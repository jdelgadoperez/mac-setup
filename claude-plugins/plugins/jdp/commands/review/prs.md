---
description: Batch review open PRs requesting your review, or an explicit list of PR URLs/IDs. Fetches, displays, and dispatches parallel reviews with optional inline comment posting.
argument-hint: "[prs] [flags]"
---

# /jdp:review:prs

Review open PRs where you are a requested reviewer, or an explicit list of PRs you name.

## Usage

/jdp:review:prs                              # standard mode (review-requested only; excludes PRs with 2+ approvals from "all")
/jdp:review:prs --all                        # includes PRs with 2+ approvals in "all" selection
/jdp:review:prs --watched                    # also fetch + show PRs from watched authors
/jdp:review:prs repo-a#123,repo-b#456        # explicit mode — review exactly these PRs (by repo#number, owner from config)
/jdp:review:prs https://github.com/owner/repo-a/pull/123 repo-a#456   # explicit mode — URLs and repo#number can mix, comma- or space-separated

## Execution

1. **Parse explicit PR refs.** Scan the arguments for anything that is NOT a flag (`--all`, `--watched`) and looks like a PR reference — `<repo>#<number>`, `<owner>/<repo>#<number>`, or a full `https://github.com/<owner>/<repo>/pull/<number>` URL. Split on commas AND whitespace. For each, extract `{owner, repo, number}`:
   - `https://github.com/owner/repo-b/pull/456` → `{owner: "owner", repo: "repo-b", number: 456}` (owner and repo are the segments after `github.com/`; number is the segment after `pull/`)
   - `owner/repo-a#123` → `{owner: "owner", repo: "repo-a", number: 123}`
   - `repo-a#123` → owner is the default owner, read with `jq -r '.org // .userGithubHandle // .handle // empty' ~/.claude/config/github-project-config.json`. If that is empty, the ref is unresolvable — report it as dropped ("no owner: use a full URL or owner/repo#number").

   Hold the result as `explicit_prs` (a list; empty if no refs were supplied). Set `explicit_mode = (explicit_prs is non-empty)`.

2. Check which flags were passed. Hold each as a boolean:
   - `all_flag = true` if `--all` was present, else `false`.
   - `watched_flag = true` if `--watched` was present, else `false`. **Watched authors defaults OFF** — only fetch Source 3 when the user explicitly asks for it.

   **In explicit mode, `--all` and `--watched` are ignored** — the supplied list IS the scope. If either flag was passed alongside explicit refs, note it in the checkpoint ("--all/--watched ignored in explicit-PR mode") and proceed.

3. Use the `Skill` tool to invoke `jdp:review-prs` — the skill contains the full orchestration workflow. Pass `explicit_prs`, `explicit_mode`, `all_flag`, and `watched_flag` context when following its instructions.

**Approve gate:** posting happens per-PR via the same flow as `/jdp:review:pr`, so the same hard block applies — Claude can NEVER post an APPROVE; `review-approve-gate.sh` hard-blocks it on every surface with no go-ahead, sentinel, or auto-mode exception. When a PR's verdict is APPROVE, hand the user the ready-to-run command per that PR's APPROVE handoff step instead of asking. See `~/.claude/rules/github-review-posting.md`. (REQUEST_CHANGES and `repost` are not gated.)

## Completeness Contract

Your output for this command MUST include, in order, **each as a SEPARATE assistant message** (no other content in the same message block). Drop a small tool call (e.g. `Bash` echo) between sections to force a fresh render boundary — combining sections into one output collapses markdown tables in the renderer.

The contract branches on mode:

### Scan mode (no explicit PRs supplied)

1. A **PR scan checkpoint** (from Phase 1.2a of the skill) showing:
   - Review-requested count
   - A watched-authors line reflecting `meta.watched_authors_status` — when `--watched` was NOT passed this reads "not requested (add --watched to include)"; when it was, it shows the count or a "not configured" / "0 PRs (reason)" message (see skill Phase 1.2a for the full branch table)
   - Sources run list
2. The **review-requested table** (Phase 2.1) — even if empty. Rows MUST be numbered (via `format-pr-table.sh`), so the user can select by row number (e.g. "Review 1, 3, 4"). **This must be its own assistant message — table only, no preamble, no trailing question.**
3. The **watched-authors table** (Phase 2.1b) — **only when `watched_authors_count > 0`**. Skip this section entirely when the count is zero (the checkpoint already explained why). Watched rows use W-prefixed numbers (W1, W2, ...). **This must also be its own standalone message — table only.**
4. A **per-PR agent selection step** (Phase 2.3) for each PR the user picked. This is mandatory — every PR gets its own `AskUserQuestion` agent picker. Do not batch the selection across the set. Do not fall back to a default agent if the user picks zero for a PR — skip that PR.

Watched authors is an **opt-in** feature, **defaulting OFF**. Without `--watched`, the checkpoint shows a "not requested" line and no watched table — this is the expected default, not a failure. With `--watched` but no `~/.claude/config/watched-authors.json`, the checkpoint shows a "not configured" line and no table — also correct. Do not prompt the user to configure it, and do not fetch watched authors unless `--watched` was passed.

If the checkpoint is missing, the run is incomplete. Do not ask the user "what about watched authors?" — the checkpoint line appears automatically, reflecting whether `--watched` was requested. If it didn't, something went wrong upstream; re-run `${CLAUDE_PLUGIN_ROOT}/scripts/review-prs-fetch.sh [--watched] | ${CLAUDE_PLUGIN_ROOT}/scripts/review-prs-enrich.sh` (add `--watched` only if the user requested it) and continue from Phase 1.2a.

### Explicit-PR mode (`explicit_prs` non-empty)

1. An **explicit-PR checkpoint** (Phase 1.0/1.2a) showing: the count of supplied PRs, any refs that failed to resolve (dropped, with reason), and — if `--all`/`--watched` were passed — a one-line "ignored in explicit-PR mode" note. No watched-authors line and no source-scan line apply here.
2. The **enriched PR table** (Phase 2.1) for exactly the supplied PRs, numbered via `format-pr-table.sh --enriched`. **Its own assistant message — table only.** There is NO watched-authors table in explicit mode (skip Phase 2.1b).
3. **No selection step** (Phase 2.2 is skipped) — the supplied list IS the selection. Go straight to per-PR agent selection.
4. A **per-PR agent selection step** (Phase 2.3) for each supplied PR — same mandatory rule as scan mode: every PR gets its own `AskUserQuestion` agent picker, never batched, no default fallback.

### Both modes

If a dispatch happens without a per-PR agent selection for each selected PR, the run is incomplete. Agents are not interchangeable across PRs — the selection is part of the review, not setup.
