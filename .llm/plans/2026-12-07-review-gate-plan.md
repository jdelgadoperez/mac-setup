# Review gate across repos (2026-12-07)

Full plan, as reviewed with Jess: https://claude.ai/artifact/TqyfM8hHCDmigGsUBgM1uc

## Goal

Every repo Jess opts in should require three reviews on HEAD before Claude opens or readies a PR or requests
reviewers: staff-eng pre-flight, `/mattpocock-skills:code-review`, and `/security-review`.

## Decisions

- **Committed per repo, not user-level.** Claude Code on the web doesn't read `~/.claude/settings.json` from the
  Mac, so the hook, the recorder and the settings go into each repo's `.claude/`.
- **One source copy.** `claude-harness/review-gate/` in mac-setup. `bin/install-review-gate` copies it into a
  repo and merges settings. Running it again upgrades the repo.
- **Ask per repo.** Jess approves each repo before it gets the harness, and each repo's change is its own PR.
- **Markers in `.git/review-gate/`.** They are never committed, worktrees share them, and they work in the cloud.
- **Builds on the old staff-eng gate.** It reuses `staff-eng-preflight-gate.sh` (never registered) and keeps its
  rules: no bypass, fail open, and push only nudges. The old script is removed.

## Rollout

1. mac-setup: source copy, installer, mac-setup's own `.claude/` harness.
2. Then one repo at a time, each after Jess says yes: job-hunter, paperboy, home-lab, job-hunter-admin,
   jdelgadoperez.github.io, memory-bank, job-hunt, cvforge.

## Open questions

- Should a plain `git push` be blocked too? For now it only gets a reminder.
- Every fix commit re-requires all three reviews. Is that cost acceptable?

## Update: bundled dependencies (Dec 7)

Jess asked for each repo's harness to carry its own dependencies. Docs check: project cloud threads and
multi-repo sessions load a repo's `.claude/skills/`, agents, commands, `CLAUDE.md` and `.claude/rules/`, but not
its `settings.json` hooks. Jess chose "vendor skills plus a rules file":

- `staff-eng-pre-flight` (dotfiles copy, records via `record-review.sh`, bundled anti-pattern template) and
  `two-axis-code-review` (Matt Pocock's MIT `code-review`, renamed off the built-in) go into `.claude/skills/`.
- `.claude/rules/review-gate.md` states the rule, so threads that skip hooks still follow it.
- `review-gate-deps.sh` (SessionStart) reports missing jq/perl/git or skills, since the gate fails open without jq.

## Update: /review-gate wrapper and bundled security review (Dec 7–8)

- `/review-gate` (skill `review-gate`): code review first in the main session (it starts its own subagents and
  is most likely to change code), then staff-eng pre-flight and security review in parallel subagents. Only the
  main session records; subagents never do.
- `pr-security-review`: Anthropic's MIT `/security-review` command, vendored with its license, diffing against
  a given merge-base instead of `origin/HEAD` (missing in fresh clones) and working without sub-tasks.
- The wrapper was run on itself (Dec 8). Fixes from that review: one skill list (installer reads `skills/`,
  a test keeps the deps check in step), no doc-only exemption in the rule file, a default-branch lookup that
  doesn't guess `origin/main`, and "main session only" recording guards in every review skill.
