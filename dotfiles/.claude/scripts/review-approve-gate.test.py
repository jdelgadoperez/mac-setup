#!/usr/bin/env python3
"""Test battery for hooks/review-approve-gate.sh. Run: python3 review-approve-gate.test.py"""
import json
import os
import subprocess
import sys
import tempfile
from pathlib import Path

HOOK = str(Path.home() / ".claude" / "hooks" / "review-approve-gate.sh")
REVIEWS_ENDPOINT = "repos/drata/api/pulls/1/reviews"

TEMP_FILES = []


def temp_json(content):
    handle = tempfile.NamedTemporaryFile(
        mode="w", suffix=".json", prefix="claude-review-payload-", dir="/tmp", delete=False)
    with handle:
        handle.write(content if isinstance(content, str) else json.dumps(content))
    TEMP_FILES.append(handle.name)
    return handle.name


def review(event):
    return {"commit_id": "abc123", "event": event, "body": "summary",
            "comments": [{"path": "src/a.ts", "line": 3, "side": "RIGHT", "body": "blocking: x"}]}


def sidecar(comment_type):
    return {"repo": "api", "pr": 1, "commit_id": "abc123", "comments": [
        {"id": "c1", "type": comment_type, "title": "t", "path": "src/a.ts", "line": 3, "body": "x"}]}


def bash(command):
    return {"tool_name": "Bash", "cwd": "/tmp", "tool_input": {"command": command}}


REQUEST_CHANGES_PATH = temp_json(review("REQUEST_CHANGES"))
APPROVE_PATH = temp_json(review("APPROVE"))
LOWERCASE_APPROVE_PATH = temp_json(review("approve"))
COMMENT_PATH = temp_json(review("COMMENT"))
NO_EVENT_PATH = temp_json({"commit_id": "abc123", "body": "summary"})
NOT_JSON_PATH = temp_json("not json {")
BLOCKING_SIDECAR = temp_json(sidecar("blocking"))
NON_BLOCKING_SIDECAR = temp_json(sidecar("non-blocking"))

CASES = [
    # (desc, payload, expect_block)
    ("ALLOW --input post whose event is REQUEST_CHANGES",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input {REQUEST_CHANGES_PATH} --jq '.html_url'"), False),
    ("ALLOW relative --input path resolved against cwd",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input {os.path.basename(REQUEST_CHANGES_PATH)}"), False),
    ("BLOCK --input post whose event is APPROVE",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input {APPROVE_PATH}"), True),
    ("BLOCK --input post whose event is lowercase approve",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input {LOWERCASE_APPROVE_PATH}"), True),
    ("BLOCK --input APPROVE with no --method (gh defaults to POST)",
     bash(f"gh api {REVIEWS_ENDPOINT} --input {APPROVE_PATH}"), True),
    ("BLOCK --input APPROVE with --method=POST",
     bash(f"gh api {REVIEWS_ENDPOINT} --method=POST --input {APPROVE_PATH}"), True),
    ("BLOCK --input APPROVE to a pending review's events endpoint",
     bash(f"gh api {REVIEWS_ENDPOINT}/99/events --method POST --input {APPROVE_PATH}"), True),
    ("BLOCK --input post whose event is COMMENT",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input {COMMENT_PATH}"), True),
    ("BLOCK --input post with no event",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input {NO_EVENT_PATH}"), True),
    ("BLOCK --input file that doesn't exist",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input /tmp/claude-review-payload-missing.json"), True),
    ("BLOCK --input file that isn't JSON",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input {NOT_JSON_PATH}"), True),
    ("BLOCK --input - heredoc",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input - <<'EOF'\n{{\"event\":\"REQUEST_CHANGES\"}}\nEOF"), True),
    ("BLOCK file rewritten in the same command before the post",
     bash(f"cp {LOWERCASE_APPROVE_PATH} {REQUEST_CHANGES_PATH}; "
          f"gh api {REVIEWS_ENDPOINT} --method POST --input {REQUEST_CHANGES_PATH}"), True),
    ("BLOCK --input REQUEST_CHANGES with an event field override",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST --input {REQUEST_CHANGES_PATH} -f event=APPROVE"), True),
    ("BLOCK inline event=APPROVE field",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST -f event=APPROVE -f body=ok"), True),
    ("BLOCK inline fields even with REQUEST_CHANGES (event unverifiable, unchanged)",
     bash(f"gh api {REVIEWS_ENDPOINT} --method POST -f event=REQUEST_CHANGES -f body=ok"), True),
    ("BLOCK gh pr review --approve",
     bash("gh pr review 1 --repo drata/api --approve"), True),
    ("ALLOW reading reviews (GET, no fields)",
     bash(f"gh api {REVIEWS_ENDPOINT} --paginate"), False),
    ("ALLOW reading reviews with an explicit GET and a query field",
     bash(f"gh api {REVIEWS_ENDPOINT} --method GET -F per_page=100"), False),
    ("ALLOW review-tool.py post --yes deriving REQUEST_CHANGES",
     bash(f"~/.claude/scripts/review-tool.py post --sidecar {BLOCKING_SIDECAR} --select all --yes"), False),
    ("BLOCK review-tool.py post --yes deriving APPROVE",
     bash(f"~/.claude/scripts/review-tool.py post --sidecar {NON_BLOCKING_SIDECAR} --select all --yes"), True),
    ("BLOCK post-review.sh run with APPROVE",
     bash("bash ~/.claude/skills/github-pr-utils/post-review.sh 12 APPROVE drata/api"), True),
    ("ALLOW post-review.sh run with REQUEST_CHANGES",
     bash("bash ~/.claude/skills/github-pr-utils/post-review.sh 12 REQUEST_CHANGES drata/api"), False),
    ("ALLOW review-tool.py repost (never gated)",
     bash(f"~/.claude/scripts/review-tool.py repost --review-id 5 --sidecar {NON_BLOCKING_SIDECAR} --select all --yes"), False),
]


def main():
    failures = 0
    try:
        for desc, payload, expect_block in CASES:
            proc = subprocess.run(["bash", HOOK], input=json.dumps(payload),
                                  capture_output=True, text=True)
            blocked = '"decision":"block"' in proc.stdout
            if blocked == expect_block and proc.returncode == 0:
                print(f"PASS [{'block' if blocked else 'allow'}] {desc}")
            else:
                failures += 1
                print(f"FAIL expected={'block' if expect_block else 'allow'} "
                      f"got={'block' if blocked else 'allow'} rc={proc.returncode} :: {desc}")
                if proc.stdout.strip():
                    print(f"       out: {proc.stdout.strip()[:400]}")
    finally:
        for path in TEMP_FILES:
            os.unlink(path)
    print(f"\n{len(CASES)-failures}/{len(CASES)} passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
