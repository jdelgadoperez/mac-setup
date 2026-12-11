# Personal Claude Code plugin (`jdp`)

A personal Claude Code plugin, published through a local marketplace named `jdp-personal`.
It is the employer-free counterpart of a separate work plugin: the two are intentionally
independent, evolve on their own, and have no sync tooling between them. The plugin is named
`jdp` (commands appear as `/jdp:review:pr`) so it can sit next to a differently named plugin
without colliding.

It lives here, outside `dotfiles/.claude/`, on purpose. `install-claude-config.sh` links every
file under `dotfiles/.claude/` into `~/.claude/` on every machine; anything in this directory
is only installed when you opt in.

## Contents

```
claude-plugins/
├── .claude-plugin/marketplace.json     # marketplace "jdp-personal"
└── plugins/jdp/
    ├── .claude-plugin/plugin.json      # plugin "jdp"
    ├── hooks/                          # git-destructive-guard (blocks destructive git commands)
    ├── commands/
    │   ├── compact-prep.md             # /jdp:compact-prep
    │   ├── prewalk.md                  # /jdp:prewalk
    │   ├── prompt/shape.md             # /jdp:prompt:shape
    │   └── review/                     # /jdp:review:{pr,prs,re-review-pr,self-review,
    │                                   #   architecture,clear-bots,address-feedback}
    ├── skills/
    │   ├── calendar-cleanup/
    │   ├── code-review-core/
    │   ├── github-pr-utils/
    │   ├── review-prs/
    │   └── send-mail/
    └── scripts/                        # gh plumbing used by the review commands
```

Only the git-destructive-guard hook is wired in `hooks.json`. The other default hooks already
ship in `dotfiles/.claude/hooks`, so they are not duplicated here.

## Install (opt-in)

Nothing installs this by default; `dorothy install` (the full setup) skips it.

```bash
dorothy install claude-plugin              # via dorothy
dorothy install claude-plugin --dry-run    # preview the commands
bash install-claude-plugin.sh              # or run the installer directly
bash install-claude-plugin.sh --dry-run    # print the commands, change nothing
```

The installer is idempotent. It runs `claude plugin marketplace add <repo>/claude-plugins`
and `claude plugin install jdp@jdp-personal --scope user`, skipping whichever is already done.
If the `claude` CLI is missing it warns and exits cleanly.

## Uninstall

```bash
bash install-claude-plugin.sh --uninstall
```

This runs `claude plugin uninstall jdp@jdp-personal` and then
`claude plugin marketplace remove jdp-personal`.

## Configuration it reads

All keys are optional; each has a documented fallback.

`~/.claude/config/github-project-config.json`

| Key | Used for |
|-----|----------|
| `.org` | Restricts the batch review commands to one GitHub org; without it no org filter applies |
| `.botLogins` | Bot accounts the review tooling and `clear-bots` treat as automated; falls back to a built-in list |
| `.defaultReviewers` | Reviewer conventions consulted by `address-feedback` |
| `.userGithubHandle` | Default reviewer for the diff-since-last-review script |

`~/.claude/config/send-mail.conf`

| Key | Used for |
|-----|----------|
| `EMAIL_TO=` | Default recipient for the `send-mail` skill; with no recipient argument and no `EMAIL_TO`, it exits with an error |

## Test without installing

Load the plugin for a single session straight from the working tree:

```bash
claude --plugin-dir claude-plugins/plugins/jdp
```

Then check that `/jdp:review:pr` resolves. To validate the manifests:

```bash
claude plugin validate claude-plugins
claude plugin validate claude-plugins/plugins/jdp
```
