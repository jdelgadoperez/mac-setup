#!/usr/bin/env bash
#
# pr-diff-since-review.sh — Compute the "diff-of-diff" for a PR since a reviewer's
# most recent review, so re-review flows can scope to only the new commits.
#
# Shared by: /jdp:review:re-review-pr and /jdp:review:pr (re-review mode). Keeps the
# "changes since last review" logic in one place so it doesn't drift across commands.
#
# Usage:
#   pr-diff-since-review.sh <pr_number> <owner>/<repo> [reviewer_login]
#
# Reviewer defaults to userGithubHandle from ~/.claude/config/github-project-config.json,
# falling back to "jdelgadoperez".
#
# Outputs (under ./tmp/pr-<n>/since-review/):
#   reviewer.txt       — the reviewer login used
#   last-sha.txt       — commit_id of the reviewer's most recent review
#   head-sha.txt       — current PR head SHA
#   diff-of-diff.patch — unified diff from last-sha..head-sha (new commits only)
#   files.txt          — filenames changed since the last review
#   summary.txt        — human-readable one-liner (also printed to stdout)
#
# Exit codes:
#   0  success — diff-of-diff written
#   2  usage / bad arguments
#   3  NO_PRIOR_REVIEW   — reviewer has no prior review on this PR (caller falls back)
#   4  NO_NEW_COMMITS    — reviewer's last review is at current HEAD (nothing new)
#
# Sentinel strings are printed to stdout for codes 3/4 so callers can branch on
# text as well as exit code.

set -euo pipefail

if [[ $# -lt 2 ]]; then
  echo "usage: pr-diff-since-review.sh <pr_number> <owner>/<repo> [reviewer_login]" >&2
  exit 2
fi

PR="$1"
REPO_SLUG="$2"
OWNER="${REPO_SLUG%%/*}"
REPO="${REPO_SLUG##*/}"

if [[ -z "$OWNER" || -z "$REPO" || "$OWNER" == "$REPO_SLUG" ]]; then
  echo "error: second argument must be <owner>/<repo> (got '$REPO_SLUG')" >&2
  exit 2
fi

CONFIG="$HOME/.claude/config/github-project-config.json"
DEFAULT_REVIEWER="jdelgadoperez"
if [[ -f "$CONFIG" ]]; then
  cfg_handle="$(jq -r '.userGithubHandle // empty' "$CONFIG" 2>/dev/null || true)"
  [[ -n "$cfg_handle" ]] && DEFAULT_REVIEWER="$cfg_handle"
fi
REVIEWER="${3:-$DEFAULT_REVIEWER}"

OUTDIR="./tmp/pr-${PR}/since-review"
mkdir -p "$OUTDIR"
printf '%s\n' "$REVIEWER" > "$OUTDIR/reviewer.txt"

HEAD_SHA="$(gh pr view "$PR" --repo "$REPO_SLUG" --json headRefOid --jq '.headRefOid')"
if [[ -z "$HEAD_SHA" ]]; then
  echo "error: could not resolve head SHA for PR #$PR in $REPO_SLUG" >&2
  exit 2
fi
printf '%s\n' "$HEAD_SHA" > "$OUTDIR/head-sha.txt"

# Most recent review by the reviewer that carries a commit_id (the SHA it was
# submitted against). Case-insensitive login match.
REVIEWS_JSON="$(gh api "repos/${OWNER}/${REPO}/pulls/${PR}/reviews?per_page=100")"
LAST_SHA="$(printf '%s' "$REVIEWS_JSON" | jq -r --arg rev "$REVIEWER" '
  [ .[]
    | select(((.user.login // "") | ascii_downcase) == ($rev | ascii_downcase))
    | select(.commit_id != null) ]
  | sort_by(.submitted_at)
  | last
  | .commit_id // empty')"

if [[ -z "$LAST_SHA" ]]; then
  echo "NO_PRIOR_REVIEW"
  echo "No prior review by '$REVIEWER' on $REPO_SLUG#$PR — caller should fall back to a full review." > "$OUTDIR/summary.txt"
  cat "$OUTDIR/summary.txt"
  exit 3
fi
printf '%s\n' "$LAST_SHA" > "$OUTDIR/last-sha.txt"

if [[ "$LAST_SHA" == "$HEAD_SHA" ]]; then
  echo "NO_NEW_COMMITS"
  echo "Reviewer '$REVIEWER' last reviewed at HEAD ($HEAD_SHA) — no new commits to re-review." > "$OUTDIR/summary.txt"
  cat "$OUTDIR/summary.txt"
  exit 4
fi

# base...head (three-dot) diff. last_sha is an ancestor of head_sha on the PR
# branch, so merge-base == last_sha and this is exactly the new commits' changes.
gh api "repos/${OWNER}/${REPO}/compare/${LAST_SHA}...${HEAD_SHA}" \
  -H "Accept: application/vnd.github.v3.diff" > "$OUTDIR/diff-of-diff.patch"

gh api "repos/${OWNER}/${REPO}/compare/${LAST_SHA}...${HEAD_SHA}" \
  --jq '.files[].filename' > "$OUTDIR/files.txt" 2>/dev/null || true

FILE_COUNT="$(wc -l < "$OUTDIR/files.txt" | tr -d ' ')"
SHORT_LAST="${LAST_SHA:0:7}"
SHORT_HEAD="${HEAD_SHA:0:7}"
printf 'Diff-of-diff for %s#%s since %s review %s..%s — %s file(s) changed.\n' \
  "$REPO_SLUG" "$PR" "$REVIEWER" "$SHORT_LAST" "$SHORT_HEAD" "$FILE_COUNT" > "$OUTDIR/summary.txt"
cat "$OUTDIR/summary.txt"
