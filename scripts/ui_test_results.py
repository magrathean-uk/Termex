#!/usr/bin/env python3
"""Fail unless every named test passed according to an Xcode result bundle.

Usage: ui_test_results.py RESULT Target/Class/test...

RESULT is an .xcresult bundle, or the JSON that
`xcrun xcresulttool get test-results tests` prints for one.
"""
import json
import subprocess
import sys
from pathlib import Path


def load(path):
    if Path(path).suffix == ".json":
        return json.loads(Path(path).read_text(encoding="utf-8"))
    output = subprocess.check_output(
        ["xcrun", "xcresulttool", "get", "test-results", "tests", "--path", path]
    )
    return json.loads(output)


def results(tree):
    found = {}
    pending = list(tree.get("testNodes", []))
    while pending:
        node = pending.pop()
        if node.get("nodeType") == "Test Case":
            identifier = node.get("nodeIdentifier") or node.get("name", "")
            key = "/".join(identifier.split("/")[-2:]).split("(")[0]
            found.setdefault(key, set()).add(node.get("result", "unknown"))
        else:
            pending.extend(node.get("children", []))
    return found


def main(arguments):
    if len(arguments) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    found = results(load(arguments[0]))
    failed = False
    for name in arguments[1:]:
        outcome = found.get("/".join(name.split("/")[-2:]), {"not run"})
        if outcome != {"Passed"}:
            print(f"Test did not pass: {name} ({', '.join(sorted(outcome)).lower()})", file=sys.stderr)
            failed = True
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
