#!/usr/bin/env python3
import json
import importlib.util
import os
import signal
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
WRAPPER = ROOT / "scripts" / "run_isolated_tmux_fixture.py"

FAKE_DOCKER = '''#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
state_path = pathlib.Path(os.environ["FIXTURE_FAKE_STATE"])
state = json.loads(state_path.read_text()) if state_path.exists() else {"objects": {}, "calls": []}
state["calls"].append(args)
state.setdefault("endpoints", []).append([os.environ.get("DOCKER_HOST"), os.environ.get("DOCKER_CONTEXT")])
objects = state["objects"]
result = 0
if args[:2] == ["context", "inspect"]: print("unix:///test.sock")
elif args[0] == "info": pass
elif args[:2] in (["container", "ls"], ["image", "ls"]):
    if os.environ.get("FAIL_LIST") == "1": result = 1
    else:
        query = args[args.index("--filter") + 1].split("=", 1)[1]
        query = query.removeprefix("^").removesuffix("$")
        if query in objects: print(objects[query]["id"], query)
elif args[:2] in (["container", "inspect"], ["image", "inspect"]):
    target = args[-1]
    item = objects.get(target) or next((v for v in objects.values() if v["id"] == target), None)
    if not item:
        result = 1
    elif "--format" in args:
        print(item["id"], item["label"])
elif args[0] == "build":
    iid = "sha256:" + ("1" if not any(v["id"].startswith("sha256:1") for v in objects.values()) else "2") * 64
    tag = args[args.index("-t") + 1]
    label = args[args.index("--label") + 1].split("=", 1)[1]
    pathlib.Path(args[args.index("--iidfile") + 1]).write_text(iid)
    objects[tag] = {"id": iid, "label": label}
elif args[0] == "run":
    name = args[args.index("--name") + 1]
    label = args[args.index("--label") + 1].split("=", 1)[1]
    cid = ("a" if not any(v["id"] == "a" * 64 for v in objects.values()) else "b") * 64
    pathlib.Path(args[args.index("--cidfile") + 1]).write_text(cid)
    objects[name] = {"id": cid, "label": label}
elif args[0] == "rm":
    for name, item in list(objects.items()):
        if item["id"] == args[-1]: del objects[name]
elif args[:2] == ["image", "rm"]:
    for name, item in list(objects.items()):
        if item["id"] == args[-1]: del objects[name]
else: result = 2
state_path.write_text(json.dumps(state))
sys.exit(result)
'''


class FixtureLifecycleTests(unittest.TestCase):
    def test_cleanup_keeps_a_foreign_resource_with_the_expected_name(self):
        spec = importlib.util.spec_from_file_location("termex_fixture", WRAPPER)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        with tempfile.TemporaryDirectory(prefix="termex-foreign-test-") as tmp:
            base = Path(tmp)
            docker = base / "docker"
            docker.write_text(FAKE_DOCKER)
            docker.chmod(0o700)
            state = base / "state.json"
            foreign = {"guest": {"id": "f" * 64, "label": "foreign"},
                       "image:local": {"id": "sha256:" + "f" * 64, "label": "foreign"}}
            state.write_text(json.dumps({"objects": foreign, "calls": []}))
            (base / "images").mkdir()
            (base / "images" / "debian.cid").write_text("a" * 64)
            (base / "images" / "debian.iid").write_text("sha256:" + "a" * 64)
            runtime = {"namespace": "our-job", "vms": {"debian": {"container": "guest", "image": "image:local"}}}
            env = {**os.environ, "FIXTURE_FAKE_STATE": str(state)}
            self.assertFalse(module.cleanup(str(docker), base, runtime, env))
            data = json.loads(state.read_text())
            self.assertEqual(data["objects"], foreign)
            self.assertFalse(any(call[0] == "rm" or call[:2] == ["image", "rm"] for call in data["calls"]))

    def run_fixture(self, mode):
        with tempfile.TemporaryDirectory(prefix="termex-lifecycle-test-") as tmp:
            base = Path(tmp)
            fakebin = base / "bin"
            fakebin.mkdir()
            docker = fakebin / "docker"
            docker.write_text(FAKE_DOCKER)
            docker.chmod(0o700)
            for name, source in {
                "ssh-keyscan": '#!/bin/sh\necho "[127.0.0.1]:1 ssh-ed25519 fake"\n',
                "ssh": '#!/bin/sh\nprintf "%s\\n" "$*" >> "$SSH_CALLS"\n[ "${FAIL_SSH:-0}" != 1 ]\n',
                "ssh-keygen": '#!/bin/sh\nif [ "$1" = -lf ]; then echo "256 SHA256:fixture test"; else exec /usr/bin/ssh-keygen "$@"; fi\n',
            }.items():
                executable = fakebin / name
                executable.write_text(source)
                executable.chmod(0o700)
            state = base / "state.json"
            state.write_text(json.dumps({"objects": {"foreign": {"id": "f" * 64, "label": "foreign"}}, "calls": []}))
            env = {**os.environ, "PATH": f'{fakebin}:{os.environ["PATH"]}', "TERMEX_DOCKER_CMD": str(docker),
                   "FIXTURE_FAKE_STATE": str(state), "COLIMA_HOME": str(base / "colima"),
                   "DOCKER_CONFIG": str(base / "docker"), "DOCKER_HOST": "unix:///test.sock",
                   "TMPDIR": str(base), "TERMEX_FIXTURE_JOURNAL_DIR": str(base / "journals"),
                   "FAIL_SSH": "1" if mode == "missing" else "0",
                   "FAIL_LIST": "1" if mode == "inspect-fail" else "0", "SSH_CALLS": str(base / "ssh-calls"),
                   "DOCKER_CONTEXT": "changing-context"}
            command = [sys.executable, "-c", "import os,signal; os.kill(os.getppid(), signal.SIGTERM)"] if mode == "interrupt" else [sys.executable, "-c", "import os; assert os.path.isfile(os.environ['TERMEX_VM_LOGIN_JSON'])"]
            result = subprocess.run([str(WRAPPER), "--port", "debian=32100", "--port", "fedora=32101",
                                     "--ready-timeout", "1", "--", *command], env=env, capture_output=True, text=True, timeout=30)
            data = json.loads(state.read_text())
            if mode == "inspect-fail":
                journals = list((base / "journals").glob("*.json"))
                self.assertEqual(len(journals), 1)
                journal_text = journals[0].read_text()
                self.assertIn('"endpoint": "unix:///test.sock"', journal_text)
                self.assertNotIn("password", journal_text.lower())
                self.assertFalse(any(path.name.startswith("termex-tmux-fixture-") for path in base.iterdir()))
                retry = subprocess.run([str(WRAPPER), "--recover", str(journals[0])],
                                       env={**env, "FAIL_LIST": "0"}, capture_output=True, text=True, timeout=30)
                self.assertEqual(retry.returncode, 0, retry.stderr)
                self.assertFalse(journals[0].exists())
                data = json.loads(state.read_text())
            self.assertEqual(data["objects"], {"foreign": {"id": "f" * 64, "label": "foreign"}})
            self.assertFalse(any(path.name.startswith("termex-tmux-fixture-") for path in base.iterdir()))
            self.assertNotIn("TERMEX_ROOT_PASSWORD=", json.dumps(data["calls"]))
            self.assertEqual(data["endpoints"][0][1], "changing-context")
            self.assertTrue(all(endpoint == ["unix:///test.sock", None] for endpoint in data["endpoints"][1:]))
            if mode != "missing":
                ssh_args = (base / "ssh-calls").read_text()
                for option in ("-F /dev/null", "ProxyCommand=none", "ProxyJump=none", "IdentityAgent=none",
                               "ClearAllForwardings=yes", "ForwardAgent=no", "GlobalKnownHostsFile=/dev/null"):
                    self.assertIn(option, ssh_args)
            return result, data["calls"]

    def test_success_cleanup_preserves_foreign_resources(self):
        result, calls = self.run_fixture("success")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sum(call[0] == "rm" for call in calls), 2)
        self.assertEqual(sum(call[:2] == ["image", "rm"] for call in calls), 2)
        for call in (entry for entry in calls if entry[:2] == ["image", "rm"]):
            self.assertEqual(call[2], "--no-prune")
            self.assertTrue(call[3].startswith("sha256:"))
        self.assertIn("fingerprint=SHA256:fixture", result.stdout)

    def test_readiness_failure_cleans_started_guest(self):
        result, calls = self.run_fixture("missing")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("did not become SSH/tmux ready", result.stderr)
        self.assertEqual(sum(call[0] == "rm" for call in calls), 1)
        self.assertEqual(sum(call[:2] == ["image", "rm"] for call in calls), 1)

    def test_interruption_cleans_both_guests(self):
        result, calls = self.run_fixture("interrupt")
        self.assertEqual(result.returncode, 130, result.stderr)
        self.assertEqual(sum(call[0] == "rm" for call in calls), 2)
        self.assertEqual(sum(call[:2] == ["image", "rm"] for call in calls), 2)

    def test_inspection_failure_keeps_recoverable_journal(self):
        result, _ = self.run_fixture("inspect-fail")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--recover", result.stderr)


if __name__ == "__main__":
    unittest.main()
