---
description: Advisory, view-only architectural review of a PR diff OR local code (uncommitted changes or branch-vs-base) — boundaries, coupling, versioning/reversibility, pattern-fit, alternatives. Non-blocking; never posts to GitHub. Grounds architects in surrounding code, not just the diff. Optional interactive follow-up.
argument-hint: "[target]"
allowed-tools: AskUserQuestion, Read, Write, Edit, Bash(mkdir:*), Bash(gh:*), Bash(git:*), Agent(Explore), Agent(general-purpose), Agent(cloud-architect), Agent(database-administrator), Agent(ai-engineer)
---

# PR Architecture Review

Answer one question: **is this the right shape?** Boundaries, coupling/cohesion, versioning/reversibility, pattern-fit, and alternatives not taken. This command deliberately does NOT do line-level correctness, style, or bug-hunting — that's `/jdp:review:pr`. It never posts to GitHub. Report-first; a discussion follow-on is offered at the gate, after the report exists.

Used when:
- You want a structural second opinion before or alongside a correctness-focused review
- A PR introduces a new boundary, service, workflow, or pattern and you want it pressure-tested against the surrounding codebase, not judged in isolation
- The author (or you, self-reviewing) wants to know if this locks the team into a hard-to-reverse path before merge

## Inputs

- **target**: $ARGUMENTS.target — a GitHub PR URL (PR mode), OR omitted / a git ref / a free-text focus description (local mode)

## Mode dispatch (argument shape)

The single `target` argument is polymorphic. Dispatch by shape:

- Matches `github.com/{owner}/{repo}/pull/{number}` → **PR MODE** (the original flow, unchanged).
- Omitted, OR a resolvable git ref/branch name, OR free-text → **LOCAL MODE** (reviews the local git repo the command is run from).
- Looks like a GitHub URL but is malformed (has `github.com` + `pull` but the wrong shape) → STOP with the malformed-URL message (Step 1) rather than silently falling into local mode.

## Artifacts

- PR mode: `/tmp/review-arch/{repo}-{pr_number}/`
- Local mode: `/tmp/review-arch/{repo}-{branch-slug}/` (branch-slug = current branch name with `/` replaced by `-`)

| File | Contents |
|------|----------|
| `diff.md` | PR/local metadata + diff summary + changed-file list |
| `context.md` | Surrounding/neighboring code the diff sits in — the anti-keyhole grounding |
| `arch-{lens}.md` | One file per dispatched architect agent (e.g. `arch-cloud.md`, `arch-database.md`) |
| `report.md` | The synthesized architectural report |

## Step 1: Parse & Prepare

**PR mode:** Parse `target` into `{owner}/{repo}/{number}`. Reject anything that isn't a valid `github.com/{owner}/{repo}/pull/{number}` shape — STOP with the malformed URL called out:

```
Malformed PR URL: "{target}"
Expected shape: https://github.com/{owner}/{repo}/pull/{number}
```

Create the artifact dir:

```bash
mkdir -p /tmp/review-arch/{repo}-{pr_number}
```

**Local mode:** Resolve the repo name via `basename $(git rev-parse --show-toplevel)` and the current branch via `git rev-parse --abbrev-ref HEAD`. Compute `branch-slug` (branch name with `/` → `-`). Create the artifact dir:

```bash
mkdir -p /tmp/review-arch/{repo}-{branch-slug}
```

Auto-detect the change set to review, in this order:

1. **Dirty working tree** (`git status --porcelain` is non-empty) → review uncommitted changes: `git diff HEAD` (staged + unstaged). This takes precedence over everything else, including an explicit ref argument — an explicit ref means "branch-vs-base," but a dirty tree means there's uncommitted work the user almost certainly wants reviewed instead.
2. **Clean working tree** → BRANCH-VS-BASE. If `target` is a resolvable git ref, use it as the base directly. Otherwise auto-detect the base: try `main`, then `master`, then `release`, whichever exists as a ref. Compute `git merge-base HEAD <base>` and review `git diff <merge-base>...HEAD`.
3. If `target` is free-text (not a URL, not a resolvable git ref) → treat it as a **review focus/intent** string, not a base ref. The change set is still auto-detected per steps 1-2; the focus text is passed as a hint to Step 3b (Explore) and Step 5a (each architect), and recorded in `diff.md` under a `## Review focus` section.
4. If NO reviewable change set exists (clean tree AND no diff vs base) → STOP:

```
No local changes to review. Working tree is clean and HEAD matches {base}.
Pass a PR URL, or make/commit changes first.
```

ALWAYS announce which target was picked and why before proceeding, e.g.:
- "Local mode: reviewing 7 uncommitted files (working tree dirty)."
- "Local mode: working tree clean — reviewing branch feat/x vs main (12 files)."

The user must never be left guessing what got reviewed.

## Step 2: Prerequisite Check (silent, fail-fast)

Verify silently. If any fails, STOP with remediation — do not prompt.

1. **`Explore` agent available** — required in both modes, for surrounding-context collection.
2. **PR mode:**
   - **PR exists and is readable** — run `gh pr view {number} --repo {owner}/{repo}`. If it fails, STOP: "PR {owner}/{repo}#{number} not found or not accessible."
3. **Local mode:**
   - **Inside a git repo** — verify with `git rev-parse --is-inside-work-tree`. If it fails, STOP: "Not inside a git repository. Run from within the repo you want to review, or pass a PR URL."
   - **A reviewable change set exists** — per the Step 1 auto-detection. If not, STOP with the "No local changes to review" message from Step 1.

No worktree needed — this command is view-only and never mutates code.

## Step 3: Parallel Collection (view-only, no shared state)

Dispatch these SIMULTANEOUSLY. They share no state with each other.

### 3a. Diff collection — PR mode via gh, local mode via direct git

**PR mode — run the two `gh` commands below once for the whole PR** (never per file), then write `diff.md`.

```
Commands for PR {owner}/{repo}#{number}:
- `gh pr view {number} --repo {owner}/{repo} --json title,body,author,state,labels,additions,deletions,files,commits`
- `gh pr diff {number} --repo {owner}/{repo}`

Write diff.md with this structure:

# {owner}/{repo}#{number} — {title}
- Author: {login}
- State: {OPEN | MERGED | CLOSED}
- Labels: {list}
- Additions / Deletions: {+N / -M}

## PR Description
{body, trimmed to ~1500 chars — preserve bullet points and checkboxes}

## Files Changed
Group by area:

### {area or top-level dir}
- `{path}` ({additions}/{deletions}) — {inferred purpose}

## Notable Code Touches
- `{file}:{line_range}` — {what it does}
{max 5 lines quoted per touch — NO full diff dumps}

Rules:
- Do NOT include full diff dumps.
- If the PR is draft or closed, include it anyway and flag the state clearly.
```

**Local mode — direct Bash git commands** (no `gh` needed). Populate `diff.md` with the SAME structure and rules (group by area, max 5 lines quoted per touch, no full diff dumps), sourced from git instead of `gh`:

```
# {repo} — Local — {"Uncommitted (working tree)" | "{branch} vs {base}"}
- Branch: {current branch}
- Author of HEAD: {`git log -1 --format='%an'`}
{omit PR-only fields (author/state/labels) that don't apply — do not fabricate them}

## Review focus
{only present if a free-text focus description was passed in Step 1 — the raw description text}

## Files Changed
`git diff --stat <range>` (where <range> is `HEAD` for uncommitted, or `<merge-base>...HEAD` for branch-vs-base) — group by area:

### {area or top-level dir}
- `{path}` ({additions}/{deletions}) — {inferred purpose}

## Notable Code Touches
- `{file}:{line_range}` — {what it does}
{from `git diff <range>` — max 5 lines quoted per touch, NO full diff dumps}

Rules:
- Do NOT include full diff dumps.
- There is no PR state/author/labels in local mode — omit those fields rather than filling them with placeholders.
```

### 3b. Explore — surrounding context (THE ANTI-KEYHOLE STEP)

This is the make-or-break step of the command. Its job is NOT to describe the diff — `diff.md` already does that. Its job is to describe the **existing architecture the change sits inside**, so the architect agents in Step 5 judge shape against real neighbors instead of the diff in isolation.

Dispatch with `model: sonnet`, search breadth **"medium"**, and this exact bound stated in the prompt:

```
For the files and directories touched by {owner}/{repo}#{number} (file list: {files from diff.md}), read the NEIGHBORS:
- Sibling modules/files in the same directories as the touched files
- Base classes, interfaces, or shared patterns the touched files extend, implement, or import
- How similar problems are solved elsewhere in this same area of the codebase

BOUND: neighbors and base patterns of the touched files ONLY. Do NOT explore the whole subsystem. Do NOT explore the whole repo. Over-scoping is slow and expensive; under-scoping produces keyhole advice that judges the diff in isolation — both are failures here. Stay bounded to what a reviewer would need to open in an IDE to understand "does this fit."

{If a focus description was passed in local mode, append: "The reviewer flagged this focus — prioritize context relevant to: {description}."}

Return context.md with this structure:

# Surrounding Architecture — {owner}/{repo}#{number}

## Established patterns in this area
{what conventions/patterns govern this directory/module today}

## Boundaries already in place
{what layer/module boundaries exist — service vs controller vs repository, workflow vs activity, component vs hook, etc.}

## Relevant neighbors
- `{file}` — {what it does, why it's a relevant comparison point}

## Base classes / shared abstractions touched files build on
- `{file}` — {what it provides, what extending/implementing it commits you to}

## Anything notably ABSENT
{a pattern you'd expect in this area that isn't there — e.g. no versioning strategy, no shared base for this kind of resource — only if genuinely notable}

Rules:
- If the touched files are new (no existing neighbors), say so explicitly and describe the closest analogous area instead.
- If context comes up thin (small area, no clear precedent), say that plainly in context.md rather than padding with distant/unrelated code — synthesis will note the degraded grounding.
```

## Step 4: Roster Selection (auto-detect + CONFIRM gate)

Agents are user-selected. Auto-detect a proposed architect roster from the changed-file paths in `diff.md`, using this mapping:

| Changed-file pattern | Architect |
|-----------------------|-----------|
| `*.tf`, `*.tfvars`, terraform/terragrunt directories | `cloud-architect` |
| Migrations, entities, repositories, `*.sql`, schema files | `database-administrator` |
| API controllers, DTOs, route/resource files, `web/**`, `*.tsx`, anything else | `general-purpose` |

`ai-engineer` is always the Step 5 synthesizer, never listed as a roster member here.

If NOTHING matches, propose `general-purpose` as a generic default and say explicitly that nothing matched and this is a fallback.

**This gate is required — never skip it.** Show the proposed roster via `AskUserQuestion`:

```
Proposed architect roster for {owner}/{repo}#{number}, based on changed files:
- {architect} — matched on {pattern/files}
- ...

Proceed with this roster? [Accept / Edit (add or remove agents) / Cancel]
```

If the user edits, apply their additions/removals before dispatching Step 5. Do not re-prompt after this — one confirm.

## Step 5: Architectural Review (parallel) → Synthesis

Throughout this step, `{owner}/{repo}#{number}` in prompts/titles refers to the PR mode label; in local mode substitute the self-describing label `{repo} — Local — {target}` (e.g. `my-app — Local — feat/x vs main`) everywhere the PR label would otherwise appear. The lens structure and finding format below are unchanged in both modes.

### 5a. Dispatch each selected architect, in parallel

Each architect gets `diff.md` + `context.md`. Every prompt states the scope boundary explicitly:

```
You are reviewing {owner}/{repo}#{number} for ARCHITECTURE ONLY. Do NOT report line-level bugs. Do NOT report style or naming nits. Do NOT do correctness review. Those are covered by other commands (/jdp:review:pr) — reporting them here is out of scope and will be discarded downstream.

Ground every finding in context.md (the surrounding codebase), not just diff.md in isolation. A finding that only cites the diff without relating it to an established pattern or neighbor is a keyhole finding — avoid it.

{If a focus description was passed in local mode, append: "Reviewer's stated focus: {description} — weight findings accordingly (do not ignore other lenses)."}

Inputs:
- diff.md: {contents}
- context.md: {contents}

Evaluate strictly along these five lenses (skip a lens only if genuinely not applicable, and say so):

## Boundaries
Is logic in the right layer/module/service? Are new boundaries drawn well relative to context.md's "Boundaries already in place"?

## Coupling & Cohesion
Does this increase coupling? Does it duplicate an existing abstraction noted in context.md?

## Versioning & Reversibility
Does this lock the team into a hard-to-reverse path?

## Pattern-fit
Does it follow or fight the established patterns from context.md?

## Alternatives not taken
A better-shaped approach the author might not have considered, and why.

Return arch-{lens}.md with this structure:

# Architecture Review: {your lens} — {owner}/{repo}#{number}

## Boundaries
- **{advisory | worth-considering | would-block-if-this-were-blocking}** — {finding}. Cite: `{file}:{line}` or context.md ("{quoted established pattern}").

## Coupling & Cohesion
{same finding format, or "No concerns."}

## Versioning & Reversibility
{same finding format, or "No concerns."}

## Pattern-fit
{same finding format, or "Follows established patterns; no concerns."}

## Alternatives not taken
{same finding format, or "None worth surfacing."}

Tone: terse, neutral. Every finding cites file:line or a quoted line from context.md. No praise-padding.
```

### 5b. Synthesis

Dispatch **one** `ai-engineer` call (main/Opus model — do not force sonnet) with all `arch-*.md` files + `context.md`.

```
Synthesize the following architect reviews of {owner}/{repo}#{number} into a single architectural report. This report is ADVISORY and VIEW-ONLY — it will never be posted to GitHub. Cite every finding's source artifact.

Inputs:
- context.md: {contents}
- arch-*.md: {contents of each, labeled by lens}

Produce report.md with this structure. The header must be self-describing so an exported report stands alone — use the PR link in PR mode, or "Local — {target}" in local mode:

# Architecture Review: {owner}/{repo}#{number} | {repo} — Local — {target}

## Summary
{2-3 sentence overall architectural read} — **Shape verdict: SOUND | MINOR-CONCERNS | RESHAPE-RECOMMENDED**

{If context.md flagged thin/degraded grounding, note it here explicitly: "Review ran with degraded context: {reason}."}

## Boundaries
{synthesized findings across all architects who spoke to this lens, each citing its source architect file}

## Coupling & Cohesion
{same}

## Versioning & Reversibility
{same}

## Pattern-fit
{same}

## Alternatives not taken
{same}

Rules:
- Every finding cites which architect file (and file:line or context.md quote) it came from.
- If two architects disagree on the same point, surface the disagreement explicitly — do not silently pick one side or average them away.
- Terse, neutral, no praise-padding. This is advisory, not a gate — do not use blocking language ("must fix"); use "worth reconsidering", "would block if this were a correctness review", etc.
```

## Step 6: Gate (view-only default) + Optional Interactive

Read `report.md` and present via `AskUserQuestion`. This command is advisory and never mutates the PR (or local code) — state that plainly before the options.

```
Architecture review complete for {owner}/{repo}#{number} | {repo} — Local — {target}.
Shape verdict: {SOUND | MINOR-CONCERNS | RESHAPE-RECOMMENDED}

This review is advisory and view-only — it will never post to GitHub.

[View only (default) / Export to _reports/ / Discuss these findings / Cancel]
```

1. **View only** (default) — exit, artifacts remain at `/tmp/review-arch/{repo}-{pr_number}/` (PR mode) or `/tmp/review-arch/{repo}-{branch-slug}/` (local mode)
2. **Export** — copy `report.md` to `_reports/review-arch/{repo}-{pr_number}-{YYYY-MM-DD}.md` (PR mode) or `_reports/review-arch/{repo}-{branch-slug}-{YYYY-MM-DD}.md` (local mode) in the current repo. On collision (same repo/PR-or-branch/date), append `-2`, `-3`, etc.
3. **Discuss these findings** — enter an interactive pressure-test in the main thread, using `diff.md` + `context.md` + all `arch-*.md` as evidence. The user drives; you defend or challenge findings using the collected evidence, not fresh speculation. This is a conversation, not a new artifact — it only starts AFTER the report exists (report-first is preserved).
4. **Cancel** — exit

There is never a "post to GitHub" option here — that's out of scope by design.

## Step 7: Summary

Print:
- **PR mode**: `[{repo}#{number}]({pr_url})`
- **Local mode**: `Target: Local — {uncommitted | branch vs base} ({N} files)`
- Shape verdict: `SOUND | MINOR-CONCERNS | RESHAPE-RECOMMENDED`
- Roster used: `{architect list, as confirmed/edited in Step 4}`
- Report path: `/tmp/review-arch/{repo}-{pr_number}/report.md` (PR mode) or `/tmp/review-arch/{repo}-{branch-slug}/report.md` (local mode)
- Exported: `_reports/review-arch/...` or `not exported`
- Discussion: `followed` or `not requested`

## Anti-patterns

| Anti-pattern | Correct pattern |
|--------------|-----------------|
| Review from the diff alone (keyhole) | Ground every architect in `context.md` (surrounding code, neighbors, base patterns) |
| Report line-level bugs / style nits | That's `/jdp:review:pr`'s job; this command is shape-only |
| Post findings to the PR | This command is advisory/view-only; never mutates GitHub — no such option exists at the gate |
| Skip the roster confirm | Always confirm agent selection via `AskUserQuestion` — never auto-dispatch silently |
| Over-scope the Explore step to the whole repo | Bound strictly to neighbors + base patterns of touched files; state the bound in the prompt |
| Enter interactive discussion before the report exists | Report-first always — discussion is offered only at the Step 6 gate |
| Fetch the diff once per file | One `gh pr diff` call for the whole PR |
| Use blocking language in advisory findings | "Worth reconsidering" / "would block if this were a correctness review" — never "must fix" |
| Silently average away disagreement between architects | Surface disagreement explicitly in synthesis |
| Silently guess the local review target | Always announce which change set was picked (dirty working tree vs branch-vs-base) so the reviewer knows what was judged |

## Troubleshooting

**Malformed PR URL** — STOP immediately in Step 1 with the exact malformed string and the expected shape. Do not attempt to guess intent.

**PR not found / no access** — STOP in Step 2 with the `gh pr view` error. Suggest checking repo access or the PR number.

**Explore returns thin `context.md`** (small/new area, no clear precedent) — proceed, but the Explore prompt requires it say so explicitly, and synthesis must note degraded context in the report summary. Do not pad with unrelated code to look thorough.

**No architect matches the diff** — fall back to `general-purpose` as a generic default, and say plainly in the Step 4 confirm that nothing matched and this is a fallback choice the user can override.

**ai-engineer synthesis disagrees across architects** — surface the disagreement directly in `report.md` under the relevant lens rather than picking a side or averaging it away. This is a genuine finding, not a synthesis error.

**Argument is ambiguous (looks like neither a URL nor a resolvable git ref)** — treat it as a local-mode focus/intent description, auto-detect the change set per Step 1, and announce both the mode and the interpretation ("treating '{target}' as a review focus, not a base ref").

**Local mode, but not run inside a git repo** — STOP in Step 2 with: "Not inside a git repository. Run from within the repo you want to review, or pass a PR URL."

**Local mode, clean working tree, and no diff vs base** — STOP in Step 1 with: "No local changes to review. Working tree is clean and HEAD matches {base}. Pass a PR URL, or make/commit changes first."

**Base branch not detectable** (none of `main`, `master`, `release` exist as refs) — STOP and ask the user to pass a base ref explicitly as `target`, rather than guessing.

## Example usages

```
# PR mode
/jdp:review:architecture https://github.com/owner/repo/pull/123

# Local mode — bare, auto-detects dirty working tree or branch-vs-base
/jdp:review:architecture

# Local mode — explicit base ref, branch vs main
/jdp:review:architecture main

# Local mode — free-text focus, change set still auto-detected
/jdp:review:architecture "the new caching layer"
```
