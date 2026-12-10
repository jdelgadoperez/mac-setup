#!/usr/bin/env python3
"""Assert that a PR-context manifest contains every required artifact.

Used as a guardrail between the fetch step and the review/post step in
review commands (review/pr.md, review/re-review-pr.md, review/self-review.md,
review/address-feedback.md, etc.).
Run AFTER fetch-pr-data.sh and BEFORE dispatching review agents.

Catches the failure mode where a future edit silently drops one of the fetch
endpoints — e.g., forgetting `issues/<n>/comments` and missing a substantive
counter-thread the author already addressed.

Usage:
    assert-pr-context.py --manifest <path> --require <names>
    assert-pr-context.py --manifest /tmp/pr-33453/manifest.json \\
        --require comments,issue-comments,reviews,review-threads,meta,diff
    assert-pr-context.py --manifest <path> --require <names> --max-age-minutes 30

Exit codes:
    0  all required artifacts present and (if requested) fresh
    1  missing artifact, empty file, or stale fetch
    2  bad invocation / manifest unreadable
"""
import argparse
import json
import sys
import time


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--manifest", required=True, help="Path to manifest.json produced by fetch-pr-data.sh")
    ap.add_argument("--require", required=True,
                    help="Comma-separated artifact names that MUST be present and non-empty "
                         "(e.g. comments,issue-comments,reviews,review-threads,meta,diff)")
    ap.add_argument("--max-age-minutes", type=int, default=None,
                    help="If set, fail when the manifest was generated more than N minutes ago")
    args = ap.parse_args()

    try:
        with open(args.manifest) as f:
            manifest = json.load(f)
    except FileNotFoundError:
        print(f"FAIL: manifest not found at {args.manifest}", file=sys.stderr)
        print("      Did fetch-pr-data.sh run? Check the previous step in this command.", file=sys.stderr)
        return 2
    except json.JSONDecodeError as e:
        print(f"FAIL: manifest is not valid JSON: {e}", file=sys.stderr)
        return 2

    required = [name.strip() for name in args.require.split(",") if name.strip()]
    if not required:
        print("FAIL: --require must list at least one artifact name", file=sys.stderr)
        return 2

    artifacts = manifest.get("artifacts", {})
    missing = []
    empty = []
    for name in required:
        entry = artifacts.get(name)
        if entry is None:
            missing.append(name)
        elif entry.get("size", 0) == 0:
            empty.append(name)

    if missing or empty:
        print(f"FAIL: PR context incomplete for {manifest.get('repo')}#{manifest.get('pr')}", file=sys.stderr)
        if missing:
            print(f"      Missing artifacts: {', '.join(missing)}", file=sys.stderr)
            print("      Update fetch-pr-data.sh to write these endpoints.", file=sys.stderr)
        if empty:
            print(f"      Empty artifacts: {', '.join(empty)}", file=sys.stderr)
            print("      Endpoint returned no data — check gh auth and the API URL.", file=sys.stderr)
        print(f"      Manifest: {args.manifest}", file=sys.stderr)
        return 1

    if args.max_age_minutes is not None:
        # Use the freshest mtime across required artifacts as the fetch timestamp.
        # (The manifest itself has fetched_at but mtime is what actually matters for staleness.)
        latest_mtime = max(artifacts[name]["mtime"] for name in required)
        age_minutes = (time.time() - latest_mtime) / 60
        if age_minutes > args.max_age_minutes:
            print(f"FAIL: PR context is stale ({age_minutes:.1f} min old, max {args.max_age_minutes})",
                  file=sys.stderr)
            print("      Re-run fetch-pr-data.sh to refresh — HEAD may have moved.", file=sys.stderr)
            return 1

    print(f"OK: PR context complete for {manifest.get('repo')}#{manifest.get('pr')} "
          f"({len(required)} required artifacts verified)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
