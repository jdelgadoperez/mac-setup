---
description: Review your own PR using multi-agent review, then interactively select findings to fix and apply changes directly.
argument-hint: "<pr_url> [agents]"
---

# Self-Review PR

Review your own PR using the same multi-agent review process as `/jdp:review:pr`, then interactively select which findings to fix and apply the changes directly.

> **Key difference from `/jdp:review:pr`**: Instead of posting review comments to GitHub, this skill prompts you to select which findings to address, then makes the code changes, commits, and pushes.

## Inputs

- **PR URL**: $ARGUMENTS.pr_url
- **Agents**: $ARGUMENTS.agents (if not provided, prompt user to select)

---

## Phase 0: Parse PR URL & Setup

Extract `OWNER`, `REPO`, and `PR_NUMBER` from the PR URL.

Determine the local repo path. If the current working directory matches the repo name, use it. Otherwise, check `$PROJ_DIR/<REPO>` (`PROJ_DIR` defaults to `$HOME/projects` if unset). If neither matches, error and ask the user to run the command from within the target repo.

Fetch branch info and ensure we're on the correct branch locally: fetch the head branch name with `gh pr view <PR_NUMBER> --repo <OWNER>/<REPO> --json headRefName --jq '.headRefName'`.

Verify the local checkout is on this branch. If not, inform the user and ask whether to switch.

---

## Phase 1: Fetch PR Context

Same as `/jdp:review:pr` Step 1 — invoke the canonical fetch script and assert completeness. Never paste `gh api` blocks here.

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/github-pr-utils/fetch-pr-data.sh <PR_NUMBER> <OWNER>/<REPO>
${CLAUDE_PLUGIN_ROOT}/scripts/assert-pr-context.py \
  --manifest ./tmp/pr-<PR_NUMBER>/manifest.json \
  --require meta,diff,reviews,comments,issue-comments,review-threads
```

Read from `./tmp/pr-<PR_NUMBER>/`:
- `meta.json` → `headRefOid`, title, body, file list
- `diff.patch` → full diff
- `comments.json` → inline review comments
- `reviews.json` → review submissions
- `issue-comments.json` → conversation-level threads (substantive design discussions live here)
- `review-threads.json` → GraphQL view including RESOLVED + OUTDATED threads

---

## Phase 2: Select Agents (MANDATORY)

**STOP — do not dispatch any review agents until the roster is confirmed.**

The PR is already fetched (Phase 1), so build the picker from `./tmp/pr-<PR_NUMBER>/` (`meta.json` title, `files.json`, additions/deletions) — plain local file work.

If agents were provided as an argument, use those. Otherwise:
1. Auto-discover available agents using the system context. Agents are user-selected; nothing is dispatched until the user confirms.
2. Use `AskUserQuestion` to present them (multi-select) and ask which should review. Start the question text with a one-line PR summary: title, N files, +A/−D, and the top 3 paths or directories touched. Label `(Recommended)` options from the touched paths: auth, input handling, or secrets → `security-auditor` (optional suggestion); query-heavy or hot-path changes → `performance-engineer` (optional suggestion); otherwise `general-purpose`. Recommend 1–2; the user chooses.
3. If none discovered, use `AskUserQuestion` to ask the user to provide agent names.

**Do NOT default to any agent. Do NOT skip this step.**

---

## Phase 3: Agent Reviews

Same as `/jdp:review:pr` Step 2 — dispatch agents in parallel using `Task` tool with each agent's `subagent_type`.

Use the same prompt template as `/jdp:review:pr` Step 2, including existing comments context.

---

## Phase 4: Synthesize Findings

Same as `/jdp:review:pr` Step 3, with line resolution folded into synthesis:

1. Combine and de-duplicate all agent feedback.
2. **Run the slop gate** from `/jdp:review:pr` Step 3.5 on every finding: confirm each one against the actual code, drop the ones not worth acting on, merge overlaps, and keep the tally. Every finding that gets through can become an edit to your own branch, so a false or low-value one costs a wasted fix.
3. **Resolve diff lines AT synthesis** — the agents already fetched the diff; if you need it, fetch the full PR diff ONCE with `gh pr diff <PR_NUMBER> --repo <OWNER>/<REPO>`. For each finding, set `line` to the resolved RIGHT-side line and classify it in-diff vs NOT-IN-DIFF; **drop NOT-IN-DIFF findings to the body** (`path: null, line: null`). No separate `resolve-lines` round-trip.
4. Write the already-line-correct sidecar JSON to `/tmp/claude-self-review-sidecar-<REPO>-<PR_NUMBER>.json`.

---

## Phase 5: Present Findings & Select Fixes

### 5.0 Handle zero findings

If all agents returned zero findings, print:

```
No findings to fix — all review agents passed with no issues.
```

Then skip to Phase 7.4 (clean up) and stop. Do NOT prompt for input.

### 5.1 Display findings

Print the Phase 4 slop-gate tally first as a plain status line (same format as `/jdp:review:pr` Step 4), even when nothing was dropped. If the gate dropped every finding, say so in the tally and handle it as zero findings (5.0).

Present all findings in a numbered/lettered list, grouped by type:

```
Self-Review Findings for <OWNER>/<REPO>#<PR_NUMBER>:

Blocking:
  1. [src/services/auth.ts:45] JSON injection risk — Consider sanitizing input before passing to query builder
  2. [src/api/users.ts:123] Missing null check — Add guard for undefined user before accessing properties

Non-blocking:
  A. [src/utils/helpers.ts:67] Simplify conditional — Could use optional chaining instead of nested ternary
  B. [general] Test coverage — Consider adding edge case tests for empty input

Which findings should be fixed? (e.g. "1, 2, A" or "all blocking" or "all" or "none")
```

### 5.2 Parse selection

| Input | Meaning |
|-------|---------|
| `1, 2, A` | Fix blocking-1, blocking-2, non-blocking-A |
| `all blocking` | Fix all blocking findings |
| `all non-blocking` | Fix all non-blocking findings |
| `all` | Fix all findings |
| `none` | Skip — no fixes applied |

If `none`, print "No changes made." and stop.

---

## Phase 6: Apply Fixes

### 6.1 Ensure local branch is up to date

```bash
git pull --rebase origin <branch>
```

### 6.2 Apply changes

For each selected finding, read the relevant source file(s) locally and apply the fix using the `Edit` tool. Use the finding's description, location, and suggested fix as guidance.

**Rules:**
- Read each file before editing
- Make minimal, targeted changes — only fix what the finding describes
- Do NOT refactor surrounding code or make unrelated improvements
- If a finding is `general` (no specific file/line), use your best judgment on where the fix belongs, or skip with a note
- If a finding cannot be automatically fixed (e.g., requires architectural decisions or new test files), note it as skipped and explain why

### 6.3 Verify changes compile

After all edits, detect the repo's package manager and run type checking to ensure nothing is broken:

```bash
# Detect package manager (check lockfiles in repo root)
if [ -f pnpm-lock.yaml ]; then
  PM="pnpm"
elif [ -f yarn.lock ]; then
  PM="yarn"
elif [ -f package-lock.json ]; then
  PM="npm run"
fi

# Run type checking if the script exists
$PM check-types
```

If the `check-types` script doesn't exist in `package.json`, skip this step with a note. If type checking fails, fix the issues before proceeding. If a fix introduces new errors that can't be resolved, revert that specific change and note it as skipped.

---

## Phase 7: Commit & Push

### 7.1 Show summary of changes

Display a summary of what was changed:

```
Changes applied:
  1. [src/services/auth.ts:45] Fixed JSON injection risk — added input sanitization
  2. [src/api/users.ts:123] Fixed missing null check — added guard clause
  A. [src/utils/helpers.ts:67] Simplified conditional — used optional chaining

Skipped:
  B. [general] Test coverage — requires new test file, skipping automated fix

Files modified:
  - src/services/auth.ts
  - src/api/users.ts
  - src/utils/helpers.ts
```

### 7.2 Confirm before committing

Use `AskUserQuestion` to ask:

```
Commit and push these changes? (y/n/edit)
  - y: commit and push
  - n: abort (changes remain unstaged)
  - edit: open for manual review before committing
```

If `n`, print "Changes left unstaged. Review with `git diff`." and stop.
If `edit`, let the user make additional changes, then re-confirm.

### 7.3 Commit and push

Stage only the files that were modified during Phase 6 (listed in the "Files modified" summary from Phase 7.1):

```bash
git add <list of files modified by applied fixes>
git commit -m "fix: address self-review findings

Applied fixes:
- <one-line summary per applied finding>"
git push origin <branch>
```

### 7.4 Clean up

```bash
rm -f /tmp/claude-self-review-sidecar-<REPO>-<PR_NUMBER>.json
```

Print:

```
Self-review complete:
  PR: <pr_url>
  Fixes applied: <count>
  Skipped: <count>
  Pushed to: <branch>
```

---

## Notes

- This skill never posts review comments to GitHub — it applies fixes directly (the approve gate in `~/.claude/rules/github-review-posting.md` / `review-approve-gate.sh` doesn't apply here, since nothing is posted)
- Agent dispatch uses the same prompt template as `/jdp:review:pr` for consistency
- Always verify type checking passes before committing
- Findings that can't be automatically fixed are reported as skipped, not silently ignored
- The commit message summarizes all applied findings for traceability

## Example Usage

```
/jdp:review:self-review https://github.com/owner/repo/pull/456 general-purpose,security-auditor
/jdp:review:self-review https://github.com/owner/other-repo/pull/789
```
