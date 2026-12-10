#!/usr/bin/env bash
# PreToolUse hook: blocks destructive/non-reversible git operations.
# Paired with Bash(git:*) and Bash(gh:*) in the permissions allow list,
# this acts as a guardrail — safe commands auto-approve, dangerous ones
# are blocked and require the user to run them manually.

INPUT=$(cat)
TOOL=$(echo "$INPUT" | jq -r '.tool_name // empty')
[ "$TOOL" != "Bash" ] && exit 0

CMD=$(echo "$INPUT" | jq -r '.tool_input.command // empty')

# `git` plus any global options (--no-pager, -c key=value, a directory flag,
# --git-dir, --work-tree) so they cannot be used to slip a subcommand past the
# patterns below.
git_command='git(\s+(-c\s+\S+|-[C]\s+\S+|--(git-dir|work-tree|namespace)(=|\s+)\S+|--[a-z-]+(=\S+)?|-[pP]))*\s+'

# The rest of the same shell command: stops at ; & | so a flag in a later chained command
# (`&& rm -f x`, `; echo "$(date +%H:%M)"`) is never read as this git subcommand's flag.
same_cmd='[^;&|]*'

# Only inspect git commands (not gh)
command_start='(^|[;&|(]|\$\()\s*([A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(sudo\s+)?'
if echo "$CMD" | grep -qE "${command_start}git\s"; then

  # Force push (--force, -f as push flag, --force-with-lease)
  if echo "$CMD" | grep -qE "${git_command}push\b${same_cmd}(\s--force\b|\s-[a-zA-Z]*f[a-zA-Z]*(\s|$)|\s--force-with-lease\b|\s\+\S)"; then
    echo '{"decision":"block","reason":"Blocked: git push --force is destructive. Run manually if intended."}'
    exit 0
  fi

  # Hard reset
  if echo "$CMD" | grep -qE "${git_command}reset\b${same_cmd}\s--hard\b"; then
    echo '{"decision":"block","reason":"Blocked: git reset --hard discards uncommitted work. Run manually if intended."}'
    exit 0
  fi

  # Clean with -f or --force (force delete untracked files)
  if echo "$CMD" | grep -qE "${git_command}clean\b${same_cmd}\s(-[a-zA-Z]*f[a-zA-Z]*|--force)(\s|$)"; then
    echo '{"decision":"block","reason":"Blocked: git clean -f deletes untracked files. Run manually if intended."}'
    exit 0
  fi

  # Force delete branch: -D, or a delete flag combined with a force flag in any form or order
  branch_delete_flag='(--delete|-[a-zA-Z]*d[a-zA-Z]*)'
  branch_force_flag='(--force|-[a-zA-Z]*f[a-zA-Z]*)'
  if echo "$CMD" | grep -qE "${git_command}branch\b${same_cmd}(\s-[a-zA-Z]*D[a-zA-Z]*(\s|$)|\s-[a-zA-Z]*(d[a-zA-Z]*f|f[a-zA-Z]*d)[a-zA-Z]*(\s|$)|\s${branch_delete_flag}(\s${same_cmd})?\s${branch_force_flag}(\s|$)|\s${branch_force_flag}(\s${same_cmd})?\s${branch_delete_flag}(\s|$))"; then
    echo '{"decision":"block","reason":"Blocked: git branch -D force-deletes a branch. Use -d for safe delete, or run manually."}'
    exit 0
  fi

  # Checkout that discards changes (checkout -- . or checkout .)
  if echo "$CMD" | grep -qE "${git_command}checkout\b${same_cmd}(\s--\s+\.|\s+\.)\s*($|[;&|])"; then
    echo '{"decision":"block","reason":"Blocked: git checkout . discards uncommitted changes. Run manually if intended."}'
    exit 0
  fi

  # Restore that discards changes (restore . or restore --staged .)
  if echo "$CMD" | grep -qE "${git_command}restore\b${same_cmd}\s\.\s*($|[;&|])"; then
    echo '{"decision":"block","reason":"Blocked: git restore . discards changes. Run manually if intended."}'
    exit 0
  fi

fi

exit 0
