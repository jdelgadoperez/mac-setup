---
description: Multi-agent PR review that synthesizes feedback into a summary comment plus inline comments.
argument-hint: "<pr_url> [agents]"
---

# Multi-Agent PR Review

Review a PR using multiple specialized agents, synthesize their feedback, and post:
1. A **brief summary review** (approve or request changes) — NOT a giant AI-generated wall of text
2. **Inline comments** attached to specific lines in the diff, each prefixed with `blocking` or `non-blocking`

> Every comment must be prefixed `blocking` or `non-blocking`. Always approve or request changes — never comment-only. Push detail into inline comments, keep the summary minimal. Account for existing comments to avoid duplicates.


## Inputs

- **PR URL**: $ARGUMENTS.pr_url
- **Agents**: $ARGUMENTS.agents

## Workflow

### Step 1: Fetch PR Context

**CANONICAL FETCH** — invoke the shared script and assert completeness. Never paste `gh api` blocks here; that drift is how missed-thread bugs land.

Run the fetch script and resolve the invoking user's login directly via `Bash`:

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/github-pr-utils/fetch-pr-data.sh <PR_NUMBER> <OWNER>/<REPO>
gh api user --jq '.login'
```

Store the returned login as `INVOKING_USER`.

**Then assert completeness:**

```bash
# Hard guardrail: fail loudly if any required endpoint is missing.
# review-threads (GraphQL) catches RESOLVED + OUTDATED inline threads the REST endpoint omits.
# issue-comments catches conversation-level discussions where substantive design back-and-forth
# (counter-arguments, resolutions) often lives — NOT in inline comments.
${CLAUDE_PLUGIN_ROOT}/scripts/assert-pr-context.py \
  --manifest ./tmp/pr-<PR_NUMBER>/manifest.json \
  --require meta,diff,reviews,comments,issue-comments,review-threads
```

**Then partition the fetched artifacts by author (other reviewers vs the invoking user)**:

```bash
TMP=./tmp/pr-<PR_NUMBER>

# Inline review comments — anchored to a file:line.
jq --arg me "$INVOKING_USER" \
  '{by_others: [.[] | select(.user.login != $me) | {id, path, line, body, user: .user.login}],
    by_self:   [.[] | select(.user.login == $me) | {id, path, line, body, created_at}]}' \
  "$TMP/comments.json"

# Review submissions (APPROVED, REQUEST_CHANGES, DISMISSED, COMMENTED).
jq --arg me "$INVOKING_USER" \
  '{by_others: [.[] | select(.user.login != $me) | {id, body, user: .user.login, state}],
    by_self:   [.[] | select(.user.login == $me) | {id, body, state, submitted_at}]}' \
  "$TMP/reviews.json"

# Issue-level conversation comments — substantive discussions between reviewers/author.
# Skipping this is how you end up duplicating a concern another reviewer already raised
# and the author already addressed. The script already fetched it; the assertion above
# already verified it's present. Here we just partition.
jq --arg me "$INVOKING_USER" \
  '{by_others: [.[] | select(.user.login != $me) | {id, body, user: .user.login, created_at}],
    by_self:   [.[] | select(.user.login == $me) | {id, body, created_at}]}' \
  "$TMP/issue-comments.json"

# Resolved + outdated review threads from GraphQL — the strongest signal for "already raised + dealt with".
jq '.data.repository.pullRequest.reviewThreads.nodes' "$TMP/review-threads.json"
```

Store the partitions as `existing_inline_by_others`, `existing_inline_by_self`, `existing_reviews_by_others`, `existing_reviews_by_self`, `existing_issue_comments_by_others`, `existing_issue_comments_by_self`, and `resolved_review_threads` for use in Steps 2 and 3.

**Important:**
- Store `headRefOid` — required as `commit_id` when posting the review.
- Comments authored by the invoking user (`by_self`) must NEVER be referenced in the orchestrator's summary as if they were from a third-party reviewer. They are either (a) the user's own prior real review, or (b) a rogue agent's posts during this session — Step 2.5 detects (b) explicitly.

### Step 1.2: Select Agents (MANDATORY)

**STOP — do not dispatch any review agents until the roster is confirmed.**

The PR is already fetched (Step 1), so build the picker from the artifacts in `./tmp/pr-<PR_NUMBER>/` — `meta.json` (title), `files.json` (touched paths), and additions/deletions. This is plain local file work (no `gh`).

If agents were provided as an argument, use those and skip the picker (the fetch above still happened first). Otherwise:
1. Auto-discover available agents using the system context (no filesystem scanning needed). Agents are user-selected; nothing is dispatched until the user confirms.
2. Use `AskUserQuestion` to present them (multi-select) and ask which should review. Start the question text with a one-line PR summary: title, N files, +A/−D, and the top 3 paths or directories touched. **Pre-mark the recommended default by PR complexity: 1 agent for low-complexity PRs (refactor, chore, ci, docs, single-file), 2 for substantive ones; reserve 3+ only when the user explicitly asks for depth or the PR spans multiple domains.** Label the recommended option(s) `(Recommended)`, choosing them from the touched paths:
   - Auth, input handling, secrets, or other security-sensitive paths → `security-auditor` (optional suggestion)
   - Query-heavy, hot-path, or data-processing changes → `performance-engineer` (optional suggestion)
   - Otherwise → `general-purpose`

   The picker still allows more — the user chooses.
3. If none discovered, use `AskUserQuestion` to ask the user to provide agent names.

> **Default lean, not broad (1–2 agents).** A review finishes only when its slowest agent returns, so each extra agent widens the critical path. "Recommended" pre-marks 1–2; it does not auto-select — the user still confirms.

The `agents` argument accepts any agent types available in your Claude Code configuration as a comma-separated list.

**Do NOT auto-proceed with a fabricated default if the user declines to pick. Do NOT skip this step. The user must confirm which agents to use.**

### Step 1.5: Baseline review/comment IDs (rogue-agent detection)

Snapshot the current review and comment ID sets so Step 2.5 can detect any new posts that appear during Step 2 — i.e., agents that ignored the do-not-post instruction.

```bash
# The fetch-pr-data.sh artifacts from Step 1 already contain all reviews and comments
# (paginated). Build the baseline ID sets from those instead of re-fetching.
TMP=./tmp/pr-<PR_NUMBER>
BASELINE_REVIEW_IDS=$(jq '[.[].id]' "$TMP/reviews.json")
BASELINE_COMMENT_IDS=$(jq '[.[].id]' "$TMP/comments.json")
```

Hold these in working context for Step 2.5.

### Step 2: Agent Reviews

For each agent, launch in parallel using the `Task` tool with the agent's `subagent_type`. Review agents work read-only from the context embedded in their prompt. Do not instruct them to run `gh` at all; they must ask the orchestrator for anything not already embedded in the prompt.

**Prompt template for each agent:**
```
Review this PR for code quality issues within your area of expertise.

The diff, PR description, and existing reviewer comments are already embedded in this prompt — do NOT re-fetch them from GitHub.

You do NOT have access to `gh` or any tool that reaches GitHub — do not attempt `gh api`, `git checkout`, `git clone`, or `gh pr diff`. If a finding genuinely requires the full contents of a specific file not visible in the diff, do not try to fetch it. Instead, note in your findings: "Would need <path> at <headRefOid> to confirm this — returning as a lower-confidence finding based on the diff alone." The orchestrator can fetch it for you in a follow-up pass if warranted.

DO NOT use `gh pr review` or `gh api` to post comments. Return your findings as text only — the orchestrator handles posting after user approval.

TOOL BUDGET: the diff, description, and existing comments are ALREADY embedded above — you should need ZERO fetches, and you have no fetch tool regardless. Work from what's embedded; flag anything you can't confirm as lower-confidence rather than trying to fetch it.

PR: <pr_url>
Title: <pr_title>
Description: <pr_body>

Changes (diff):
<diff>

## EXISTING REVIEWER COMMENTS (DO NOT REPEAT THESE)

The following comments have already been left by other reviewers on this PR. Do NOT raise the same issues or make substantially similar suggestions. Focus only on NEW findings not already covered.

**Existing inline comments by other reviewers:**
<existing_inline_by_others>

**Existing review comments by other reviewers:**
<existing_reviews_by_others>

**Comments authored by the invoking user themselves** (do NOT refer to these as third-party feedback in your output — they are the user's own prior comments and the orchestrator will not attribute them to anyone else):

Inline:
<existing_inline_by_self>

Review-level:
<existing_reviews_by_self>

If you have nothing new to add beyond what's already been flagged, return an empty list for that category. Quality over quantity — only flag genuinely new issues.

---

## HARD RULE — DO NOT POST TO GITHUB

Under NO circumstances may you use any tool that writes to the PR or its repository. This includes (but is not limited to):
- `gh pr review`, `gh pr comment`
- `gh api ... --method POST ... /reviews`
- `gh api ... --method POST ... /comments`
- Any "post review" / "submit review" capability hardcoded in your agent definition

Return your findings as text only. The orchestrator handles all posting after explicit user approval.

The orchestrator snapshots all review and comment IDs before dispatching you and re-checks after you return. If new posts authored as the invoking user appear during your run, the orchestrator surfaces a "rogue agent post detected" warning to the user and the user is given the option to delete the rogue posts. Your agent name will be on that warning. Do not be on that list.

---

Provide feedback in TWO categories:

## INLINE COMMENTS
For issues tied to a SPECIFIC LINE in the diff, provide:
- **File**: exact path from the diff (e.g., `src/services/auth.ts`)
- **Line**: line number in the NEW file (right side of diff, the + lines)
- **Type**: `blocking` or `non-blocking`
- **Comment**: 1-2 sentence suggestion (collaborative tone), MUST start with `blocking:` or `non-blocking:`

Example:
- **File**: `src/api/users.ts`
- **Line**: 45
- **Type**: blocking
- **Comment**: `blocking:` Consider adding null check here to handle edge case when user is not found.

## GENERAL FEEDBACK
For overall patterns, architecture, or issues NOT tied to a specific line:
- **Type**: `blocking` or `non-blocking` (MUST prefix your feedback with this)
- **Issue**: 1 sentence
- **Suggestion**: 1 sentence (collaborative tone)
Keep general feedback minimal. If a concern can be expressed as an inline comment, put it there instead.

Guidelines:
- Use collaborative tone ("Consider...", "One option...", "You might...", "Should...?", "Would it make sense to...?")
- For structural suggestions (ordering, missing steps, architecture), prefer questions over directives
- Be succinct (1-2 sentences max per item)
- Focus on genuine improvements, not nitpicks
- For inline comments, use the ACTUAL line number visible in the diff
- Only create inline comments when you can pinpoint the EXACT line
- **WET > DRY**: Do NOT flag duplication until the same pattern appears 3 or more times. Two instances of similar code is acceptable and often preferable to a premature abstraction. Only suggest extracting a helper, utility, or shared function when there are 3+ occurrences.
```

### Step 2.5: Detect rogue agent posts

Before synthesizing, re-fetch review and comment IDs and compare against the baseline captured in Step 1.5.

Re-fetch (not a first fetch — this refreshes `reviews.json` and `comments.json`):

```bash
bash ${CLAUDE_PLUGIN_ROOT}/skills/github-pr-utils/fetch-pr-data.sh <PR_NUMBER> <OWNER>/<REPO>
```

Then compute the set difference:

```bash
${CLAUDE_PLUGIN_ROOT}/scripts/assert-pr-context.py \
  --manifest ./tmp/pr-<PR_NUMBER>/manifest.json --require reviews,comments
TMP=./tmp/pr-<PR_NUMBER>
NEW_REVIEW_IDS=$(jq '[.[].id]' "$TMP/reviews.json")
NEW_COMMENT_IDS=$(jq '[.[].id]' "$TMP/comments.json")

# IDs that appeared during agent dispatch (set difference)
ROGUE_REVIEW_IDS=$(jq -n --argjson new "$NEW_REVIEW_IDS" --argjson old "$BASELINE_REVIEW_IDS" '$new - $old')
ROGUE_COMMENT_IDS=$(jq -n --argjson new "$NEW_COMMENT_IDS" --argjson old "$BASELINE_COMMENT_IDS" '$new - $old')
```

For any rogue ID, fetch its details and check authorship. If `INVOKING_USER` is the author, an agent posted as the user despite the do-not-post instruction.

For each rogue review ID run `gh api repos/<OWNER>/<REPO>/pulls/<PR_NUMBER>/reviews/<id> --jq '{id, state, body, user: .user.login, submitted_at}'`, and for each rogue comment ID run `gh api repos/<OWNER>/<REPO>/pulls/comments/<id> --jq '{id, path, line, body, user: .user.login}'`.

If any rogue self-authored posts are detected, surface them to the user via `AskUserQuestion` BEFORE proceeding to synthesis:

```
⚠️ Rogue agent post detected on this PR.

While agents were running, <N> new review(s) and <M> new inline comment(s) were posted as @<INVOKING_USER>. These posts came from an agent that ignored the do-not-post instruction.

Options:
- (Recommended) Treat these as the user's own comments and avoid attributing them as third-party feedback in the orchestrator's summary. Continue to synthesis.
- Delete the rogue posts before synthesis (irreversible — only do this if the rogue agent's findings duplicate what your other agents will surface).
- Cancel the orchestrator review entirely.
```

Refresh `existing_inline_by_self` and `existing_reviews_by_self` from the new fetch before continuing to Step 3 so rogue posts are correctly classified as self-authored. They MUST NOT be attributed to anyone else in the summary.

### Step 3: Synthesize Feedback

Combine all agent feedback into two distinct lists:

**Inline Comments** (for posting on specific lines):
- Group by file
- Keep unique file:line combinations (if multiple agents flag same line, merge into one comment)
- **Drop any comment that overlaps with an existing inline comment** on the same file/line or that raises the same concern as an existing comment on a nearby line
- Format: `{file: string, line: number, body: string}` — body MUST start with `blocking:` or `non-blocking:`

**General Feedback** (for the summary comment — ONLY cross-cutting concerns):
- De-duplicate overlapping concerns across agents
- **Drop any feedback that substantially overlaps with existing review comments** — if a previous reviewer already raised the same issue or suggestion (even in different words), omit it
- **Drop any feedback that is already covered by an inline comment** — if an issue has an inline comment, it MUST NOT appear as a spelled-out item in the summary. The summary uses counts to reference inline comments and only spells out concerns that span multiple locations, are architectural in nature, or cannot be pinpointed to a single line
- Sort: blocking items first, then non-blocking
- Format: `{type: "blocking" | "non-blocking", issue: string, suggestion: string}`

**Self-attribution rule (HARD):** Comments authored by `INVOKING_USER` (the `existing_inline_by_self` and `existing_reviews_by_self` lists from Step 1, plus any rogue posts surfaced in Step 2.5) MUST NOT be referenced in the summary as if a third party wrote them. NEVER write phrases like "on top of @<INVOKING_USER>'s earlier inline comments" or "alongside @<INVOKING_USER>'s prior review" — that tags the user as if they reviewed their own PR through someone else.

If you need to acknowledge that prior comments exist on the PR (e.g., to avoid duplicating them), use neutral phrasing: "Adding to the comments already on the PR" or simply "On top of earlier feedback". Attribution is only appropriate for `by_others` authors.

**If all findings overlap with existing comments**, skip posting entirely and inform the user that previous reviewers have already covered the relevant feedback.

**Resolve diff lines AT synthesis.** You already have the diff from Step 1 (`./tmp/pr-<PR_NUMBER>/diff.patch`). For each surviving inline finding, set `line` to the resolved RIGHT-side diff line number and classify it in-diff vs NOT-IN-DIFF. **Drop every NOT-IN-DIFF finding to the review body** (`path: null, line: null`). This makes the sidecar already-line-correct — there is NO separate resolve-lines round-trip below.

### Step 3.5: Slop gate (MANDATORY — self-adversarial pass before writing the sidecar)

Agent findings up to this point are unverified assertions — Step 2's agents propose, Step 3 only dedupes. Nothing has checked whether each surviving finding is *actually true* or *actually worth the author's time*. This step is that check. Apply it to every finding that survived Step 3, inline and general alike.

**For each finding, answer both questions before it can proceed to the sidecar:**

1. **Is it true?** Re-read the actual line(s) in the diff (not the agent's paraphrase of them). If the finding claims something is missing, broken, or unhandled — confirm it by reading the surrounding code, not by trusting the agent's restatement. Drop or correct any finding that doesn't hold up. This is the same discipline as re-review: findings are claims, not facts, until checked against the code.
2. **Is it worth a human's time?** Drop the finding if it is:
   - **A restated fact, not a suggestion** — describes what the code does without proposing anything different. ("This function fetches the user." "This loop iterates over items.")
   - **Formatting/style that a linter owns** — whitespace, import ordering, trailing commas, quote style, line length. If biome/eslint would catch it, it isn't a review finding.
   - **A premature-abstraction nit** — flagging 2 similar blocks as duplication. WET > DRY; only 3+ occurrences count (already stated in the agent prompt, but agents still slip past it — catch it here).
   - **Preference dressed as a finding** — "I would have named this differently," "I'd structure this loop differently" with no functional difference and no readability regression.
   - **Already true of the codebase at large** — an existing, pervasive pattern the PR merely continues, where flagging it in this one file singles out the author for something that isn't this PR's problem to fix.
   - **Hedged into meaninglessness** — "you might want to consider maybe possibly..." If the agent isn't confident enough to state it plainly, it isn't confident enough to post.

**Merge, don't just drop, when findings overlap in spirit but not wording.** If two survived Step 3's file:line dedup but are really the same underlying observation phrased differently, combine them into the stronger single version rather than posting both.

**Count what you dropped.** Keep a running tally (e.g., "Step 3.5 dropped 4 of 9 findings: 2 unverified, 1 formatting, 1 restated-fact"). Surface this tally at Step 4's approval prompt — the user should see the filter worked, not just trust that it did.

**When in doubt, drop it.** A missed nitpick costs nothing. A posted nitpick costs the author's attention and erodes trust in future reviews from this pipeline — the asymmetry favors under-posting, not over-posting.

### Step 3.6: Write the sidecar (lines already resolved)

Write the synthesized inline comments to the sidecar with the lines you resolved in Step 3, after the slop gate in Step 3.5 has dropped/merged findings.

**Step 3.6a: Write sidecar JSON**

Use the `Bash` tool to write the synthesized inline comments to a temp sidecar file. The sidecar format:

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

Lines were already resolved against the diff at synthesis (Step 3), and NOT-IN-DIFF findings already dropped to body comments (`path: null`). The sidecar is post-ready — do **not** run a separate `resolve-lines` round-trip. The only thing that can invalidate it is HEAD moving: if Step 5a's SHA differs from the one you resolved against, re-fetch the diff and re-resolve before posting.

### Step 4: Format Review Output

**Before presenting the review, print the Step 3.5 slop-gate tally as a plain status line** (not part of the posted review — this is for the user's visibility only, never goes to GitHub): e.g. `Slop gate: dropped 4 of 9 findings (2 unverified, 1 formatting, 1 restated-fact) — 5 survived to review.` If nothing was dropped, still print the line (e.g. `Slop gate: 0 of 6 findings dropped — all survived.`) so silence never gets read as "the gate didn't run."

Use `AskUserQuestion` to present the formatted review and get approval BEFORE posting:

```markdown
## Summary Comment (keep this SHORT — 2-4 lines max)

<1-2 sentence overall assessment — e.g., "Solid approach, a couple of blocking items to address." or "Clean implementation, a few non-blocking suggestions.">

<Count of inline comments by type — e.g., "1 blocking + 2 non-blocking inline comments." Only include this line when inline comments exist.>

<ONLY if there are general/cross-cutting items that have NO corresponding inline comment, list them here. Otherwise, omit the Blocking/Non-blocking sections entirely.>

### Blocking (only cross-cutting items without an inline comment)
- `blocking:` <architectural or multi-location concern that can't be pinned to one line>

### Non-blocking (only cross-cutting items without an inline comment)
- `non-blocking:` <pattern-level observation that spans the PR>

See inline comments for details.

---

## Inline Comments (<N> total)

Each comment body MUST start with `blocking:` or `non-blocking:` prefix.

| File | Line | Comment (as posted) |
|------|------|---------------------|
| `src/auth.ts` | 45 | `blocking:` Consider adding error handling here |
| `src/api.ts` | 123 | `non-blocking:` This could be simplified using X |

---
**Action: Approve / Request Changes**
```

**Redundancy rule**: The summary MUST NOT repeat what inline comments already say. If every finding has an inline comment, the summary is just an overall assessment + counts. Only spell out items in the summary when they are cross-cutting concerns with no inline comment. The summary covers the "what" at a glance; inline comments cover the "where" and "why".

**No "Strengths" section**: Do not enumerate what the PR does well. If the code is good, the brevity of the review says that. Do not summarize what the PR does — the author knows.

**Always approve or request changes**: Never post a comment-only review. If there are blocking items, post with `--request-changes`. If there are no blocking items (only non-blocking suggestions or no issues), the verdict is APPROVE — which Claude cannot post; follow the APPROVE handoff step instead.

**Approve gate:** Claude can NEVER post an APPROVE — `review-approve-gate.sh` hard-blocks it on every surface and there is deliberately no go-ahead, sentinel, or auto-mode exception. When the verdict is APPROVE, do not ask whether to post: hand the user the ready-to-run command per the APPROVE handoff step. See `~/.claude/rules/github-review-posting.md`. (REQUEST_CHANGES and `repost` are not gated.)

If no issues are found, include a brief positive assessment (e.g., "Looks good, clean implementation.") as the body text in the APPROVE handoff command rather than posting it directly.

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
Verdict: APPROVE — I cannot post this (org policy: every PR needs human review first).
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

Substitute the real sidecar path, PR number, and repo — never leave placeholders. Print the commands in a fenced block so they are copy-pasteable. Then state plainly that both inline notes are optional if that is true, and stop. Do NOT offer to post the findings as a `COMMENT` review as a workaround — `COMMENT` is banned per `~/.claude/rules/github-review-posting.md`, and downgrading an approve to a comment misrepresents the verdict.

If the event is `REQUEST_CHANGES`, skip this step and proceed to Step 5 normally (it is not gated).

### Step 5: Post Review (on user approval)

**Critical: post the review body and all inline comments as ONE atomic API call** so GitHub creates a single review record. The previous flow used `gh pr review` (review record) followed by N × `gh api ... /comments POST` (each of which auto-wraps in its own COMMENTED review record), producing 1 + N review entries on the PR. The atomic flow below produces exactly 1 review record regardless of N.

**Step 5a: Get the commit SHA**

Fetch the current head SHA: `gh pr view <PR_NUMBER> --repo <OWNER>/<REPO> --json headRefOid --jq '.headRefOid'`.

**Step 5b: Post review + all inline comments in one call**

The sidecar JSON written in Step 3.6 already has the `commit_id`, `comments` array, and per-comment `path`/`line`/`side`/`body`. Use `~/.claude/scripts/review-tool.py post` — it issues a single `POST /repos/<owner>/<repo>/pulls/<pr>/reviews` with `event`, `body`, and the `comments` array embedded:

```bash
SIDECAR=/tmp/claude-review-sidecar-<REPO>-<PR_NUMBER>.json
~/.claude/scripts/review-tool.py post --sidecar "$SIDECAR" --select "all" --yes
```

If you need to override the auto-generated review body (e.g., a custom summary that names cross-cutting concerns the inline comments don't cover), do NOT fall back to the old multi-call pattern. Instead, build the same atomic payload with `jq` and POST it with `gh api`:

```bash
# This manual-payload path is only for REQUEST_CHANGES. An APPROVE verdict must go
# through the APPROVE handoff step instead — the gh api POST below is fail-closed
# blocked by review-approve-gate.sh, so setting EVENT="APPROVE" here would just
# fail after the round-trip.
EVENT="REQUEST_CHANGES"

# Read inline comments from sidecar (already line-corrected at synthesis)
COMMENTS_JSON=$(jq '[.comments[] | {path, line, side, body}]' "$SIDECAR")

# Build payload
PAYLOAD=$(jq -n \
  --arg commit_id "$COMMIT_SHA" \
  --arg event "$EVENT" \
  --arg body "$SUMMARY_BODY" \
  --argjson comments "$COMMENTS_JSON" \
  '{commit_id: $commit_id, event: $event, body: $body, comments: $comments}')
echo "$PAYLOAD" > /tmp/claude-review-payload-<REPO>-<PR_NUMBER>.json
```

Then POST it and note the returned `{id, state, html_url}`:

```bash
gh api repos/<OWNER>/<REPO>/pulls/<PR_NUMBER>/reviews --method POST --input /tmp/claude-review-payload-<REPO>-<PR_NUMBER>.json
```

**Important notes:**
- `commit_id` must be the `headRefOid` from Step 1.
- Each `comments[]` entry uses `path`, `line` (NEW file, resolved at synthesis in Step 3), `side` (`RIGHT` for added/modified, `LEFT` for deletions), and `body` (must start with `blocking:` or `non-blocking:`).
- DO NOT use `gh pr review --approve/--request-changes` followed by separate `gh api .../comments POST` calls. That multi-call pattern creates 1 + N review records on the PR (the bug this section exists to prevent).
- DO NOT use `gh pr comment` — that posts an issue comment, not a review.
- If posting fails with HTTP 422 because `event` is missing or invalid, check that `EVENT` is exactly `APPROVE`, `REQUEST_CHANGES`, or `COMMENT` (uppercase, no quotes around the value when set as a shell var).

### Step 6: Confirm Success

After posting, output:
- Link to the PR
- Count of inline comments posted
- Any errors encountered

## Example Usage

```
/jdp:review:pr https://github.com/owner/repo/pull/456 general-purpose
/jdp:review:pr https://github.com/owner/repo/pull/456 security-auditor,performance-engineer
```

## Tone Guidelines

**Be collaborative, not condescending.** Assume the author is a competent engineer who made deliberate choices. Feedback should open a dialogue, not lecture.

**Open with a brief overall assessment, skip the recap.** The author knows what their PR does — don't summarize it back to them. Open with a 1-2 sentence overall take (e.g., "Overall this looks solid. Just a few suggestions." or "Clean implementation, one thing to flag before merging."), then move into suggestions. Don't enumerate strengths — if the code is good, the brevity of the review says that.

- **Do**: Open with a concise overall statement that sets the tone
- **Don't**: Open with a "What's Done Well" section listing strengths, or a summary of what the PR is about

- **Do**: "Consider extracting this to a helper for reusability"
- **Don't**: "You should extract this" or "This needs to be extracted"

- **Do**: "One option would be to add error handling here"
- **Don't**: "Missing error handling" or "Add error handling"

- **Do**: "This could be simplified by using X"
- **Don't**: "This is too complex"

- **Do**: "I'm curious about the reasoning here—would X work for this case?"
- **Don't**: "This is wrong" or "You forgot to handle Y"

- **Do**: "Should the existence check come before the create step to fail fast?"
- **Don't**: "The existence check should come before the create step"

**Prefer questions over directives for structural suggestions.** When flagging ordering, missing steps, or architectural choices, frame the feedback as a question (e.g., "Should X happen before Y?", "Would it make sense to...?"). This acknowledges the author may have context you don't and invites discussion rather than prescribing a fix.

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
  # Then repost (get review_id from the PR's review list)
  ~/.claude/scripts/review-tool.py repost --review-id <REVIEW_ID> --sidecar <sidecar_path> --select all --yes
  ```
