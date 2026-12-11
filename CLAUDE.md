# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Claude Code Workflow

### Planning and Documentation

When working on complex tasks that require planning:

1. **Store all plans in `.llm/plans/`**: Create detailed implementation plans, architecture decisions, and task breakdowns in markdown files within this directory.
2. **Plan naming convention**: Use descriptive names like `feature-name-plan.md`, `refactor-component-plan.md`, or `YYYY-MM-DD-task-description.md`.
3. **Version control**: Plans are tracked in git to maintain a history of decision-making and implementation approaches.
4. **Reference plans**: When executing tasks, reference the relevant plan document to maintain context and track progress.

The `.llm/plans/` directory serves as a knowledge base for:
- Feature implementation roadmaps
- Refactoring strategies
- Bug fix approaches
- Architecture decisions
- Complex debugging sessions

## Repository Overview

This is a macOS development environment setup and dotfiles repository. It automates the installation and configuration of development tools, shell customizations, and system settings for a new or existing Mac.

## Architecture

### Installation Flow

**Recommended: Dorothy CLI**

The primary interface is the `dorothy` CLI tool, which provides a modern command-line experience:

```bash
sh ./install-dorothy.sh          # Install dorothy globally
dorothy install --interactive    # Guided installation
dorothy update                   # Update everything
dorothy doctor                   # Check system health
```

**Legacy: Direct Scripts**

Alternatively, `run.sh` orchestrates the setup in this order:
1. XCode Command Line Tools (`install-xcode.sh`)
2. Homebrew and packages (`install-brew.sh`)
3. Git configuration (`config-git.sh`)
4. Zsh and Oh My Zsh (`install-zsh.sh`)
5. Dracula theme (`install-dracula.sh`)

### Directory Structure

- **`dorothy`**: Main CLI tool (installed globally via `install-dorothy.sh`)
  - Bash-based command-line interface with subcommand routing
  - Provides: install, update, sync, list, doctor, help, version
  - Features: interactive mode, dry-run, component selection, health checks
  - Wraps existing installation scripts with better UX

- **`install-dorothy.sh`**: Installer for Dorothy CLI (creates symlink in `/usr/local/bin`)

- **`dotfiles/`**: Source dotfiles that get symlinked to `$HOME`
  - `.zshrc` - Main Zsh configuration with lazy-loading patterns for performance
  - `.config/` - Application configs (starship, ripgrep, 1Password agent)
  - `.gitconfig` - Git configuration
  - `iterm2/` - iTerm2 preferences
  - `.claude/commands/job/` - Claude Code slash commands for job tracking (`/job:apply`, `/job:list`, `/job:status`, `/job:note`, `/job:stats`, `/job:search`, `/job:prep`)

- **`custom-zsh/`**: Modular Zsh functionality files sourced by Oh My Zsh
  - `aliases.zsh` - System, navigation, git, and development aliases
  - `development.zsh` - Package management utilities (npm/yarn/pnpm detection, `cleanpkgs`, `updatelibs`)
  - `git-tools.zsh` - Git helpers (`gccd`, `showgitbranch`, `getcommitcount`, etc.)
  - `system-tools.zsh` - System utilities (`cleansys`, `viewports`, `listhelpers`, `brew_installed`)
  - `utilities.zsh` - General helper functions
  - `styles.zsh` - Color definitions and theming
  - `history.zsh` - History configuration
  - `nerdtopia.zsh` - Nerd font and display utilities
  - `zsh-syntax-highlighting.zsh` - Syntax highlighting customization

- **`claude-harness/`**: Claude Code harnesses committed into other repos' `.claude/` (see `review-gate/`)

- **`claude-plugins/`**: Personal Claude Code plugin marketplace (`jdp-personal`, plugin `jdp`), kept outside `dotfiles/.claude/` so the per-file installer never links it
  - Opt-in only: `dorothy install claude-plugin` (or `bash install-claude-plugin.sh [--dry-run|--uninstall]`); never part of the default `all` install
  - Test without installing: `claude --plugin-dir claude-plugins/plugins/jdp`
  - See `claude-plugins/README.md`

- **`install-claude-plugin.sh`**: Idempotent installer/uninstaller for the `jdp` plugin (used by the `claude-plugin` component)

- **`ai/`**: AI tool configurations (MCP plugins for Claude Desktop)

- **`scripts/`**: macOS system preference automation

- **`shared.sh`**: Common bash utilities used across installation scripts
  - Color definitions (BLUE, GREEN, RED, YELLOW, etc.)
  - Logging functions (loginstall, loginfo, logsuccess, logerror)
  - Directory variables (DIR_ROOT, DIR_PROJECTS, ZSH_CUSTOM, etc.)
  - Utility functions (createdirsafely, gitclonesafely)

- **`env.sh`**: Environment variable definitions (sourced by `shared.sh`)

- **`DOROTHY.md`**: Comprehensive Dorothy CLI reference documentation

### Key Design Patterns

**Lazy Loading**: The `.zshrc` uses `zsh-lazyload` to defer initialization of heavy tools (pyenv, pnpm, java, kubernetes) until first use. This keeps shell startup fast.

**Modular Zsh Files**: Custom Zsh functionality is split into focused files under `custom-zsh/` rather than one monolithic config. These are automatically sourced by Oh My Zsh.

**Dotfile Management**: Dotfiles in `dotfiles/` are meant to be symlinked to `$HOME`, not copied. This allows easy version control of system configs.

**Package Manager Detection**: Functions like `getlocktype()` automatically detect whether a project uses npm, yarn, or pnpm by checking for lockfiles.

## Common Commands

### Dorothy CLI (Recommended)

```bash
# Installation
sh ./install-dorothy.sh                # Install Dorothy globally

# Setup & Installation
dorothy install                        # Full setup with confirmation
dorothy install --interactive          # Guided installation with prompts
dorothy install --dry-run              # Preview what would be installed
dorothy install brew zsh               # Install specific components
dorothy install --apps                 # Include GUI applications
dorothy install claude-plugin          # Opt in to the personal Claude plugin (never part of a full install)

# Maintenance
dorothy update                         # Update all tools
dorothy update --clean                 # Clean reinstall
dorothy sync                           # Sync dotfiles
dorothy doctor                         # Check system health
dorothy list                           # Show component status

# Help
dorothy help                           # General help
dorothy install --help                 # Command-specific help
```

### Direct Script Installation (Legacy)
```bash
# Run full setup (installs everything)
sh ./run.sh

# Run individual installers
sh ./install-xcode.sh
sh ./install-brew.sh true    # Pass 'true' to install apps
sh ./config-git.sh
sh ./install-zsh.sh
sh ./install-dracula.sh
```

### Development Helpers (from custom-zsh/)

```bash
# Clean and rebuild node_modules with auto-detected package manager
cleanpkgs [npm|yarn|pnpm]    # Auto-detects if not specified

# Update all projects, plugins, themes, and tools
updatelibs                   # Normal update
updatelibs clean             # Clean reinstall of all dependencies

# Make a directory (with parents) and cd into it
mkcd <dir>

# Kill whatever process is listening on a TCP port (complements viewports)
killport 3000

# Clone and cd into repo
gccd <git-repo-url>

# Show current branch for all repos in a directory
showgitbranch ~/projects

# Classify every local branch (gone/merged/squashed/local/stale/active) and prune
gitprune                     # Dry run
gitprune -i                  # fzf multi-select over all unprotected branches
gitprune -f                  # Delete gone + merged + squash-merged branches
gitprune -f -p 'pr-*'        # Delete every branch matching the glob, any label

# fetch --prune that first clears remote refs differing only by case (macOS lock collision)
gitfetch [git-fetch-args]

# System cleanup (caches, logs, docker, etc.)
cleansys

# List all custom helpers
listhelpers aliases          # Show all aliases
listhelpers functions        # Show all custom functions
listhelpers parameters       # Show all custom parameters

# View ports in use
viewports [TCP|UDP|*]

# Show Homebrew formula install times (newest first)
brew_installed
```

### Environment Variables (defined in env.sh)

- `DIR_ROOT` - User home directory root
- `DIR_PROJECTS` - `$DIR_ROOT/projects`
- `DIR_CONFIG` - `$DIR_ROOT/.config`
- `ZSH_CUSTOM` - `$DIR_ROOT/.oh-my-zsh/custom`
- `DIR_DRACULA` - Dracula theme directory
- `GITHUB_RAW` - Base URL for raw GitHub content

## Important Context

### Symlink Setup
The install scripts create symlinks from `dotfiles/` to `$HOME`. When modifying dotfiles, edit the source files in this repo's `dotfiles/` directory.

### Multi-Machine Support
The repository supports both Intel and Apple Silicon Macs via the `getmactype()` function. Homebrew paths are configured for Apple Silicon (`/opt/homebrew`).

### Custom Zsh Files Location
During `install-zsh.sh`, files from `custom-zsh/` are copied to `$ZSH_CUSTOM/` (typically `~/.oh-my-zsh/custom/`), where Oh My Zsh automatically sources them.

### Shell Navigation & Project Binaries
- **`CDPATH`** (`custom-zsh/aliases.zsh`) is set to `.:$PROJ_DIR:$HOME`, so `cd <repo-name>` jumps into any project under `~/projects` from anywhere. The leading `.` keeps normal relative `cd` taking precedence.
- **Project-local `node_modules/.bin`** (`custom-zsh/development.zsh`) is prepended to `PATH` as relative entries walking up 8 directory levels, so project binaries (`eslint`, `vitest`, `tsc`, ...) run directly without `npx`. The block is idempotent (guarded against duplicate entries on re-source).

### Login Agents Observability
Login tasks run as launchd LaunchAgents wrapped by `bin/run-agent <name> -- <cmd>`,
which stamps timing, captures exit code + duration, writes a last-run snapshot to
`~/.local/state/login-agents/<name>.json`, and appends a rotated log
(`<name>.log`, capped at 1 MB). Plists in `on-login/` are the source of truth and
exec the wrapper — never the script directly — so observability is uniform.

The `agents` CLI (`custom-zsh/login-agents.zsh`, `caff`-style) gives Docker-style views:
- `agents ps [--running]` — table of all defined agents: name, state, last-run, exit, runs, kind
- `agents logs [-f] <name>` — per-agent log (`-f` follows, like `docker logs -f`)
- `agents events <name>` — live `log stream` for the process
- `agents health <name>` — runs `on-login/health/<name>.sh` on demand
- `agents stats <name>` — `%cpu/%mem/etime` for a running daemon
- `agents restart <name>` — `launchctl kickstart -k`
- `agents inspect <name>` — raw state + resolved label/plist/health paths

Install/uninstall via `dorothy agents install|uninstall|list [name]` — it substitutes
the `__REPO__` placeholder in each plist with the absolute repo path, symlinks/materializes
into `~/Library/LaunchAgents/`, and `launchctl bootstrap`s. Agents are labeled
`com.jdp.agent.<name>`. Add a new agent: see `on-login/README.md`.

Standalone executables (e.g. `run-agent`) live in `bin/`, which is on `PATH`.

### Review Gate Harness (per repo)
`claude-harness/review-gate/` is the source copy of a Claude Code hook plus everything it depends on. The hook
blocks opening a PR, marking it ready, or requesting reviewers until staff-eng pre-flight, code-review and
`/security-review` are recorded for the commit going out (the PR's head branch tip, else HEAD).
`bin/install-review-gate <repo>` copies the hooks, the vendored skills (`/review-gate`, which runs all
three, plus `staff-eng-pre-flight`, `two-axis-code-review` and `pr-security-review`) and `.claude/rules/review-gate.md` into a repo's committed `.claude/` and merges
`settings.json`. Project cloud threads don't run repo hooks, so there the rule file is the only gate. Edit the
source here and re-run the installer, never a repo's copy. The exception is `.claude/staff-eng-antipatterns.md`:
each repo owns its catalog, edits it in place, and the installer leaves it alone. This repo's own `.claude/` is installed the same way.
`record-review.sh` also posts each review as a `review-gate/<review>` commit status (best effort); `--publish`
re-posts them after a push, or falls back to a PR comment when status writes are refused.
Ask Jess before installing it in any other repo. See `claude-harness/review-gate/README.md`.

### Performance Optimization
The `.zshrc` uses lazy loading for heavy tools. To profile shell startup:
```bash
ZPROF=true zsh    # Shows profiling output
```
