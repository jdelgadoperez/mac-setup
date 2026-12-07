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
