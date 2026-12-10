#!/bin/bash
# review-prs-enrich.sh - Enrich PR lists from review-prs-fetch.sh with review status fields.
#
# Reads fetch JSON from stdin. Runs all gh pr view calls in parallel (one per PR),
# computes state/approvals/status/action from the skill's status matrix, and outputs
# enriched JSON with the same top-level structure (review_requested, watched_authors, meta).
#
# Usage:
#   ./review-prs-fetch.sh | ./review-prs-enrich.sh
#   cat fetch-output.json | ./review-prs-enrich.sh
#
# Each enriched PR gains these fields:
#   state       — Ready | Draft | Merged | Closed
#   approvals   — count of APPROVED reviews (all reviewers)
#   status      — New | Approved | Needs re-review | Changes requested | Reviewed
#   action      — Review | Re-review | Waiting | Done
#   headRefOid  — current head commit SHA

set -uo pipefail

# Bot logins (case-insensitive substring match) come from `.botLogins` in the GitHub
# config, with a generic built-in fallback.
BOTS_PATTERN="dependabot|github-actions|sonarcloud|coderabbitai"
GITHUB_CONFIG="$HOME/.claude/config/github-project-config.json"
if [ -f "$GITHUB_CONFIG" ]; then
    CONFIGURED_BOTS=$(jq -r '(.botLogins // []) | map(sub("\\[bot\\]$"; "")) | join("|")' "$GITHUB_CONFIG" 2>/dev/null || true)
    [ -n "$CONFIGURED_BOTS" ] && BOTS_PATTERN="$CONFIGURED_BOTS"
fi

USER_LOGIN=$(gh api user --jq .login 2>/dev/null || true)
if [ -z "${USER_LOGIN:-}" ]; then
    echo "Error: could not determine GitHub login via gh api user" >&2
    exit 1
fi

INPUT=$(cat)

WORK_DIR=$(mktemp -d -t review-prs-enrich.XXXXXX)
trap 'rm -rf "$WORK_DIR"' EXIT

# ---------------------------------------------------------------------------
# enrich_one_pr: fetch gh details for a single PR and write enriched JSON
# ---------------------------------------------------------------------------
enrich_one_pr() {
    local pr_json="$1"
    local out="$2"

    local repo_full num
    repo_full=$(echo "$pr_json" | jq -r '.repository.nameWithOwner')
    num=$(echo "$pr_json" | jq -r '.number')

    local details
    if ! details=$(gh pr view "$num" --repo "$repo_full" \
            --json state,isDraft,reviews,headRefOid 2>/dev/null); then
        details='{}'
    fi

    echo "$pr_json" | jq \
        --argjson d "$details" \
        --arg user "$USER_LOGIN" \
        --arg bots "$BOTS_PATTERN" '
        ($d.isDraft // false) as $draft |
        ($d.state // "OPEN") as $raw_state |
        ($d.headRefOid // "") as $head |
        ($d.reviews // []) as $reviews |

        # PR lifecycle state
        (if $draft then "Draft"
         elif $raw_state == "MERGED" then "Merged"
         elif $raw_state == "CLOSED" then "Closed"
         else "Ready"
         end) as $state |

        # Approval count: deduplicate per reviewer (keep latest review per person),
        # then count APPROVED. Prevents double-counting when a reviewer approved
        # and later requested changes (old APPROVED event would still be in history).
        # Bots are excluded for the same reason as the status matrix.
        ($reviews
         | map(select(.author.login | test($bots; "i") | not))
         | group_by(.author.login)
         | map(sort_by(.submittedAt) | last)
         | map(select(.state == "APPROVED"))
         | length) as $approvals |

        # User latest review, bots excluded
        ($reviews
            | map(select(
                .author.login == $user
                and (.author.login | test($bots; "i") | not)
              ))
            | sort_by(.submittedAt) | last // null) as $ur |

        # Status matrix (from review-prs skill)
        (if $ur == null then "New"
         elif $ur.state == "APPROVED" then
             if ($ur.commit.oid // "") == $head then "Approved" else "Needs re-review" end
         elif $ur.state == "CHANGES_REQUESTED" then
             if ($ur.commit.oid // "") == $head then "Changes requested" else "Needs re-review" end
         elif $ur.state == "COMMENTED" then
             if ($ur.commit.oid // "") == $head then "Reviewed" else "Needs re-review" end
         else "Needs re-review"
         end) as $status |

        # Action derived from status
        (if $status == "New" then "Review"
         elif $status == "Approved" then "Done"
         elif $status == "Needs re-review" then "Re-review"
         else "Waiting"
         end) as $action |

        . + {state: $state, approvals: $approvals, status: $status, action: $action, headRefOid: $head}
    ' > "$out" 2>/dev/null || echo "$pr_json" > "$out"
}

# ---------------------------------------------------------------------------
# enrich_array: enrich all PRs in a JSON array, all gh calls run in parallel
# ---------------------------------------------------------------------------
enrich_array() {
    local prs_json="$1"
    local tag="$2"

    local count
    count=$(echo "$prs_json" | jq 'length')

    if [ "$count" -eq 0 ]; then
        echo "[]"
        return
    fi

    local pids=()
    local files=()

    for i in $(seq 0 $((count - 1))); do
        local pr out
        pr=$(echo "$prs_json" | jq -c ".[$i]")
        out="$WORK_DIR/${tag}-${i}.json"
        files+=("$out")
        enrich_one_pr "$pr" "$out" &
        pids+=($!)
    done

    for pid in "${pids[@]}"; do
        wait "$pid" 2>/dev/null || true
    done

    jq -s '.' "${files[@]}"
}

# ---------------------------------------------------------------------------
# Main: enrich both arrays concurrently
# ---------------------------------------------------------------------------
RR_JSON=$(echo "$INPUT" | jq -c '.review_requested // []')
WA_JSON=$(echo "$INPUT" | jq -c '.watched_authors // []')
META_JSON=$(echo "$INPUT" | jq -c '.meta // {}')

RR_FILE="$WORK_DIR/rr.json"
WA_FILE="$WORK_DIR/wa.json"

enrich_array "$RR_JSON" "rr" > "$RR_FILE" &
PID_RR=$!
enrich_array "$WA_JSON" "wa" > "$WA_FILE" &
PID_WA=$!

wait $PID_RR
wait $PID_WA

jq -nc \
    --argjson rr "$(cat "$RR_FILE")" \
    --argjson wa "$(cat "$WA_FILE")" \
    --argjson meta "$META_JSON" \
    '{review_requested: $rr, watched_authors: $wa, meta: $meta}'
