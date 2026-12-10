---
name: review-prs
description: Batch review open PRs requesting your review. Fetches, displays, and dispatches parallel reviews with optional inline comment posting.
user-invocable: false
---

# review-prs Skill

Orchestrates fetching, selecting, and reviewing PRs where the user is a requested reviewer.

---

## Phase 0: Sandbox Detection

Before fetching PRs, determine whether the sandbox is active by running **without** `dangerouslyDisableSandbox`:

```bash
gh auth status 2>&1
```

- If the command **succeeds** (exit 0): set `sandbox_active = false`. All subsequent `gh` commands run normally.
- If the command **fails with a TLS/certificate/sandbox error** (e.g. `x509`, `OSStatus`, `Operation not permitted`, `token in keyring is invalid`): set `sandbox_active = true`. All subsequent `gh` commands must run with `dangerouslyDisableSandbox: true`. The sandbox blocks keychain access, causing `gh` to report an invalid keyring token — this is a sandbox signal, not a real auth failure.
- If it fails for any **other reason** (network timeout, explicit login prompt): report the error and stop.

Hold `sandbox_active` in context for all subsequent Bash calls.

---

## Phase 1: Fetch & Enrich

**Mode split.** The caller passes `explicit_mode` and `explicit_prs` (a list of `{owner, repo, number}`). If `explicit_mode = true`, run **Phase 1.0** and skip Phase 1.1 entirely. Otherwise run Phase 1.1 (the review-requested scan). Both paths converge on the same enriched JSON shape `{ review_requested: [...], watched_authors: [...], meta: {...} }`, so everything from Phase 2.1 onward is identical.

### 1.0 Explicit-PR mode (bypass the scan)

When `explicit_mode = true`, do NOT call `review-prs-fetch.sh`. Instead build the `review_requested` array yourself from the supplied refs, then reuse the SAME enrichment script the scan path uses.

1. For each `{owner, repo, number}` in `explicit_prs`, fetch the display fields with a single `gh pr view` (parallelize across refs; pass `dangerouslyDisableSandbox: true` only if `sandbox_active = true`):

   ```bash
   gh pr view <number> --repo <owner>/<repo> \
     --json number,title,author,url,createdAt,isDraft
   ```

   Wrap each result to match the fetch-script per-PR shape, injecting `repository` (which `gh pr view` does not return in this field set):

   ```bash
   # given RAW = the gh pr view JSON above, for owner=<owner>, repo=<repo>:
   echo "$RAW" | jq --arg owner "<owner>" --arg repo "<repo>" \
     '{number, title, author, url, createdAt, isDraft,
       repository: {name: $repo, nameWithOwner: ($owner + "/" + $repo)}}'
   ```

   - If a ref fails to resolve (wrong repo, closed/deleted PR, `gh` error), DROP it and record it for the checkpoint (`<repo>#<number>: <reason>`). Do not abort the whole run for one bad ref.

2. Assemble the fetch-shaped blob and pipe it through the enrich script (NOT the fetch script):

   ```bash
   echo "$ASSEMBLED_JSON" | ${CLAUDE_PLUGIN_ROOT}/scripts/review-prs-enrich.sh
   ```

   where `$ASSEMBLED_JSON` is:

   ```json
   {
     "review_requested": [ /* the wrapped PRs from step 1 */ ],
     "watched_authors": [],
     "meta": {
       "mode": "explicit",
       "generated_at": "<ISO timestamp>",
       "review_requested_count": <n>,
       "watched_authors_status": "not-requested",
       "sources_run": ["explicit"],
       "dropped_refs": [ /* {ref, reason} for any that failed step 1 */ ]
     }
   }
   ```

   The enrich script adds `state`, `approvals`, `status`, `action`, and `headRefOid` per PR exactly as it does for the scan path. Capture the full enriched blob as `$CLI_JSON` — the same variable, same shape, and same `review_requested` array that the scan path produces, so Phase 2.1 formats it identically. (`format-pr-table.sh --enriched` consumes the PR array; feed it `$CLI_JSON | jq '.review_requested'` if your `$CLI_JSON` holds the wrapper object — this is the same array extraction the scan path relies on.)

3. Proceed to Phase 1.2a with `explicit_mode = true`.

### 1.1 Fetch and enrich PRs (single CLI call)

> Skip this entire section when `explicit_mode = true` (Phase 1.0 already produced `$CLI_JSON`).

**Watched authors (Source 3) is opt-in and defaults OFF.** Review-requested (Sources 1 + 2) always runs. Source 3 runs only when the caller sets `watched_flag = true` (i.e. the user passed `--watched` to `/jdp:review:prs`).

Run the fetch and enrich scripts ONCE (pass `dangerouslyDisableSandbox: true` only if `sandbox_active = true`). Add `--watched` to the fetch script only when `watched_flag = true`:

```bash
# default — review-requested only:
${CLAUDE_PLUGIN_ROOT}/scripts/review-prs-fetch.sh | ${CLAUDE_PLUGIN_ROOT}/scripts/review-prs-enrich.sh

# with watched authors:
${CLAUDE_PLUGIN_ROOT}/scripts/review-prs-fetch.sh --watched | ${CLAUDE_PLUGIN_ROOT}/scripts/review-prs-enrich.sh
```

The pipeline emits one enriched JSON blob: `{ review_requested: [...], watched_authors: [...], meta: {...} }`. Each PR includes `state`, `approvals`, `status`, `action`, and `headRefOid`. When `--watched` is omitted, `watched_authors` is `[]` and `meta.watched_authors_status` is `not-requested` — this is the expected default, not an error.

Parse the JSON. Extract:
- `review_requested` — main table (Phase 2.1)
- `watched_authors` — secondary table (Phase 2.1b)
- `meta` — display before any other output (Phase 1.2a)

### 1.2a Checkpoint (MANDATORY — print before any table)

**Every invocation MUST print the meta checkpoint before the PR tables.** This is the observable signal for which sources ran. If the checkpoint is missing from your output, the run is incomplete and you must re-run the fetch.

**Explicit-PR mode checkpoint.** When `explicit_mode = true`, print this shorter form instead of the source-scan checkpoint below — there is NO watched-authors line and NO source-scan line:

```
**Explicit PR review** — <generated_at>
- Reviewing: <review_requested_count> supplied PR(s)
- Dropped: <none, or one line per meta.dropped_refs entry: `<ref> — <reason>`>
- --all/--watched: ignored in explicit-PR mode   ← print this line only if a flag was passed
```

Then skip directly to Phase 2.1 (the enriched table). Do not print the scan-mode checkpoint, and do not evaluate the watched-authors branch table below.

**Scan-mode checkpoint** (when `explicit_mode = false`). This is the observable signal for which sources ran (review-requested always; watched-authors only when `--watched` was passed).

Base format:

```
**PR scan complete** — <generated_at>
- Review-requested: <review_requested_count> PRs
- Watched authors: <see watched-authors line rules below>
- Sources run: <sources_run joined>
```

**Watched-authors line rules** — branch on `meta.watched_authors_status`:

| Status | Line format |
|--------|-------------|
| `not-requested` | `Watched authors: not requested (add --watched to include)` — the default when `/jdp:review:prs` is run without `--watched`; this is expected, not an error |
| `missing-config` | `Watched authors: not configured (create ~/.claude/config/watched-authors.json to enable)` |
| `no-authors` | `Watched authors: config present but author list is empty` |
| `no-results` | `Watched authors: 0 PRs (none open from watched authors)` |
| `filtered-out` | `Watched authors: 0 PRs (all filtered — no PRs from watched authors in the configured org)` |
| `unfiltered` | `Watched authors: <count> PRs` |

Example — default run (no `--watched`):

```
**PR scan complete** — 2026-04-21T19:31:50Z
- Review-requested: 6 PRs
- Watched authors: not requested (add --watched to include)
- Sources run: review-requested, notifications
```

Example — `--watched` passed, user has config and results:

```
**PR scan complete** — 2026-04-21T19:31:50Z
- Review-requested: 6 PRs
- Watched authors: 7 PRs
- Sources run: review-requested, notifications, watched-authors
```

Example — `--watched` passed, user without a config file:

```
**PR scan complete** — 2026-04-21T19:31:50Z
- Review-requested: 6 PRs
- Watched authors: not configured (create ~/.claude/config/watched-authors.json to enable)
- Sources run: review-requested, notifications, watched-authors
```

**Never silently drop the watched-authors line** — the whole point of this checkpoint is to make the watched-authors state observable. Always print the line, matching `meta.watched_authors_status`. When the user didn't pass `--watched`, the honest line is "not requested" — that is a legitimate state, not an error. Do not omit the line just because watched wasn't requested.

If `source_exit_codes` shows any non-zero exit, surface that in the checkpoint before proceeding.

A PR with **2 or more approvals** is **pre-approved** (used by the `"all"` selection filter in Phase 2.2).

---

## Phase 2: Present & Select

### 2.1 Display the list

Sort PRs by `createdAt` ascending (oldest first). **Print the table directly as output text** (NOT inside `AskUserQuestion`).

**CRITICAL — render as its own message.** Emit the review-requested table as a STANDALONE assistant message — no preamble, no checkpoint, no question after it. Combining the table with other prose in a single output collapses the markdown table in the renderer. Run a trivial `Bash` command (e.g. `echo "---"`) right before printing to force a fresh render boundary if needed.

**Formatting:** Use `format-pr-table.sh` to generate the table. Pipe the enriched JSON (captured from Phase 1.1) through the script with `--enriched`:

```bash
echo "$CLI_JSON" | ${CLAUDE_PLUGIN_ROOT}/scripts/format-pr-table.sh --enriched
```

If building the table manually (e.g. for quick cron passes with no changes), PR links MUST use the format `[repo#number](https://github.com/<owner>/repo/pull/number)` — never bare `repo#number`.

Example output:

```
| # | PR | Author | Title | State | Approvals | Status | Action |
|---|-----|--------|-------|-------|-----------|--------|--------|
| 1 | [api#31497](https://github.com/owner/api/pull/31497) | alice | fix(cli): require -r flag | Ready | 1 | New | **Review** |
| 2 | [api#30934](https://github.com/owner/api/pull/30934) | bob | feat(build): migrate to pnpm | Ready | 0 | Needs re-review | **Re-review** |
| 3 | [my-repo#59](https://github.com/owner/my-repo/pull/59) | carol | fix(agents): add docs | Draft | 0 | Changes requested | **Waiting** |
```

- **State** is the PR's lifecycle state: `Ready`, `Draft`, `Merged`, or `Closed`.
- **Status** reflects the user's review state (from Phase 1.2): `New`, `Approved`, `Changes requested`, `Reviewed`, or `Needs re-review`.
- **Action** tells the user what type of review is needed: **Review**, **Re-review**, **Waiting**, or **Done**.
- `[2+ approvals]` tag appears after the title when applicable.
- PRs with Action **Waiting** or **Done** are still shown for visibility but noted as not actionable.

This lets the user see their pending reviews without being forced into the review workflow.

### 2.1b Display watched authors' PRs

> Skip this entire section when `explicit_mode = true` — explicit mode has no watched-authors list (`watched_authors` is always `[]`).

**This section runs whenever `watched_authors_count > 0` in the meta checkpoint.** It is NOT optional in that case. If you printed the checkpoint with a non-zero count but skipped the watched-authors table, the run is incomplete.

**CRITICAL — render as its own message.** Like Phase 2.1, emit the watched-authors table as a STANDALONE assistant message. Insert a small `Bash` call (`echo "---"`) between Phase 2.1's output and this one to force separate render boundaries. Tables stacked in a single output block get collapsed by the renderer.

When `watched_authors_count == 0`, skip this section entirely (the checkpoint already explained why the count was zero — no need to emit an empty table). This applies uniformly regardless of cause (no config, no authors, no results, filtered out).

If `watched_authors` produced results, display them in a separate section below the main table.

**Formatting:** Use the same `format-pr-table.sh` script with the `--watched` flag:

```bash
echo "$CLI_JSON" | ${CLAUDE_PLUGIN_ROOT}/scripts/format-pr-table.sh --enriched --watched
```

Example output:

```
**PRs from watched authors** (not requesting your review):

| # | PR | Author | Title | State | Approvals | Status | Action |
|---|-----|--------|-------|-------|-----------|--------|--------|
| W1 | [api#32340](https://github.com/owner/api/pull/32340) | dave | feat(auth): add token history | Ready | 0 | New | **Review** |
| W2 | [api#31811](https://github.com/owner/api/pull/31811) | erin | feat(sync): look up users by external id | Draft | 1 | New | **Review** |
```

- Number with `W` prefix (W1, W2, ...) to distinguish from the main review-requested list.
- Same columns, same Status/Action logic as the main table.
- `[2+ approvals]` tag applies the same way.
- These PRs are selectable in Phase 2.2 using their `W` numbers (e.g., `"W1, W2"`).

If no watched-author PRs are found, skip this section silently.

### Configuring watched authors (optional)

Watched authors is opt-in. Without a config, `/jdp:review:prs` still works — the checkpoint prints "Watched authors: not configured" and no watched-authors table renders. To enable, create `~/.claude/config/watched-authors.json`:

```json
{
  "description": "Authors whose PRs are shown in /jdp:review:prs regardless of review-requested status",
  "authors": ["login1", "login2"]
}
```

Fields:
- `authors` (required, array of GitHub logins) — PRs from these users will surface in a separate table

To restrict every source to one org, set `org` in `~/.claude/config/github-project-config.json`; without it no org filter applies.

The `watched_authors_status` in the script's meta block reports which outcome applied (`missing-config` / `no-authors` / `no-results` / `filtered-out` / `unfiltered`).

### 2.2 Ask for selection

> **Explicit-PR mode skips this step.** When `explicit_mode = true`, the supplied list IS the selection — every resolved PR is auto-selected. Do NOT prompt for row numbers. Go straight to Phase 2.3. (One consequence, per the user's standing choice: explicit PRs are reviewed regardless of Action — a supplied PR whose Action is `Waiting` or `Done` is still dispatched, unlike scan mode where "all" filters pre-approved PRs. Action still governs the *dispatch method* in Phase 3.3 — Review vs Re-review — but never causes an explicitly-named PR to be skipped.)

After printing the table (scan mode only), use `AskUserQuestion` to ask:

```
Enter the row numbers (# column) of the PRs to review (e.g. "1, 3, 4"), "all", or "done" to stop here.
Watched-author PRs use W-prefixed numbers (e.g. "W1, W2").
"all" excludes [2+ approvals] PRs unless --all was passed.
```

Parse the user's response:
- `"done"` or `"none"` → stop. Print "No reviews started." and exit.
- `"all"` → select all PRs that are NOT pre-approved (or ALL PRs if `all_flag = true`)
- Comma-separated row numbers (e.g. `"1, 3"` or `"1, 3, W2"`) → select those specific PRs by the `#` column in the table
- Any number, including pre-approved PRs, is valid regardless of mode

If the user's input is empty or unrecognizable, re-display the selection prompt.

Explicit selection (comma-separated numbers) always reviews the specified PRs, even if pre-approved. The "all" keyword is the only path that applies the pre-approval filter.

### 2.2b Fetch PR Metadata for Agent Selection

Once the selection is final (scan mode: after 2.2; explicit mode: straight after resolution), fetch lightweight metadata for **all** selected PRs in one batch of parallel `gh pr view` calls, and do not fetch anything else before dispatch.

For each selected PR run `gh pr view <number> --repo <owner>/<repo> --json title,additions,deletions,changedFiles,files` (read-only — no PR mutations) and build one compact JSON array with an entry per PR: `{repo, number, title, changedFiles, additions, deletions, files: [<path>, ...]}`.

Store the result as `pr_meta[<repo>#<number>]` for 2.3. This is metadata for agent selection only — not a diff fetch. If the fetch fails for a PR, fall back to the title from the Phase 1 table and show the 2.3 picker without a path-based recommendation.

### 2.3 Select Agents Per PR (MANDATORY)

**STOP — do not dispatch any reviews until agents are confirmed for every selected PR.**

Agent selection happens **per-PR**. Never ask once and apply the same agents to the whole batch. Every selected PR gets its own agent picker, because a database-migration PR and a UI PR benefit from different reviewers.

For each selected PR (in the order they appear in the table):

1. Auto-discover available agent types from the current Claude Code configuration. Agents are user-selected; suggest `general-purpose`, `Explore`, and `Plan`, plus generic specialists such as `security-auditor` or `performance-engineer` only as optional suggestions. Do **not** scan the filesystem — use the agent list already available in the system context.

2. Use `AskUserQuestion` (multi-select) to ask:
   ```
   Agents for <owner>/<repo>#<number> — "<truncated title>":
   ```
   Follow the question with a one-line summary from `pr_meta` (title, N files, +A/−D, top 3 paths or directories touched).

   Options: the discovered agent types. **Pre-mark the recommended default by PR complexity: 1 agent for low-complexity PRs (refactor, chore, ci, docs, single-file), 2 for substantive ones; reserve 3+ only when the user explicitly asks for depth or the PR spans multiple domains.** Label recommended option(s) `(Recommended)`, choosing them from the touched paths: auth, input handling, or secrets → `security-auditor` (optional suggestion); query-heavy or hot-path changes → `performance-engineer` (optional suggestion); otherwise `general-purpose`. The picker still allows more — the user chooses.

   > A phase finishes only when its slowest agent returns, so each extra agent per PR widens the critical path. Default lean (1–2), not broad.

3. Record the selection as `agents_for_pr[<repo>#<number>] = [agent1, agent2, ...]`.

**Rules:**
- Do NOT default to any agent if the user declines to pick.
- Do NOT offer a "use same as previous PR" shortcut — every PR gets its own prompt.
- If the user picks zero agents for a PR, skip that PR and note it in the final summary (`<repo>#<number>: skipped — no agents selected`).
- Agent selection for re-reviews (Action = Re-review) follows the same rule — see Phase 3 for how the re-review skill consumes the selection.

After all per-PR agent selections are captured, proceed to Phase 3.

---

## Phase 3: Parallel Dispatch

### 3.1 Ensure output directory exists

```bash
mkdir -p ~/.claude/reviews
```

### 3.2 Determine output filename for each selected PR

Format: `YYYY-MM-DD-<repository.name>--<number>.md`

Use today's date. Double dash (`--`) separates repo name from PR number to handle hyphenated repo names.

If a file at that path already exists, it will be overwritten.

### 3.3 Dispatch based on Action type

Dispatch ALL selected PRs in parallel. Each PR uses the agents the user selected for it in Phase 2.3. The dispatch method depends on each PR's **Action** from Phase 1.2:

> **Do NOT pre-fetch the full diff or comments (gh pr diff, gh api) in the main session before dispatching.** The lightweight metadata fetch in Phase 2.2b (title, file paths, additions/deletions) is the only pre-dispatch fetch, and it exists solely to inform agent selection. Each reviewer subagent still fetches its own full diff and context.

**Action = Review (new PRs):** For each selected agent in `agents_for_pr[<repo>#<number>]`, dispatch a subagent in parallel using the Agent tool with that agent's `subagent_type`. Each agent reviews the PR independently and returns findings as text (not writing files directly).

Agent prompt template (reuse across all agents for a PR, filling `<agent_expertise_area>`):

> You are performing a code review as a <agent_expertise_area> specialist. Do NOT clone or checkout the branch — use `gh pr diff`, `gh pr view`, and `gh api` only.
>
> Read `${CLAUDE_PLUGIN_ROOT}/skills/code-review-core/SKILL.md` for the review standards (blocking/non-blocking format, tone guidelines, WET-over-DRY rule, existing-comment deduplication) AND its **Tool Budget**: fetch `gh pr view` + `gh pr diff` once, cache, stop exploring once you have the diff + existing comments — soft cap ~15 gh/tool calls, never re-fetch the same diff.
>
> Review PR #<number> in the `<owner>/<repo>` repository from the angle of your expertise. Return your findings as text in the two-category format (INLINE COMMENTS + GENERAL FEEDBACK) from code-review-core Step 3.
>
> Do NOT post anything to GitHub. Do NOT approve or comment on the PR. Do NOT write any files. Return your findings as text only — the orchestrator synthesizes and writes the final output.

**Per-PR pipeline — do NOT barrier the batch.** Each PR is independent: the moment a PR's own reviewers return, synthesize and write THAT PR's review immediately. Do not wait for other PRs' agents — a fast PR must never sit behind a slow unrelated PR's straggler.

For each PR, as its agents return:

1. Synthesize their findings following `${CLAUDE_PLUGIN_ROOT}/commands/review/pr.md` Step 3 (de-duplicate inline comments by file:line, drop items that overlap with existing comments on the PR, blocking items first).
2. **Resolve diff lines AT synthesis.** The reviewers already fetched the diff; if you need it for resolution, fetch it ONCE with `gh pr diff <number> --repo <owner>/<repo>`. For each finding, set `line` to the resolved RIGHT-side diff line number and classify it in-diff or NOT-IN-DIFF. **Drop every NOT-IN-DIFF finding to the review body** by writing it with `path: null, line: null` (the sidecar's body-comment form). This makes the sidecar already-line-correct — there is NO separate resolve-lines round-trip later in Phase 5.
3. Write the synthesized review:
   - Markdown: `<output_path>` — full review with Summary, Blocking, Non-Blocking, Final Verdict
   - Sidecar JSON: `<sidecar_path>` — one `comments[]` entry per surviving finding, with `commit_id`, `path`, `line`, `side`, `body`, and `id` (`blocking-1`, `non-blocking-A`, ...). In-diff findings carry their resolved line; NOT-IN-DIFF findings carry `path: null, line: null`.

`<sidecar_path>` is `<output_path>` with `.json` instead of `.md`.

**Action = Re-review (previously reviewed, new commits pushed):** Use the `Skill` tool to invoke `jdp:review:re-review-pr` with the PR URL AND the selected agents list. The re-review skill runs a lighter follow-up pass using those agents, focused on verifying prior feedback was addressed and checking for regressions.

**Action = Waiting or Done:**
- **Scan mode** (`explicit_mode = false`): Skip. Inform the user these PRs are not actionable.
- **Explicit mode** (`explicit_mode = true`): Do NOT skip — the user named the PR deliberately. Dispatch it through the **Action = Review** path above (a fresh multi-agent review) so they get a full look regardless of its current review state. Note in the Phase 4 summary that the PR was already `Waiting`/`Done` but reviewed on request.

**No agents selected:** If `agents_for_pr[<repo>#<number>]` is empty (user declined to pick), skip the PR and note `<repo>#<number>: skipped — no agents selected` in the Phase 4 summary.

If a subagent fails or errors, write the following to its output path instead:

```markdown
# Review Failed

**PR:** <owner>/<repo>#<number>
**Error:** <error message or "Unknown error">
**Date:** <YYYY-MM-DD>
```

Do not let one failure block other subagents or the summary phase.

---

## Phase 4: Summary

Each PR's review (`.md` + sidecar `.json`) was written in Phase 3 the moment that PR's own agents returned — Phase 4 does NOT re-introduce a barrier on the slowest PR's work. Once every selected PR has been written (the fast ones long since done), assemble the summary by reading each review's **sidecar JSON** (`.json` file). The verdict comes from the sidecar's `verdict` field.

**Fallback:** If a sidecar JSON is missing or unparseable for a PR, fall back to scanning the markdown file for the verdict line (`APPROVE` or `REJECT`). Show the verdict and review link for that PR, but replace the finding index with `(inline posting unavailable — sidecar missing)`.

Print the summary using `AskUserQuestion`:

```
Reviews complete:

 Repo        PR       Verdict
 my-repo     #59      REJECT     ~/.claude/reviews/2026-03-12-my-repo--59.md
   Blocking:
     1. JSON injection risk                  (agents/helper.md:47)
     2. Overly broad skill glob              (agents/helper.md:12)
   Non-blocking:
     A. Path mismatch                        (agents/other/helper.md:12)
     B. Keychain check coverage              (install-agents.sh:45)

 api         #31497   APPROVE    ~/.claude/reviews/2026-03-12-api--31497.md
   Non-blocking:
     A. Hard-coded region lists              (scripts/cli.sh:142)
     B. No test coverage                     (general)

Post comments? Enter selections (e.g. "my-repo 1, 2, D" or "api approve" or "none")
  Format: <repo> <ids>  where numbers = blocking, letters = non-blocking
  Use "all" for all findings, "approve" for bare approval with no comments
  If multiple PRs from same repo: use "<repo> #<number> <ids>" syntax
```

For each finding in the sidecar's `comments` array:
- Blocking items: display number from the `id` field (e.g. `blocking-1` → `1.`)
- Non-blocking items: display letter from the `id` field (e.g. `non-blocking-A` → `A.`)
- Location: `(<path>:<line>)` if path is non-null, otherwise `(general)`

---

## Phase 5: Post

> **Canonical rules**: Follow `${CLAUDE_PLUGIN_ROOT}/refs/github-review-posting.md` for the atomic-posting rule, event derivation, and pre-post checklist. The steps below are the tactical implementation in this skill.

### 5.1 Parse Selection

Wait for user input. Parse the input:

| Input example | Meaning |
|---------------|---------|
| `my-repo 1, 2, D` | Post blocking-1, blocking-2, non-blocking-D from my-repo |
| `my-repo all` | Post all findings from my-repo |
| `api approve` | Post bare APPROVE with no inline comments |
| `my-repo 1, 2, api approve` | Selected from my-repo + bare approve on api |
| `none` | Skip posting, done |

- Numbers map to blocking items; letters map to non-blocking items.
- `<repo>` must match the Repo column from the Phase 4 summary table.
- **Same-repo disambiguation:** If multiple reviewed PRs share the same repo name, require `<repo> #<number> <ids>` syntax (e.g. `"api #31497 1, 2"`). If only one PR was reviewed for a repo, bare repo name is sufficient.
- **Invalid IDs:** If a selected ID doesn't exist in the sidecar, report the invalid selection and re-prompt.
- If input is unrecognizable, re-display the selection prompt.

If `none`, print "No comments posted." and stop.

### 5.2 Derive Review Event

For each repo/PR being posted to:

- Any selected finding with `"type": "blocking"` → event = `REQUEST_CHANGES`
- No blocking findings selected (or bare `approve`) → event = `APPROVE`

### 5.3 Verify Commit Freshness

For each PR about to be posted to, fetch the current head SHA with `gh pr view <number> --repo <owner>/<repo> --json headRefOid --jq '.headRefOid'`.

(Use `dangerouslyDisableSandbox: true` if `sandbox_active = true`.)

If the current head SHA differs from the sidecar's `commit_id`, print:

```
Warning: <owner>/<repo> #<number> has new commits since the review was generated.
  Reviewed: <sidecar commit_id>  |  Current: <current SHA>
  Inline comments may land on wrong lines. Re-review recommended.
  Post anyway? (y/n/re-review)
```

- `re-review` → abort posting for this PR, suggest re-running `/jdp:review:prs`
- `n` → skip this PR
- `y` → proceed

### 5.4 (Lines already resolved at synthesis — no round-trip here)

Sidecar line numbers were resolved against the diff at **synthesis time** (Phase 3), and NOT-IN-DIFF findings were already dropped to body comments (`path: null`). The sidecar is post-ready — there is **no separate resolve-lines pass here**. The only thing that can invalidate it is the freshness check in 5.3: if HEAD moved since synthesis the resolved lines may be stale, so that path warns and offers re-review.

### 5.5 Compose Review Payloads

For each PR being posted (after the freshness check), compose the payload directly from the already-resolved sidecar: select the chosen `<ids>`, derive the event (5.2), and tally inline vs body comments. **Do NOT run a separate `--dry-run` subagent round-trip** — the composed payload is shown to the user in the confirmation gate (5.6), which IS the preview. The actual post (5.7) is a single atomic `review-tool.py post ... --yes` call.

### 5.6 Confirm Before Posting

Display using `AskUserQuestion`:

```
About to post:

  owner/my-repo #59 (commit 87486ea):
    Review type: REQUEST_CHANGES
    Inline comments: 3  (blocking-1, blocking-2, non-blocking-D)
    Body comments: 0

  owner/api #31497 (commit e3be9d5):
    Review type: APPROVE
    Inline comments: 1  (non-blocking-A)
    Body comments: 0

Proceed? (y/n)
```

If `n`, return to the selection prompt (5.1). If `y`, proceed.

### 5.7 Post via review-tool.py

Post each PR (can be parallel if multiple):

```bash
~/.claude/scripts/review-tool.py post --sidecar <sidecar_path> --select "<ids>" --yes
```

(Use `dangerouslyDisableSandbox: true` if `sandbox_active = true`.)

### 5.8 Report and Clean Up

Print results:

```
Posted:
  owner/my-repo #59   — REQUEST_CHANGES, 3 inline comments  <pr url>
  owner/api #31497    — APPROVE, 1 inline comment           <pr url>
```

Clean up temp files:

```bash
rm -f /tmp/claude-review-*.json
```

---

## Notes

- Use `dangerouslyDisableSandbox: true` only when `sandbox_active = true` (determined in Phase 0)
- Subagents must NOT post to GitHub under any circumstances
- Each subagent is fully independent — no shared state between them
- Phase 5 is the ONLY place where GitHub posts are made — and only after explicit user selection and confirmation
- Sidecar JSON files live alongside the markdown reviews in `~/.claude/reviews/` with the same filename and `.json` extension
- This command produces multi-agent reviews per PR. Agents are selected per-PR via `AskUserQuestion` in Phase 2.3 (informed by the Phase 2.2b metadata fetch) — never batched across the set. For a single-PR deep review with the same pattern, use `/jdp:review:pr`
- **Explicit-PR mode** (`/jdp:review:prs api#123,platform#456`) bypasses the review-requested scan and reviews exactly the supplied PRs. It reuses the same enrichment (`review-prs-enrich.sh`), table, per-PR agent selection, and posting flow — only the source of the PR list and the selection step differ. Use it to batch-review PRs you weren't formally requested on, or to re-review a specific set on demand.

### Atomic Review Posting

Posting rules (atomic API call, event derivation, freshness check) live in `${CLAUDE_PLUGIN_ROOT}/refs/github-review-posting.md`. Phase 5 references it.

## Anti-Patterns

| Anti-pattern | Correct pattern |
|--------------|-----------------|
| Skip watched-authors checkpoint because config is missing | Checkpoint is mandatory — show `missing-config` status and continue. Users without the config still see what was checked. |
| Combine multiple `--author` flags in one `gh search prs` call | Silently returns zero results. Search each author individually in parallel. |
| Post inline comments via standalone `/comments` endpoint | Use `/reviews` with inline `comments` array — see rules doc |
| Show `repo#number` without a clickable link in the PR table | Always `[repo#number](url)` — use `${CLAUDE_PLUGIN_ROOT}/scripts/format-pr-table.sh` |
| Let a subagent post to GitHub | Subagents return findings only. Main session posts after user confirmation. |
| Run `resolve-lines` (or a `--dry-run`) as a separate pass before posting | Resolve lines AT synthesis (Phase 3) — the synthesizer has the diff, emits already-correct lines, and drops NOT-IN-DIFF to the body. The confirmation gate is the preview. No second round-trip. |
| Pre-fetch the full diff or comments (`gh pr diff` / `gh api`) in the main session before dispatch, or fetch metadata per PR instead of once | The only pre-dispatch fetch is the single batched metadata call in Phase 2.2b, for agent selection. Each subagent fetches its own full context in Step 1 of code-review-core.md |
| Ask for agents once and apply the same set to every selected PR | Every PR gets its own agent picker via `AskUserQuestion` in Phase 2.3. No "use same as previous PR" shortcut. |
| Default to a generic reviewer when the user picks zero agents for a PR | Skip the PR entirely — do not fabricate a default agent |
| In explicit mode, re-fetch via `review-prs-fetch.sh` or prompt for row-number selection | Build the `review_requested` array from the supplied refs, pipe through `review-prs-enrich.sh` only, and auto-select every resolved PR (Phase 1.0 / 2.2) |
| In explicit mode, skip a supplied PR because its Action is `Waiting`/`Done` | The user named it — dispatch a fresh review anyway (Phase 3.3). Action only picks the dispatch method, never skips an explicit PR |

## Troubleshooting

**Explicit ref fails to resolve (`gh pr view` errors)** — wrong repo name, closed/deleted PR, or a typo in `repo#number`. Drop that ref, record it in `meta.dropped_refs`, and surface it in the explicit-mode checkpoint. Continue with the refs that did resolve; only abort if ALL refs failed (nothing to review).

**Explicit ref has no resolvable owner or a bare number** — the command parser accepts full PR URLs, `<owner>/<repo>#<number>`, and `<repo>#<number>` (owner from `.org` / `.userGithubHandle` / `.handle` in `~/.claude/config/github-project-config.json`). A bare number with no repo, or a `<repo>#<number>` with no configured owner, can't be resolved — report it as a dropped ref with reason "unrecognized PR reference".

**`review-prs-fetch.sh --watched` returns `watched_authors_status: missing-config`** — the user hasn't set up `~/.claude/config/watched-authors.json`. Expected for team members who don't track specific authors. Proceed; the checkpoint confirms the zero count. (Scan mode only — explicit mode never touches watched authors.)

**`gh search prs` returns re-review requests late (~30min lag)** — GitHub's search index has propagation delay. For PRs recently reviewed by the user, fall back to `gh pr view` on the specific PR to check `reviewDecision` state.

**Sidecar `???` marker after `resolve-lines`** — file not present in the current diff (rebase, removed file, etc.). Drop that comment from the payload; don't post blind.

**Commit freshness warning before posting** — PR received new commits between review generation and post. Verify inline comments still reference valid lines; if unsure, re-run `/jdp:review:prs` on that PR.

**`gh pr review --approve` fails with scope error** — known `gh pr edit` scope issue. Use `~/.claude/scripts/review-tool.py post --yes` which calls the correct endpoint.

**Posting to same repo, different PRs, confused by bare repo name in selection** — require `<repo> #<number> <ids>` syntax when multiple reviewed PRs share a repo.

For `APPROVE` with no inline comments, `gh pr review --approve --body "..."` is fine since there are no comments to attach.
