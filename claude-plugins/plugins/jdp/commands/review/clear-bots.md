---
description: Clear automated bot review findings on a PR before human review — fix the real ones, dismiss false positives with rationale, resolve cleanly, never touch human threads or re-request reviewers.
argument-hint: "<pr_url> [bots]"
allowed-tools: AskUserQuestion, Read, Write, Edit, Bash(gh:*), Bash(git:*), Bash(mkdir:*), Bash(test:*), Bash(ls:*), Bash(jq:*), Bash(command -v:*), Agent(ai-engineer), Agent(general-purpose), Agent(Explore), Skill(writing-voice)
---

# Clear Bot Findings (Pre-Human-Review Pass)

Clear all **automated** (bot) review findings on a PR so human reviewers land on a clean, green PR with no bot noise. Fix the real findings, dismiss the false positives with a reasoned reply (using each tool's own suppression directive where one exists), resolve what should be resolved, and surface anything that genuinely needs author judgment.

> **This is NOT `/jdp:review:address-feedback`.** That command handles *human* `CHANGES_REQUESTED` and re-requests reviewers. This command touches **only bot-authored threads** and **never re-requests humans** — bots don't re-review on request, and humans haven't reviewed yet. The two commands share shape but do distinct jobs.

> **No worktree required.** Unlike address-feedback, this runs in whatever checkout is on the PR's head branch. See Step 2.

## Inputs

- **PR URL**: $ARGUMENTS.pr_url
- **Extra bots** (optional): $ARGUMENTS.bots — appended to the allowlist for this run only. Normalized in Step 1.

## Bot List (config-driven)

A thread is **bot-authored** if its first comment's author is in the bot list below, OR the heuristic fallback. The list is the union of:

1. `.botLogins` (array of logins) in `~/.claude/config/github-project-config.json`, read with `jq -r '.botLogins[]?' ~/.claude/config/github-project-config.json` when the file and field exist.
2. The built-in fallback, used when the config has no `.botLogins`: `dependabot[bot]`, `github-actions[bot]`, `sonarcloud[bot]`, `coderabbitai[bot]`.
3. Any login from the normalized `--bots` set (run-scoped extension).

Resolve the list once in Step 1 as `BOT_LOGINS` and echo it so the run is auditable.

**Heuristic fallback** (when not on the list): treat as a bot if the GraphQL author `typename` is `Bot`/`App`, or the login ends in `[bot]`.

**Ambiguity rule:** if an author is not *clearly* a bot (not on the list, no `[bot]` suffix, `typename` is `User`), treat it as **human** — do nothing, and list it under "Ambiguous (left untouched)" in the summary. **Never guess a human is a bot.**

## Artifacts

All intermediate files land in `/tmp/clear-bots/{repo}-{pr}/`:

| File | Contents |
|------|----------|
| `threads.md` | Unresolved review threads, with a `bot?` column and resolved-thread section |
| `head-files.md` | Current HEAD contents of files touched by bot threads (already-fixed check) |
| `triage.md` | Per-bot-thread category + action + owner agent + dismissal directive |
| `plan.md` | Grouped execution plan — Fixes / Replies / Dismissals / Skip / Escalate |
| `patches.md` | Per-agent patch summaries after Step 6a |

## Step 1: Parse PR URL & normalize the bot allowlist

Extract `owner`, `repo`, `pr_number` from the URL. Fetch the head branch name with `gh pr view {pr_number} --repo {owner}/{repo} --json headRefName --jq '.headRefName'` and store it as `pr_branch`.

**Normalize the optional extra-bots input into `EXTRA_BOTS`** so it is handled deterministically regardless of how the runner surfaces it:

1. Read the raw value from `$ARGUMENTS.bots`. If unset/empty, `EXTRA_BOTS` is the empty set — proceed with the built-in allowlist only.
2. Strip a leading `--bots` / `--bots=` token if it leaked into the value (defensive — the runner should already strip the flag name, but do not assume it).
3. Split on commas, `trim` whitespace from each entry, drop empties.
4. Lowercase for comparison only (GitHub logins are case-insensitive); preserve the original casing for display.
5. Dedupe against the configured/built-in bot list — an entry already covered is a no-op, not an error.

`EXTRA_BOTS` is merged into `BOT_LOGINS` and used in Step 3a. Echo the resolved set once at the start (`Extra bots this run: <list or "none">`) so the run is auditable.

Create the artifact directory:

```bash
TOPIC="{repo}-{pr_number}"
mkdir -p /tmp/clear-bots/$TOPIC
```

## Step 2: Prerequisite Check (silent, fail-fast — LIGHT)

This command does **not** require a worktree. Verify only:

1. **Current branch == PR head branch.**
   - Check: `git branch --show-current` equals `<pr_branch>`.
   - Fail message: "Not on the PR's head branch. `git checkout <pr_branch>` (any checkout — worktree not required), then re-run. clear-bots does not create or demand a worktree."
2. **HEAD in sync with origin.**
   - Check: `git fetch` then compare `HEAD` to `origin/<pr_branch>`.
   - Fail message: "Local HEAD differs from `origin/<pr_branch>`. Pull/push to align, then re-run."

Do not prompt — these are hard preconditions. Note the divergence: address-feedback fails if you're *not* in a worktree; clear-bots is indifferent to worktree vs main checkout, it only cares that you're on the right branch.

## Step 3: Parallel Collection

Run these two collections simultaneously. Do not serialize.

### 3a. Fetch all review threads, tagged bot vs human

Fetch with `gh` and write a single markdown artifact. Use the **GraphQL `reviewThreads` query** — REST `/comments` does not expose `isResolved` or the author `typename` needed to distinguish bots. Capture, per thread: the `PRRT_...` node ID, the first comment's author login, the author `typename` (`User`/`Bot`), `isResolved`, file, line, and body.

> **[CRITICAL] Never truncate bodies.** Reproduce every comment body in full — no `[0:N]` jq slicing, no "…". A truncated bot body can hide a second finding or the suppression context, leading to a wrong dismiss/fix decision. Also capture EVERY comment on each thread (not just the first) so existing dismissal / "Fixed in" replies are visible — that's how triage distinguishes already-handled from genuinely-open.

Apply the **Bot List** rules above — `BOT_LOGINS` (config or fallback, plus `EXTRA_BOTS`) + heuristic fallback — to set the `bot?` column (`yes` / `no` / `ambiguous`).

**Output schema — `threads.md`:**

```markdown
# PR Metadata
- Title: {title}
- Branch: {head_branch}
- Head SHA: {head_oid}
- Review decision: {REVIEW_REQUIRED|APPROVED|CHANGES_REQUESTED}

# Unresolved Threads
| thread_id | author | typename | bot? | tool | file | line | body |
|-----------|--------|----------|------|------|------|------|------|
| PRRT_...  | sonarcloud[bot] | Bot | yes | SonarCloud | src/x.ts | 45 | CWE-134 format string ... |
| PRRT_...  | alice | User | no | — | src/y.ts | 12 | nit: rename |
| PRRT_...  | new-scanner | User | ambiguous | — | src/z.ts | 9 | possible leak |

# Resolved Threads (informational — skip)
| thread_id | author | bot? | file:line |

# Review-level Summary Comments (informational)
| review_id | author | bot? | state | body |
```

Write to `/tmp/clear-bots/$TOPIC/threads.md`.

### 3b. Explore — fetch HEAD file contents (model: sonnet)

**Speculative dispatch** (preferred — keeps parallelism): launch Explore in parallel with the thread fetch using the file list from `gh pr view {pr_number} --repo {owner}/{repo} --json files`. Files in bot threads are a subset of PR files, so over-fetching is acceptable. Run with `model: "sonnet"`.

Prompt Explore to return the current HEAD contents of each file (full file), grouped by path.

**Output schema — `head-files.md`:**

```markdown
## {file_path} (HEAD: {short_sha})
\`\`\`
{full file contents}
\`\`\`
```

## Step 3.5: Early exit

After `threads.md` is written, count unresolved threads with `bot? == yes`. **If zero**, print `No bot findings to clear.` and exit — do not run triage, do not touch human or ambiguous threads.

## Step 4: Triage (single ai-engineer call)

Dispatch **one** call to `ai-engineer` with `threads.md` + `head-files.md`. It triages **only the `bot? == yes` threads** — ambiguous and human threads are out of scope entirely.

**Prompt:**

```
You are triaging AUTOMATED (bot) review findings on a PR, ahead of human review. Your output drives an approval gate, then automated execution. Triage ONLY threads where bot? == yes. Ignore human and ambiguous threads.

Inputs:
- threads.md — threads with author, typename, bot?, tool, file:line, body
- head-files.md — current HEAD contents of affected files

For each bot thread, classify into ONE category:

| Category | Meaning | Action |
|----------|---------|--------|
| fix | Real finding requiring a code change | Apply the change |
| dismiss | False positive / not applicable | Reasoned reply; use the tool's suppression directive if one exists |
| already-fixed | HEAD already addresses it | Reply "Fixed in <sha>" + resolve |
| defer | Valid but out of scope for this PR | Reply naming a follow-up; leave open |
| escalate-to-human | Genuinely needs author judgment | Do nothing automatically; surface at the gate |

Assign an owner agent for each `fix` by file path / nature (agents are user-selected at the gate):
- general-purpose — default owner for app code, workflows, scripts, docs, config
- security-auditor — optional, for security-scanner findings that need a careful read
- ai-engineer — optional, for AI/ML code

Per-tool dismissal directive (for `dismiss` category):
- A tool with its own suppression directive that it acts on → begin the reply with that directive and a reason. Do NOT manually resolve; the bot owns dismissal.
- SonarCloud/SonarQube → note that resolution is via the Sonar UI "Won't Fix"/safe-rule mechanism; post a reasoned reply, do not fabricate a magic comment.
- All others / unknown → plain reasoned reply, lead with the technical reason. No bot mechanism → leave the thread OPEN for visibility.

Produce TWO artifacts.

## triage.md

| thread_id | tool | category | owner_agent | dismissal_directive | rationale |
|-----------|------|----------|-------------|---------------------|-----------|

Rationale: 1 sentence. For already-fixed, cite the HEAD line/snippet. For dismiss, state why it's a false positive.

## plan.md

### Fixes (grouped by owner_agent)
#### {owner_agent}
- **{thread_id}** — {tool} — {file}:{line}
  - Bot said: "{body excerpt}"
  - Problem: {DESCRIBE the problem and direction — NOT a prescribed value. For version pins / SHA refs, describe the mismatch; the owning agent resolves the correct value from authoritative sources.}

### Replies (dismiss / defer / already-fixed)
| thread_id | tool | category | resolve? | reply_draft |
|-----------|------|----------|----------|-------------|
| PRRT_... | CodeRabbit | dismiss | no (leave open) | "<technical reason>" |
| PRRT_... | Codecov | already-fixed | yes | "Fixed in {HEAD_SHA}. <note>" |

### Skip / Defer (leave open)
| thread_id | reason |
|-----------|--------|

### Escalate to human (NOT auto-actioned)
- {thread_id} ({tool}): {what needs author judgment}

Tone rules (match the user's voice — terse, first-person, technical point first):
- already-fixed: include `{HEAD_SHA}` placeholder — the command substitutes the real SHA after push.
- dismiss: REASON first, not the disagreement. Mirror: "CWE-134 is a format-string vuln; these are JS template literals with no user-controlled format specifier."
- defer: name the follow-up.
```

Write `triage.md` and `plan.md` to the artifact dir.

## Step 5: Approval Gate (single prompt)

Read `plan.md` and present via `AskUserQuestion`. Options: **Proceed** / **Edit** / **Cancel**. Default is view-only — nothing executes until Proceed.

If the **Escalate to human** section is non-empty, show it **prominently** above the action prompt — those threads are NOT auto-actioned under any option.

**Present format:**

```markdown
## Bot Triage Summary — {repo}#{pr}
- {N} bot threads: {fix} fix, {dismiss} dismiss, {af} already-fixed, {defer} defer, {esc} escalate
- Fixes by owner: general-purpose ({n}), security-auditor ({n}), ...
- Dismissals: {bot-directive} via tool directive (if any), {plain} plain reply (left open)
- Human / ambiguous threads: {h} untouched

## ⚠ Escalate to human (will NOT be actioned)
{escalate list, or "none"}

## Plan
{contents of plan.md}

**Action: Proceed / Edit / Cancel**
```

On **Edit**, apply the user's changes (recategorize, reassign owner, drop a thread), re-render `plan.md`, re-present the same gate. On **Proceed**, run to completion with **no further prompts**.

## Step 6: Execute (only on Proceed)

### 6a. Apply fixes (parallel dispatch per owner agent)

For each owner-agent group in `plan.md`, dispatch that agent in parallel. Each receives its thread subset (thread_id, file:line, bot body, planned problem statement) and a standing instruction: **read the file before editing**, respect existing style, do not refactor beyond the fix, return a patch summary (file:line, what changed, one-sentence rationale). Collect into `patches.md`.

### 6b. Pre-push quality gate

Run the repo's own pre-push checks (lint, type check, and tests as defined in the repo's scripts, plus any pre-push hook). **All checks must complete synchronously** — never `run_in_background: true`. The push depends on their results. On failure: STOP, print the failure + artifact path, do **not** push.

### 6c. Commit

Themed commit(s) — message format: `fix(<scope>): address <bot> findings`
- `<scope>` from the primary file path of that agent's changes
- `<bot>` = the tool(s) addressed (e.g., `sonar`, `codeql`)

If fewer than 3 total changes, collapse into a single commit. **Never** add a `Co-Authored-By: Claude` footer.

### 6d. Push

```bash
git push
```

No `--no-verify`. On failure: STOP, surface the error, no auto-retry.

### 6e. Post replies & resolve (push FIRST, then substitute SHA)

> **Posting model — read this.** Unlike `${CLAUDE_PLUGIN_ROOT}/refs/github-review-posting.md` (which governs *submitting a single review* with inline comments atomically), clear-bots posts **per-thread replies via GraphQL** — there is no single review submission to batch. The atomic principle still applies *per thread*: one mutation carries the reply; resolution is a separate, deliberate mutation gated by category.

After push succeeds:

```bash
HEAD_SHA=$(git rev-parse HEAD)
```

Substitute `{HEAD_SHA}` into every `already-fixed` reply draft **only now** — never before push.

For each reply in `plan.md` (categories `fix`, `dismiss`, `already-fixed`, `defer`), post via GraphQL using the `PRRT_...` thread node ID:

```bash
gh api graphql -f query='mutation($threadId: ID!, $body: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $threadId, body: $body}) { comment { id url } } }' -F threadId="<thread_id>" -F body="<reply_draft>"
```

> Do **NOT** use `POST /pulls/{n}/comments/{id}/replies` — it takes a numeric comment ID and 404s on `PRRT_...` thread node IDs.

**Resolution rules (category-driven):**

| Category | Resolve via `resolveReviewThread`? |
|----------|-----------------------------------|
| `fix` | Yes |
| `already-fixed` | Yes |
| `dismiss` **with a bot directive** (a suppression comment the tool acts on) | **No** — the bot resolves on its own directive |
| `dismiss` **plain reply** (no bot mechanism) | No — leave open for human visibility |
| `defer` | No — leave open |

```bash
gh api graphql -f query='mutation { resolveReviewThread(input: {threadId: "<thread_id>"}) { thread { isResolved } } }'
```

### 6f. NO reviewer re-request

**Omit entirely.** This is the key divergence from address-feedback: bots do not re-review on request, and humans have not reviewed yet. Do not call `requested_reviewers`.

## Step 7: Summary

Print:
- Commit SHA(s) pushed
- Counts: fixed / dismissed / already-fixed / deferred / escalated
- Threads resolved vs left-for-bot vs left-open-for-visibility
- Escalated-to-human threads (with what each needs)
- Human / ambiguous threads left untouched
- Artifact path: `/tmp/clear-bots/$TOPIC/`
- Closing line: **"PR is bot-clean; ready for human review."** — or, if anything still blocks that (failed push, escalations outstanding, plain dismissals left open), list precisely what.

## Anti-patterns (do not do these)

| Anti-pattern | Correct pattern |
|--------------|-----------------|
| Reply to, resolve, or edit a **human-authored** thread | Bot-only scope — humans and ambiguous authors are untouched |
| Guess that an ambiguous author is a bot | Ambiguous → treat as human, do nothing, surface in summary |
| Re-request reviewers after pushing | Omit — bots don't re-review, humans haven't reviewed (key divergence from address-feedback) |
| Require / create a worktree | No worktree precondition — only "on the PR head branch" |
| Manually `resolveReviewThread` a bot-directive dismissal | Post the directive reply; let the bot resolve |
| Resolve a plain-reply dismissal or a `defer` | Leave open for human visibility |
| Post `"Fixed in <sha>"` before pushing | Push first, then substitute the real HEAD SHA |
| Prescribe a version/SHA target in the triage plan | ai-engineer describes the problem; the owner agent resolves the value |
| Run pre-push checks as background jobs | All checks complete synchronously before push |
| `POST /pulls/{n}/comments/{id}/replies` with a `PRRT_` id | GraphQL `addPullRequestReviewThreadReply` with the thread node ID |
| Add a `Co-Authored-By: Claude` footer | Forbidden by user instructions |
| Triage off a truncated bot body, or only the first comment on a thread | Fetch full bodies + all comments (no `[0:N]` slicing) — a truncated finding or an unseen prior dismissal/"Fixed in" reply causes a wrong dismiss/fix/double-post decision |
| Prompt the user between approval and completion | One gate; if you need another decision, triage was under-specified |
| Auto-retry a failed push | Stop, surface, let the user decide |

## Tone Guidelines (reply drafts — via `writing-voice` skill)

- Terse, first-person, lead with the technical point.
- **Dismiss**: reason first, not the disagreement. Mirror: `CWE-134 is a format-string vuln; these are JS template literals with no user-controlled format specifier.`
- **already-fixed**: `Fixed in {sha}.` — add context only if non-obvious.
- **defer**: name the follow-up — `Valid, but out of scope here. Filing a follow-up.`

## Troubleshooting

**Not on the PR head branch** — `git checkout <pr_branch>` (worktree not required) and re-run. clear-bots will not create one.

**HEAD differs from origin** — Pull/push to align, then re-run; otherwise "Fixed in <sha>" lands on the wrong commit.

**`reviewThreads` returns only human threads** — Step 3.5 exits early with "No bot findings to clear."

**An author is ambiguous** — Not actioned. If it's actually a bot, add its login via `--bots "<login>"` and re-run, or add it to the allowlist permanently.

**Pre-push hooks fail** — Fix the underlying issue; never `--no-verify`.

**Reply posting fails for a thread** — Likely resolved/deleted mid-flow. Log it, continue with remaining replies, surface in Step 7.

**Bot re-opens a thread after a fix** — Its check ran on the new commit and still flags. Re-run clear-bots; the finding will re-triage as fix or dismiss.
