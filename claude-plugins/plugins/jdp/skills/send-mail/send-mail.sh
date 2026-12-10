#!/bin/bash
# send-mail.sh — send an email from your default macOS Mail.app account (token-free).
#
# Uses AppleScript via `osascript` to drive Mail.app, so the message is sent from
# your configured default account — mail to yourself arrives as from-you-to-you.
# No SMTP/API setup.
#
# Usage: send-mail.sh "<subject>" "<body>" [recipient]
#   recipient defaults to EMAIL_TO from ~/.claude/config/send-mail.conf; with neither, it exits with an error.
#
# Args are passed to AppleScript via `on run argv` (NOT interpolated into the script),
# so subjects/bodies containing quotes, newlines, or ';' are safe.
set -euo pipefail

SUBJECT="${1:?usage: send-mail.sh <subject> <body> [recipient]}"
BODY="${2:?usage: send-mail.sh <subject> <body> [recipient]}"

# Resolve the default recipient from notify-config EMAIL_TO. No hardcoded fallback.
NOTIFY_CONF="$HOME/.claude/config/send-mail.conf"
DEFAULT_TO=""
[ -f "$NOTIFY_CONF" ] && DEFAULT_TO="$(. "$NOTIFY_CONF" 2>/dev/null; echo "${EMAIL_TO:-}")"
TO="${3:-${DEFAULT_TO:?no recipient: pass one, or set EMAIL_TO in ~/.claude/config/send-mail.conf}}"

if ! osascript - "$TO" "$SUBJECT" "$BODY" >/dev/null 2>&1 <<'OSA'
on run argv
  tell application "Mail"
    set msg to make new outgoing message with properties {subject:(item 2 of argv), content:(item 3 of argv), visible:false}
    tell msg to make new to recipient at end of to recipients with properties {address:(item 1 of argv)}
    send msg
  end tell
end run
OSA
then
  echo "FAILED to send via Mail.app." >&2
  echo "  Check: (1) Mail.app has an account configured (it's the sender)," >&2
  echo "         (2) Automation is allowed — System Settings → Privacy & Security →" >&2
  echo "             Automation → your terminal → enable Mail." >&2
  exit 1
fi

echo "Sent: \"$SUBJECT\" → $TO"
