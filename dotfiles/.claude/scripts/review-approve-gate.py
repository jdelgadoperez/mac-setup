#!/usr/bin/env python3
"""
review-approve-gate.py — derives whether a `review-tool.py post` invocation
would resolve to an APPROVE event, by reusing the real parse_selection()
logic from review-tool.py (no reimplementation, no drift).

Called by ~/.claude/hooks/review-approve-gate.sh. Not meant to be run
standalone except for testing.

With --input-command instead of --command, it checks a raw
`gh api .../reviews --input <file>` post: the file's `event` must be exactly
REQUEST_CHANGES. The file is read through gh_input_payload, which only accepts a
single plain `gh api` call, so the file can't be swapped between this check and
gh reading it within the same command.

Exit codes:
  0 = ALLOW  (event derives to / is REQUEST_CHANGES)
  2 = BLOCK  (event derives to / is APPROVE)
  3 = BLOCK, fail-closed (sidecar or --input file missing/unreadable/invalid,
      --sidecar/--select couldn't be parsed, or the --input event is anything
      other than REQUEST_CHANGES or APPROVE)

On exit 2 or 3, prints the human-runnable command to paste (the original
command, verbatim). With --input-command, a fail-closed exit prints the reason
on the line before it. Prints nothing on exit 0.
"""

import argparse
import importlib.util
import json
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))


def load_review_tool():
    """Import review-tool.py as a module to reuse parse_selection() exactly."""
    path = os.path.expanduser("~/.claude/scripts/review-tool.py")
    spec = importlib.util.spec_from_file_location("review_tool", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def extract_flag_value(command, flag_names):
    """Extract the value of a flag from a command string.

    Handles: --flag value | --flag "value" | --flag 'value' | --flag=value
    Returns None if not found.
    """
    for flag in flag_names:
        # --flag=value or --flag="value" or --flag='value'
        match = re.search(
            rf'{re.escape(flag)}=("([^"]*)"|\'([^\']*)\'|(\S+))', command
        )
        if match:
            return match.group(2) or match.group(3) or match.group(4)

        # --flag value or --flag "value" or --flag 'value'
        match = re.search(
            rf'{re.escape(flag)}\s+("([^"]*)"|\'([^\']*)\'|(\S+))', command
        )
        if match:
            return match.group(2) or match.group(3) or match.group(4)

    return None


def check_input_command(command, cwd):
    try:
        from gh_input_payload import PayloadError, read_input_payload
    except ImportError:
        print("gh_input_payload.py is missing next to this script")
        print(command)
        sys.exit(3)

    try:
        event = read_input_payload(command, cwd).payload.get("event")
    except PayloadError as error:
        print(error)
        print(command)
        sys.exit(3)

    if event == "REQUEST_CHANGES":
        sys.exit(0)
    if isinstance(event, str) and event.strip().upper() == "APPROVE":
        print(command)
        sys.exit(2)
    print(f"the --input event is {event!r}, not REQUEST_CHANGES")
    print(command)
    sys.exit(3)


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--command")
    mode.add_argument("--input-command")
    parser.add_argument("--cwd", default="")
    args = parser.parse_args()

    if args.input_command is not None:
        check_input_command(args.input_command, args.cwd)

    command = args.command

    sidecar_path = extract_flag_value(command, ["--sidecar"])
    select_value = extract_flag_value(command, ["--select"])

    if not sidecar_path or select_value is None:
        # Can't verify the derivation from the command — fail closed.
        print(command)
        sys.exit(3)

    sidecar_path = os.path.expanduser(sidecar_path)

    try:
        with open(sidecar_path) as f:
            sidecar = json.load(f)
    except (OSError, json.JSONDecodeError, ValueError):
        print(command)
        sys.exit(3)

    try:
        review_tool = load_review_tool()
        selected_ids = review_tool.parse_selection(select_value, sidecar)
        selected = [c for c in sidecar["comments"] if c["id"] in selected_ids]
        has_blocking = any(c["type"] == "blocking" for c in selected)
    except (KeyError, TypeError, AttributeError):
        print(command)
        sys.exit(3)

    event = "REQUEST_CHANGES" if has_blocking else "APPROVE"

    if event == "REQUEST_CHANGES":
        sys.exit(0)

    print(command)
    sys.exit(2)


if __name__ == "__main__":
    main()
