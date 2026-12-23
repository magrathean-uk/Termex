#!/usr/bin/env python3
"""Compare NOTICE and docs/legal/third-party-notices.md with the resolved packages.

Also checks that the list of changed swift-nio-ssh files names every file that
carries the "Modified by MAGRATHEAN UK LTD" line. Changes nothing.
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
APP_RESOLVED = ROOT / "Termex.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
SHIPPED = {
    "swift-nio": "SwiftNIO",
    "swift-crypto": "Swift Crypto",
    "swift-asn1": "SwiftASN1",
    "swift-atomics": "Swift Atomics",
    "swift-collections": "Swift Collections",
    "sshconfig": "SshConfig",
}
NOT_SHIPPED = {"swift-argument-parser": "swift-argument-parser", "swift-system": "Swift System"}
FORK = ROOT / "Packages/swift-nio-ssh"


def main():
    problems = []
    pins = json.loads(APP_RESOLVED.read_text(encoding="utf-8"))["pins"]
    resolved = {pin["identity"]: pin["state"].get("version", "no version") for pin in pins}
    notice = (ROOT / "NOTICE").read_text(encoding="utf-8")
    legal = (ROOT / "docs/legal/third-party-notices.md").read_text(encoding="utf-8")

    for identity in sorted(set(resolved) - set(SHIPPED) - set(NOT_SHIPPED)):
        problems.append(f"{identity} {resolved[identity]} is resolved but not known to this check")

    def compare(place, text, pattern, name, version, required=True):
        found = re.findall(pattern, text, re.MULTILINE)
        if required and not found:
            problems.append(f"{place}: {name} is missing, resolved is {version}")
        problems.extend(f"{place}: {name} {other}, resolved is {version}" for other in found if other != version)

    number = r"(\d+(?:\.\d+)+)"
    for identity, name in {**SHIPPED, **NOT_SHIPPED}.items():
        if identity not in resolved:
            problems.append(f"{name} is no longer resolved")
            continue
        version, escaped = resolved[identity], re.escape(name)
        if identity in SHIPPED:
            compare("NOTICE", notice, rf"\b{escaped}\s+{number}", name, version)
        compare("third-party-notices.md", legal, rf"^\| {escaped} \| {number}", name, version)
        compare("third-party-notices.md", legal, rf"^### {escaped} {number}", name, version, required=False)

    section = legal.split("## Modified swift-nio-ssh", 1)[1].split("\nFour files are new", 1)[0]
    listed = set(re.findall(r"^- `([^`]+)`", section, re.MULTILINE))
    files = [FORK / "Package.swift", *(path for path in (FORK / "Sources").rglob("*") if path.is_file())]
    marked = {str(path.relative_to(FORK)) for path in files
              if b"Modified by MAGRATHEAN UK LTD" in path.read_bytes()}
    problems.extend(f"third-party-notices.md: changed file is not listed: {name}" for name in sorted(marked - listed))
    problems.extend(f"third-party-notices.md: listed file has no change notice: {name}" for name in sorted(listed - marked))

    for problem in problems:
        print(problem, file=sys.stderr)
    if problems:
        return 1
    print("NOTICE and the third-party notices match the resolved packages")
    return 0


if __name__ == "__main__":
    sys.exit(main())
