#!/usr/bin/env bash
# Fetch every comment surface of a PR with plain `gh`.
#
# The /jdp:review:pr command family requires meta, files, diff, review
# submissions, inline comments, issue-level comments (where substantive design
# back-and-forth often lives, not in inline comments) and GraphQL
# review-threads (RESOLVED + OUTDATED state, which the REST /comments endpoint
# omits) — see assert-pr-context.py's --require list. This script fetches all
# of them and writes manifest.json in the shape assert-pr-context.py expects
# ({repo, pr, artifacts: {name: {size, mtime}}}).
#
# Usage: fetch-pr-data.sh <PR_NUMBER> <OWNER>/<REPO>
# Output: ./tmp/pr-<N>/{meta,files,reviews,comments,issue-comments,review-threads,manifest}.json,
#         ./tmp/pr-<N>/diff.patch
#
# Requires: gh CLI authenticated.

set -euo pipefail

PR_NUMBER="${1:?Usage: fetch-pr-data.sh <PR_NUMBER> <OWNER>/<REPO>}"
REPO="${2:?Usage: fetch-pr-data.sh <PR_NUMBER> <OWNER>/<REPO>}"
TMP_DIR="./tmp/pr-${PR_NUMBER}"

mkdir -p "${TMP_DIR}"

echo "Fetching PR metadata..."
gh pr view "${PR_NUMBER}" --repo "${REPO}" \
  --json number,url,title,body,isDraft,headRefName,baseRefName,headRefOid,baseRefOid,additions,deletions,changedFiles,author,headRepository,headRepositoryOwner \
  | jq '. + {currentHeadRefOid: .headRefOid}' > "${TMP_DIR}/meta.json"

echo "Fetching changed files..."
gh api "repos/${REPO}/pulls/${PR_NUMBER}/files?per_page=100" --paginate | jq -s 'add // []' > "${TMP_DIR}/files.json"

echo "Fetching diff..."
gh pr diff "${PR_NUMBER}" --repo "${REPO}" > "${TMP_DIR}/diff.patch"

echo "Fetching review submissions..."
gh api "repos/${REPO}/pulls/${PR_NUMBER}/reviews" --paginate | jq -s 'add // []' > "${TMP_DIR}/reviews.json"

echo "Fetching inline review comments..."
gh api "repos/${REPO}/pulls/${PR_NUMBER}/comments" --paginate | jq -s 'add // []' > "${TMP_DIR}/comments.json"

echo "Fetching issue-level conversation comments..."
gh api "repos/${REPO}/issues/${PR_NUMBER}/comments" --paginate | jq -s 'add' > "${TMP_DIR}/issue-comments.json"

echo "Fetching review threads via GraphQL (resolved + outdated state)..."
OWNER="${REPO%%/*}"
NAME="${REPO##*/}"
GRAPHQL_REVIEW_THREADS='
query($owner: String!, $repo: String!, $pr: Int!, $cursor: String) {
  repository(owner: $owner, name: $repo) {
    pullRequest(number: $pr) {
      reviewThreads(first: 100, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes {
          id
          isResolved
          isOutdated
          comments(first: 1) {
            nodes {
              id
              databaseId
              path
              line
              body
              author { login __typename }
            }
          }
        }
      }
    }
  }
}'

# Paginate — a PR can have >100 review threads; re-review-preflight.py's
# fixed first:100 silently drops threads beyond that. Loop until hasNextPage
# is false and merge all pages into one array.
CURSOR="null"
ALL_THREADS="[]"
while true; do
  GRAPHQL_ERR="$(mktemp)"
  if ! PAGE=$(gh api graphql -f query="$GRAPHQL_REVIEW_THREADS" \
    -F owner="$OWNER" -F repo="$NAME" -F pr="$PR_NUMBER" \
    -F cursor="$CURSOR" 2>"$GRAPHQL_ERR"); then
    echo "FAIL: review-threads GraphQL query failed (auth expiry, rate limit, or schema drift) — not silently reporting zero threads." >&2
    cat "$GRAPHQL_ERR" >&2
    rm -f "$GRAPHQL_ERR"
    exit 1
  fi
  rm -f "$GRAPHQL_ERR"
  NODES=$(echo "$PAGE" | jq '.data.repository.pullRequest.reviewThreads.nodes')
  ALL_THREADS=$(jq -n --argjson a "$ALL_THREADS" --argjson b "$NODES" '$a + $b')
  HAS_NEXT=$(echo "$PAGE" | jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage')
  if [[ "$HAS_NEXT" != "true" ]]; then
    break
  fi
  CURSOR=$(echo "$PAGE" | jq -r '.data.repository.pullRequest.reviewThreads.pageInfo.endCursor')
done
echo "{\"data\":{\"repository\":{\"pullRequest\":{\"reviewThreads\":{\"nodes\":${ALL_THREADS}}}}}}" > "${TMP_DIR}/review-threads.json"

echo "Writing manifest.json..."
python3 - "${TMP_DIR}" "${REPO}" "${PR_NUMBER}" <<'PYEOF'
import json
import os
import sys
import time

tmp_dir, repo, pr = sys.argv[1], sys.argv[2], int(sys.argv[3])

artifact_files = {
    "meta": "meta.json",
    "files": "files.json",
    "diff": "diff.patch",
    "reviews": "reviews.json",
    "comments": "comments.json",
    "issue-comments": "issue-comments.json",
    "review-threads": "review-threads.json",
}

artifacts = {}
for name, filename in artifact_files.items():
    path = os.path.join(tmp_dir, filename)
    if os.path.exists(path):
        st = os.stat(path)
        artifacts[name] = {"size": st.st_size, "mtime": st.st_mtime}

manifest = {
    "repo": repo,
    "pr": pr,
    "fetched_at": time.time(),
    "artifacts": artifacts,
}

with open(os.path.join(tmp_dir, "manifest.json"), "w") as f:
    json.dump(manifest, f, indent=2)
PYEOF

echo "Done. Output: ${TMP_DIR}/"
