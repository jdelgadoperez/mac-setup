# Staff-Eng Anti-Pattern Catalog: mac-setup

Proven misses in this repo. Sources cite PR #9 (squash-merged as a38bdff); the short SHAs are its original
commits on the PR. Read by the `staff-eng-pre-flight` skill (dimension 0). For each diff, ask the
**Check** question of every entry whose **Tell** matches. A "no" is a `FIX`. Add an entry whenever something
slips past review here, so the same class never slips twice. This file is the repo's own: the review-gate
installer doesn't overwrite it.

---

## AP-1 — Scripts must parse under macOS bash 3.2

**Lesson:** Anything run by `/bin/bash` on the Mac (hooks, installers, `bin/` tools) has to parse and run under
bash 3.2, not just the bash 5 that Linux and CI use.

**Concrete:** The review gate held its perl splitter in a heredoc inside `$( )`. Bash 5 parsed it; bash 3.2
would have hit a parse error on every Bash tool call, blocking them all instead of failing open. Fixed in
8d3368b (PR #9).

**Tell:** A new or changed `.sh`, hook or `bin/` script; heredocs, `$( )` with nested quoting, `mapfile`,
associative arrays, `${var,,}`, `[[ -v ]]`, `|&`.

**Check:** Has this been parsed with `/bin/bash -n` on macOS (or does it avoid every bash 4+ feature)?

---

## AP-2 — Commands must work with BSD tools

**Lesson:** macOS ships BSD `sed`, `awk`, `grep`, `date`, `readlink` and `stat`; GNU-only flags and escapes
silently do something else there.

**Concrete:** The first draft of the `/review-gate` default-branch lookup used `sed` with `\t` in the pattern,
which BSD `sed` doesn't read as a tab. It passed on Linux and was caught before commit; the version that
shipped uses `awk` (PR #9).

**Tell:** `sed -i` without a suffix, `\t`/`\n` in sed patterns, `grep -P`, `readlink -f`, `date -d`, `stat -c`,
`xargs -r`; including commands written in skills, docs and rules.

**Check:** Does every command behave the same with macOS BSD tools as with GNU?

---

## AP-3 — An exemption must cover only the piece it is for

**Lesson:** When a check has an exception, scope the exception to the exact command or segment it is meant for,
never to the whole input.

**Concrete:** The review gate exempted `--undo` and `DELETE` requests, but matched them against the whole
chained command, so `gh pr ready --undo; gh pr create` went through ungated. Fixed by classifying each simple
command separately (566e758, PR #9).

**Tell:** An allow-list, skip pattern or "read-only" carve-out inside a gate, hook or validator; anything matched
against a whole command line or payload.

**Check:** If the exempt piece is chained with a non-exempt one, is the non-exempt one still checked?

---

## AP-4 — Installers merge into user config, never replace it

**Lesson:** Scripts that write into `~/`, `.claude/settings.json` or another repo must keep every key, hook and
file they don't own, and be safe to run twice.

**Concrete:** The first `install-review-gate` replaced the whole `PreToolUse` entry, dropping sibling hooks a
repo already had. Fixed to remove only its own hook and merge the rest (87efcd8, PR #9).

**Tell:** A script that writes JSON/YAML config, dotfiles, symlinks or files into a directory it doesn't own;
`>` redirection or `rm -rf` on a target path.

**Check:** Run it against a target that already has other settings, then run it again: is everything that was
there still there, with no duplicates?

---

## AP-5 — One list, one source

**Lesson:** A list of names (skills, reviews, components) written out in several files drifts; keep one source
or add a test that ties the copies together.

**Concrete:** The bundled skill names were hard-coded separately in the installer and the startup dependency
check. Fixed by reading the installer's list from `skills/` and testing the other copy against it
(8f9c78c, PR #9).

**Tell:** The same set of names or values added to a second file, or a change that has to touch several files to
add one item.

**Check:** If someone adds one item in one place, does something fail until every copy has it?

---

## AP-6 — Docs and rules must match what the code enforces

**Lesson:** READMEs, rule files, skills and error messages are instructions too; when they disagree with the
code, sessions that read the docs behave differently from sessions that run the code.

**Concrete:** The review-gate rule file said doc-only changes needn't be reviewed, while the hook blocks them,
so project cloud threads (which follow only the rule) were looser than local sessions. Removed the exemption
(8f9c78c, PR #9).

**Tell:** A change to a hook, gate or script's behaviour; or a change to a README, rule file, SKILL.md or deny
message that describes behaviour.

**Check:** Do the code, its tests, the README, the rule file and the user-facing messages all describe the same
behaviour?
