#!/bin/bash
# review-prs-fetch.sh - Fetch PRs from all three sources for /jdp:review:prs.
#
# Runs in parallel:
#   Source 1: PRs where user is a requested reviewer (gh search --review-requested=@me)
#   Source 2: PRs from /notifications?reason=review_requested, filtered to OPEN PRs
#             where the user is currently in reviewRequests (catches re-reviews and
#             primary reviews that gh search misses due to index lag)
#   Source 3: PRs from watched authors in ~/.claude/config/watched-authors.json
#
# Optional org filter: if ~/.claude/config/github-project-config.json sets `.org`,
# every source is restricted to repos owned by that org. Otherwise no org filter.
#
# Output: single JSON blob with all three source results, deduplicated, plus a meta
# block showing which sources ran and their counts. Existence of the meta block is
# the signal that all sources ran.
#
# Usage:
#   review-prs-fetch.sh [--watched] [--author=<login>]
#
# Flags:
#   --watched          Opt in to Source 3 (watched authors). When omitted, Source 3 is
#                      skipped entirely and meta.watched_authors_status = "not-requested".
#   --author=<login>   Filter the review-requested list to PRs authored by <login>
#                      (case-insensitive). Does not affect the watched-authors list.
#
# Flags are order-independent. All are additive — omitting them preserves the prior
# default behavior except that Source 3 now requires --watched.
#
# Exit codes:
#   0  Success — JSON emitted on stdout
#   1  gh auth failure or other fatal error

set -e

WATCHED_FLAG="false"
AUTHOR_FILTER=""
for arg in "$@"; do
    case "$arg" in
        --watched)    WATCHED_FLAG="true" ;;
        --author=*)   AUTHOR_FILTER="${arg#--author=}" ;;
    esac
done

CONFIG_FILE="$HOME/.claude/config/watched-authors.json"
GITHUB_CONFIG="$HOME/.claude/config/github-project-config.json"
ORG=""
if [ -f "$GITHUB_CONFIG" ]; then
    ORG=$(jq -r '.org // empty' "$GITHUB_CONFIG" 2>/dev/null || true)
fi
TMPDIR=$(mktemp -d -t review-prs-fetch.XXXXXX)
trap 'rm -rf "$TMPDIR"' EXIT

source1_file="$TMPDIR/source1.json"
source2_file="$TMPDIR/source2.json"
source3_file="$TMPDIR/source3.json"
meta_file="$TMPDIR/meta.json"

# Common fields fetched from gh search
COMMON_FIELDS="number,title,author,repository,url,createdAt,isDraft"

# ---- Source 1: review-requested ----
fetch_source1() {
    local org_args=()
    [ -n "$ORG" ] && org_args=(--owner="$ORG")
    gh search prs --review-requested=@me --state=open "${org_args[@]}" --json "$COMMON_FIELDS" --limit 25 2>"$TMPDIR/s1.err" \
        | jq -c '.' > "$source1_file" \
        || echo '[]' > "$source1_file"
}

# ---- Source 2: notifications + reviewRequests membership check ----
# Uses /notifications?reason=review_requested instead of `gh search prs --reviewed-by=@me`
# because the search index is unreliable — re-review requests can take ~30 min to
# surface, or sometimes return 0 results entirely (transient index outages).
# Notifications API is realtime and reliable; we then verify each PR is still
# OPEN and the user is currently in reviewRequests (notifications persist after
# the request is satisfied, so this filter is required).
fetch_source2() {
    local user_login
    user_login=$(gh api user --jq .login 2>/dev/null || echo "")

    if [ -z "$user_login" ]; then
        echo "[]" > "$source2_file"
        return
    fi

    # Pull review_requested notifications across all repos (paginated up to 100).
    # Optionally filter to the configured org; dedupe on (repo, number).
    local candidates
    candidates=$(gh api '/notifications?all=true&participating=true&per_page=100' 2>"$TMPDIR/s2.err" \
        | jq -c --arg org "$ORG" '[.[]
            | select(.reason == "review_requested")
            | select(.subject.type == "PullRequest")
            | select($org == "" or (.repository.full_name | startswith($org + "/")))
            | {
                repo_full: .repository.full_name,
                repo: (.repository.full_name | split("/")[1]),
                number: (.subject.url | split("/") | last | tonumber)
              }
        ] | unique_by("\(.repo_full)#\(.number)")' \
        || echo '[]')

    if [ "$candidates" = "[]" ] || [ -z "$candidates" ]; then
        echo "[]" > "$source2_file"
        return
    fi

    local tmp_s2="$TMPDIR/s2-filtered.jsonl"
    : > "$tmp_s2"

    # Use process substitution so the while loop runs in the parent shell — this
    # keeps backgrounded jobs as direct children of fetch_source2, so `wait` on
    # the collected PIDs actually reaches them. A pipe-into-while form would put
    # `&` jobs in a subshell and the script's EXIT trap could remove $TMPDIR
    # before those subshells finished writing.
    local pids=()
    while IFS= read -r cand; do
        [ -z "$cand" ] && continue
        local repo_full repo num
        repo_full=$(echo "$cand" | jq -r '.repo_full')
        repo=$(echo "$cand" | jq -r '.repo')
        num=$(echo "$cand" | jq -r '.number')
        (
            # Fetch full PR data; skip if closed/merged or user no longer requested.
            local pr_json
            pr_json=$(gh pr view "$num" --repo "$repo_full" \
                --json number,title,author,url,createdAt,isDraft,state,reviewRequests \
                2>/dev/null || echo '{}')

            local state requested author_login
            state=$(echo "$pr_json" | jq -r '.state // empty')
            author_login=$(echo "$pr_json" | jq -r '.author.login // empty')
            requested=$(echo "$pr_json" | jq -c '[.reviewRequests[]?.login // empty]')

            if [ "$state" = "OPEN" ] \
                && [ "$author_login" != "$user_login" ] \
                && echo "$requested" | jq -e --arg u "$user_login" 'index($u)' >/dev/null 2>&1; then
                # Reshape to match Source 1's gh-search output schema.
                echo "$pr_json" | jq -c --arg repo_full "$repo_full" --arg repo "$repo" '{
                    number,
                    title,
                    author,
                    url,
                    createdAt,
                    isDraft,
                    repository: {name: $repo, nameWithOwner: $repo_full}
                }' >> "$tmp_s2"
            fi
        ) &
        pids+=($!)
    done < <(echo "$candidates" | jq -c '.[]')

    for pid in "${pids[@]}"; do
        wait "$pid" 2>/dev/null || true
    done

    if [ -s "$tmp_s2" ]; then
        jq -s '.' "$tmp_s2" > "$source2_file"
    else
        echo "[]" > "$source2_file"
    fi
}

# ---- Source 3: watched authors (optional org filter) ----
fetch_source3() {
    if [ "$WATCHED_FLAG" != "true" ]; then
        echo "[]" > "$source3_file"
        echo "not-requested" > "$TMPDIR/s3.status"
        return
    fi

    if [ ! -f "$CONFIG_FILE" ]; then
        echo "[]" > "$source3_file"
        echo "missing-config" > "$TMPDIR/s3.status"
        return
    fi

    local authors
    authors=$(jq -r '.authors[]?' "$CONFIG_FILE" 2>/dev/null)

    if [ -z "$authors" ]; then
        echo "[]" > "$source3_file"
        echo "no-authors" > "$TMPDIR/s3.status"
        return
    fi

    # Fetch each author in parallel — one gh call each (multi-author flags silently fail)
    local tmp_s3_raw="$TMPDIR/s3-raw.jsonl"
    : > "$tmp_s3_raw"

    while IFS= read -r author; do
        [ -z "$author" ] && continue
        (
            gh search prs --author="$author" --state=open --json "$COMMON_FIELDS" --limit 10 2>/dev/null \
                | jq -c '.[]?' >> "$tmp_s3_raw" 2>/dev/null || true
        ) &
    done <<< "$authors"
    wait

    if [ ! -s "$tmp_s3_raw" ]; then
        echo "[]" > "$source3_file"
        echo "no-results" > "$TMPDIR/s3.status"
        return
    fi

    # Optional org filter
    local tmp_s3_scoped="$TMPDIR/s3-scoped.jsonl"
    jq -c --arg org "$ORG" 'select($org == "" or (.repository.nameWithOwner | startswith($org + "/")))' "$tmp_s3_raw" > "$tmp_s3_scoped" 2>/dev/null || : > "$tmp_s3_scoped"

    if [ ! -s "$tmp_s3_scoped" ]; then
        echo "[]" > "$source3_file"
        echo "filtered-out" > "$TMPDIR/s3.status"
        return
    fi

    jq -s '.' "$tmp_s3_scoped" > "$source3_file"
    echo "unfiltered" > "$TMPDIR/s3.status"
}

# ---- Run all three sources in parallel ----
fetch_source1 &
PID1=$!
fetch_source2 &
PID2=$!
fetch_source3 &
PID3=$!

wait $PID1
S1_EXIT=$?
wait $PID2
S2_EXIT=$?
wait $PID3
S3_EXIT=$?

# ---- Merge + dedupe ----
# Source 1 + 2 = review-requested list (dedupe by repo.name + number)
# Source 3 = watched-authors list, excluding any already in review-requested

REVIEW_REQUESTED=$(jq -sc '
    (.[0] + .[1])
    | unique_by("\(.repository.name)#\(.number)")
' "$source1_file" "$source2_file" 2>/dev/null || echo "[]")

# Optional author filter — narrow review-requested to PRs by a single login
# (case-insensitive). Applied only to the review-requested list, not watched.
if [ -n "$AUTHOR_FILTER" ]; then
    REVIEW_REQUESTED=$(echo "$REVIEW_REQUESTED" | jq -c --arg a "$AUTHOR_FILTER" '
        map(select((.author.login // "") | ascii_downcase == ($a | ascii_downcase)))
    ' 2>/dev/null || echo "[]")
fi

WATCHED=$(jq -sc --argjson rr "$REVIEW_REQUESTED" '
    .[0]
    | map(select(
        [.repository.name, .number] as $key
        | ($rr | map([.repository.name, .number]) | index($key) | not)
    ))
' "$source3_file" 2>/dev/null || echo "[]")

# ---- Meta block ----
RR_COUNT=$(echo "$REVIEW_REQUESTED" | jq 'length' 2>/dev/null || echo 0)
W_COUNT=$(echo "$WATCHED" | jq 'length' 2>/dev/null || echo 0)
S3_STATUS=$(cat "$TMPDIR/s3.status" 2>/dev/null || echo "unknown")

AUTHORS_LIST=$(jq -c '.authors // []' "$CONFIG_FILE" 2>/dev/null || echo "[]")
FILTER_LABEL="${ORG:-none}"

GENERATED_AT=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

jq -nc \
    --argjson rr "$REVIEW_REQUESTED" \
    --argjson w "$WATCHED" \
    --arg rrCount "$RR_COUNT" \
    --arg wCount "$W_COUNT" \
    --arg s1Exit "$S1_EXIT" \
    --arg s2Exit "$S2_EXIT" \
    --arg s3Exit "$S3_EXIT" \
    --arg s3Status "$S3_STATUS" \
    --arg watchedFlag "$WATCHED_FLAG" \
    --arg authorFilter "$AUTHOR_FILTER" \
    --argjson authors "$AUTHORS_LIST" \
    --arg filter "$FILTER_LABEL" \
    --arg generatedAt "$GENERATED_AT" \
    '{
        review_requested: $rr,
        watched_authors: $w,
        meta: {
            generated_at: $generatedAt,
            sources_run: (["review-requested", "notifications"]
                + (if $watchedFlag == "true" then ["watched-authors"] else [] end)),
            watched_flag: ($watchedFlag == "true"),
            author_filter: (if $authorFilter == "" then null else $authorFilter end),
            review_requested_count: ($rrCount | tonumber),
            watched_authors_count: ($wCount | tonumber),
            watched_authors_list: $authors,
            watched_authors_filter: $filter,
            watched_authors_status: $s3Status,
            source_exit_codes: {
                source1_review_requested: ($s1Exit | tonumber),
                source2_notifications: ($s2Exit | tonumber),
                source3_watched_authors: ($s3Exit | tonumber)
            }
        }
    }'
