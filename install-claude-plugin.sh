#!/bin/bash
# install-claude-plugin.sh — opt-in install of the personal "jdp" Claude Code plugin
#
# The plugin lives in claude-plugins/ (marketplace "jdp-personal", plugin "jdp"),
# deliberately OUTSIDE dotfiles/.claude/ so install-claude-config.sh never links
# it. It is only installed when this script runs, either directly or through
# `dorothy install claude-plugin`.
#
# Idempotent: an already-added marketplace and an already-installed plugin are
# skipped.
#
# Flags:
#   --dry-run     Print the commands that would run, change nothing
#   --uninstall   Uninstall the plugin, then remove the marketplace
#   -h, --help    Show this help

set -e
set -o pipefail

# CDPATH= : cd echoes the resolved dir when it uses CDPATH, which would be
# captured by $( ) and double the path.
SCRIPT_DIR="$(CDPATH= cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/shared.sh"

MARKETPLACE_NAME="jdp-personal"
PLUGIN_NAME="jdp"
PLUGIN_ID="$PLUGIN_NAME@$MARKETPLACE_NAME"
MARKETPLACE_DIR="$SCRIPT_DIR/claude-plugins"

DRY_RUN=false
UNINSTALL=false

show_usage() {
  sed -n '2,15p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

for arg in "$@"; do
  case "$arg" in
    --dry-run)   DRY_RUN=true ;;
    --uninstall) UNINSTALL=true ;;
    -h|--help)   show_usage; exit 0 ;;
    *)
      printf "${RED}Error:${NC} unknown option: %s\n" "$arg" >&2
      show_usage >&2
      exit 1
      ;;
  esac
done

if ! command -v claude &> /dev/null; then
  printf "${YELLOW}Warning:${NC} claude CLI not found — install it via Homebrew or npm first\n"
  printf "  brew install claude\n"
  printf "Skipping personal Claude plugin; re-run this script once claude is installed.\n"
  exit 0
fi

# Runs a claude command, or only prints it under --dry-run.
run_claude() {
  if [ "$DRY_RUN" = "true" ]; then
    printf "${YELLOW}[DRY-RUN]${NC} claude %s\n" "$*"
  else
    claude "$@"
  fi
}

marketplace_is_added() {
  local listing
  listing="$(claude plugin marketplace list 2>/dev/null || true)"
  grep -q "$MARKETPLACE_NAME" <<< "$listing"
}

plugin_is_installed() {
  local listing
  listing="$(claude plugin list 2>/dev/null || true)"
  grep -q "$PLUGIN_ID" <<< "$listing"
}

if [ "$UNINSTALL" = "true" ]; then
  loginstall "Personal Claude plugin ($PLUGIN_ID) — uninstall"

  if [ "$DRY_RUN" = "true" ] || plugin_is_installed; then
    run_claude plugin uninstall "$PLUGIN_ID"
  else
    loginfo "Plugin not installed: $PLUGIN_ID"
  fi

  if [ "$DRY_RUN" = "true" ] || marketplace_is_added; then
    run_claude plugin marketplace remove "$MARKETPLACE_NAME"
  else
    loginfo "Marketplace not added: $MARKETPLACE_NAME"
  fi
  exit 0
fi

loginstall "Personal Claude plugin ($PLUGIN_ID)"

if [ ! -d "$MARKETPLACE_DIR" ]; then
  logerror "Marketplace directory not found: $MARKETPLACE_DIR"
  exit 1
fi

if [ "$DRY_RUN" != "true" ] && marketplace_is_added; then
  loginfo "Marketplace already added: $MARKETPLACE_NAME"
else
  run_claude plugin marketplace add "$MARKETPLACE_DIR"
fi

if [ "$DRY_RUN" != "true" ] && plugin_is_installed; then
  loginfo "Plugin already installed: $PLUGIN_ID"
else
  run_claude plugin install "$PLUGIN_ID" --scope user
fi

if [ "$DRY_RUN" = "true" ]; then
  printf "${YELLOW}[DRY-RUN]${NC} No changes made.\n"
else
  logsuccess "Personal Claude plugin ready. Uninstall with: bash install-claude-plugin.sh --uninstall"
fi
