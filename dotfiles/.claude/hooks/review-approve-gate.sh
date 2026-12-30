#!/usr/bin/env bash
# PreToolUse hook: hard-blocks GitHub PR review APPROVE posts.
#
# ORG POLICY: all PRs require human review before approval. Claude is
# structurally not permitted to post an approve — the final approval click
# must be a human's, so the human has the chance to review first. This is a
# compliance boundary, NOT a preference: there is deliberately no go-ahead,
# sentinel, or auto-mode path that lets Claude approve. When blocked, run the
# printed command yourself after you have reviewed. This hook blocks three
# surfaces:
#   1. `review-tool.py post --yes` when the derived event is APPROVE
#      (derivation reuses review-tool.py's own parse_selection() via
#      review-approve-gate.py — no reimplementation, no drift)
#   2. raw `gh pr review --approve`
#   3. raw `gh api .../pulls/<n>/reviews` POST with event=APPROVE. An --input
#      post is allowed only when its JSON file's event is exactly
#      REQUEST_CHANGES and the command is a single plain `gh api` call
#      (checked by review-approve-gate.py --input-command); anything it can't
#      verify fails closed. A reviews call counts as a post when it uses
#      --input or fields, even without an explicit --method POST, because gh
#      then defaults to POST.
#
#   4. `github-pr-utils/post-review.sh ... APPROVE` (backstop; the script
#      also refuses APPROVE itself)
#
# `review-tool.py repost` is NEVER gated — it deletes+reposts individual
# inline comments and carries no review event.

INPUT=$(cat)
TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty')
[ "$TOOL" != "Bash" ] && exit 0

CMD=$(echo "$INPUT" | jq -r '.tool_input.command // empty')
[ -z "$CMD" ] && exit 0

# --- Step 1b: github-pr-utils post-review.sh with an APPROVE event ---
# The script refuses APPROVE itself; this is the backstop in case it's edited,
# since the gh call it makes is invisible to this hook.
if echo "$CMD" | grep -qE 'post-review\.sh\b' && echo "$CMD" | grep -qiE '\bAPPROVE\b'; then
  REASON="Blocked: post-review.sh is being run with an APPROVE event. Org policy requires every PR to be human-reviewed before approval, so Claude cannot post an approve — there is no go-ahead or auto-mode exception. Review the PR, then run it yourself:

$CMD"
  jq -nc --arg r "$REASON" '{decision:"block", reason:$r}'
  exit 0
fi

# --- Step 2: skip commands with no post intent ---
HAS_YES=0
echo "$CMD" | grep -qE '(\s|^)--yes(\s|$)|(\s|^)-y(\s|$)' && HAS_YES=1

IS_RAW_GH_APPROVE=0
if echo "$CMD" | grep -qE 'gh\s+pr\s+review\b' && echo "$CMD" | grep -qE '\s--approve\b'; then
  IS_RAW_GH_APPROVE=1
fi

IS_RAW_GH_API_REVIEWS_POST=0
if echo "$CMD" | grep -qE 'pulls/[0-9]+/reviews\b'; then
  if echo "$CMD" | grep -qE '(--method[=[:space:]]+POST|-X[[:space:]]*POST)'; then
    IS_RAW_GH_API_REVIEWS_POST=1
  elif ! echo "$CMD" | grep -qE '(--method[=[:space:]]+GET|-X[[:space:]]*GET)' \
    && echo "$CMD" | grep -qE '(^|[[:space:]])(--input|--field|--raw-field|-f|-F)([=[:space:]]|$)'; then
    IS_RAW_GH_API_REVIEWS_POST=1
  fi
fi

if [ "$HAS_YES" -eq 0 ] && [ "$IS_RAW_GH_APPROVE" -eq 0 ] && [ "$IS_RAW_GH_API_REVIEWS_POST" -eq 0 ]; then
  exit 0
fi

# --- Step 3: raw `gh pr review --approve` ---
if [ "$IS_RAW_GH_APPROVE" -eq 1 ]; then
  REASON="Blocked: this is a raw 'gh pr review --approve'. Org policy requires every PR to be human-reviewed before approval, so Claude cannot post an approve — there is no go-ahead or auto-mode exception. Review the PR, then run it yourself:

$CMD"
  jq -nc --arg r "$REASON" '{decision:"block", reason:$r}'
  exit 0
fi

# --- Step 4: raw `gh api .../pulls/<n>/reviews` POST ---
if [ "$IS_RAW_GH_API_REVIEWS_POST" -eq 1 ]; then
  if echo "$CMD" | grep -qE '\bAPPROVE\b'; then
    REASON="Blocked: this 'gh api' call posts a PR review with event=APPROVE. Org policy requires every PR to be human-reviewed before approval, so Claude cannot post an approve — there is no go-ahead or auto-mode exception. Review the PR, then run it yourself:

$CMD"
    jq -nc --arg r "$REASON" '{decision:"block", reason:$r}'
    exit 0
  fi

  if echo "$CMD" | grep -qE '\-\-input\b'; then
    CWD=$(echo "$INPUT" | jq -r '.cwd // empty')
    RESULT=$(python3 "$HOME/.claude/scripts/review-approve-gate.py" --input-command "$CMD" --cwd "$CWD" 2>/dev/null)
    RC=$?
    case "$RC" in
      0)
        exit 0
        ;;
      2)
        REASON="Blocked: this 'gh api' call posts a PR review whose --input payload has event=APPROVE. Org policy requires every PR to be human-reviewed before approval, so Claude cannot post an approve — there is no go-ahead or auto-mode exception. Review the PR, then run it yourself:

$CMD"
        ;;
      *)
        REASON="Blocked (fail-closed): this 'gh api' call posts a PR review via --input and its event couldn't be verified as REQUEST_CHANGES${RESULT:+ — $(echo "$RESULT" | head -n 1)}. It is refused rather than assumed safe. Run it yourself:

$CMD"
        ;;
    esac
    jq -nc --arg r "$REASON" '{decision:"block", reason:$r}'
    exit 0
  fi

  # POST to .../reviews with neither a literal APPROVE nor --input (e.g.
  # event passed as some other inline flag) — event is still unverifiable
  # from the command string. Fail closed.
  REASON="Blocked (fail-closed): this 'gh api' call posts a PR review but the event couldn't be verified from the command. Run it yourself:

$CMD"
  jq -nc --arg r "$REASON" '{decision:"block", reason:$r}'
  exit 0
fi

# --- Step 5: review-tool.py post --yes ---
# \bpost\b requires a word boundary on both sides, so it does not match
# inside `repost` (no boundary between the 'e' of 're' and the 'p' of
# 'post') — repost is never gated. Covered by review-approve-gate.test.py.
if echo "$CMD" | grep -qE 'review-tool\.py' && echo "$CMD" | grep -qE '\bpost\b' && [ "$HAS_YES" -eq 1 ]; then
  RESULT=$(python3 "$HOME/.claude/scripts/review-approve-gate.py" --command "$CMD" 2>/dev/null)
  RC=$?

  case "$RC" in
    0)
      exit 0
      ;;
    2)
      REASON="Blocked: this review resolves to APPROVE. Org policy requires every PR to be human-reviewed before approval, so Claude cannot post an approve — there is no go-ahead or auto-mode exception. Review the PR, then run it yourself:

$RESULT"
      jq -nc --arg r "$REASON" '{decision:"block", reason:$r}'
      exit 0
      ;;
    3)
      REASON="Blocked (fail-closed): the review event couldn't be verified from the sidecar, so it's refused rather than assumed safe. Run it yourself:

$RESULT"
      jq -nc --arg r "$REASON" '{decision:"block", reason:$r}'
      exit 0
      ;;
    *)
      REASON="Blocked (fail-closed): couldn't verify the review event for this command. Run it yourself:

$CMD"
      jq -nc --arg r "$REASON" '{decision:"block", reason:$r}'
      exit 0
      ;;
  esac
fi

exit 0
