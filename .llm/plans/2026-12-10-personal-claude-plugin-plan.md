# Personal Claude plugin (opt-in) — plan

## Objective

Create a **personal** instance of the `my` plugin's tooling inside mac-setup, with Drata
specifics stripped, installable only by explicit opt-in. The **work** instance in
`buggy-tools/jess/jdp-plugin/plugins/my` is untouched — nothing is moved out of it or
deleted as a "duplicate". The two instances evolve independently.

## Current state

- Work plugin `my@jdp-local` — 111 files, sourced from
  `/Users/jessdelgadoperez/projects/drata/buggy-tools/jess/jdp-plugin`. Most of it is
  bound to Drata (Linear, workboard, Glean, Zoom, Temporal, dmcp, `github-cli:cli`).
- `install-claude-config.sh` links **every** file under `dotfiles/.claude/` into
  `~/.claude/` on every machine (per-file model). Anything placed there is not opt-in.
- mac-setup already has August-era loose copies of `review/pr`, `review/prs`,
  `review/re-review-pr`, `review/code-review-core` (and some `work/*` commands) that
  are installed by default and have drifted 64–384 lines from the plugin.
- `claude plugin marketplace add <path>`, `claude plugin install`, `claude plugin
  validate`, and `claude --plugin-dir` are all available.

## Proposed solution

### Layout — outside `dotfiles/.claude/`

The plugin must live outside `dotfiles/.claude/`, or the per-file installer will link it
by default and it stops being opt-in.

```
claude-plugins/
├── .claude-plugin/marketplace.json      # marketplace "jdp-personal"
└── plugins/jdp/
    ├── .claude-plugin/plugin.json       # plugin "jdp"
    ├── hooks/{hooks.json,git-destructive-guard.sh}
    ├── commands/review/{pr,prs,re-review-pr,self-review,architecture,clear-bots,address-feedback}.md
    ├── skills/{code-review-core,review-prs,github-pr-utils,send-mail}/
    └── scripts/{assert-pr-context.py,pr-diff-since-review.sh,pr-reviews.sh,
                 format-pr-table.sh,review-prs-fetch.sh,review-prs-enrich.sh}
```

Name `jdp` (commands become `/jdp:review:pr`) so it can sit next to the work plugin `my`
without colliding.

### Opt-in install

- New script `install-claude-plugin.sh` with `--dry-run` and `--uninstall`:
  `claude plugin marketplace add <repo>/claude-plugins` then
  `claude plugin install jdp@jdp-personal --scope user`. Idempotent; exits cleanly with a
  warning if `claude` is missing.
- New dorothy component `claude-plugin`:
  - **excluded** from the default `all` list — only runs via
    `dorothy install claude-plugin`;
  - interactive mode asks `Install personal Claude plugin? (y/N)`, defaulting to No;
  - `is_installed` checks `claude plugin list` for `jdp@jdp-personal`;
  - `dorothy list` and `dorothy doctor` show it as *optional*, not missing.
- Docs: `DOROTHY.md`, `CLAUDE.md` (repo), and `claude-plugins/README.md`.

### Contents and stripping rules (copied from the work plugin, never moved)

| Source (work plugin) | Personal copy | Strip / change |
|---|---|---|
| `hooks/git-destructive-guard.sh` | as-is | none |
| `skills/send-mail/` | as-is | drop the "lifted from buggy-tools" line |
| `skills/github-pr-utils/fetch-pr-data.sh`, `scripts/assert-pr-context.py`, `scripts/pr-diff-since-review.sh`, `scripts/format-pr-table.sh` | as-is | comment-only edits (command names) |
| `scripts/pr-reviews.sh` | edit | repo argument required; no `drata/api` default |
| `scripts/review-prs-fetch.sh`, `review-prs-enrich.sh` | edit | org filter from `~/.claude/config/github-project-config.json` (fall back to all PRs); drop Temporal-relevance filter |
| `commands/review/{pr,re-review-pr,self-review,architecture,prs}.md`, `skills/code-review-core`, `skills/review-prs` | edit | remove `drata`-org refusal; `github-cli:cli` dispatch → direct `gh`; `$DRATA_DIR` → cwd / `$PROJ_DIR`; agent roster → general agents only (no `temporal:*`, `engineering-advisor:*`); generic `owner/repo` examples; `/my:` → `/jdp:` |
| `commands/review/clear-bots.md` | edit | bot table → config list; drop the Wiz `#wiz_ignore` rule |
| `commands/review/address-feedback.md` | edit | drop Linear and `wb journal` steps |

Also from mac-setup itself:

| Source | Personal copy | Change |
|---|---|---|
| `dotfiles/.claude/commands/compact-prep.md` | `commands/compact-prep.md` → `/jdp:compact-prep` | none (already Drata-free); loose copy stays as the default install |
| `~/.claude/commands/prewalk.md` | `commands/prewalk.md` | none (0 Drata refs) |
| `~/.claude/commands/prompt/shape.md` (live copy, newer than `dotfiles/.claude/commands/prompt/shape.md`) | `commands/prompt/shape.md` → `/jdp:prompt:shape` | none (0 Drata refs); loose copy stays as the default install |
| `~/.claude/skills/calendar-cleanup/` | `skills/calendar-cleanup/` | none (0 Drata refs) |

Hooks: the plugin's `hooks.json` wires **only** `git-destructive-guard.sh`.
`inject-sonnet-default.sh` and `opus-delegation-reminder.sh` already ship in
`dotfiles/.claude/hooks` and run by default — not copied, to avoid running twice.

Not included (stay work-only): `buggy/*`, `work/*`, `research/deep`, `hire/interview`,
`slack/watch`, `review/{temporal-pr,readiness-pr,scalable-syncs-pr,doc,em-audit,
update-description,spec-audit}`, `refs/`, `work-cli`, buggy-monitor, slack-unanswered,
linear/jira utils, meeting skills, the `api/src` llm-search hooks, `rachel-refiner`.

### Existing loose review copies in `dotfiles/.claude`

`commands/review/{pr,prs,re-review-pr,code-review-core}.md` are the stale default-installed
copies. Recommended: delete them from `dotfiles/.claude` once the plugin versions exist,
so personal review tooling is opt-in only, and remove the resulting dangling links in
`~/.claude/commands/review/` (a per-file `--update` run reports them). **Needs sign-off**
— see open questions. `work/*` loose commands are out of scope.

## Implementation steps (one themed commit each)

1. Plan doc (this file).
2. Scaffold `claude-plugins/` marketplace + `jdp` plugin manifest; copy the as-is files
   (hook, send-mail, gh plumbing scripts).
3. Copy + strip the review scripts.
4. Copy + strip the review commands and skills.
5. `install-claude-plugin.sh` + dorothy `claude-plugin` component (opt-in, excluded
   from `all`).
6. Docs.
7. (If approved) remove the stale loose review commands + clean dangling links.

## Testing strategy

- `bash -n` + `shellcheck` on every copied/edited script; `python3 -m py_compile` on
  `assert-pr-context.py`.
- `claude plugin validate claude-plugins` and `.../plugins/jdp`.
- Strip check: `rg -i 'drata|linear|wb journal|github-cli:cli|temporal|DRATA_DIR|/my:'`
  over `claude-plugins/` returns nothing.
- `dorothy install --dry-run` lists no `claude-plugin`; `dorothy install claude-plugin
  --dry-run` shows the two `claude plugin` commands.
- Smoke test without installing: `claude --plugin-dir claude-plugins/plugins/jdp` →
  `/jdp:review:pr` resolves and `git-destructive-guard` blocks `git reset --hard`.
- Work plugin unchanged: `cd` into buggy-tools, `git status` shows nothing under
  `jess/jdp-plugin/`.

## Risks and mitigations

- **Accidental default install** — the plugin lives outside `dotfiles/.claude/`, and
  `all` doesn't include it; covered by the dry-run test.
- **Both plugins on one machine** — distinct names (`jdp` vs `my`) avoid collisions;
  the guard hook would fire from both if both are installed — harmless (same verdict).
- **Personal `gh` calls blocked on the work Mac** by the `github-cli` delegation hook —
  expected; the personal plugin is not meant to be installed there.
- **Instances drift** — intentional; no sync tooling.

## Success criteria

- Fresh `dorothy install` installs no plugin; `dorothy install claude-plugin` installs
  `jdp@jdp-personal`.
- No Drata-specific references in `claude-plugins/`.
- Work plugin in buggy-tools is byte-for-byte unchanged.

## Sweep: other non-Drata commands, skills, agents (2026-12-10)

Swept `~/.claude/{commands,skills,agents}`, classifying each by symlink target, presence
in buggy-tools / mac-setup, Drata-reference count, and mac-setup git history.

**Excluded — third-party packs, installed from upstream, not vendored:**
- 21 generic agents (`ai-engineer`, `python-pro`, `sql-expert`, …) — VoltAgent
  awesome-claude-code-subagents. Removed from mac-setup on 2026-07-10 by design; see
  `dotfiles/.claude/agents-README.md`. (`docker-expert`, `performance-engineer`,
  `research-analyst` also carry local Drata edits.)
- `~/projects/ai/mp-skills/*` links (grill-me, tdd, triage, to-prd, handoff, …) and
  `~/.agents/skills/*` links (taste/design, knock, notion, find-skills, …).

**Excluded — Drata-derived even where generic-looking:** `md-to-pdf` (Drata brand),
`silent-failure-patterns`, `claude-code-audit`, `pre-push-checks` (mirrors
`git-drata-conventions`), `gha-audit`, `observability-review`, `migration-preflight-report`,
`slack-configure`, `gh-project-config`, `resolve-nb-comments`, and all of `bug`, `cs`, `qe`,
`release`, `hud`, `developer`, `feature-flags`, `kb`, `temporal-*`, `epic-*`, `jira-*`.

**Excluded — personal but only useful on the work Mac:** `harness:export-audit`
(exports work-Mac `~/.claude` into mac-setup; the plugin won't be installed there).

**Provenance unknown — owner's call (Memory Bank was unreachable during the sweep):**
- Included (confirmed personal): `prewalk` and `prompt:shape` (commands), `calendar-cleanup` (skill).
- Excluded: `excalidraw-diagram`, `eslint-checker`, `typescript-checker`, `bot-post`.

## Decisions

- Name `jdp` / `jdp-personal` — approved.
- Stale loose `review/*` copies — removed in step 7 (approved with the plan).
- `rachel-refiner` — not included.
