---
name: calendar-cleanup
description: "Delete or preview events from Google Calendar within a date range. Supports bulk and interactive modes with dry-run capability. Use when the user wants to clean up, declutter, purge, wipe, clear, or audit their calendar. Triggers on phrases like 'clean my calendar', 'delete meetings between X and Y', 'clear next month', 'calendar bankruptcy', or 'audit my meetings'."
install: mcp
---

# Calendar Cleanup

Delete or preview events from Google Calendar. Supports two modes:

- **Bulk mode** — delete all targeted events in one pass after confirmation
- **Interactive mode** — walk through each meeting individually

## Quick Reference

```
/calendar-cleanup                           # Interactive: prompts for options (preview only)
/calendar-cleanup --after 2025-06-01        # Preview events from June 1st forward
/calendar-cleanup --before 2025-07-01       # Preview events before July 1st
/calendar-cleanup --after 2025-06-01 --before 2025-07-01  # Preview between dates
/calendar-cleanup --next 30d                # Preview next 30 days
/calendar-cleanup --next 2w --delete        # DELETE events in next 2 weeks
/calendar-cleanup --after 2025-06-01 --delete --bulk      # DELETE in bulk mode
/calendar-cleanup --after 2025-06-01 --delete --interactive  # DELETE one-by-one
```

## Parameters

| Parameter | Description | Examples |
|-----------|-------------|----------|
| `--after DATE` | Include events starting on or after this date | `2025-06-01`, `tomorrow`, `next monday` |
| `--before DATE` | Include events before this date (exclusive) | `2025-07-01`, `end of month` |
| `--next DURATION` | Shorthand for "from now to X" | `30d`, `2w`, `3m`, `90 days` |
| `--delete` | **Required to delete.** Without this flag, only preview is shown. | — |
| `--calendar NAME` | Target a specific calendar (default: primary) | `Work`, `Personal` |
| `--bulk` | Skip interactive mode, use bulk confirmation (requires `--delete`) | — |
| `--interactive` | Force interactive mode, one event at a time (requires `--delete`) | — |

**Safety:** Default behavior is **dry-run** (preview only). You must explicitly pass `--delete` to remove any events.

**Date formats accepted:** ISO 8601 (`2025-06-15`), natural language (`next monday`, `end of quarter`, `tomorrow`), relative (`+7d`, `+2w`).

## Prerequisites

This skill requires a Google Calendar MCP server. Discover available tools by looking for tools ending in `__list_events`, `__delete_event`, `__list_calendars`. Common prefixes:

- `mcp__claude_ai_Google_Calendar__*`
- `mcp__google-calendar__*`

If no Google Calendar MCP is connected, stop and tell the user to connect one.

## Before Doing Anything

Calendar deletion is destructive and partially irreversible. Always state the blast radius before any deletion:

> Before I touch anything, here's what you should know:
> - **Default is preview-only.** Nothing gets deleted unless you add `--delete`.
> - Deleting events you **organized** sends cancellation emails to all attendees. There's no undo.
> - Deleting events you were **invited to** only removes them from your calendar — the organizer's copy stays.
>
> **Modes (all require `--delete` to actually delete):**
> 1. **Preview** (default) — I'll show exactly what would be deleted. Nothing changes.
> 2. **Bulk** (`--delete --bulk`) — Preview everything, you confirm once, I delete it all.
> 3. **Interactive** (`--delete --interactive`) — Review each meeting one at a time (keep/delete/skip).
>
> What's your date range?

## Date Range Resolution

Convert user input to ISO 8601 timestamps for the API:

| User says | Resolve to |
|-----------|------------|
| `--after tomorrow` | Start of tomorrow (00:00 local) |
| `--before end of month` | First day of next month (00:00) |
| `--next 30d` | Now to now + 30 days |
| `--after 2025-06-01 --before 2025-06-30` | June 1-29, 2025 |

**Important:** `--before` is exclusive — events starting exactly at that time are NOT included.

## Default Behavior (Preview / Dry-Run)

**This is the default.** When `--delete` is NOT specified:

1. Fetch all events in the date range
2. Display a summary:
   ```
   DRY RUN — No events will be deleted

   Date range: June 1, 2025 → June 30, 2025

   Found 47 events:
   • 12 you organized (cancellations WOULD be sent)
   • 35 you were invited to
   • 8 recurring series (23 total instances)

   Preview (first 15):
   [Jun 2, 10:00] Weekly standup — 8 attendees — recurring
   [Jun 2, 14:00] 1:1 with Alice — you organized
   [Jun 3, 09:00] Sprint planning — 12 attendees
   ...

   To proceed with deletion, add --delete flag
   ```

3. Do NOT delete anything
4. Offer to proceed: "Want me to add `--delete` and remove these?"

## Bulk Mode (requires `--delete`)

Flow: fetch → preview → confirm → delete → report

**Requires `--delete` flag.** Without it, only preview is shown.

### Preview

Show:
1. Total count of events
2. Breakdown: organized-by-user vs invited, recurring vs one-off
3. First 10-20 entries as examples
4. Count of cancellation notifications that would be sent

### Notification Level

When deleting, use `notificationLevel`:

- `NONE` (default for bulk) — no emails sent
- `EXTERNAL_ONLY` — only external attendees notified
- `ALL` — everyone gets cancellation

Ask the user which they want. Default to `NONE`: "This avoids spamming people with unexpected cancellations — you can message anyone who needs to know."

### Confirmation

Get explicit yes. If user hedges ("maybe", "I guess"), switch to interactive mode.

### Deletion

Delete events serially with small pauses to avoid rate limits. For recurring events, delete the parent series (the event with `recurrence` field) rather than individual instances — one call removes all future occurrences.

### Report

```
Deleted 47 events:
• 12 organized (no notifications sent)
• 35 invited
• 8 recurring series (23 instances removed)

Failed: 2
• "Q3 Planning" — permission denied (calendar owned by someone else)
• "Board Meeting" — already deleted

Would you like to retry the failed ones?
```

## Interactive Mode (requires `--delete`)

Flow: for each event → present context → ask action → act → next

**Requires `--delete` flag.** Without it, only preview is shown.

### Per-Event Display

```
[3/47] Wednesday Jun 4, 10:00–10:30 AM PT
Title:       Weekly product sync
Organizer:   alice@company.com (you were invited)
Attendees:   12 — alice, bob, carol, dave, … (+8 more)
Recurrence:  Every Wednesday (RRULE:FREQ=WEEKLY;BYDAY=WE)
Your RSVP:   Accepted
Description: "Weekly review of in-flight product work"
```

### Action Options

Use AskUserQuestion with these options:

- **Keep** — leave event alone, move to next
- **Delete this one** — delete just this instance
- **Delete whole series** — (only for recurring) delete parent series
- **Skip for now** — don't decide yet, move on
- **Delete + notify** — (only if you organized) send cancellation to attendees

Default `notificationLevel` to `NONE` unless user chooses "Delete + notify".

### Pacing

Show one event at a time. If user says "stop" or "I'm done", summarize progress and exit cleanly.

When you detect patterns (user declined same recurring meeting 4 times), suggest: "Want me to delete the rest of this series?"

## Recurring Events

- **Instance** — single occurrence (has `recurringEventId`). Deleting removes only that date.
- **Parent/Series** — event with `recurrence` field. Deleting removes all future instances.

In bulk mode, prefer series-level deletion. Show in preview: "This will delete 8 recurring series — for example 'Weekly standup' which has 23 future instances."

## Event Types

By default, include only `default` events. Optionally include:

- **Focus time** — user's protected blocks (usually shouldn't delete)
- **Out of office** — OOO blocks
- **Gmail events** — flight confirmations, reservations (usually shouldn't delete)

Ask before including non-default types: "I see you have 5 Focus Time blocks in this range. Include those too, or just meetings?"

## Error Handling

- **Rate limits (429)** — back off, retry once. If persistent, stop and report progress.
- **Permission errors** — skip, note in final report.
- **User changes mind mid-bulk** — stop immediately, report what's deleted. No undo exists.
- **MCP not connected** — stop before doing anything, tell user to connect Google Calendar MCP.

## What This Skill Does NOT Do

- **No auto-delete** — `--delete` flag is required. Default is always preview.
- **No undo** — once deleted, gone. Be explicit about this.
- **No bulk decline** — this deletes, not declines. For declining (keeps event on organizer's calendar, sets your RSVP to "declined"), use `respond_to_event` tool instead.
- **No content filtering** — if user says "delete all 1:1s", fetch candidates and confirm. Don't guess with title matching for destructive actions.

## Examples

### Clear next month except organized events

```
User: Clear my calendar for July but keep meetings I organized

Agent:
1. Resolve: --after 2025-07-01 --before 2025-08-01
2. Fetch events in range
3. Filter to only invited events (exclude where user is organizer)
4. Show preview (default behavior)
5. Ask user to confirm with --delete flag
6. If confirmed: --after 2025-07-01 --before 2025-08-01 --delete --bulk
7. Delete and report
```

### Preview what would be deleted

```
User: Show me what you'd delete if I cleared everything after tomorrow

Agent:
1. --after tomorrow (no --delete = preview only)
2. Fetch all events from tomorrow forward (default 90 days)
3. Display comprehensive preview
4. No deletion
5. Offer: "Want me to add --delete and remove these?"
```

### Delete a specific week

```
User: Delete all meetings June 9-13

Agent:
1. --after 2025-06-09 --before 2025-06-14 (preview first)
2. Fetch events in range
3. Show preview
4. User confirms deletion
5. --after 2025-06-09 --before 2025-06-14 --delete --bulk
6. Delete and report
```

## Closing Nicety

After completion, offer: "Want me to run this monthly so your calendar doesn't fill back up?" If yes, help schedule a recurring cleanup.
