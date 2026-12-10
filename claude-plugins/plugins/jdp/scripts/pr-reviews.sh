#!/usr/bin/env bash
# Fetch non-empty PR reviews (excluding inline COMMENTED state)
# Usage: pr-reviews.sh <pr_number> <repo> [min_id]
#   pr_number  - PR number (required)
#   repo       - GitHub repo as owner/repo, e.g. owner/repo (required)
#   min_id     - Only show reviews with id > this value (default: 0)

set -euo pipefail

PR_NUMBER="${1:?Usage: pr-reviews.sh <pr_number> <owner>/<repo> [min_id]}"
REPO="${2:?Usage: pr-reviews.sh <pr_number> <owner>/<repo> [min_id]}"
MIN_ID="${3:-0}"

# Validate PR_NUMBER is a positive integer (prevent path traversal in URL)
if ! [[ "$PR_NUMBER" =~ ^[0-9]+$ ]]; then
  echo "ERROR: PR_NUMBER must be a positive integer: $PR_NUMBER" >&2
  exit 1
fi

# Validate REPO format to prevent path traversal (must be owner/repo)
if ! [[ "$REPO" =~ ^[a-zA-Z0-9_.-]+/[a-zA-Z0-9_.-]+$ ]]; then
  echo "ERROR: Invalid REPO format: $REPO" >&2
  exit 1
fi

# Validate MIN_ID is a non-negative integer
if ! [[ "$MIN_ID" =~ ^[0-9]+$ ]]; then
  echo "ERROR: MIN_ID must be a non-negative integer: $MIN_ID" >&2
  exit 1
fi

gh api "repos/${REPO}/pulls/${PR_NUMBER}/reviews" \
  --jq "[.[] | select(.id > ${MIN_ID} and .body != \"\" and .state != \"COMMENTED\") | {id: .id, user: .user.login, body: .body, state: .state}]"
