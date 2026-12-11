# Review gate

A per-repo Claude Code harness. Claude can't open a PR, mark one ready, or request reviewers until these three
reviews have been recorded for the commit going out:

| Review | How Claude runs it |
|--------|--------------------|
| `staff-eng-pre-flight` | the repo's `staff-eng-pre-flight` skill (or `anthropic-skills:staff-eng-pre-flight`) |
| `code-review` | the repo's `two-axis-code-review` skill (or `/mattpocock-skills:code-review`) against the merge-base |
| `security-review` | the repo's `pr-security-review` skill (or the built-in `/security-review`) against the merge-base |

`/review-gate` (the `review-gate` skill) runs all three: code review first in the main session, since it starts
its own subagents and is the review most likely to change the code, then staff-eng pre-flight and security review
in parallel subagents. It records each clean result; subagents never record.

A plain `git push` only gets a reminder. Everything the gate needs is committed into each repo's `.claude/`, so
cloud sessions (Claude Code on the web) get it without your user-level `~/.claude` or any plugin.

### Where it enforces

| Session | Hook gate | Skills + rule |
|---------|-----------|---------------|
| Local Claude Code | yes | yes |
| Single-repo cloud session | yes | yes |
| Project cloud thread, or a multi-repo session | **no**: these don't run repo hooks | yes |

Project threads load a repo's `.claude/skills/` and `.claude/rules/` but not its `settings.json` hooks
([docs](https://code.claude.com/docs/en/claude-projects#what-threads-pick-up-from-your-repositories)). There,
`.claude/rules/review-gate.md` tells Claude to run and record the three reviews, without a hard block.

### Dependencies

- **Skills:** vendored into `.claude/skills/`. `two-axis-code-review` is Matt Pocock's MIT-licensed `code-review`
  skill, renamed so it doesn't clash with the built-in `/code-review`, with its `LICENSE` alongside.
  `staff-eng-pre-flight` is the dotfiles copy, recording through `record-review.sh` and falling back to a bundled
  `antipatterns.md` template when neither the repo's `.claude/staff-eng-antipatterns.md` nor
  `~/.claude/staff-eng-antipatterns.md` exists. The repo catalog is the repo's own file: the installer never
  touches it, so add entries there when something slips in that repo. `pr-security-review` is
  Anthropic's MIT-licensed `/security-review` command
  ([anthropics/claude-code-security-review](https://github.com/anthropics/claude-code-security-review)), changed to
  diff against a given merge-base instead of `origin/HEAD`, to work without sub-tasks inside a subagent, and to
  record its result.
- **Tools:** `bash`, `git`, `jq` and `perl`. All four are in the Claude Code cloud image and on macOS. Without
  `jq` the gate fails open, so `review-gate-deps.sh` (SessionStart) tells Claude what's missing. Like the gate,
  it only runs where repo hooks run; project threads skip both and rely on the rule file.

## Files

| File | Installed as | Role |
|------|--------------|------|
| `review-gate.sh` | `.claude/hooks/review-gate.sh` | PreToolUse hook for `Bash` and GitHub MCP tools |
| `record-review.sh` | `.claude/hooks/record-review.sh` | `record-review.sh <review> "<verdict>"` writes a marker for HEAD and posts a `review-gate/<review>` commit status (best effort); `--publish` posts every review recorded for HEAD |
| `review-gate-deps.sh` | `.claude/hooks/review-gate-deps.sh` | SessionStart hook: reports missing tools or skills |
| `skills/review-gate/` | `.claude/skills/review-gate/` | `/review-gate`: runs and records all three reviews |
| `skills/staff-eng-pre-flight/` | `.claude/skills/staff-eng-pre-flight/` | Staff-eng lens + bundled anti-pattern template |
| `skills/pr-security-review/` | `.claude/skills/pr-security-review/` | Security review (MIT, vendored from Anthropic) |
| `skills/two-axis-code-review/` | `.claude/skills/two-axis-code-review/` | Standards + spec review (MIT, vendored) |
| `rules/review-gate.md` | `.claude/rules/review-gate.md` | The rule, for sessions that don't run hooks |
| `settings.fragment.json` | merged into `.claude/settings.json` | Hook entries, recorder permission, `mattpocock-skills` plugin |
| `review-gate.test.sh` | not installed | Tests for the gate, recorder and installer |

Markers live in `<git-common-dir>/review-gate/<review>/<sha>`. They are never committed, and all worktrees share
them. A new commit has a new SHA, so it needs all three reviews again. The skill's own
`~/.claude/.staff-preflight/<sha>.done` sentinel also counts for `staff-eng-pre-flight`.

## Install or update a repo

```bash
install-review-gate --dry-run ~/projects/<repo>   # show the settings.json diff
install-review-gate ~/projects/<repo>             # copy scripts, skills and rule, merge settings
```

The installer merges into existing settings and replaces any older review-gate entry, so running it again
upgrades the repo. Commit the result in that repo. Edit the scripts and skills here, never a repo's copy. The installer replaces any skill in the target repo with the same
name as one here. Re-sync `skills/staff-eng-pre-flight/` by hand from the
dotfiles skill, keeping its local changes: recording through `record-review.sh` in the main session only,
reading the repo's `.claude/staff-eng-antipatterns.md`, the bundled `antipatterns.md` fallback, and no
doc-only exemption. Do it when the dotfiles skill changes.

## Test

```bash
/bin/bash claude-harness/review-gate/review-gate.test.sh   # on a Mac: tests under bash 3.2
```

The tests run the scripts with whichever bash runs the test file, so use `/bin/bash` on a Mac to cover the
bash 3.2 that `bash` usually resolves to when the hook runs.

## Behavior notes

- **No bypass.** There is no env var to skip the gate. Recorded markers are the only way through.
- **Fails open.** The gate allows the command when it errors, can't parse its input, or isn't inside a git repo.
- **Prose is ignored.** Heredoc bodies and multi-word quoted strings, such as commit messages and notes files,
  are blanked before classifying. Text handed to a shell (`bash -c`, `eval`, `sh <<EOF`, `| sh`) and command
  substitutions (`"$(gh pr create)"`) are still checked.
- **What is checked.** `gh pr create|new|ready` (global flags allowed), reviewer requests, `gh api`/`curl` REST
  writes to `pulls`, `requested_reviewers` and `ready_for_review`, un-draft PATCHes, the GraphQL
  `createPullRequest`/`requestReviews`/`markPullRequestReadyForReview` mutations, and GitHub MCP tools from any
  server whose name contains "github".
- **Which commit.** When a `gh pr create` names the PR's branch (`--head`/`-H`), or a `gh api` call sends
  `head=`, or the MCP call has a `head` field, the gate checks that branch's tip. It uses `origin/<branch>` when
  it exists, else the local branch. Otherwise it checks HEAD. `record-review.sh` records HEAD, so check that
  branch out before reviewing it.
- **Not gated.** `gh pr ready --undo` and `DELETE` calls, such as removing a requested reviewer, don't ship
  anything, so they pass. The exemption covers only that one command, not others chained with it.
- **Simple commands.** The gate splits a command line on `;`, `&&`, `||`, `|` and `&` outside quotes, and treats each
  `$( )` or backtick body as its own command, then classifies each one.
- **Honor system.** `record-review.sh` is pre-allowed so it doesn't prompt. The gate makes sure Claude is told to
  run the reviews, but it can't prove they ran.
- **Commit statuses.** Recording posts `review-gate/<review>` on HEAD through `gh` (repo from `origin`), so a
  ruleset can require the reviews before merge. Unpushed commits or a refused write leave the local marker in
  place; push and run `record-review.sh --publish`. If statuses can't be written at all, `--publish` posts one
  `<!-- review-gate {json} -->` comment on the branch's open PR. Turning that comment into statuses, and
  carrying statuses across "Update branch", takes repo-specific workflows that aren't part of this harness
  (job-hunter has them in `.github/`).
- **Shell.** The scripts are bash 3.2 compatible (macOS `/bin/bash`) and need `git` 2.31+ and `jq`.
