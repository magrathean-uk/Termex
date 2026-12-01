#!/usr/bin/env python3
import json
import os
import shlex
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

    def test_start_vm_exports_routed_colima_and_docker_state(self):
        with tempfile.TemporaryDirectory(prefix="termex-vm-fixtures-") as tmp:
            tmp_path = Path(tmp)
            root = tmp_path / "fixtures"
            subprocess.run(
                [str(GENERATOR), "--root", str(root), "--vm-list", "debian", "--generate-only"],
                cwd=REPO_ROOT,
                check=True,
            )
            start_vm = root / "bin" / "start_vm.sh"

            record = tmp_path / "docker-env.txt"
            stub = tmp_path / "docker-stub.sh"
            stub.write_text(
                "#!/usr/bin/env bash\n"
                'printf "%s|%s\\n" "${COLIMA_HOME-unset}" "${DOCKER_CONFIG-unset}" >> "$STUB_RECORD"\n'
                "exit 0\n",
                encoding="utf-8",
            )
            stub.chmod(0o755)

            fake_home = tmp_path / "home"
            fake_home.mkdir()
            routed_colima = str(tmp_path / "routed-colima")
            routed_docker = str(tmp_path / "routed-docker")
            base_env = {
                "PATH": os.environ["PATH"],
                "HOME": str(fake_home),
                "TERMEX_DOCKER_CMD": str(stub),
                "STUB_RECORD": str(record),
            }

            def run_start(env: dict) -> subprocess.CompletedProcess:
                return subprocess.run(
                    [str(start_vm), "debian"],
                    env=env,
                    capture_output=True,
                    text=True,
                )

            # Inherited routing reaches the docker and colima children unchanged.
            result = run_start({**base_env, "COLIMA_HOME": routed_colima, "DOCKER_CONFIG": routed_docker})
            self.assertEqual(result.returncode, 0, result.stderr)
            lines = record.read_text(encoding="utf-8").splitlines()
            self.assertTrue(lines)
            self.assertEqual(set(lines), {f"{routed_colima}|{routed_docker}"})

            # A scrubbed environment without the machine routing fails instead of writing ~/.colima or ~/.docker.
            record.unlink()
            result = run_start(base_env)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("COLIMA_HOME", result.stderr)
            self.assertFalse(record.exists())
            self.assertEqual(list(fake_home.iterdir()), [])

            # A scrubbed environment recovers the routing from ~/dev/machine/env.zsh and exports it explicitly.
            routing_dir = fake_home / "dev" / "machine"
            routing_dir.mkdir(parents=True)
            (routing_dir / "env.zsh").write_text(
                f"export COLIMA_HOME={shlex.quote(routed_colima)}\nexport DOCKER_CONFIG={shlex.quote(routed_docker)}\n",
                encoding="utf-8",
            )
            result = run_start(base_env)
            self.assertEqual(result.returncode, 0, result.stderr)
            lines = record.read_text(encoding="utf-8").splitlines()
            self.assertTrue(lines)
            self.assertEqual(set(lines), {f"{routed_colima}|{routed_docker}"})


if __name__ == "__main__":
    unittest.main()
