#!/usr/bin/env python3
"""Leak-scan tests for review-tool.py post/repost. Run: python3 review-tool.test.py

No network: gh calls are stubbed, so nothing reaches GitHub.
"""
import argparse
import importlib.util
import io
import json
import os
import sys
import tempfile
from contextlib import redirect_stderr
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "review_tool", str(Path(__file__).with_name("review-tool.py")))
review_tool = importlib.util.module_from_spec(spec)
spec.loader.exec_module(review_tool)

HOME_PATH = "/Users/jessdelgadoperez/notes/r.md"


def exit_code_of(function, *arguments):
    stderr = io.StringIO()
    try:
        with redirect_stderr(stderr):
            function(*arguments)
    except SystemExit as exit_signal:
        return exit_signal.code, stderr.getvalue()
    return 0, stderr.getvalue()


def test_clean_payload_passes():
    code, _ = exit_code_of(review_tool.refuse_if_payload_leaks,
                           {"body": "summary", "comments": [{"path": "src/a.ts", "body": "blocking: x"}]}, "t")
    return code == 0


def test_leaking_comment_refused_with_field():
    code, stderr = exit_code_of(review_tool.refuse_if_payload_leaks,
                                {"body": "summary", "comments": [{"path": "src/a.ts", "body": f"see {HOME_PATH}"}]}, "t")
    return code == 1 and "comments[0].body: home path" in stderr


def test_repost_refuses_before_deleting():
    sidecar = {"repo": "api", "pr": 1, "commit_id": "abc123", "comments": [
        {"id": "c1", "type": "blocking", "title": "t", "path": "src/a.ts", "line": 3,
         "body": f"blocking: log at {HOME_PATH}"}]}
    with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as handle:
        json.dump(sidecar, handle)
    gh_calls = []
    original_run = review_tool.subprocess.run
    review_tool.subprocess.run = lambda *a, **k: gh_calls.append(a) or (_ for _ in ()).throw(
        AssertionError("gh must not run"))
    try:
        arguments = argparse.Namespace(sidecar=handle.name, repo=None, pr=None, review_id="5", org="drata",
                                       select="all", dry_run=False, yes=True)
        code, stderr = exit_code_of(review_tool.cmd_repost, arguments)
    finally:
        review_tool.subprocess.run = original_run
        os.unlink(handle.name)
    return code == 1 and not gh_calls and "Refusing to post" in stderr


TESTS = [
    ("ALLOW clean payload", test_clean_payload_passes),
    ("REFUSE payload with a home path in a comment, naming the field", test_leaking_comment_refused_with_field),
    ("REFUSE repost with a leak before any gh call (nothing deleted)", test_repost_refuses_before_deleting),
]


def main():
    failures = 0
    for description, test in TESTS:
        passed = test()
        failures += not passed
        print(f"{'PASS' if passed else 'FAIL'} {description}")
    print(f"\n{len(TESTS) - failures}/{len(TESTS)} passed")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
