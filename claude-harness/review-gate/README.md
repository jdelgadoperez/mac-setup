# Review gate

A per-repo Claude Code harness. Claude can't open a PR, mark one ready, or request reviewers until these three
reviews have been recorded for the current HEAD:

| Review | How Claude runs it |
|--------|--------------------|
| `staff-eng-pre-flight` | the `staff-eng-pre-flight` skill (records itself on READY) |
| `code-review` | `/mattpocock-skills:code-review` against the merge-base with the default branch |
| `security-review` | `/security-review` |

A plain `git push` only gets a reminder. The harness is committed into each repo's `.claude/`, so cloud sessions
(Claude Code on the web) get it as well as local ones. Your user-level `~/.claude` doesn't need it.

## Files

| File | Installed as | Role |
|------|--------------|------|
| `review-gate.sh` | `.claude/hooks/review-gate.sh` | PreToolUse hook for `Bash` and GitHub MCP tools |
| `record-review.sh` | `.claude/hooks/record-review.sh` | `record-review.sh <review> "<verdict>"` writes a marker for HEAD |
| `settings.fragment.json` | merged into `.claude/settings.json` | Hook entry, recorder permission, `mattpocock-skills` plugin |
| `review-gate.test.sh` | not installed | Tests for the gate, recorder and installer |

Markers live in `<git-common-dir>/review-gate/<review>/<sha>`. They are never committed, and all worktrees share
them. A new commit has a new SHA, so it needs all three reviews again. The skill's own
`~/.claude/.staff-preflight/<sha>.done` sentinel also counts for `staff-eng-pre-flight`.

## Install or update a repo

```bash
install-review-gate --dry-run ~/projects/<repo>   # show the settings.json diff
install-review-gate ~/projects/<repo>             # copy scripts, merge settings
```

The installer merges into existing settings and replaces any older review-gate entry, so running it again
upgrades the repo. Commit the result in that repo. Edit the scripts here, never a repo's copy.

## Test

```bash
bash claude-harness/review-gate/review-gate.test.sh
```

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
- **Which commit.** When the command names the PR's branch (`--head`/`-H`, `-f head=`, the MCP `head` field) and
  that branch exists locally or on `origin`, its tip is what must be reviewed. Otherwise HEAD is.
- **Honor system.** `record-review.sh` is pre-allowed so it doesn't prompt. The gate makes sure Claude is told to
  run the reviews, but it can't prove they ran.
- **Shell.** The scripts are bash 3.2 compatible (macOS `/bin/bash`) and need `git` 2.31+ and `jq`.
