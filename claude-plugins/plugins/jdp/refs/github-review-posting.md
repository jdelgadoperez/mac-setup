# GitHub Review Posting Rules

Rules for posting code reviews to GitHub PRs. Applies to any command or skill in this plugin that posts a review (inline comments + body + event).

## The atomic-posting rule

**Inline comments, the body, and the review event MUST post in a single API call.** Never post the body with one call and then add inline comments with another. The PR gets two separate "reviews" in its history, the inline comments land without context, and the event type gets associated only with whichever call carried it.

Use `POST /repos/{owner}/{repo}/pulls/{pull_number}/reviews` with the full payload:

```json
{
  "commit_id": "<head SHA>",
  "body": "<review summary>",
  "event": "REQUEST_CHANGES",
  "comments": [
    {"path": "src/foo.ts", "line": 42, "side": "RIGHT", "body": "..."}
  ]
}
```

Prefer `~/.claude/scripts/review-tool.py post` (shipped with mac-setup), which wraps this endpoint correctly, over a hand-rolled `gh api` call.

## Event derivation

The review event is derived, not asked:

| Selected findings include | Event |
|---------------------------|-------|
| Any `blocking` finding | `REQUEST_CHANGES` |
| Only `non-blocking` findings, or a bare approve | `APPROVE` verdict (handoff only, see below) |
| Explicit user override | Respect the user's choice, except that Claude still never posts an APPROVE |

Never post `COMMENT`. It is ambiguous. Every review should either approve or request changes.

**Claude never posts an APPROVE, on any surface.** This is a personal rule: the final approval is always a human click. When the verdict is APPROVE, Claude prints the ready-to-run `gh pr review --approve` (or `review-tool.py post`) command for the user to review and run, and does not ask whether to post it. Nothing (a go-ahead, "looks good", plan-mode exit, auto mode) changes this. REQUEST_CHANGES posts and `repost` (comment re-anchoring) are unaffected.

## Pre-post checklist (in order)

1. **Verify commit freshness.** Fetch the current `headRefOid` via `gh pr view <n> --repo <owner>/<repo> --json headRefOid`. If it differs from the sidecar's recorded `commit_id`, warn the user and require explicit opt-in before posting, since inline comments may land on wrong lines.

2. **Run `resolve-lines`.** Pipe `gh pr diff` through `~/.claude/scripts/review-tool.py resolve-lines --sidecar <path>` to correct line numbers against the current diff. Any comment whose file isn't in the diff (`???` marker) must be dropped, not posted blind.

3. **Show the dry-run payload.** Use `review-tool.py post --dry-run` so the user sees what GitHub will receive.

4. **Confirmation gate (REQUEST_CHANGES only).** Display a structured summary via `AskUserQuestion` with the review event, inline count, and body size. Posting is an externally visible mutation, so ask for one explicit opt-in per session.

5. **APPROVE handoff, no confirmation gate.** If the derived event is `APPROVE`, skip step 4: there is no post Claude can make, so there is no decision to confirm. Hand the user the ready-to-run command directly instead of asking "should I post the approve?".

6. **Post with `--yes`.** For `REQUEST_CHANGES`, after confirmation, call `review-tool.py post --yes`. Each PR posts independently, so parallelize across PRs.

7. **Report posted URLs.** Print the PR URL for each posted review so the user can verify.

## What NOT to do

| Anti-pattern | Correct pattern |
|--------------|-----------------|
| Post body first, then add comments in a loop | Single atomic API call with body, comments, and event together |
| Skip `resolve-lines` when the diff is "simple" | Always run it; diff hunks truncate, and wrong plus confident is worse than slow |
| Use `gh pr review --comment` for approval | Hand the user the `--approve` command; use `--request-changes` for blocking. `--comment` leaves PR state unchanged. |
| Re-prompt the user between dry-run and post | One confirmation gate covers the actual post |
| Post without verifying commit freshness | Verify first; stale reviews land inline comments on wrong lines |
| Paste raw diff content into a comment body | Cite file:line; reviewers already have the diff |
| Ask the user whether to post an APPROVE | Emit the ready-to-run command directly; the answer can never change the outcome |
| Downgrade an APPROVE to a `COMMENT` review | Hand over the approve command; `COMMENT` is banned and misrepresents the verdict |

## Consumers

- `commands/review/pr.md`, `commands/review/re-review-pr.md`, `commands/review/prs.md` (single, re-review, and batch PR reviews)
- `commands/review/clear-bots.md` (per-thread replies via GraphQL, a different API shape with the same atomic principle)
- `skills/review-prs/SKILL.md` (batch review posting)
- `skills/code-review-core/SKILL.md` (produces the sidecar that the posting callers consume)
