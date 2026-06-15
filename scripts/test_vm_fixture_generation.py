#!/usr/bin/env python3
import json
import os
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path


REPO_ROOT = Path(__file__).resolve().parents[1]
GENERATOR = REPO_ROOT / "scripts" / "create_colima_vm_fixtures.py"
PREFLIGHT = REPO_ROOT / "scripts" / "preflight_vm_fixtures.sh"


class VMFixtureGenerationTests(unittest.TestCase):
    def test_generates_schema_compatible_matrix_assets(self):
        with tempfile.TemporaryDirectory(prefix="termex-vm-fixtures-") as tmp:
            root = Path(tmp)
            vm_list = "debian fedora alma opensuse"

            subprocess.run(
                [
                    str(GENERATOR),
                    "--root",
                    str(root),
                    "--vm-list",
                    vm_list,
                    "--generate-only",
                ],
                cwd=REPO_ROOT,
                check=True,
            )

            login_path = root / "login.json"
            matrix = json.loads(login_path.read_text(encoding="utf-8"))
            self.assertEqual(set(matrix), {"debian", "fedora", "alma", "opensuse"})

            for index, vm in enumerate(["debian", "fedora", "alma", "opensuse"], start=2222):
                item = matrix[vm]
                self.assertEqual(item["host"], "127.0.0.1")
                self.assertEqual(item["port"], index)
                self.assertEqual(item["guest_ssh_port"], 22)
                self.assertEqual(item["password_logins"][0]["username"], "root")
                self.assertEqual(item["password_logins"][1]["username"], "pwuser")
                self.assertEqual(len(item["cert_logins"]), 2)

                for login in item["cert_logins"]:
                    self.assertTrue(Path(login["key"]).is_file())
                    self.assertTrue(Path(login["cert"]).is_file())

                self.assertTrue((root / "docker" / vm / "Dockerfile").is_file())

            start_vm = root / "bin" / "start_vm.sh"
            self.assertTrue(start_vm.is_file())
            self.assertTrue(os.stat(start_vm).st_mode & stat.S_IXUSR)

            env = {
                **os.environ,
                "TERMEX_VM_ROOT": str(root),
                "TERMEX_VM_LOGIN_JSON": str(login_path),
                "TERMEX_VM_LIST": vm_list,
                "TERMEX_VM_PREFLIGHT_REQUIRE_START_SCRIPT": "1",
                "TERMEX_VM_PREFLIGHT_REQUIRE_PORTS": "0",
            }
            subprocess.run([str(PREFLIGHT)], cwd=REPO_ROOT, env=env, check=True)


if __name__ == "__main__":
    unittest.main()
