---
name: send-mail
description: Use when the user asks to email or send mail to themselves (or a recipient) from their own account — "email me this", "send this to my inbox", "mail myself a note/reminder/draft", "shoot me an email". macOS + Mail.app.
---

# send-mail

## Overview
Send an email from your default macOS **Mail.app** account via AppleScript — token-free, no SMTP or API setup. Because it drives your configured account, mail to yourself arrives **from you, to you**.
## When to use
- "email me …", "send this to my inbox", "mail myself …", "shoot me an email with …"
- Sending notes, reminders, drafts, summaries, or command output to yourself
- Any quick from-me-to-me email on this Mac

**Not for:** bulk/external campaigns, attachments, HTML bodies, or multiple recipients — this is plain-text, single-recipient.

## Usage
Run the bundled script — **do NOT hand-roll the AppleScript** (the `make new to recipient` syntax is easy to get subtly wrong):

```bash
${CLAUDE_PLUGIN_ROOT}/skills/send-mail/send-mail.sh "<subject>" "<body>" [recipient]
```

- **recipient is optional** → defaults to `EMAIL_TO` in `~/.claude/config/send-mail.conf`. There is no other fallback: with no 3rd arg and no `EMAIL_TO`, the script exits with an error. Pass a 3rd arg to send elsewhere, or when `EMAIL_TO` isn't set.
- **Multi-line body:** pass a normal string with embedded newlines.
- Prints `Sent: "<subject>" → <recipient>` on success; exits non-zero with a diagnostic on failure.

## Requirements / gotchas
- **Mail.app must have an account configured** — it is the sender; `osascript` uses the default account, which is what makes the mail "from you."
- **Automation permission (one-time):** the first send may trigger a macOS prompt — System Settings → Privacy & Security → **Automation** → allow your terminal/Claude to control **Mail**. A silent failure usually means this grant is missing.
- Sends **immediately** (not a draft). Confirm in Mail's **Sent** mailbox.

## Common mistakes
| Mistake | Fix |
|---|---|
| Reconstructing the AppleScript inline | Call the script — args go via `on run argv`, so quotes/newlines are safe |
| Looking for SMTP creds / an API token | None needed; it drives Mail.app |
| Empty subject or body | Both are required. Recipient is optional only when `EMAIL_TO` is set |
| "no recipient" error | Pass a recipient as the 3rd arg, or set `EMAIL_TO` in `~/.claude/config/send-mail.conf` |
| "Nothing happened" | Almost always the Automation permission grant — see gotchas |
