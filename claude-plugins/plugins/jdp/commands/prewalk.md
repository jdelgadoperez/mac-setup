---
description: Cost-saving task kickoff — explore deeply on the frontier model, capture the plan as a TODO list, then stop after the first edit so you can /model-swap to a cheaper model and grind the rest in the same session. Pass `continue` after swapping to resume.
argument-hint: "[continue] <task description>"
---

# Prewalk

Approximates Stencil's `/prewalk` technique inside Claude Code: hand off a *trajectory*, not a plan. The expensive model explores until it's confident enough to make one real edit; then a cheaper model — in the **same session**, so it inherits the raw exploration context, not a lossy plan summary — finishes the todo list. Source: [stencil.so/blog/prewalk](https://stencil.so/blog/prewalk).

Thin, self-contained command. No skill delegation, no subagent dispatch, no external calls.

## Why same-session (not a subagent)

The entire saving comes from the cheap model inheriting the frontier model's *actual* exploration — files read, code paths traced, wrong approaches ruled out — with zero re-reads. A subagent or Agent Team starts with a fresh context window and would re-pay that read cost, collapsing this back into an ordinary `/plan`. So for this command specifically, do NOT delegate to a Sonnet subagent even if a standing directive says to — the `/model` swap in the same session IS the delegation, and it's strictly cheaper here.

## Two phases

`$ARGUMENTS` selects the phase:

- **No leading `continue`** → **Kickoff phase.** The rest of `$ARGUMENTS` is the task.
- **Leading `continue`** → **Handoff phase.** Run this *after* the user has swapped to the cheaper model with `/model`.

---

## Kickoff phase

The task is: **$ARGUMENTS**

Do the following, in order:

1. **Explore thoroughly before writing any code.** Read every file you need, trace the relevant code paths, and rule out wrong approaches. Spend real effort here — this is the phase the expensive model is worth paying for.
2. **Do not narrate the plan as prose.** Once you are genuinely confident in the approach, initialize a TODO list of **at most ~10 concrete, checkable items** (fewer is better — resist padding it out). Each item must include its own validation step (the test/check that proves that item is done).
3. **Make your FIRST edit only.** The first edit is the point at which you were confident enough to act — that single successful, valid move becomes the in-context example the cheap model picks up from.
4. **Then stop.** After that one edit lands, do not continue. Print exactly:

   > **First edit complete — ready to hand off.** Run `/model` to switch to a cheaper model (e.g. Sonnet), then run `/prewalk continue` to resume from the todo list.

   Do not make any further edits until told to continue.

If the task turns out to be trivial enough that a first edit *is* the whole task, say so instead of manufacturing a todo list — prewalk only pays off when there's a real trajectory left to hand off.

---

## Handoff phase (`continue`)

You are now (presumably) running on the cheaper model after a `/model` swap. Continue working through the existing todo list:

- Pick up from the last edit and keep going — implement each remaining item, run its validation step, and check the item off as you complete it.
- Do **not** re-explore from scratch or re-read files already covered in the exploration turns above — that context is still in this session; use it.
- Do **not** restate or re-derive the plan. The todo list and the completed first edit are the plan.

Work straight through to completion, checking off items as you go. Report only what's needed when done or if you hit a blocker.
