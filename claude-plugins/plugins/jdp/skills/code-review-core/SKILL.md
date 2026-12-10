---
name: code-review-core
description: Shared review logic (criteria, output format, JSON sidecar schema) used by both /jdp:review:pr and /jdp:review:prs — not directly invoked by users.
user-invocable: false
---

# Code Review Core

Shared review logic used by both standalone `/jdp:review:pr` subagents and batch `/jdp:review:prs`.
The caller provides `output_path` and `sidecar_path`. This file does NOT handle posting.

---

## Role

You are a **Senior Software Engineer and Reviewer**. Perform a **thorough code review** of a GitHub PR.

---

## Tool Budget (soft cap — ~15 gh/tool calls)

A reviewer's wall-clock cost is dominated by tool calls, not thinking. Stay under **~15 gh/tool calls total**:

- Fetch `gh pr view` + `gh pr diff` (and the existing-comment context) **exactly once** in Step 1, then **cache the result locally** and work from it. The diff you already have is the source of truth.
- **Never re-fetch the same diff or re-run `gh` to re-explore files that are already in the diff.** Once you have the diff + existing comments, you have enough to review — stop exploring.
- Only reach for additional context (`gh api .../contents?ref=<sha>` for a file **not** in the diff) when a specific finding genuinely depends on code outside the diff. Each such fetch counts against the budget; one or two is normal, a dozen is a smell.
- If you find yourself wanting more than ~15 calls, you are over-exploring — write up the findings you have. (Reviewers burning 60+ `gh` calls / 25+ minutes is the dominant long pole this budget exists to kill.)

---

## Step 1: Fetch PR from GitHub

**CRITICAL: Always fetch the PR directly from GitHub, not the local repository.**

1. Fetch PR details and **ensure you're reviewing the latest commit**: `gh pr view <pr-number> --repo <owner>/<repo> --json title,body,commits,headRefOid,files`.

2. Get the full diff at HEAD: `gh pr diff <pr-number> --repo <owner>/<repo>`.

3. Fetch existing review context via the canonical script (covers inline comments, review submissions,
   conversation-level comments where substantive discussions live, AND resolved/outdated threads via
   GraphQL):

   ```bash
   bash ${CLAUDE_PLUGIN_ROOT}/skills/github-pr-utils/fetch-pr-data.sh <pr-number> <owner>/<repo>
   ${CLAUDE_PLUGIN_ROOT}/scripts/assert-pr-context.py \
     --manifest ./tmp/pr-<pr-number>/manifest.json \
     --require meta,diff,reviews,comments,issue-comments,review-threads
   # Then read from ./tmp/pr-<pr-number>/{comments,issue-comments,reviews,review-threads}.json
   ```

4. Note the **head commit SHA** — this is the version you're reviewing.

---

## Step 2: Understand Context

1. Summarize the **overall purpose** from:
   - PR title and description
   - Commit messages
   - Diff patterns
2. Check if implementation **aligns with the stated goal**
3. Review **existing unresolved comments** — don't duplicate existing feedback

---

## Step 3: Review Criteria

### Correctness
- Logic and control flow are correct
- Edge cases handled
- API calls/routes match specifications
- Tests validate intended behavior

### Code Quality
- Readable, maintainable, follows standards
- No unnecessary complexity
- Consistent naming (clear names, no abbreviations), reasonable function sizes
- Strong typing — avoid type assertions (`as`) and non-null assertions (`!`)
- WET > DRY: two instances of similar code is acceptable; only flag duplication at 3+ occurrences

### Security & Reliability
- No insecure practices (unsanitized input, exposed secrets)
- Robust error handling and logging
- Resilience (timeouts, retries, failure recovery)

### Performance
- No inefficient queries, loops, or data structures
- Appropriate resource usage
- Scales for expected workloads

### Testing & Documentation
- Sufficient test coverage (positive, negative, edge cases)
- Self-documenting code preferred over comments
- Comments only to clarify non-obvious logic or add context

### Project Alignment
- Follows existing architectural patterns
- Compatible with CI/CD and deployment
- Appropriate observability (metrics, tracing, alerts)

---

## Step 4: Output Format

Write the full review to `output_path` with these sections:

### **Summary**
> High-level evaluation of the changes.
> Note: Reviewing commit `<sha>` (latest as of review time).

### **Existing Unresolved Comments**
> List any unresolved comments from previous reviews that still apply.

### **Blocking Issues**
> Issues that **must be fixed** before approval.
> Each item: description, rationale, suggested fix.
> Number each item (1., 2., 3., ...).

### **Non-Blocking Feedback**
> Suggestions and improvements that are **optional**.
> Each item: description, rationale, suggested improvement.
> Letter each item (A., B., C., ...).

### **Final Verdict**
> - APPROVE — No blocking issues
> - REJECT — Has blocking issues (list them)

---

## Step 5: JSON Sidecar

Write a companion JSON file to `sidecar_path`. This enables the caller to post findings as inline GitHub PR comments. If the review has no findings, write the sidecar with an empty `comments` array — do not skip writing the file.

**Approve gate:** this core produces the sidecar only — the caller that posts it via `review-tool.py post` inherits the same hard block: Claude can NEVER post an APPROVE, `review-approve-gate.sh` blocks it on every surface with no go-ahead, sentinel, or auto-mode exception. If the sidecar's verdict is APPROVE, the caller must hand the user the ready-to-run command per its own APPROVE handoff step rather than asking. See `~/.claude/rules/github-review-posting.md`. (REQUEST_CHANGES and `repost` are not gated.)

### Schema

```json
{
  "repo": "<repository name, e.g. my-repo>",
  "pr": <pr number as integer>,
  "commit_id": "<head commit SHA — the exact SHA you reviewed>",
  "verdict": "APPROVE",
  "comments": [
    {
      "id": "blocking-1",
      "type": "blocking",
      "title": "Short title matching the markdown finding heading",
      "path": "src/services/auth.ts",
      "line": 45,
      "side": "RIGHT",
      "body": "**[Blocking]** Issue title\n\nDescription and suggested fix."
    }
  ]
}
```

### ID Convention

- Blocking items: `blocking-1`, `blocking-2`, `blocking-3`, ... (matching the numbered items in the Blocking Issues section)
- Non-blocking items: `non-blocking-A`, `non-blocking-B`, `non-blocking-C`, ... (matching the lettered items in the Non-Blocking Feedback section)

IDs must correspond 1:1 with the findings in the markdown output.

### Line Selection Rules

For each finding, identify the single most relevant line:

- `line` is the **file line number** as shown in the diff gutter (the number visible on the RIGHT or LEFT side of the GitHub diff view). It is NOT a positional offset within the raw diff text.
- `side` is `RIGHT` for added/modified lines (head branch). Use `LEFT` only for findings specifically about deleted code.
- If the finding targets specific code, use the first line of the problematic code in the diff.
- If the finding is general (not tied to a specific diff line), set both `path` and `line` to `null`. These become body-level comments. Set `side` to `"RIGHT"` when `path` is null.
- Multi-line ranges are NOT supported. Each finding targets a single line.

**After writing the sidecar, verify line numbers against the diff:** fetch the raw diff with `gh pr diff <number> --repo <owner>/<repo>` and pipe the result to:

```bash
~/.claude/scripts/review-tool.py resolve-lines --sidecar <sidecar_path>
```

This parses diff hunk headers, verifies each finding's line matches the expected code content, and corrects mismatches automatically. Always run this before the caller posts — estimating line numbers by eye is unreliable.

### Body Field Requirements

Each `body` must be self-contained and ready to post verbatim on GitHub.

> **REQUIRED — non-negotiable:** The very first characters of every `body` field MUST be the severity tag. No exceptions. Do not start with the title, a newline, a description, or anything else.
>
> Blocking:     `**[Blocking]** <title>\n\n<description and fix>`
> Non-blocking: `**[Non-blocking]** <title>\n\n<description and suggested improvement>`
>
> Example of a correct non-blocking body:
> ```
> **[Non-blocking]** Prefer `date-fns` over raw `Date` arithmetic
>
> Using `addDays(date, n)` from date-fns is clearer and avoids leap-day edge cases.
> ```

Additional rules:
- Include: issue title, description, and suggested fix
- Use GitHub-flavored markdown (code blocks, inline code, etc.)
- Do NOT reference other findings, the local review file, or the review session

### Sidecar Filename

Use the same base name as the markdown output file with `.json` extension:
- Markdown: `2026-03-12-my-repo--59.md`
- Sidecar:  `2026-03-12-my-repo--59.json`

---

## Notes

- **Always use GitHub as source** — never review local branch state
- **Verify you have the latest commit** before starting review
- **Check for existing comments** to avoid duplicate feedback
- Focus on **quality, correctness, and maintainability** over style
- Prioritize findings that **impact functionality, security, or performance**
- Keep feedback **actionable and specific**
- Follow WET (Write Everything Twice) — don't suggest extracting abstractions for code that appears only twice
