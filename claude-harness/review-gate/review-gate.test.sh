#!/usr/bin/env bash
# Tests for review-gate.sh, record-review.sh, review-gate-deps.sh and bin/install-review-gate.
# Self-contained: builds throwaway repos under mktemp and points HOME at a
# temp dir, so real markers in ~/.claude are never read or touched.
# Run: bash claude-harness/review-gate/review-gate.test.sh
set -uo pipefail

HERE="$(CDPATH= cd "$(dirname "$0")" && pwd)"
GATE="$HERE/review-gate.sh"
RECORD="$HERE/record-review.sh"
INSTALL="$HERE/../../bin/install-review-gate"
DEPS="$HERE/review-gate-deps.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
export HOME="$TMP/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$TMP/gitconfig"
git config --global user.email test@example.com
git config --global user.name Test
git config --global init.defaultBranch main

PASS=0
FAIL=0

new_repo() {
  local d="$TMP/$1"
  mkdir -p "$d"
  git -C "$d" init -q
  echo x > "$d/f"
  git -C "$d" add f
  git -C "$d" commit -q -m init
  printf '%s' "$d"
}

outcome() { # output → DENY|NUDGE|SILENT|UNKNOWN
  if [ -z "$1" ]; then echo SILENT
  elif printf '%s' "$1" | jq -e '.hookSpecificOutput.permissionDecision == "deny"' >/dev/null 2>&1; then echo DENY
  elif printf '%s' "$1" | jq -e '.hookSpecificOutput | has("additionalContext")' >/dev/null 2>&1; then echo NUDGE
  else echo "UNKNOWN($1)"
  fi
}

check() { # expected label payload-json [cwd]
  local expected="$1" label="$2" payload="$3" cwd="${4:-$REPO}" out actual
  out=$(printf '%s' "$payload" | (cd "$cwd" && "$BASH" "$GATE" 2>/dev/null))
  actual=$(outcome "$out")
  if [ "$actual" = "$expected" ]; then
    printf 'PASS  %-7s %s\n' "$expected" "$label"; PASS=$((PASS + 1))
  else
    printf 'FAIL  expected=%s got=%s  %s\n' "$expected" "$actual" "$label"; FAIL=$((FAIL + 1))
  fi
}

bash_case() { # expected command [label] [cwd]
  local cwd="${4:-$REPO}"
  check "$1" "${3:-$2}" "$(jq -n --arg c "$2" --arg d "$cwd" '{tool_name:"Bash",tool_input:{command:$c},cwd:$d}')" "$cwd"
}

mcp_case() { # expected tool input-json label
  check "$1" "$4" "$(jq -n --arg t "$2" --argjson i "$3" --arg d "$REPO" '{tool_name:$t,tool_input:$i,cwd:$d}')"
}

assert() { # label command...
  local label="$1"; shift
  if "$@" >/dev/null 2>&1; then printf 'PASS  %-7s %s\n' ok "$label"; PASS=$((PASS + 1))
  else printf 'FAIL  %s\n' "$label"; FAIL=$((FAIL + 1)); fi
}

REPO=$(new_repo app)

echo "--- no reviews recorded: block PR exposure ---"
bash_case DENY "gh pr create --title x --body y"
bash_case DENY "cd $REPO && gh pr create --head br" "cd + gh pr create"
bash_case DENY "gh pr ready 12"
bash_case DENY "gh pr edit 12 --add-reviewer someone"
bash_case DENY "gh api repos/o/r/pulls/12/requested_reviewers -X POST -f 'reviewers[]=x'" "gh api requested_reviewers"
bash_case DENY "gh api repos/o/r/pulls -f title=x -f head=br -f base=main -F draft=true" "gh api POST pulls (implicit POST)"
bash_case DENY "gh api -X POST repos/o/r/pulls --input body.json" "gh api -X POST pulls --input"
bash_case DENY "gh api -X PUT repos/o/r/pulls/12/ccr/ready_for_review" "gh api ccr ready_for_review"
bash_case DENY "gh api -X PATCH repos/o/r/pulls/12 -F draft=false" "gh api PATCH draft=false"
bash_case DENY "STAFF_PREFLIGHT_SKIP=1 gh pr create" "old env bypass does nothing"
mcp_case DENY mcp__github__create_pull_request '{"title":"x","draft":true}' "GitHub MCP create_pull_request"
mcp_case DENY mcp__github__request_copilot_review '{}' "GitHub MCP request_copilot_review"
mcp_case DENY mcp__github__update_pull_request '{"draft":false}' "GitHub MCP un-draft"

echo "--- no reviews recorded: nudge or allow ---"
bash_case NUDGE "git push -u origin br"
bash_case SILENT "git push origin --delete br" "git push --delete"
bash_case SILENT "gh pr view 12"
bash_case SILENT "gh pr list"
bash_case SILENT "gh pr checks 12"
bash_case SILENT "gh pr diff 12"
bash_case SILENT "gh pr review 12 --approve"
bash_case SILENT "gh api repos/o/r/pulls" "gh api GET pulls"
bash_case SILENT "gh api repos/o/r/pulls/12/comments -f body=hi" "gh api POST comment"
bash_case SILENT "gh api -X GET repos/o/r/pulls -f state=open" "gh api -X GET with -f"
bash_case SILENT 'git commit -m "gh pr create later"' "commit message mentioning gh pr create"
# Built with printf: bash 3.2 can't parse a quoted heredoc inside $( ).
HEREDOC_COMMIT=$(printf '%s\n' 'git commit -m "$(cat <<'"'"'EOF'"'"'' 'feat: x' '' "Next: gh pr create, then gh pr ready. Don't forget." 'EOF' ')"')
bash_case SILENT "$HEREDOC_COMMIT" "heredoc commit message mentioning gh pr create/ready"
bash_case DENY 'gh api "repos/o/r/pulls" -X "POST" -f title=x' "quoted endpoint still gated"
bash_case DENY 'bash -c "gh pr create --fill"' "bash -c still gated"
bash_case DENY "eval 'gh pr ready 12'" "eval still gated"
bash_case DENY "gh pr new --fill" "gh pr new (alias of create)"
bash_case DENY "gh -R o/r pr create --fill" "global flag before pr"
bash_case DENY "gh pr view 1 || gh pr create --fill" "read-only command chained in front"
bash_case DENY "git push origin --delete old && gh pr create" "branch delete chained in front"
bash_case DENY 'URL="$(gh pr create --fill)"' "command substitution in quotes"
bash_case DENY "gh api graphql -f query='mutation { createPullRequest(input: {}) { pullRequest { url } } }'" "GraphQL createPullRequest"
bash_case DENY "gh api graphql -f query='mutation { requestReviews(input: {}) { clientMutationId } }'" "GraphQL requestReviews"
bash_case DENY "curl -s -X POST -H 'Authorization: token x' https://api.github.com/repos/o/r/pulls -d @body.json" "curl POST pulls"
bash_case DENY "bash <<EOF
gh pr create --fill
EOF" "heredoc fed to a shell"
mcp_case DENY mcp__claude_ai_GitHub__create_pull_request '{}' "claude.ai GitHub connector"
mcp_case DENY mcp__plugin_github_github__create_pull_request '{}' "GitHub plugin MCP"
bash_case SILENT "cat > notes.md <<EOF
next: gh pr create, gh pr ready
EOF" "heredoc notes mentioning gh pr create"
bash_case SILENT "git commit -F - <<'MSG'
chore: then gh pr new
MSG" "commit -F heredoc"
bash_case SILENT "gh api graphql -f query='query { repository(owner: \"o\", name: \"r\") { pullRequests(first: 1) { nodes { url } } } }'" "GraphQL read query"
bash_case SILENT "curl -s https://api.github.com/repos/o/r/pulls" "curl GET pulls"
bash_case DENY "gh \\
  pr create --fill" "line continuation after gh"
bash_case DENY "gh pr create\\
 --fill" "line continuation with no space"
bash_case NUDGE "git -C . push -u origin br" "git -C dir push"
bash_case NUDGE "git -c push.default=current push" "git -c k=v push"
bash_case SILENT "git push -d origin br" "git push -d (short delete)"
bash_case SILENT "gh pr ready 12 --undo" "gh pr ready --undo (back to draft)"
bash_case SILENT "gh api -X DELETE repos/o/r/pulls/12/requested_reviewers -f 'reviewers[]=bob'" "removing a reviewer"
bash_case SILENT "git commit -F - <<\\EOF
docs: then gh pr create
EOF" "heredoc with backslash-quoted delimiter"
bash_case SILENT "sigh pr create" "no left boundary match"
bash_case DENY "gh pr ready 1 --undo && gh pr ready 2" "--undo only exempts its own command"
bash_case DENY "gh pr ready 2 && echo --undo" "--undo elsewhere doesn't exempt"
bash_case DENY "gh api --method DELETE repos/o/r/git/refs/heads/x; gh api repos/o/r/pulls -f head=feat -f base=main -f title=t" "DELETE only exempts its own call"
bash_case DENY "(gh pr create --fill)" "subshell parens"
bash_case NUDGE "git push origin feat && git push origin -d old" "push + delete chained: still nudged"
bash_case SILENT "legit push" "push needs git as a word"
bash_case DENY 'gh pr edit 5 --body "$(cat body.md)" --add-reviewer bob' "substitution mid-command keeps the command whole"
bash_case DENY 'curl -s -H "Authorization: Bearer $(gh auth token)" https://api.github.com/repos/o/r/pulls -d @b.json' "curl with token substitution"
bash_case DENY 'gh api -X PATCH -f body="$(cat b.md)" repos/o/r/pulls/5 -F draft=false' "endpoint after a substitution"
bash_case DENY "gh api -f 'title=a&b' -f head=x repos/o/r/pulls" "& inside a quoted token"
bash_case DENY "gh pr create --fill 2>&1 | tee out.txt" "redirection and pipe"
bash_case SILENT "gh pr list --json url --jq '.[] | .url'" "pipe inside a jq filter"
bash_case SILENT 'git stash push -m wip' "git stash push isn't a push"
QHD=$(printf "git commit -F - <<'EOF'\ndocs: mention gh pr create \\\\\nEOF")
bash_case SILENT "$QHD" "backslash-newline inside a quoted heredoc"
bash_case SILENT "ls -la"
mcp_case SILENT mcp__github__update_pull_request '{"title":"new"}' "GitHub MCP title edit"
mcp_case SILENT mcp__github__get_pull_request '{}' "GitHub MCP read"
mcp_case SILENT mcp__Slack__send_message '{}' "non-GitHub MCP"
NOREPO="$TMP/plain"; mkdir -p "$NOREPO"
bash_case SILENT "gh pr create" "outside any git repo → fail open" "$NOREPO"
check SILENT "garbage stdin → fail open" "not json"

echo "--- partial, then full reviews ---"
( cd "$REPO" && "$BASH" "$RECORD" code-review "clean" >/dev/null )
( cd "$REPO" && "$BASH" "$RECORD" security-review "clean" >/dev/null )
bash_case DENY "gh pr create" "two of three recorded"
out=$(jq -n --arg d "$REPO" '{tool_name:"Bash",tool_input:{command:"gh pr create"},cwd:$d}' | (cd "$REPO" && "$BASH" "$GATE"))
assert "deny names only the missing review" sh -c 'printf "%s" "$1" | grep -q "missing required reviews: staff-eng-pre-flight\." ' _ "$out"
( cd "$REPO" && "$BASH" "$RECORD" staff-eng-pre-flight "READY" >/dev/null )
bash_case SILENT "gh pr create" "all three recorded"
bash_case SILENT "git push -u origin br" "push after all three: no nudge"
mcp_case SILENT mcp__github__create_pull_request '{}' "MCP create after all three"

echo "--- new commit invalidates ---"
echo y >> "$REPO/f"; git -C "$REPO" commit -qam change
bash_case DENY "gh pr create" "new HEAD needs reviews again"

echo "--- legacy staff-eng sentinel counts ---"
( cd "$REPO" && "$BASH" "$RECORD" code-review >/dev/null && "$BASH" "$RECORD" security-review >/dev/null )
mkdir -p "$HOME/.claude/.staff-preflight"
touch "$HOME/.claude/.staff-preflight/$(git -C "$REPO" rev-parse HEAD).done"
bash_case SILENT "gh pr create" "~/.claude/.staff-preflight sentinel accepted"

echo "--- worktrees ---"
WT="$TMP/app-wt"
git -C "$REPO" worktree add -q -b feature "$WT" 2>/dev/null
echo z >> "$WT/f"; git -C "$WT" commit -qam wt
bash_case DENY "gh pr create" "worktree HEAD unreviewed" "$WT"
for r in staff-eng-pre-flight code-review security-review; do ( cd "$WT" && "$BASH" "$RECORD" "$r" >/dev/null ); done
bash_case SILENT "gh pr create" "reviews recorded in worktree" "$WT"
assert "markers live in the shared .git dir" test -d "$REPO/.git/review-gate/code-review"
echo w >> "$REPO/f"; git -C "$REPO" commit -qam primary
bash_case SILENT "gh pr create --head feature" "primary checkout cleared via sibling worktree"
mcp_case SILENT mcp__github__create_pull_request '{"head":"feature"}' "MCP head names the reviewed branch"
echo v >> "$WT/f"; git -C "$WT" commit -qam unreviewed
bash_case DENY "gh pr create --head feature" "named branch moved on: needs review again"
echo q >> "$REPO/f"; git -C "$REPO" commit -qam primary2
for r in staff-eng-pre-flight code-review security-review; do ( cd "$REPO" && "$BASH" "$RECORD" "$r" >/dev/null ); done
bash_case DENY "gh pr create --head feature" "reviewed HEAD can't open a PR for an unreviewed branch"
bash_case DENY "gh api repos/o/r/pulls -f head=feature -f base=main -f title=x" "gh api head= field checked too"
out=$(jq -n --arg d "$REPO" '{tool_name:"Bash",tool_input:{command:"gh pr create --head nosuchbranch"},cwd:$d}' | (cd "$REPO" && "$BASH" "$GATE"))
assert "unresolved --head falls back to HEAD, no branch label" sh -c '! printf "%s" "$1" | grep -q nosuchbranch' _ "$out"
bash_case SILENT "curl -H 'Accept: application/json' -X GET https://api.github.com/repos/o/r/pulls/1" "curl -H header is not a head branch"
# Remote tip wins over the local branch of the same name.
git -C "$REPO" update-ref refs/remotes/origin/feature "$(git -C "$REPO" rev-parse HEAD~1)"
bash_case DENY "gh pr create --head feature" "remote tip of --head branch is what must be reviewed"
git -C "$REPO" update-ref refs/remotes/origin/feature "$(git -C "$REPO" rev-parse HEAD)"
bash_case SILENT "gh pr create --head feature" "reviewed remote tip clears"

echo "--- record-review.sh ---"
assert "rejects unknown review" sh -c '! (cd "$1" && bash "$2" lint)' _ "$REPO" "$RECORD"
assert "rejects outside a repo" sh -c '! (cd "$1" && bash "$2" code-review)' _ "$NOREPO" "$RECORD"

echo "--- record-review.sh publishing (stubbed gh) ---"
# A fake gh on PATH: logs each call's arguments, fails status writes when GH_STATUS_FAIL=1,
# answers the open-PR lookup with GH_PR, and accepts comments.
STUB="$TMP/stubbin"; mkdir -p "$STUB"
cat > "$STUB/gh" <<'SH'
#!/usr/bin/env bash
{ printf '%s\n' "$@"; echo ---; } >> "$GH_LOG"
case "$*" in
  *"/statuses/"*) [ "${GH_STATUS_FAIL:-0}" = 1 ] && { echo "HTTP 403: Resource not accessible" >&2; exit 1; }; exit 0 ;;
  *"/pulls?"*) printf '%s\n' "${GH_PR:-}" ;;
  *"/comments"*) exit 0 ;;
esac
SH
chmod +x "$STUB/gh"
export GH_LOG="$TMP/gh.log"
PUB=$(new_repo publish)
git -C "$PUB" remote add origin git@github.com:o/r.git
git -C "$PUB" checkout -q -b claude/topic
PUB_SHA=$(git -C "$PUB" rev-parse HEAD)
PUB_COMMON=$(git -C "$PUB" rev-parse --path-format=absolute --git-common-dir)
record() { (cd "$PUB" && PATH="$STUB:$PATH" "$BASH" "$RECORD" "$@" 2>&1); }

: > "$GH_LOG"
out=$(record code-review "clean")
assert "recording posts a status" sh -c 'printf "%s" "$1" | grep -q "published review-gate/code-review on o/r"' _ "$out"
assert "status goes to origin's repo at HEAD" grep -qx "repos/o/r/statuses/$PUB_SHA" "$GH_LOG"
assert "status context names the review" grep -qx "context=review-gate/code-review" "$GH_LOG"

: > "$GH_LOG"
out=$(GH_STATUS_FAIL=1 record security-review "no findings")
rc=$?
assert "refused status still records" test -f "$PUB_COMMON/review-gate/security-review/$PUB_SHA"
assert "refused status doesn't fail the record" test "$rc" -eq 0
assert "refused status says how to publish later" sh -c 'printf "%s" "$1" | grep -q -- "--publish"' _ "$out"

: > "$GH_LOG"
record --publish >/dev/null
assert "--publish posts every recorded review" sh -c 'grep -qx "context=review-gate/code-review" "$1" && grep -qx "context=review-gate/security-review" "$1" && ! grep -q "staff-eng-pre-flight" "$1"' _ "$GH_LOG"

out=$(GH_STATUS_FAIL=1 record --publish)
rc=$?
assert "--publish fails with no status and no open PR" test "$rc" -ne 0
assert "--publish says to open the PR first" sh -c 'printf "%s" "$1" | grep -q "no open PR for claude/topic"' _ "$out"

GH_STATUS_FAIL=1 record staff-eng-pre-flight "READY --> ship" >/dev/null
: > "$GH_LOG"
GH_STATUS_FAIL=1 GH_PR=7 record --publish >/dev/null
rc=$?
assert "--publish falls back to a PR comment" test "$rc" -eq 0
assert "comment goes to the open PR" grep -qx "repos/o/r/issues/7/comments" "$GH_LOG"
assert "PR lookup is scoped to the branch" grep -q "head=o:claude/topic" "$GH_LOG"
RECORD_JSON=$(sed -nE 's/^body=<!-- review-gate (\{.*\}) -->$/\1/p' "$GH_LOG")
assert "comment record carries HEAD and all three reviews" sh -c 'printf "%s" "$1" | jq -e --arg sha "$2" ".sha == \$sha and (.reviews | keys | length == 3)"' _ "$RECORD_JSON" "$PUB_SHA"
assert "a --> in a verdict can't close the comment early" sh -c '! printf "%s" "$1" | grep -q -- "-->" && printf "%s" "$1" | jq -e ".reviews[\"staff-eng-pre-flight\"] == \"READY --> ship\""' _ "$RECORD_JSON"

NOORIGIN=$(new_repo noorigin)
(cd "$NOORIGIN" && PATH="$STUB:$PATH" "$BASH" "$RECORD" code-review >/dev/null 2>&1)
out=$(cd "$NOORIGIN" && PATH="$STUB:$PATH" "$BASH" "$RECORD" --publish 2>&1)
rc=$?
assert "--publish without origin fails" test "$rc" -ne 0
assert "--publish without origin says why" sh -c 'printf "%s" "$1" | grep -q "can.t read owner/repo from origin"' _ "$out"
EMPTY=$(new_repo empty)
(cd "$EMPTY" && PATH="$STUB:$PATH" "$BASH" "$RECORD" --publish >/dev/null 2>&1)
rc=$?
assert "--publish with nothing recorded fails" test "$rc" -ne 0

echo "--- install-review-gate ---"
TGT=$(new_repo target)
mkdir -p "$TGT/.claude"
cat > "$TGT/.claude/settings.json" <<'JSON'
{"model":"opus","permissions":{"allow":["Bash(ls:*)"],"deny":["Read(.env)"]},
 "hooks":{"PreToolUse":[{"matcher":"Bash","hooks":[{"type":"command","command":"echo other"},
                                                    {"type":"command","command":"bash old/review-gate.sh"}]}],
          "Stop":[{"hooks":[{"type":"command","command":"echo stop"}]}]}}
JSON
echo "# repo catalog" > "$TGT/.claude/staff-eng-antipatterns.md"
"$BASH" "$INSTALL" "$TGT" >/dev/null
"$BASH" "$INSTALL" "$TGT" >/dev/null   # second run must not duplicate
S="$TGT/.claude/settings.json"
assert "copies executable gate" test -x "$TGT/.claude/hooks/review-gate.sh"
assert "copies executable recorder" test -x "$TGT/.claude/hooks/record-review.sh"
assert "keeps existing keys" jq -e '.model == "opus" and .permissions.deny == ["Read(.env)"] and (.hooks.Stop | length == 1)' "$S"
assert "keeps other PreToolUse hooks" jq -e '[.hooks.PreToolUse[].hooks[].command] | index("echo other") != null' "$S"
assert "old gate hook replaced, sibling kept" jq -e '[.hooks.PreToolUse[].hooks[].command] | (index("bash old/review-gate.sh") == null) and (index("echo other") != null)' "$S"
assert "one gate entry after two runs" jq -e '[.hooks.PreToolUse[].hooks[].command | select(test("review-gate"))] | length == 1' "$S"
assert "allow list deduped" jq -e '.permissions.allow | length == 3' "$S"
assert "copies deps check" test -x "$TGT/.claude/hooks/review-gate-deps.sh"
assert "copies /review-gate wrapper skill" grep -q "^name: review-gate$" "$TGT/.claude/skills/review-gate/SKILL.md"
assert "copies security-review skill with license" test -f "$TGT/.claude/skills/pr-security-review/LICENSE"
assert "security skill named off built-in" grep -q "^name: pr-security-review$" "$TGT/.claude/skills/pr-security-review/SKILL.md"
want=$(cd "$HERE/skills" && ls -d */ | tr -d / | sort | tr "\n" " ")
have=$(sed -n "s/^for s in \(.*\); do$/\1/p" "$DEPS" | tr " " "\n" | sort | tr "\n" " ")
assert "deps check lists every bundled skill" test "$want" = "$have"
assert "leaves the repo's own anti-pattern catalog alone" grep -qx "# repo catalog" "$TGT/.claude/staff-eng-antipatterns.md"
assert "copies staff-eng skill" test -f "$TGT/.claude/skills/staff-eng-pre-flight/SKILL.md"
assert "copies anti-pattern template" test -f "$TGT/.claude/skills/staff-eng-pre-flight/antipatterns.md"
assert "copies code-review skill with license" test -f "$TGT/.claude/skills/two-axis-code-review/LICENSE"
assert "code-review skill renamed off built-in" grep -q '^name: two-axis-code-review$' "$TGT/.claude/skills/two-axis-code-review/SKILL.md"
assert "copies rule" test -f "$TGT/.claude/rules/review-gate.md"
assert "one SessionStart deps entry after two runs" jq -e '[.hooks.SessionStart[].hooks[].command | select(test("review-gate-deps"))] | length == 1' "$S"
assert "enables mattpocock-skills" jq -e '.enabledPlugins["mattpocock-skills@claude-plugins-official"] == true' "$S"
NEW=$(new_repo fresh)
"$BASH" "$INSTALL" "$NEW" >/dev/null
assert "creates settings.json when absent" jq -e '.hooks.PreToolUse | length == 1' "$NEW/.claude/settings.json"
LINKDIR="$TMP/linkbin"; mkdir -p "$LINKDIR"
REL=$(python3 -c 'import os,sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$INSTALL" "$LINKDIR")
ln -sf "$REL" "$LINKDIR/irg"
LNK=$(new_repo vialink)
assert "runs through a relative symlink" sh -c '(cd / && "$1" "$2")' _ "$LINKDIR/irg" "$LNK"
# The installed copy, invoked the way settings.json invokes it, still gates.
out=$(jq -n --arg d "$NEW" '{tool_name:"Bash",tool_input:{command:"gh pr create"},cwd:$d}' \
  | (cd "$NEW" && CLAUDE_PROJECT_DIR="$NEW" bash -c "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$NEW/.claude/settings.json")"))
assert "installed hook command denies" test "$(outcome "$out")" = DENY
out=$(cd "$NEW" && CLAUDE_PROJECT_DIR="$NEW" bash -c "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$NEW/.claude/settings.json")")
assert "deps check silent when complete" test -z "$out"
rm -rf "$NEW/.claude/skills/two-axis-code-review"
out=$(cd "$NEW" && CLAUDE_PROJECT_DIR="$NEW" "$BASH" "$DEPS")
assert "deps check names a missing skill" sh -c 'printf "%s" "$1" | jq -e ".hookSpecificOutput.additionalContext | test(\"two-axis-code-review\")"' _ "$out"
FAKEBIN="$TMP/nojq"; mkdir -p "$FAKEBIN"
for t in git perl bash dirname; do ln -sf "$(command -v $t)" "$FAKEBIN/$t"; done
out=$(cd "$NEW" && CLAUDE_PROJECT_DIR="$NEW" PATH="$FAKEBIN" "$BASH" "$DEPS")
assert "deps check names missing jq in plain text" sh -c 'printf "%s" "$1" | grep -q "Missing tools: jq"' _ "$out"
"$BASH" "$INSTALL" --dry-run "$(new_repo dry)" >/dev/null
assert "dry run writes nothing" test ! -e "$TMP/dry/.claude"

echo
echo "Results: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
