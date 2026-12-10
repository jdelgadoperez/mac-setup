---
description: Lighter follow-up PR review focused on verifying prior feedback, catching regressions, and final QA before merge.
argument-hint: "<pr_url> [agents]"
---

# Re-Review PR

A lighter follow-up pass for PRs that have already been through a full `/jdp:review:pr`. Use this after the author has addressed initial feedback and pushed new commits.

## Inputs

- **PR URL**: $ARGUMENTS.pr_url
- **Agents**: $ARGUMENTS.agents

## Scope

**Focus areas (in order of priority):**
1. **Prior feedback verification** — Were the issues from the previous review actually addressed? Flag anything that was missed or only partially fixed.
2. **Regressions** — Did the new changes introduce any bugs, break existing behavior, or undo something that was working?
3. **Final QA** — Edge cases, off-by-ones, naming consistency, missing null checks, typos in user-facing strings. The kind of thing that slips through on the last push before merge.

**NOT in scope:**
- Re-litigating architecture or design decisions already approved
- Raising new medium/low priority suggestions unrelated to the recent changes
- Nitpicks or style preferences

## Workflow

### Step 1: Fetch PR Context + Prior Review

Run the fetch script and the review-summary helper directly via `Bash`:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/github-pr-utils/fetch-pr-data.sh <PR_NUMBER> <OWNER>/<REPO>
${CLAUDE_PLUGIN_ROOT}/scripts/pr-reviews.sh <PR_NUMBER> <OWNER>/<REPO>
```

The fetch is the canonical one (all four comment surfaces, never hand-rolled). `pr-reviews.sh` is the substantive review summary helper (filters empty bodies and inline COMMENTED state).

Then assert completeness:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/assert-pr-context.py \
  --manifest ./tmp/pr-<PR_NUMBER>/manifest.json \
  --require meta,diff,reviews,comments,issue-comments,review-threads
```

Read from `./tmp/pr-<PR_NUMBER>/`:
- `meta.json` → `headRefOid` (required for posting inline comments later)
- `diff.patch` → current diff
- `comments.json` → previous inline comments
- `issue-comments.json` → conversation-level threads (substantive author/reviewer back-and-forth)
- `review-threads.json` → GraphQL view including RESOLVED + OUTDATED threads

**Important**: Store `headRefOid` for posting inline comments later.

#### Step 1a: Scope to the diff-of-diff (shared helper)

Compute the changes since your last review so agents review only the new commits, not the whole PR:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/scripts/pr-diff-since-review.sh <PR_NUMBER> <OWNER>/<REPO>
```

Exit 0 → `./tmp/pr-<PR_NUMBER>/since-review/diff-of-diff.patch` + `files.txt`. Exit 3 → NO_PRIOR_REVIEW. Exit 4 → NO_NEW_COMMITS.

- exit 0 → pass `since-review/diff-of-diff.patch` to agents as the focal diff; keep prior inline comments as the prior-feedback checklist.
- exit 3 (no prior review) → there's nothing to "re-" review; tell the user this looks like a first review and suggest `/jdp:review:pr` (or proceed against the full diff if they confirm).
- exit 4 (no new commits) → your last review is already at HEAD; stop, nothing changed.

Line resolution in Step 3 still runs against the **full PR diff** (`gh pr diff`) — GitHub anchors inline comments to head-vs-base; the diff-of-diff only scopes what the agents examine.

### Step 1.5: Select Agents (MANDATORY)

**STOP — do not dispatch any review agents until the roster is confirmed.**

The PR is already fetched (Step 1), so build the picker from `./tmp/pr-<PR_NUMBER>/` (`meta.json` title and file list, additions/deletions). When Step 1a has run, use the diff-of-diff scope (`since-review/files.txt`) for the touched-path list and note it in the summary. If agents were provided as an argument, use those and skip the picker. Otherwise:
1. Auto-discover available agents using the system context (no filesystem scanning needed). Agents are user-selected; nothing is dispatched until the user confirms.
2. Use `AskUserQuestion` to present them (multi-select) and ask which should review. Start the question text with a one-line PR summary: title, N files, +A/−D, and the top 3 paths or directories touched — and, when available, the diff-of-diff scope (e.g. "since last review: M files changed"). Label `(Recommended)` options from the touched paths: auth, input handling, or secrets → `security-auditor` (optional suggestion); query-heavy or hot-path changes → `performance-engineer` (optional suggestion); otherwise `general-purpose`. Recommend 1–2; the user chooses.
3. If none discovered, use `AskUserQuestion` to ask the user to provide agent names.

The `agents` argument accepts any agent types available in your Claude Code configuration as a comma-separated list.

**Do NOT default to any agent. Do NOT skip this step. The user must confirm which agents to use.**

### Step 2: Agent Reviews

For each agent, launch in parallel using the `Task` tool with the agent's `subagent_type`. Review agents work read-only from the context embedded in their prompt. Do not instruct them to run `gh`; they must work from what's embedded in the prompt.

**Prompt template for each agent:**
```
This is a FOLLOW-UP review. The PR has already been through a full review round.
Your job is lighter and more focused — think final QA before merge.

The diff-of-diff (or full diff) is already embedded below — do NOT attempt to fetch it yourself.
You do NOT have access to `gh` or any tool that reaches GitHub — do not attempt `gh api`, `git checkout`, or `git clone`. If a finding genuinely requires the full contents of a file not visible in the diff, do not try to fetch it. Instead, note: "Would need <path> to confirm this — returning as a lower-confidence finding." The orchestrator can fetch it for you in a follow-up pass if warranted.

DO NOT use `gh pr review`, `gh api` to post comments, or any tool that writes to the PR. Return your findings as text only — the orchestrator handles posting after user approval.

PR: <pr_url>
Title: <pr_title>

Current diff:
<diff>

Previous review comments:
<previous_comments>

Your review should ONLY cover:

## 1. PRIOR FEEDBACK CHECK
For each previous review comment, verify whether it was addressed.
- If addressed: note it briefly
- If missed or partially addressed: flag it clearly

## 2. REGRESSIONS
Did the new changes break anything or undo prior work? Only flag actual problems.
Do NOT re-raise issues that are already called out in the previous review comments above.

## 3. FINAL QA
Look for last-mile issues ONLY in the changed code:
- Edge cases, off-by-ones, boundary conditions
- Null/undefined risks
- Naming inconsistencies within the PR
- Typos in user-facing strings or log messages
- Missing or incorrect types

**Skip any issue already raised in the previous review comments** — even if it hasn't been resolved yet. Those belong in the Prior Feedback Check section, not here.

For any issues tied to a SPECIFIC LINE, provide:
- **File**: exact path from the diff
- **Line**: line number in the NEW file (right side of diff, the + lines)
- **Comment**: 1-2 sentence suggestion

DO NOT:
- Re-litigate architecture or design decisions from the first review
- Raise new medium/low suggestions unrelated to recent changes
- Nitpick style preferences
- Summarize what the PR does
- Flag duplication unless the same pattern appears 3+ times (WET > DRY — two instances of similar code is acceptable and often preferable to a premature abstraction)
```

### Step 3: Synthesize Feedback

Combine all agent feedback into two lists:

**Inline Comments**: Group by file, merge duplicates on the same line. **Drop any comment that overlaps with an existing inline comment** on the same file/line or that raises the same concern already present in the prior review comments.

**General Feedback**: Organize into the three focus areas (prior feedback, regressions, final QA). **Drop any regression or QA finding that substantially overlaps with an existing review comment** — if a previous reviewer already flagged it (even in different words), omit it from those sections. It should only appear under Prior Feedback Check if it wasn't addressed. **If a finding has a corresponding inline comment, do NOT spell it out in the summary** — reference it by count only (e.g., "1 blocking inline comment on edge case handling").

**If all findings overlap with existing comments** (and all prior feedback was addressed), skip posting and inform the user that previous reviewers have already covered the relevant feedback.

**Resolve diff lines AT synthesis.** You already have the full PR diff from Step 1 (`./tmp/pr-<PR_NUMBER>/diff.patch`). For each surviving inline finding, set `line` to the resolved RIGHT-side diff line number and classify it in-diff or NOT-IN-DIFF. **Drop every NOT-IN-DIFF finding to the review body** (`path: null, line: null`). Resolution runs against the **full PR diff** (not the diff-of-diff) — GitHub anchors inline comments head-vs-base. This makes the sidecar already-line-correct, so there is NO separate resolve-lines round-trip below.

### Step 3.5: Slop gate (MANDATORY — before writing the sidecar)

Run the slop gate from `/jdp:review:pr` Step 3.5 on every finding that survived Step 3, with one difference by section:

- **Prior Feedback verdicts** get the "is it true?" check only. Re-read the current code and confirm each "addressed" or "not addressed" verdict holds. Correct any that don't. Never drop an unaddressed prior finding as slop, because the reviewer already asked for it.
- **Regressions and Final QA findings** get the full gate. Re-reviews already drop all nits, so anything that reads as one goes here.

Keep the tally as `/jdp:review:pr` describes.

### Step 3.6: Write the sidecar (lines already resolved)

Write the synthesized inline comments to the sidecar with the lines you resolved in Step 3, after the slop gate in Step 3.5 has dropped or corrected findings.

**Step 3.6a: Write sidecar JSON**

Use the `Bash` tool to write the synthesized inline comments to a temp sidecar file:

```json
{
  "repo": "<REPO>",
  "pr": <PR_NUMBER>,
  "commit_id": "<headRefOid>",
  "comments": [
    {
      "id": "blocking-1",
      "type": "blocking",
      "title": "Short title",
      "path": "src/services/auth.ts",
      "line": 45,
      "side": "RIGHT",
      "body": "blocking: Consider adding null check here..."
    },
    {
      "id": "non-blocking-A",
      "type": "non-blocking",
      "title": "Short title",
      "path": "src/api/users.ts",
      "line": 123,
      "side": "RIGHT",
      "body": "non-blocking: This could be simplified..."
    }
  ]
}
```

ID convention: `blocking-1`, `blocking-2`, ... for blocking; `non-blocking-A`, `non-blocking-B`, ... for non-blocking.

Write to `/tmp/claude-review-sidecar-<REPO>-<PR_NUMBER>.json`.

**Step 3.6b: (no separate resolve-lines pass)**

Lines were already resolved against the full PR diff at synthesis (Step 3), and NOT-IN-DIFF findings already dropped to body comments (`path: null`). The sidecar is post-ready — do **not** run a separate `resolve-lines` round-trip. The only thing that can invalidate it is HEAD moving since synthesis; if Step 5a's SHA differs from the one you resolved against, re-fetch the diff and re-resolve before posting.

### Step 4: Format Review Output

**Print the Step 3.5 slop-gate tally first**, as a plain status line that never goes to GitHub (same format as `/jdp:review:pr` Step 4). Print it even when nothing was dropped.

Use `AskUserQuestion` to present the formatted review and get approval BEFORE posting:

```markdown
## Re-Review Summary (keep this SHORT — counts for inline items, only spell out cross-cutting concerns)

<1-2 sentence overall assessment — e.g., "All prior feedback addressed, one new edge case to flag." or "Mostly good, one missed item from prior review.">

### Prior Feedback
- [Addressed] <brief note on what was fixed>
- [Missed — blocking] <only if NOT covered by an inline comment; otherwise just count: "1 missed item — see inline comment on file.ts:45">

### Regressions
- <only cross-cutting regressions not covered by inline comments, or "None found">

### Final QA
- <only cross-cutting QA items not covered by inline comments; use counts for inline items: "1 non-blocking inline comment on naming">

<Count of inline comments by type — e.g., "1 blocking + 1 non-blocking inline comment." Only include when inline comments exist.>

See inline comments for details.

---

## Inline Comments (<N> total)

| File | Line | Comment |
|------|------|---------|
| `src/auth.ts` | 45 | `blocking:` This was flagged in the prior review but looks unchanged |

---
**Action: Approve / Request Changes**
```

**Redundancy rule**: The summary MUST NOT repeat what inline comments already say. If a finding has an inline comment, reference it by count only in the summary (e.g., "1 blocking inline comment on missed null check"). Only spell out items in the summary when they are cross-cutting concerns with no inline comment.

**Always approve or request changes**: Never post a comment-only review. If there are missed prior feedback items, regressions, or blocking QA issues, post with `--request-changes`. Otherwise, the verdict is APPROVE — which Claude cannot post; follow the APPROVE handoff step instead.

**Approve gate:** Claude never posts an APPROVE — personal rule: approvals are always a human click, with no go-ahead or auto-mode exception. When the verdict is APPROVE, do not ask whether to post: hand the user the ready-to-run command per the APPROVE handoff step. See `${CLAUDE_PLUGIN_ROOT}/refs/github-review-posting.md`. (REQUEST_CHANGES and `repost` are unaffected.)

If all prior feedback was addressed and no regressions or QA issues found, post a clean approval: "All prior feedback addressed, no new issues. Good to merge."

**User overrides at the approval gate**: The user may modify the shape of the handoff when the verdict is APPROVE (e.g., "approve with no comments", "no inline comments", "just approve"). Since Claude never posts an APPROVE itself, these adjust which command gets handed over (and what the sidecar selection feeds into it), not a post Claude performs:
- **"no comments"** or **"just approve"** = hand over `gh pr review <PR_NUMBER> --repo <OWNER>/<REPO> --approve` with no `--body` flag. No summary, no inline comments in the command.
- **"no inline comments"** = hand over a command with the summary review body only; drop the inline comments from the sidecar selection.
- **"approve without the summary"** = hand over a command with inline comments only, `--approve` with no `--body`.
- **"skip [specific comment]"** = omit that comment from the sidecar selection; hand over the rest as presented.

For a REQUEST_CHANGES verdict, these same overrides still shape the post Claude performs itself.

When in doubt, the user's instruction overrides the default posting/handoff behavior.

### Step 4.9: APPROVE handoff (no post, no question)

If the derived event is `APPROVE`, **stop here — do not call `AskUserQuestion` and do not attempt the post.** The hook will block it, and asking wastes a round-trip on a decision the user cannot delegate. Instead, verify commit freshness and run `resolve-lines` as normal, then emit the dry-run summary followed by the exact command(s) for the user to run themselves:

````
Verdict: APPROVE — I cannot post this (personal rule: approvals are always a human click).
<N> non-blocking inline comment(s) staged. No blocking findings.

To post the review with the inline comments, run:

```
~/.claude/scripts/review-tool.py post --sidecar <SIDECAR_PATH> --select all --yes
```

To approve with no comments at all:

```
gh pr review <PR_NUMBER> --repo <OWNER>/<REPO> --approve
```
````

Substitute the real sidecar path, PR number, and repo — never leave placeholders. Print the commands in a fenced block so they are copy-pasteable. Then state plainly that both inline notes are optional if that is true, and stop. Do NOT offer to post the findings as a `COMMENT` review as a workaround — `COMMENT` is banned per `${CLAUDE_PLUGIN_ROOT}/refs/github-review-posting.md`, and downgrading an approve to a comment misrepresents the verdict.

If the event is `REQUEST_CHANGES`, skip this step and proceed to Step 5 normally (the never-approve rule does not apply).

### Step 5: Post Review (on user approval)

Use the `Bash` tool for each of the following:

**Step 5a: Get the commit SHA**

Fetch the current head SHA: `gh pr view <PR_NUMBER> --repo <OWNER>/<REPO> --json headRefOid --jq '.headRefOid'`.

**Step 5b/5c: Post review + all inline comments atomically**

Use `~/.claude/scripts/review-tool.py post` to issue a single atomic `POST /repos/<owner>/<repo>/pulls/<pr>/reviews` with the event, body, and all inline comments embedded. This prevents the multi-call anti-pattern (separate `gh pr review` + individual comment POSTs):

```bash
SIDECAR=/tmp/claude-review-sidecar-<REPO>-<PR_NUMBER>.json
~/.claude/scripts/review-tool.py post --sidecar "$SIDECAR" --select "all" --yes
```

### Step 6: Confirm Success

After posting, output:
- Link to the PR
- Count of inline comments posted
- Any errors encountered

## Example Usage

```
/jdp:review:re-review-pr https://github.com/owner/repo/pull/456 general-purpose
/jdp:review:re-review-pr https://github.com/owner/repo/pull/456 general-purpose,security-auditor
```

## Tone Guidelines

**Be collaborative, not condescending.** Assume the author is a competent engineer who addressed your feedback thoughtfully. If something wasn't fixed, it may have been a deliberate choice — ask rather than assume.

**Skip the recap.** The author knows what the PR does and what the prior review said. Get straight to the point.

- **Do**: "Looks like the null check from the earlier review might still be missing here"
- **Don't**: "In my previous review I mentioned that..."

- **Do**: "This edge case might be worth covering before merge"
- **Don't**: Re-raise architectural concerns that were already resolved

**Follow WET (Write Everything Twice) over DRY.** Do not suggest extracting shared helpers, utilities, or abstractions for code that only appears twice. Two similar blocks of code is fine — premature abstraction creates coupling that's harder to undo than duplication. Only flag duplication when the same pattern appears 3+ times.

- **Do**: (on 3rd occurrence) "This pattern appears in three places now — would a shared helper make sense?"
- **Don't**: (on 2nd occurrence) "Consider extracting this into a reusable utility"

## Troubleshooting

**Inline comment fails with "line not part of diff"**:
- The line number must be from the diff, not the original file
- Only lines that appear in the diff can have inline comments
- Use `side="RIGHT"` for added/modified lines, `side="LEFT"` for removed lines
- Re-run resolve-lines to verify: fetch the diff via `gh pr diff <PR_NUMBER> --repo <OWNER>/<REPO>`, then pipe it to `~/.claude/scripts/review-tool.py resolve-lines --sidecar <sidecar_path> --dry-run`

**No inline comments posted**:
- Verify agents provided specific file:line references
- Check that the file path matches exactly (case-sensitive)
- Ensure line numbers are within the diff range

**Need to fix posted comments with wrong line numbers**:
- Use the repost command to delete and re-post with corrected lines:
  Fetch the diff via `gh pr diff <PR_NUMBER> --repo <OWNER>/<REPO>`, then pipe the result to:
  ```bash
  ~/.claude/scripts/review-tool.py resolve-lines --sidecar <sidecar_path>
  ~/.claude/scripts/review-tool.py repost --review-id <REVIEW_ID> --sidecar <sidecar_path> --select all --yes
  ```
