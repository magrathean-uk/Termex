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
    def test_isolated_fixtures_use_distinct_loopback_ports_and_resource_names(self):
        with tempfile.TemporaryDirectory(prefix="termex-isolated-") as tmp:
            base = Path(tmp)
            docker = base / "docker-stub"
            record = base / "calls.jsonl"
            docker.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys\n"
                "from pathlib import Path\n"
                "args = sys.argv[1:]\n"
                "if args[:2] in (['container', 'inspect'], ['image', 'inspect']):\n"
                "    sys.exit(1)\n"
                "if args[0] in ('build', 'run'):\n"
                "    record = Path(os.environ['STUB_RECORD'])\n"
                "    previous = [json.loads(line) for line in record.read_text().splitlines()] if record.exists() else []\n"
                "    if args[0] == 'build':\n"
                "        build = 1 + sum(call[0] == 'build' for call in previous)\n"
                "        Path(args[args.index('--iidfile') + 1]).write_text(f'sha256:{build:064x}\\n')\n"
                "    elif not (os.environ.get('TERMEX_ROOT_PASSWORD') and os.environ.get('TERMEX_PASSWORD_USER_PASSWORD')):\n"
                "        sys.exit('fixture run did not receive synthetic passwords')\n"
                "    with record.open('a') as output:\n"
                "        output.write(json.dumps(args) + '\\n')\n",
                encoding="utf-8",
            )
            docker.chmod(0o700)
            env = {"PATH": os.environ["PATH"], "HOME": str(base), "TERMEX_DOCKER_CMD": str(docker), "STUB_RECORD": str(record),
                   "COLIMA_HOME": str(base / "colima"), "DOCKER_CONFIG": str(base / "docker"), "DOCKER_HOST": "unix:///test.sock"}
            expected_calls = []
            namespaces = set()
            for index in range(2):
                root = base / f"job-{index}"
                subprocess.run([str(GENERATOR), "--root", str(root), "--vm-list", "debian fedora",
                                "--isolated", "--namespace", "same-name", "--port", f"debian={32000 + index * 2}",
                                "--port", f"fedora={32001 + index * 2}", "--generate-only"],
                               cwd=REPO_ROOT, check=True, capture_output=True, text=True)
                runtime = json.loads((root / "runtime.json").read_text())
                matrix = json.loads((root / "login.json").read_text())
                namespace = runtime["namespace"]
                self.assertTrue(namespace.startswith("same-name-"))
                namespaces.add(namespace)
                label = f"com.magrathean.termex.fixture={namespace}"
                self.assertEqual((root / "docker" / "debian" / "Dockerfile").read_text().splitlines()[0],
                                 "FROM debian:13@sha256:db311a288aef4e4e0a3c2c1de9a948150774c7a16ac449fc117c899faff8902c")
                self.assertEqual((root / "docker" / "fedora" / "Dockerfile").read_text().splitlines()[0],
                                 "FROM fedora:latest@sha256:a7d72ba2745b100a3351087472e5ee7b2450af7cf331e7673007e3817612839c")
                self.assertEqual(stat.S_IMODE((root / "login.json").stat().st_mode), 0o600)
                for offset, vm in enumerate(("debian", "fedora")):
                    port = 32000 + index * 2 + offset
                    image_id = f"sha256:{index * 2 + offset + 1:064x}"
                    container = f"termex-{namespace}-{vm}"
                    image = f"{container}:local"
                    self.assertEqual(runtime["vms"][vm], {"container": container, "image": image})
                    self.assertEqual(matrix[vm]["port"], port)
                    dockerfile = (root / "docker" / vm / "Dockerfile").read_text().splitlines()
                    install_line = next(line for line in dockerfile if line.startswith("RUN set -eux;"))
                    self.assertIn("openssh-server", install_line)
                    self.assertIn("; rm -f /etc/ssh/ssh_host_*;", install_line)
                    self.assertGreater(install_line.index("rm -f /etc/ssh/ssh_host_*"), install_line.index("openssh-server"))
                    self.assertIn("ssh-keygen -A", (root / "docker" / vm / "entrypoint.sh").read_text())
                    subprocess.run([str(root / "bin" / "start_vm.sh"), vm], env=env, check=True,
                                   capture_output=True, text=True)
                    expected_calls.extend([
                        ["build", "--iidfile", str(root / "images" / f"{vm}.iid"), "--label", label,
                         "-t", image, str(root / "docker" / vm)],
                        ["run", "-d", "--label", label, "--cidfile", str(root / "images" / f"{vm}.cid"),
                         "--name", container, "--hostname", f"termex-{vm}", "-p", f"127.0.0.1:{port}:22",
                         "-e", f"TERMEX_VM_NAME={vm}", "-e", "TERMEX_ROOT_PASSWORD",
                         "-e", "TERMEX_PASSWORD_USER_PASSWORD", "-v", f"{root / 'keys'}:/termex-keys:ro", image_id],
                    ])
            self.assertEqual(len(namespaces), 2)
            self.assertEqual([json.loads(line) for line in record.read_text().splitlines()], expected_calls)

    def test_isolated_fixture_refuses_foreign_container_without_mutation(self):
        with tempfile.TemporaryDirectory(prefix="termex-collision-") as tmp:
            base = Path(tmp)
            root = base / "fixture"
            subprocess.run([str(GENERATOR), "--root", str(root), "--vm-list", "debian", "--isolated",
                            "--namespace", "collision", "--port", "debian=32100", "--generate-only"],
                           cwd=REPO_ROOT, check=True, capture_output=True, text=True)
            docker = base / "docker-stub"
            record = base / "calls.txt"
            docker.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "$STUB_RECORD"\n'
                              '[[ "$1" == info || "$1 $2" == "container inspect" ]]\n', encoding="utf-8")
            docker.chmod(0o700)
            env = {**os.environ, "TERMEX_DOCKER_CMD": str(docker), "STUB_RECORD": str(record),
                   "COLIMA_HOME": str(base / "colima"), "DOCKER_CONFIG": str(base / "docker"), "DOCKER_HOST": "unix:///test.sock"}
            result = subprocess.run([str(root / "bin" / "start_vm.sh"), "debian"], env=env,
                                    capture_output=True, text=True)
            identity = json.loads((root / "runtime.json").read_text())["vms"]["debian"]
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("fixture container already exists", result.stderr)
            self.assertEqual(record.read_text().splitlines(), ["info", f'container inspect {identity["container"]}'])

    def test_isolated_fixture_rejects_duplicate_ports_and_existing_root(self):
        with tempfile.TemporaryDirectory(prefix="termex-invalid-") as tmp:
            root = Path(tmp) / "fixture"
            args = [str(GENERATOR), "--root", str(root), "--vm-list", "debian fedora", "--isolated"]
            duplicate = subprocess.run(args + ["--port", "debian=32100", "--port", "fedora=32100"],
                                       capture_output=True, text=True)
            self.assertNotEqual(duplicate.returncode, 0)
            root.mkdir()
            (root / "keep").write_text("preserve")
            occupied = subprocess.run(args + ["--port", "debian=32100", "--port", "fedora=32101"],
                                      capture_output=True, text=True)
            self.assertNotEqual(occupied.returncode, 0)
            self.assertEqual((root / "keep").read_text(), "preserve")

    def test_isolated_fixture_refuses_existing_image_before_build(self):
        with tempfile.TemporaryDirectory(prefix="termex-image-collision-") as tmp:
            base = Path(tmp)
            root = base / "fixture"
            subprocess.run([str(GENERATOR), "--root", str(root), "--vm-list", "debian", "--isolated",
                            "--namespace", "collision", "--port", "debian=32100", "--generate-only"],
                           cwd=REPO_ROOT, check=True, capture_output=True, text=True)
            docker = base / "docker-stub"
            record = base / "calls.txt"
            docker.write_text('#!/usr/bin/env bash\nprintf "%s\\n" "$*" >> "$STUB_RECORD"\n'
                              '[[ "$1" == info || "$1 $2" == "image inspect" ]]\n', encoding="utf-8")
            docker.chmod(0o700)
            env = {**os.environ, "TERMEX_DOCKER_CMD": str(docker), "STUB_RECORD": str(record),
                   "COLIMA_HOME": str(base / "colima"), "DOCKER_CONFIG": str(base / "docker"), "DOCKER_HOST": "unix:///test.sock"}
            result = subprocess.run([str(root / "bin" / "start_vm.sh"), "debian"], env=env,
                                    capture_output=True, text=True)
            identity = json.loads((root / "runtime.json").read_text())["vms"]["debian"]
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("fixture image already exists", result.stderr)
            self.assertEqual(record.read_text().splitlines(), ["info", f'container inspect {identity["container"]}',
                                                             f'image inspect {identity["image"]}'])

    def test_isolated_starter_requires_valid_runtime_before_docker(self):
        with tempfile.TemporaryDirectory(prefix="termex-runtime-invalid-") as tmp:
            base = Path(tmp)
            root = base / "fixture"
            subprocess.run([str(GENERATOR), "--root", str(root), "--vm-list", "debian", "--isolated",
                            "--namespace", "job", "--port", "debian=32100", "--generate-only"],
                           cwd=REPO_ROOT, check=True, capture_output=True, text=True)
            docker = base / "docker-stub"
            record = base / "calls.txt"
            docker.write_text('#!/usr/bin/env bash\nprintf "called\\n" >> "$STUB_RECORD"\n', encoding="utf-8")
            docker.chmod(0o700)
            env = {**os.environ, "TERMEX_DOCKER_CMD": str(docker), "STUB_RECORD": str(record),
                   "COLIMA_HOME": str(base / "colima"), "DOCKER_CONFIG": str(base / "docker"), "DOCKER_HOST": "unix:///test.sock"}
            runtime_path = root / "runtime.json"
            runtime = json.loads(runtime_path.read_text())
            runtime_path.unlink()
            for invalid in (None, "{", json.dumps({**runtime, "namespace": "other"}),
                            json.dumps({**runtime, "vms": {"debian": {"container": "foreign", "image": "foreign"}}})):
                if invalid is not None:
                    runtime_path.write_text(invalid)
                result = subprocess.run([str(root / "bin" / "start_vm.sh"), "debian"], env=env,
                                        capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(record.exists())

    def test_isolated_starter_does_not_start_colima_when_docker_is_unavailable(self):
        with tempfile.TemporaryDirectory(prefix="termex-engine-unavailable-") as tmp:
            base = Path(tmp)
            root = base / "fixture"
            subprocess.run([str(GENERATOR), "--root", str(root), "--vm-list", "debian", "--isolated",
                            "--port", "debian=32100", "--generate-only"],
                           cwd=REPO_ROOT, check=True, capture_output=True, text=True)
            docker = base / "docker-stub"
            docker.write_text("#!/bin/sh\nexit 1\n", encoding="utf-8")
            docker.chmod(0o700)
            colima = base / "colima-stub"
            colima.write_text('#!/bin/sh\ntouch "$STUB_RECORD"\n', encoding="utf-8")
            colima.chmod(0o700)
            record = base / "called"
            env = {**os.environ, "TERMEX_DOCKER_CMD": str(docker), "TERMEX_COLIMA_CMD": str(colima),
                   "STUB_RECORD": str(record), "COLIMA_HOME": str(base / "colima"),
                   "DOCKER_CONFIG": str(base / "config"), "DOCKER_HOST": "unix:///test.sock"}
            result = subprocess.run([str(root / "bin" / "start_vm.sh"), "debian"], env=env,
                                    capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("require a running Docker engine", result.stderr)
            self.assertFalse(record.exists())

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

            self.assertEqual((root / "docker" / "debian" / "Dockerfile").read_text().splitlines()[0], "FROM debian:13")
            self.assertEqual((root / "docker" / "fedora" / "Dockerfile").read_text().splitlines()[0], "FROM fedora:latest")
            for vm in ("debian", "fedora", "alma", "opensuse"):
                dockerfile = (root / "docker" / vm / "Dockerfile").read_text()
                self.assertNotIn("rm -f /etc/ssh/ssh_host_*", dockerfile)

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

            # The matrix runner needs both of these, so they have to fail here and not half-way through a run.
            for field in ("name", "guest_ssh_port"):
                broken = json.loads(json.dumps(matrix))
                del broken["fedora"][field]
                login_path.write_text(json.dumps(broken), encoding="utf-8")
                result = subprocess.run([str(PREFLIGHT)], cwd=REPO_ROOT, env=env, capture_output=True, text=True)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(f"fedora missing '{field}'", result.stderr)

    def test_shared_fixture_repair_keeps_other_logins_and_replaces_the_file(self):
        with tempfile.TemporaryDirectory(prefix="termex-vm-repair-") as tmp:
            root = Path(tmp)
            command = [str(GENERATOR), "--root", str(root), "--generate-only"]
            subprocess.run(command, check=True, capture_output=True, text=True)
            login_path = root / "login.json"
            previous = json.loads(login_path.read_text(encoding="utf-8"))
            previous["debian"]["guest_ssh_port"] = 23
            for vm in ("fedora", "alma", "opensuse"):
                previous[vm]["test_metadata"] = vm
            login_path.write_text(json.dumps(previous), encoding="utf-8")
            contexts = {vm: (root / "docker" / vm / "Dockerfile").read_bytes()
                        for vm in ("fedora", "alma", "opensuse")}

            with login_path.open(encoding="utf-8") as old_file:
                subprocess.run(command + ["--vm-list", "debian"], check=True, capture_output=True, text=True)
                self.assertEqual(json.load(old_file), previous)

            repaired = json.loads(login_path.read_text(encoding="utf-8"))
            self.assertEqual(set(repaired), set(previous))
            for vm, content in contexts.items():
                self.assertEqual(repaired[vm], previous[vm])
                self.assertEqual((root / "docker" / vm / "Dockerfile").read_bytes(), content)
            self.assertEqual(repaired["debian"]["guest_ssh_port"], 22)
            self.assertEqual(repaired["debian"]["password_logins"], previous["debian"]["password_logins"])
            self.assertEqual(stat.S_IMODE(login_path.stat().st_mode), 0o600)

    def test_preflight_checks_generated_inventory_and_context_without_docker(self):
        with tempfile.TemporaryDirectory(prefix="termex-vm-generation-") as tmp:
            root = Path(tmp)
            command = [str(GENERATOR), "--root", str(root), "--vm-list", "debian", "--generate-only"]
            subprocess.run(command, check=True, capture_output=True, text=True)
            login_path = root / "login.json"
            entrypoint = root / "docker" / "debian" / "entrypoint.sh"
            original = login_path.read_text(encoding="utf-8")
            env = {**os.environ, "TERMEX_VM_ROOT": str(root), "TERMEX_VM_LOGIN_JSON": str(login_path),
                   "TERMEX_VM_LIST": "debian", "TERMEX_VM_PREFLIGHT_REQUIRE_START_SCRIPT": "1",
                   "TERMEX_VM_PREFLIGHT_REQUIRE_PORTS": "0"}

            def check_preflight():
                return subprocess.run([str(PREFLIGHT)], env=env, capture_output=True, text=True)

            self.assertEqual(check_preflight().returncode, 0)
            for generation in (None, "0" * 64):
                matrix = json.loads(original)
                if generation is None:
                    matrix["debian"].pop("image_generation", None)
                else:
                    matrix["debian"]["image_generation"] = generation
                login_path.write_text(json.dumps(matrix), encoding="utf-8")
                result = check_preflight()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("debian fixture assets are outdated", result.stderr)

            login_path.write_text(original, encoding="utf-8")
            entrypoint.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
            result = check_preflight()
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("debian fixture assets are outdated", result.stderr)

            subprocess.run(command, check=True, capture_output=True, text=True)
            self.assertEqual(check_preflight().returncode, 0)

    def test_shared_starter_checks_docker_generation_before_reusing_resources(self):
        with tempfile.TemporaryDirectory(prefix="termex-vm-docker-generation-") as tmp:
            base = Path(tmp)
            root = base / "fixtures"
            subprocess.run([str(GENERATOR), "--root", str(root), "--vm-list", "debian", "--generate-only"],
                           check=True, capture_output=True, text=True)
            item = json.loads((root / "login.json").read_text(encoding="utf-8"))["debian"]
            generation = item["image_generation"]
            docker = base / "docker-stub"
            docker.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, sys\n"
                "args = sys.argv[1:]\n"
                "with open(os.environ['STUB_RECORD'], 'a') as record:\n"
                "    record.write(json.dumps(args) + '\\n')\n"
                "if args[:2] in (['container', 'inspect'], ['image', 'inspect']):\n"
                "    if args[0] not in os.environ:\n"
                "        sys.exit(1)\n"
                "    print(os.environ[args[0]])\n",
                encoding="utf-8",
            )
            docker.chmod(0o700)
            env = {"PATH": os.environ["PATH"], "HOME": str(base), "TERMEX_DOCKER_CMD": str(docker),
                   "COLIMA_HOME": str(base / "colima"), "DOCKER_CONFIG": str(base / "docker-config")}
            label = f"com.magrathean.termex.fixture-generation={generation}"
            started = root / "bin" / "start_vm.sh"
            cases = [
                ({}, ["info", "container", "image", "build", "run"], None),
                ({"image": ""}, ["info", "container", "image"], "fixture image is outdated"),
                ({"image": "0" * 64}, ["info", "container", "image"], "fixture image is outdated"),
                ({"container": "old-container true " + "0" * 64}, ["info", "container"],
                 "fixture container is outdated"),
                ({"container": "old-container false", "image": generation}, ["info", "container"],
                 "fixture container is outdated"),
                ({"container": f"current-container true {generation}"}, ["info", "container"], None),
                ({"container": f"current-container false {generation}", "image": generation},
                 ["info", "container", "image", "rm", "run"], None),
            ]
            for index, (inventory, expected_calls, error) in enumerate(cases):
                with self.subTest(inventory=inventory):
                    record = base / f"calls-{index}"
                    result = subprocess.run([str(started), "debian"],
                                            env={**env, **inventory, "STUB_RECORD": str(record)},
                                            capture_output=True, text=True)
                    calls = [json.loads(line) for line in record.read_text().splitlines()]
                    self.assertEqual([call[0] for call in calls], expected_calls)
                    if error is not None:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertIn(error, result.stderr)
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)
                    if "build" in expected_calls:
                        self.assertEqual(calls[expected_calls.index("build")],
                                         ["build", "--label", label, "-t", "termex-vm-debian:local",
                                          str(root / "docker" / "debian")])
                    if "rm" in expected_calls:
                        self.assertEqual(calls[expected_calls.index("rm")], ["rm", "current-container"])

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
                'if [[ "$1 $2" == "container inspect" || "$1 $2" == "image inspect" ]]; then exit 1; fi\n'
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
