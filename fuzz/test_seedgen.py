#!/usr/bin/env python3
"""Checks that seedgen.py and the Swift seedgen own different seeds. Needs no Swift and no ssh-keygen."""
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

FUZZ = Path(__file__).resolve().parent

# Stand-in for ssh-keygen: the seed names do not depend on the keys.
SSH_KEYGEN = """#!/usr/bin/env python3
import sys
path = sys.argv[sys.argv.index("-f") + 1]
open(path, "w").write("-----BEGIN OPENSSH PRIVATE KEY-----\\nZnV6eg==\\n-----END OPENSSH PRIVATE KEY-----\\n")
open(path + ".pub", "w").write("ssh-ed25519 ZnV6eg== fuzz-throwaway\\n")
"""


def seeds_in(root):
    return {f"{path.parent.name}/{path.name}" for path in root.glob("*/*")}


def python_seeds():
    with tempfile.TemporaryDirectory() as tmp:
        stub = Path(tmp, "bin", "ssh-keygen")
        stub.parent.mkdir()
        stub.write_text(SSH_KEYGEN)
        stub.chmod(0o755)
        env = {**os.environ, "PATH": f"{stub.parent}{os.pathsep}{os.environ.get('PATH', os.defpath)}"}
        subprocess.run([sys.executable or "python3", "-I", str(FUZZ / "seedgen.py"), tmp], env=env, check=True, capture_output=True)
        return seeds_in(Path(tmp, "seeds"))


def swift_seeds():
    """Every name in main.swift is a literal. One that is not makes the counts differ."""
    source = (FUZZ / "Sources/seedgen/main.swift").read_text()
    names = [f"{target}/{name}" for target, name in re.findall(r'^put\("([^"\\]+)", "([^"\\]+)", ', source, re.M)]
    calls = len(re.findall(r"\bput\(", source)) - len(re.findall(r"\bfunc put\(", source))
    if len(names) != calls or len(set(names)) != calls:
        raise AssertionError(f"main.swift: {calls} put calls, {len(names)} literal names, {len(set(names))} distinct")
    return set(names)


class SeedOwnershipTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.python = python_seeds()
        cls.swift = swift_seeds()

    def test_no_seed_is_written_by_both_generators(self):
        self.assertEqual(sorted(self.python & self.swift), [])

    def test_the_committed_corpus_is_what_the_generators_declare(self):
        self.assertEqual(sorted(seeds_in(FUZZ / "seeds")), sorted(self.python | self.swift))


if __name__ == "__main__":
    unittest.main()
