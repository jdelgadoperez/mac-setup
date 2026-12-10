---
description: Orchestrate review feedback response — fetch unresolved threads, triage, apply fixes, reply, push, and re-request review in a single flow.
argument-hint: "<pr_url>"
allowed-tools: AskUserQuestion, Read, Write, Edit, Bash(gh:*), Bash(git:*), Bash(mkdir:*), Bash(test:*), Bash(ls:*), Bash(command -v:*), Agent(ai-engineer), Agent(general-purpose), Agent(Explore)
---

# Address PR Review Feedback

Collapse the "fetch review threads → triage → fix → reply → push → re-request" loop into a single orchestrated flow with one approval gate.

> This command assumes the PR branch is checked out in a git worktree. If it isn't, the command fails in Step 2 with instructions.

## Inputs

- **PR URL**: $ARGUMENTS.pr_url

## Artifacts

All intermediate files land in `/tmp/review-feedback/{repo}-{pr}/`:

| File | Contents |
|------|----------|
| `threads.md` | Unresolved review threads — file:line, author, body, type hint, already-fixed check |
| `head-files.md` | Current HEAD contents of files touched by threads (for already-fixed check) |
| `triage.md` | Per-thread category (incl. `slop`) + action + owner agent |
| `plan.md` | Grouped execution plan — Fixes / Replies / Skip |
| `patches.md` | Per-agent patch summaries after Step 6a |

## Step 1: Parse PR URL

Extract `owner`, `repo`, `pr_number` from the URL. Fetch the head branch name with `gh pr view {pr_number} --repo {owner}/{repo} --json headRefName --jq '.headRefName'`. Store as variables for subsequent steps.

Create the artifact directory:

```bash
TOPIC="{repo}-{pr_number}"
mkdir -p /tmp/review-feedback/$TOPIC
```

## Step 2: Prerequisite Check (silent, fail-fast)

Verify all of the following. If any fails, STOP and print the remediation.

1. **Current directory is a git worktree for the PR's head branch.**
   - Check: `git branch --show-current` matches `<pr_branch>` AND `git rev-parse --show-toplevel` ends in a worktree path
   - Fail message: "This command must run from a worktree checked out to `<pr_branch>`. Create one with the `worktree-workflow` skill, then re-run."
2. **HEAD is up to date with remote.**
   - Check: `git fetch` then compare `HEAD` to `origin/<pr_branch>`
   - Fail message: "Local HEAD differs from `origin/<pr_branch>`. Pull/push to align, then re-run."

Do not prompt the user — these are hard preconditions.

## Step 3: Parallel Collection

Run these two collections simultaneously. Do not wait for one to complete before starting another.

### 3a. Fetch all PR review state

Fetch with `gh` and write a single markdown artifact with five sections. Use the **GraphQL `reviewThreads` query** so thread resolution state is captured — REST `/comments` does not expose `isResolved`.

> **[CRITICAL] Never truncate bodies.** Reproduce every thread comment body AND every review-level summary body **in full** — no `[0:N]` jq slicing, no "…". Reviewers routinely put substantive, multi-item feedback in the **review summary body** (e.g. an `APPROVED`/`COMMENTED` review whose body contains a "a few non-blocking items remain:" section), not in inline threads. Triaging off a truncated body silently drops those items and reports feedback as "addressed" when it isn't. If a body is long, return it long.

**Output schema — `threads.md`:**

```markdown
# PR Metadata
- Title: {title}
- Branch: {head_branch}
- Head SHA: {head_oid}
- Draft: {true|false}
- Review decision: {REVIEW_REQUIRED|APPROVED|CHANGES_REQUESTED}

# Unresolved Threads
| thread_id | author | file | line | type_hint | body |
|-----------|--------|------|------|-----------|------|
| PRRT_...  | alice  | src/x.ts | 45 | blocking | blocking: consider null check |
| PRRT_...  | bob    | src/y.ts | 12 | non-blocking | nit: rename |
| PRRT_...  | carol  | (review-level) | — | question | why this approach? |

# Resolved Threads (skip — informational)
| thread_id | author | file:line |

# Review-level Summary Comments
| review_id | author | state | body |

# General Issue Comments (non-review)
| comment_id | author | body |
```

`type_hint` parsing: if the body starts with `blocking:` or `non-blocking:`, use that. Otherwise classify as `question` (ends with `?`) or `needs-classification`.

Write to `/tmp/review-feedback/$TOPIC/threads.md`.

### 3b. Explore — fetch HEAD file contents

Collect the set of files mentioned in unresolved threads (from the thread fetch — agents cannot message each other, so this requires Step 3 to wait for the thread fetch before launching Explore OR a speculative dispatch of Explore using `gh pr view --json files`).

**Speculative dispatch** (preferred — keeps parallelism): launch Explore in parallel with the thread fetch using the file list from `gh pr view --json files`. The set of files in unresolved threads is a subset of files in the PR, so over-fetching is acceptable.

Prompt Explore to return the current HEAD contents of each file (full file, not diff), grouped by path.

**Output schema — `head-files.md`:**

```markdown
## {file_path} (HEAD: {short_sha})
\`\`\`
{full file contents}
\`\`\`
```

## Step 4: Triage (single agent call)

Dispatch **one** call to `ai-engineer` with both artifacts as input. It produces the triage table and the execution plan.

**Prompt:**

```
You are triaging unresolved review feedback on a PR. Your output will drive an approval gate and then automated execution.

Inputs:
- threads.md — unresolved threads with file:line, author, body
- head-files.md — current HEAD contents of affected files

**Review-level summary comments are first-class feedback, not just inline threads.** Triage the "Review-level Summary Comments" section too. If a review body contains multiple items (a "non-blocking items remain:" list, numbered points, multiple bullets), split it into ONE triage row PER item — never collapse a multi-item review body into a single entry. A reviewer can `APPROVE` and still leave items in the body; those still need fix/reply/defer triage.

For each thread (and each review-body item) in threads.md, classify into ONE category:

| Category | Meaning | Action |
|----------|---------|--------|
| fix | Thread is valid and requires a code change | Apply the change |
| reply-only | Thread is a question or observation that needs a written response, not a code change | Post a reply only |
| already-fixed | HEAD already addresses the comment (line changed, code removed, different code present) | Reply "Fixed in <sha>" and resolve |
| disagree | Thread's suggestion is wrong or out of scope | Reply with a push-back, do not change code |
| question | Clarification needed before acting — block the command, ask the user | Surface at approval gate |
| defer | Valid but out of scope for this PR (spin-off ticket) | Reply with rationale, do not change code |
| slop | The comment itself is low-value, not a real actionable finding (see Slop Check below) | Skip — do not fix or reply, surface at approval gate for visibility |

### Slop check (apply BEFORE the category table above, to every thread — this is not clear-bots' job)

This is distinct from `/jdp:review:clear-bots`, which only touches automated-tool-authored threads (Sonar, Dependabot, CodeRabbit, etc.) before human review even starts. This check applies to threads from **human accounts** (or ambiguous/unknown authorship) that have already reached `CHANGES_REQUESTED` — the content can still be low-value even when the author is a real person, e.g. AI-assisted drive-by comments, copy-pasted boilerplate nits, or a reviewer restating what the diff already shows.

Before assigning `fix`, `reply-only`, `disagree`, `question`, or `defer`, check whether the thread body is slop. Mark it `slop` instead if it is:

- **A restated fact, not a suggestion** — describes what the code does without proposing anything different ("This function fetches the user." "This adds a null check.")
- **Formatting/style a linter already owns** — whitespace, import order, trailing commas, quote style, line length. If biome/eslint would catch it, it isn't actionable review feedback.
- **A premature-abstraction nit** — flagging 2 similar blocks as duplication (WET > DRY; only 3+ occurrences count).
- **Preference dressed as a finding, with no functional difference** — "I would have named this differently" with no readability regression and no proposed alternative.
- **Already true of the codebase at large** — flags an existing, pervasive pattern the PR merely continues, singling out this author for something that isn't this PR's problem.
- **Hedged into meaninglessness** — "you might want to consider maybe possibly..." with no concrete ask. If the reviewer isn't confident enough to state it plainly, it isn't actionable.
- **Generic boilerplate with no PR-specific content** — a comment that reads as templated/copy-pasted and doesn't reference anything specific to this diff (common signature of low-effort AI-assisted review comments).

**When in doubt, do NOT mark it slop.** This check exists to avoid wasting a fix cycle on noise, not to dismiss real feedback — false-negative (treating slop as real) costs a wasted edit; false-positive (dismissing real feedback as slop) costs trust with the reviewer and is far worse. Bias toward `question` or `reply-only` over `slop` when genuinely ambiguous.

**Never mark `disagree`-worthy substantive pushback as slop** — a comment that makes a real technical claim you happen to disagree with is `disagree`, not `slop`. Slop is about comments with no actionable content at all, not comments you disagree with.

Slop threads still need a rationale in `triage.md` citing which slop criterion applied, and are NOT auto-resolved — they're surfaced at the approval gate so the user decides (a human reviewer requested changes; silently ignoring their thread without visibility would be worse than the noise itself).

Assign an **owner agent** for each `fix` thread based on the file path and nature:
- `general-purpose` — default owner for application code, workflows, scripts, docs, config
- `ai-engineer` — optional, for AI/ML code



Produce TWO markdown artifacts:

## triage.md

| thread_id | category | owner_agent | rationale |
|-----------|----------|-------------|-----------|

Rationale: 1 sentence explaining the category choice. For `already-fixed`, cite the HEAD line or code snippet. For `disagree`, state the technical reason.

## plan.md

### Fixes (grouped by owner_agent)

#### {owner_agent}
- **{thread_id}** — {file}:{line} — {one-line change description}
  - Reviewer said: "{body excerpt}"
  - Change: {what will be edited — describe the problem and direction, not the specific value. For version pins, dependency bumps, or SHA references, write the problem (e.g. "mismatched major versions between upload-artifact and download-artifact") rather than a target value. The owning agent will determine the correct version from authoritative sources.}

### Replies
| thread_id | reply_draft |
|-----------|-------------|
| PRRT_...  | "Fixed in {commit_sha placeholder}. {brief note}" |
| PRRT_...  | "Considered this — keeping as-is because {reason}." |

### Skip
| thread_id | reason |
|-----------|--------|
| PRRT_...  | "Deferred to a follow-up — out of scope for this PR" |

### Slop (no fix, no reply — surfaced for visibility only)
| thread_id | author | file:line | slop_criterion |
|-----------|--------|-----------|-----------------|
| PRRT_...  | dave   | src/x.ts:12 | restated-fact |

### Open Questions (block execution if non-empty)
- {thread_id}: {what the user needs to decide}

Tone rules for reply drafts:
- Collaborative, not defensive
- Match the user's voice (terse, direct, first-person)
- For `already-fixed`, include the SHA placeholder `{HEAD_SHA}` — the command will substitute the real SHA before posting
- For `disagree`, lead with the technical reason, not the disagreement itself
```

Write `triage.md` and `plan.md` to the artifact dir.

## Step 5: Approval Gate (single prompt)

Read `plan.md` and present it via `AskUserQuestion`. The user has four options:

1. **Proceed as-is** — execute the plan
2. **Edit** — user provides changes (e.g., "change T-3 to defer", "skip T-7", "change owner of T-5 to ai-engineer"), re-render `plan.md`, re-present
3. **Resolve open questions first** — if the Open Questions section is non-empty, the user must answer before proceed is offered
4. **Cancel** — exit without changes

If the user proceeds, do not prompt again until the flow completes. All subsequent work runs under this approval.

**Present format:**

```markdown
## Triage Summary
- {N} threads total: {X} fix, {Y} reply-only, {Z} already-fixed, {W} disagree, {V} defer, {U} slop
- Fixes grouped by: general-purpose ({n}), ai-engineer ({n})
- Slop (surfaced, no action): {U} — {list slop_criterion per thread}
- Open questions: {N}

## Plan
{contents of plan.md}

**Action: Proceed / Edit / Cancel**
```

## Step 6: Execute

### 6a. Apply fixes (parallel dispatch per owner agent)

For each owner agent group in `plan.md`, dispatch that agent in parallel. Each agent receives:
- The subset of threads assigned to it (thread_id, file:line, body, planned change)
- A standing instruction: **read the current file before editing**, respect existing style, do not refactor beyond the change
- An instruction to return a **patch summary** (file:line, what changed, one-sentence rationale)

Collect all patch summaries into `/tmp/review-feedback/$TOPIC/patches.md`.

### 6b. Pre-push quality gate

Run the repo's own pre-push checks (lint, type check, and tests as defined in the repo's scripts, plus any pre-push hook). All checks must **complete and return results** before proceeding — do not run any check as a background job (`run_in_background: true`).

If it reports failures:
- STOP
- Print the failure and artifact path
- Do not push

### 6c. Commit

Default: **one themed commit per owner agent** (aligns with the user's "smaller themed commits" preference).
- Commit message format: `fix(<scope>): address <author> review feedback`
- `<scope>` derived from the primary file path of that agent's changes
- `<author>` = the review thread author(s) addressed

If fewer than 3 total changes across all agents, collapse into a single commit.

**Never** add a `Co-Authored-By: Claude` footer. Respect `~/.claude/CLAUDE.md` and `~/.config/git/hooks/prepare-commit-msg` guardrails.

### 6d. Push

```bash
git push
```

If push fails (rejected, hooks, etc.), STOP and surface the error. Do not retry.

### 6e. Post replies

After push succeeds, substitute `{HEAD_SHA}` in reply drafts with the actual new HEAD:

```bash
HEAD_SHA=$(git rev-parse HEAD)
```

For each thread in `plan.md` (categories: `fix`, `reply-only`, `already-fixed`, `disagree`, `defer`), use the GraphQL `addPullRequestReviewThreadReply` mutation. This accepts the `PRRT_...` thread node IDs directly. Do NOT use `POST /pulls/{n}/comments/{id}/replies` — that endpoint takes a numeric comment ID, not a GraphQL thread ID, and silently 404s when given a `PRRT_...` value.

**Skip `slop` threads entirely in this step** — no reply, no resolve. They were surfaced at the approval gate; the user may act on them manually, but the command does not.

Post each reply with:

```bash
gh api graphql -f query='mutation($threadId: ID!, $body: String!) { addPullRequestReviewThreadReply(input: {pullRequestReviewThreadId: $threadId, body: $body}) { comment { id url } } }' -F threadId="<thread_id>" -F body="<reply_draft>"
```

For `already-fixed` and `fix` threads, also resolve the thread:

```bash
gh api graphql -f query='mutation { resolveReviewThread(input: {threadId: "<thread_id>"}) { thread { isResolved } } }'
```

Do not resolve `disagree` or `defer` threads — those stay open for the reviewer to decide.

### 6f. Re-request review

Fetch the current reviewers and latest reviews with `gh pr view <pr> --repo <owner>/<repo> --json reviewRequests,latestReviews`. Then for each reviewer whose latest review was `CHANGES_REQUESTED` and whose concerns were addressed (category `fix` or `already-fixed`), re-request with `gh api repos/<owner>/<repo>/pulls/<pr>/requested_reviewers --method POST -f "reviewers[]=<login>"`.

**Do not parse the POST response to confirm success** — its shape is the full PR object, not the reviewer list, and extracting reviewers from it will return empty. After posting, fetch the current reviewRequests with `gh pr view <pr> --repo <owner>/<repo> --json reviewRequests --jq '[.reviewRequests[].login]'` and check the list of logins.

Confirm each re-requested login appears in the result. If it doesn't, surface the failure in the Step 7 summary — do not retry silently.

Consult `defaultReviewers` in `~/.claude/config/github-project-config.json` for reviewer conventions if the existing reviewer list looks incomplete.

## Step 7: Summary

Print:
- Commit SHA(s) pushed
- Count of replies posted / threads resolved
- Reviewers re-requested
- Any skipped threads (with reason)
- Path to artifact dir for audit: `/tmp/review-feedback/$TOPIC/`

## Anti-patterns (do not do these)

| Anti-pattern | Correct pattern |
|--------------|-----------------|
| Parse the POST /requested_reviewers response to confirm re-request success | The response is the full PR object — verify via a separate `gh pr view --json reviewRequests` fetch |
| Prescribe a specific version/SHA target in the triage plan | The ai-engineer describes the problem and direction; the owning agent resolves the correct target value from authoritative sources |
| Run lint or typecheck as background jobs in Step 6b | All quality gate checks must complete synchronously — sentinel write and push depend on their results |
| Post replies before push succeeds | Push first, then substitute real SHA into replies |
| Prompt the user between approval and completion | One approval gate. If you need another decision, it's a bug in triage. |
| Retry a failed push automatically | Stop, surface the error, let the user decide |
| Combine all fixes into one commit regardless of count | Theme commits per owner agent when ≥3 changes |
| Resolve `disagree` threads | Leave open — reviewer decides |
| Add `Co-Authored-By: Claude` footer | Forbidden by user instructions |
| Skip the worktree check | Hard precondition — fail fast |
| Triage off a truncated review/thread body | Fetch full bodies (no `[0:N]` slicing). Substantive feedback often lives in the review *summary* body, not inline threads — read the whole thing |
| Collapse a multi-item review body into one triage entry | One triage row per item — a "non-blocking items remain:" list is N items, not 1 |
| Mark ambiguous feedback as `slop` to avoid the fix cycle | When in doubt, use `question` or `reply-only`. Slop is for content with zero actionable substance, not a shortcut to skip real (if debatable) feedback |
| Reply to or resolve a `slop` thread | Slop threads get zero reply/resolve — they're display-only at the approval gate; the reviewer's thread stays open and untouched |
| Route bot-authored (Sonar/CodeRabbit/etc.) threads through the slop check | That's `/jdp:review:clear-bots`'s job — this command's slop check is scoped to human `CHANGES_REQUESTED` threads whose *content* is low-value, not automated-tool findings |

## Tone Guidelines (for reply drafts)

- Terse, first-person, direct — match the user's voice
- Lead with the technical point, not the social framing
- `already-fixed`: "Fixed in {sha}." (one sentence is enough; add context only if the fix is non-obvious)
- `disagree`: lead with the reason — "Keeping this because X. Y would break Z."
- `defer`: name the follow-up — "Valid point, but out of scope here. Tracking in a follow-up issue or will file."
- Questions to reviewer: "Could you clarify X? If it's Y I'd do Z, if it's W I'd do V."

## Troubleshooting

**Worktree check fails** — You're in the main checkout or wrong branch. Use `worktree-workflow` skill to create a worktree at the PR branch, cd into it, re-run.

**The `reviewThreads` query returns empty** — PR has no review threads (only issue comments). The command still runs but `threads.md` will be empty; the triage will have nothing to do and will exit early at Step 4.

**Explore returns stale files** — HEAD moved between Step 3 dispatch and execution. Re-run Step 3c or do a `git pull` and re-run the command.

**Pre-push hooks fail** — Fix the underlying issue. Never bypass with `--no-verify`.

**Reply posting fails for a thread** — Likely the thread was resolved/deleted by the reviewer mid-flow. Log the failure, continue with remaining replies, surface in Step 7 summary.

**Everything got marked `slop`** — Likely triage was too aggressive, or the PR genuinely only received low-effort comments. Re-check `triage.md` rationale per thread against the "when in doubt, do NOT mark it slop" rule before trusting the run; if it looks wrong, re-triage with the `Edit` option at the approval gate.
