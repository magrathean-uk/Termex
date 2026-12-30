#!/usr/bin/env python3
"""Checks the UI test scripts with a stand-in for xcodebuild. Needs no Xcode."""
import json
import os
import plistlib
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = REPO_ROOT / "scripts"
CLASS = "TermexUITests/TermexUITests"

XCODEBUILD = """#!/usr/bin/env python3
import json, os, pathlib, sys
args = sys.argv[1:]
root = pathlib.Path(os.environ["STUB_ROOT"])
with open(root / "calls", "a") as f:
    f.write("call\\n")
calls = (root / "calls").read_text().count("call")
settings = {k: os.environ.get(k) for k in (
    "TEST_RUNNER_TERMEX_UI_TEST_LIVE_HOST",
    "TEST_RUNNER_TERMEX_UI_TEST_LIVE_PORT",
    "TEST_RUNNER_TERMEX_UI_TEST_LIVE_JUMP_HOST",
    "TEST_RUNNER_TERMEX_UI_TEST_JUMP_HOST",
)}
(root / "environment.json").write_text(json.dumps(settings))
with open(root / "runner-settings.jsonl", "a") as f:
    f.write(json.dumps(settings) + "\\n")
tests = [a.split(":", 1)[1] for a in args if a.startswith("-only-testing:")]
failures = os.environ.get("STUB_LOG", "")
print("Signing TermexUITests.xctrunner")
if failures and calls == 1:
    print(failures)
    sys.exit(65)
skipped = os.environ.get("STUB_SKIP", "").split()
nodes = [{"nodeType": "Test Case", "nodeIdentifier": "/".join(t.split("/")[-2:]) + "()",
          "result": "Skipped" if t.split("/")[-1] in skipped else "Passed"} for t in tests]
bundle = pathlib.Path(args[args.index("-resultBundlePath") + 1])
bundle.mkdir()
(bundle / "tests.json").write_text(json.dumps({"testNodes": [{"nodeType": "Test Plan", "children": nodes}]}))
"""

SWIFT = """#!/usr/bin/env python3
import json, os, pathlib, sys
root = pathlib.Path(os.environ["STUB_ROOT"])
log = root / "swift-calls"
with open(log, "a") as f:
    f.write(json.dumps(sys.argv[1:]) + "\\n")
if len(log.read_text().splitlines()) == int(os.environ.get("STUB_SWIFT_FAIL_CALL", "0")):
    sys.exit(3)
if "--filter" in sys.argv:
    login_matrix = os.environ.get("TERMEX_VM_LOGIN_JSON", "")
    (root / "package-login-json").write_text(login_matrix + "\\n")
    if os.environ.get("TERMEX_SFTP_MATRIX_REQUIRED") != "1" or not pathlib.Path(login_matrix).is_file():
        sys.exit(1)
"""

XCRUN = """#!/usr/bin/env bash
if [[ "$1" == xcresulttool ]]; then cat "${@: -1}/tests.json"; fi
"""


PREFLIGHT = """#!/usr/bin/env bash
if [[ ! -f "$TERMEX_VM_LOGIN_JSON" ]]; then
  echo "fixture preflight: missing login matrix" >&2
  exit 1
fi
"""

MATRIX_RECORDER = """#!/usr/bin/env bash
printf '%s\\n' "${TERMEX_VM_LOGIN_JSON:-}" > "$STUB_ROOT/matrix-login-json"
"""


class UITestScriptTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="termex-ui-scripts-"))
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "bin").mkdir()
        for name, text in (("xcodebuild", XCODEBUILD), ("xcrun", XCRUN), ("swift", SWIFT),
                           ("sshpass", "#!/usr/bin/env bash\nexit 0\n")):
            (self.root / "bin" / name).write_text(text)
            (self.root / "bin" / name).chmod(0o755)
        (self.root / "build-env.sh").write_text(
            f"XCODE_DERIVED_DATA_PATH='{self.root}/derived'\nSWIFTPM_SHARED_CACHE='{self.root}/packages'\n")
        (self.root / "scripts").mkdir()
        for name in ("ui_test_common.sh", "ui_test_results.py", "run_live_ui_tests.sh",
                     "run_vm_matrix_ui_tests.sh", "run_full_feature_gate.sh"):
            text = (SCRIPTS / name).read_text()
            text = text.replace("/tmp/termex-ui-test-config.plist", f"{self.root}/config.plist")
            (self.root / "scripts" / name).write_text(text)
        self.write_stub_script("preflight_vm_fixtures.sh", PREFLIGHT)
        self.live = {
            "TERMEX_UI_TEST_LIVE_HOST": "192.0.2.1", "TERMEX_UI_TEST_LIVE_USERNAME": "demo",
            "TERMEX_UI_TEST_PASSWORD_HOST": "192.0.2.1", "TERMEX_UI_TEST_PASSWORD_USERNAME": "demo",
            "TERMEX_UI_TEST_PASSWORD": "example",
        }

    def write_stub_script(self, name, text):
        path = self.root / "scripts" / name
        path.write_text(text)
        path.chmod(0o755)

    def run_script(self, script, **extra):
        env = {k: v for k, v in os.environ.items()
               if not k.startswith(("TERMEX_", "TEST_RUNNER_")) and k != "BOLYKI_DEV_LIBS"}
        env.update({"PATH": f"{self.root}/bin:{env['PATH']}", "STUB_ROOT": str(self.root), "TMPDIR": str(self.root),
                    "TERMEX_BUILD_ENV": str(self.root / "build-env.sh"), "TERMEX_UI_TEST_SET": "smoke",
                    "TERMEX_UI_TEST_DESTINATION": "platform=iOS Simulator,id=TEST"})
        env.update(extra)
        return subprocess.run(["bash", str(self.root / "scripts" / script)],
                              env=env, capture_output=True, text=True)

    def run_live(self, **extra):
        return self.run_script("run_live_ui_tests.sh", **extra)

    def make_vm_login(self, login_path):
        login_path.parent.mkdir(parents=True, exist_ok=True)
        key = self.root / "fixture-key"
        certificate = self.root / "fixture-cert"
        key.write_text("synthetic key")
        certificate.write_text("synthetic certificate")
        login_path.write_text(json.dumps({
            vm: {
                "host": host, "port": port, "name": vm, "guest_ssh_port": 22,
                "password_logins": [
                    {"username": "root", "password": "synthetic password"},
                    {"username": "test", "password": "synthetic password"},
                ],
                "cert_logins": [
                    {"username": "cert", "key": str(key), "cert": str(certificate)},
                    {"username": "key", "key": str(key)},
                ],
            }
            for vm, host, port in (("first", "192.0.2.1", 2201), ("second", "192.0.2.2", 2202))
        }))

    def calls(self):
        path = self.root / "calls"
        return path.read_text().count("call") if path.exists() else 0

    def common(self, command, *arguments, root=None):
        return subprocess.run(["bash", "-euo", "pipefail", "-c", f'source "{SCRIPTS}/ui_test_common.sh"; {command}',
                               "test", *map(str, arguments), str(root or REPO_ROOT)], capture_output=True, text=True)

    def run_gate(self, **extra):
        """Runs the full gate using stand-ins for Xcode, Swift and the live matrix."""
        self.write_stub_script("run_vm_matrix_ui_tests.sh", MATRIX_RECORDER)
        shutil.copytree(REPO_ROOT / "TermexUITests", self.root / "TermexUITests", dirs_exist_ok=True)
        login = self.root / "login.json"
        self.make_vm_login(login)
        for name in ("swift-calls", "calls"):
            (self.root / name).unlink(missing_ok=True)
        settings = {
            "TERMEX_VM_LIST": "first", "TERMEX_VM_LOGIN_JSON": str(login), "TERMEX_START_VM_FIXTURES": "0",
            "TERMEX_FEATURE_GATE_ARTIFACTS_DIR": str(self.root / "artifacts"),
            "TERMEX_UI_TEST_BATCH": "1", "TERMEX_UI_TEST_SHUTDOWN_BETWEEN": "0",
        }
        settings.update(extra)
        result = self.run_script("run_full_feature_gate.sh", **settings)
        log = self.root / "swift-calls"
        return result, [json.loads(line) for line in log.read_text().splitlines()] if log.exists() else []

    def gate_call(self, package, *flags, build="swiftpm-build", cache="swiftpm-cache", jobs="4"):
        if build == "swiftpm-build":
            build = f"{build}/{self.root.name}"
        return ["test", "--package-path", f"{self.root}/Packages/{package}", "--jobs", jobs,
                "--scratch-path", f"{self.root}/{build}/{package}", "--cache-path", f"{self.root}/{cache}", *flags]

    def gate_calls(self, **paths):
        pinned = "--force-resolved-versions"
        return [
            self.gate_call("ConfigKit", **paths),
            self.gate_call("TerminalKit", **paths),
            self.gate_call("AgentKit", pinned, **paths),
            self.gate_call("SSHCore", pinned, **paths),
            self.gate_call("SSHHybridKEX", **paths),
            self.gate_call("swift-nio-ssh", **paths),
            self.gate_call("SSHCore", pinned, "--filter", "SFTPMatrixLiveTests|LiveSFTPIntegrationTests", **paths),
        ]

    def test_gate_runs_every_package_with_the_documented_flags(self):
        result, calls = self.run_gate()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, self.gate_calls())

        # Every such command in the runbook, also one inside a sentence.
        commands = re.findall(r"swift test --package-path Packages/(\S+)([^`\n]*)",
                              (REPO_ROOT / "docs/development/runbook.md").read_text())
        documented = {(package, "--force-resolved-versions" in flags) for package, flags in commands}
        self.assertEqual({(call[2].split("/")[-1], "--force-resolved-versions" in call) for call in calls}, documented)

    def test_gate_uses_the_given_package_folders_and_jobs(self):
        result, calls = self.run_gate(TERMEX_SWIFTPM_BUILD_ROOT=str(self.root / "my-build"),
                                      TERMEX_SWIFTPM_CACHE_PATH=str(self.root / "my-cache"), TERMEX_SWIFTPM_JOBS="2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, self.gate_calls(build="my-build", cache="my-cache", jobs="2"))

    def test_gate_stops_at_the_first_failed_package(self):
        for number in range(1, len(self.gate_calls()) + 1):
            with self.subTest(call=number):
                result, calls = self.run_gate(STUB_SWIFT_FAIL_CALL=str(number))
                self.assertEqual(result.returncode, 3, result.stderr)
                self.assertEqual(calls, self.gate_calls()[:number])

    def test_live_run_stops_before_the_build_without_settings(self):
        result = self.run_live()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("TERMEX_UI_TEST_LIVE_HOST", result.stderr)
        self.assertEqual(self.calls(), 0)

    def test_live_run_hands_the_settings_to_the_test_process(self):
        result = self.run_live(**self.live)
        self.assertEqual(result.returncode, 0, result.stderr)
        environment = json.loads((self.root / "environment.json").read_text())
        self.assertEqual(environment["TEST_RUNNER_TERMEX_UI_TEST_LIVE_HOST"], "192.0.2.1")

    def test_live_run_fails_when_a_test_was_skipped(self):
        skipped = "testOnboardingAllowsSlowHostTrustAndDisconnectsFromTerminalWhenConfigured"
        result = self.run_live(STUB_SKIP=skipped, **self.live)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(f"{skipped} (skipped)", result.stderr)
        self.assertEqual(self.calls(), 1)

    def test_live_run_leaves_out_only_the_jump_host_test(self):
        certificate = {f"TERMEX_UI_TEST_CERT_{key}": "example" for key in ("HOST", "USERNAME", "TEXT", "KEY_TEXT")}
        result = self.run_live(TERMEX_UI_TEST_SET="full", **self.live, **certificate)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Leaving out the jump host test", result.stderr)

        result = self.run_live(TERMEX_UI_TEST_SET="full", **self.live)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("TERMEX_UI_TEST_CERT_TEXT", result.stderr)

    def test_live_run_repeats_a_failed_launch_but_not_a_failed_test(self):
        launch = self.run_live(STUB_LOG="FBSOpenApplicationServiceErrorDomain", **self.live)
        self.assertEqual(launch.returncode, 0, launch.stderr)
        self.assertEqual(self.calls(), 2)

        (self.root / "calls").unlink()
        failed = self.run_live(STUB_LOG="Test Case '-[TermexUITests.TermexUITests testA]' failed (1.0 seconds).", **self.live)
        self.assertEqual(failed.returncode, 65)
        self.assertEqual(self.calls(), 1)

    def test_matrix_uses_only_each_machine_settings_and_preserves_the_standalone_fixture(self):
        vm_root = self.root / "vms"
        self.make_vm_login(vm_root / "login.json")
        config_path = self.root / "config.plist"
        original = plistlib.dumps({"TERMEX_UI_TEST_LIVE_HOST": "192.0.2.3"})
        settings = {
            "TERMEX_VM_ROOT": str(vm_root), "TERMEX_VM_LIST": "first second",
            "TERMEX_VM_PREPARE_PLAIN_KEYS": "0", "TERMEX_VM_PREPARE_TMUX": "0",
            "TERMEX_UI_TEST_ONLY": f"{CLASS}/testOnboardingAllowsSlowHostTrustAndDisconnectsFromTerminalWhenConfigured",
            "TERMEX_UI_TEST_STRICT": "1",
            "TEST_RUNNER_TERMEX_UI_TEST_LIVE_HOST": "192.0.2.4",
            "TEST_RUNNER_TERMEX_UI_TEST_LIVE_JUMP_HOST": "192.0.2.4",
        }
        for failure in ("", "Test Case '-[TermexUITests.TermexUITests testA]' failed (1.0 seconds)."):
            with self.subTest(failure=failure):
                (self.root / "calls").unlink(missing_ok=True)
                (self.root / "runner-settings.jsonl").unlink(missing_ok=True)
                config_path.write_bytes(original)
                result = self.run_script("run_vm_matrix_ui_tests.sh", STUB_LOG=failure, **settings)
                self.assertEqual(result.returncode, 65 if failure else 0, result.stdout + result.stderr)
                self.assertTrue(config_path.is_file(), "The matrix removed the standalone login configuration")
                self.assertEqual(config_path.read_bytes(), original)
                records = [json.loads(line) for line in (self.root / "runner-settings.jsonl").read_text().splitlines()]
                expected = [("192.0.2.1", "2201")] if failure else [("192.0.2.1", "2201"), ("192.0.2.2", "2202")]
                self.assertEqual([
                    (record["TEST_RUNNER_TERMEX_UI_TEST_LIVE_HOST"], record["TEST_RUNNER_TERMEX_UI_TEST_LIVE_PORT"])
                    for record in records
                ], expected)
                self.assertTrue(all(record["TEST_RUNNER_TERMEX_UI_TEST_LIVE_JUMP_HOST"] is None for record in records))
                self.assertEqual([record["TEST_RUNNER_TERMEX_UI_TEST_JUMP_HOST"] for record in records],
                                 [host for host, _ in expected])

    def test_feature_gate_passes_the_resolved_login_matrix_to_both_live_lanes(self):
        shutil.copytree(REPO_ROOT / "TermexUITests", self.root / "TermexUITests")
        self.write_stub_script("run_vm_matrix_ui_tests.sh", MATRIX_RECORDER)
        vm_root = self.root / "vms"
        settings = {
            "TERMEX_VM_ROOT": str(vm_root), "TERMEX_VM_LIST": "first second",
            "TERMEX_START_VM_FIXTURES": "0", "TERMEX_UI_TEST_BATCH": "1",
            "TERMEX_UI_TEST_SHUTDOWN_BETWEEN": "0",
        }
        for override in (None, self.root / "custom path" / "custom.json"):
            with self.subTest(override=override):
                login = override or vm_root / "login.json"
                self.make_vm_login(login)
                environment = {"TERMEX_VM_LOGIN_JSON": str(override)} if override else {}
                result = self.run_script("run_full_feature_gate.sh", **settings, **environment)
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
                for filename in ("matrix-login-json", "package-login-json"):
                    self.assertEqual((self.root / filename).read_text().strip(), str(login))
        (vm_root / "login.json").unlink()
        (self.root / "package-login-json").unlink()
        result = self.run_script("run_full_feature_gate.sh", **settings)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("fixture preflight: missing login matrix", result.stderr)
        self.assertFalse((self.root / "package-login-json").exists())

    def test_a_failed_test_in_the_log_is_never_a_launch_failure(self):
        log = self.root / "log"
        log.write_text("FBSOpenApplicationServiceErrorDomain\n"
                       "Test Case '-[TermexUITests.TermexUITests testB]' failed (1.0 seconds).\n")
        self.assertNotEqual(self.common('ui_runner_launch_failed "$1"', log).returncode, 0)
        self.assertEqual(self.common('ui_failed_tests "$1"', log).stdout.strip(), "testB")

    def test_every_ui_test_is_run_by_the_gate_or_listed(self):
        result = self.common('ui_check_test_lists "$1"')
        self.assertEqual(result.returncode, 0, result.stderr)
        gate = self.common('ui_non_live_tests "$1"').stdout.split()
        self.assertIn(f"{CLASS}/testDemoDownloadOfExistingFileAsksBeforeReplacing", gate)
        self.assertNotIn(f"{CLASS}/testOnboardingAllowsSlowHostTrustAndDisconnectsFromTerminalWhenConfigured", gate)

    def test_an_unlisted_live_test_is_reported(self):
        shutil.copytree(REPO_ROOT / "TermexUITests", self.root / "TermexUITests")
        (self.root / "TermexUITests" / "NewUITests.swift").write_text(
            "final class NewUITests: XCTestCase {\n    func testNewLive() throws {\n"
            "        _ = try requireLiveSSHConfiguration(\"\")\n    }\n    func testPlain() {\n    }\n}\n")
        result = self.common('ui_check_test_lists "$1"', root=self.root)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("NewUITests/testNewLive", result.stderr)
        self.assertNotIn("testPlain", result.stderr)

    def test_strict_mode_fails_after_a_retry(self):
        for strict, expected in (("0", 0), ("1", 1)):
            log = self.root / f"retries-{strict}"
            result = self.common('UI_RETRY_LOG="$1"; TERMEX_UI_TEST_STRICT="$2"; '
                                 'ui_record_retry testA 2 "UI test failed"; ui_print_retry_summary', log, strict)
            self.assertEqual(result.returncode, expected)
            self.assertIn("testA: passed on attempt 2", result.stdout)


CAPTURE_XCODEBUILD = """#!/usr/bin/env python3
import os, pathlib, sys
root = pathlib.Path(os.environ["TEST_RUNNER_TERMEX_ASC_SCREENSHOT_DIR"])
for shot in os.environ["STUB_SHOTS"].split():
    (root / shot).parent.mkdir(exist_ok=True)
    (root / shot).write_text("" if shot in os.environ.get("STUB_EMPTY", "").split() else "new")
sys.exit(int(os.environ.get("STUB_STATUS", "0")))
"""

MAGICK = """#!/usr/bin/env python3
import os, pathlib, sys
log = pathlib.Path(os.environ["STUB_ROOT"]) / "magick-calls"
with open(log, "a") as f:
    f.write(sys.argv[1] + "\\n")
failed = len(log.read_text().splitlines()) == int(os.environ.get("STUB_MAGICK_FAIL_CALL", "0"))
pathlib.Path(sys.argv[-1].removeprefix("PNG24:")).write_text("" if failed else "converted")
sys.exit(4 if failed else 0)
"""


@unittest.skipUnless(shutil.which("zsh"), "capture_asc_screenshots.sh needs zsh")
class CaptureScreenshotTests(unittest.TestCase):
    SHOTS = [path.name for path in sorted((REPO_ROOT / "marketing/app-store/screenshots/iPhone17ProMax").glob("*.png"))]

    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="termex-capture-")).resolve()
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "bin").mkdir()
        for name, text in (("xcodebuild", CAPTURE_XCODEBUILD), ("magick", MAGICK), ("xcrun", "#!/bin/sh\n")):
            (self.root / "bin" / name).write_text(text)
            (self.root / "bin" / name).chmod(0o755)
        # Both families and other pictures from before.
        self.out = self.root / "out"
        for name in [f"{family}/{shot}" for family in ("iphone", "ipad") for shot in self.SHOTS] + ["old/test.png"]:
            (self.out / name).parent.mkdir(parents=True, exist_ok=True)
            (self.out / name).write_text("old")
        self.before = self.files()

    def files(self):
        return {str(path.relative_to(self.out)): path.read_text() for path in self.out.rglob("*") if path.is_file()}

    def capture(self, shots, out=None, **extra):
        env = {k: v for k, v in os.environ.items() if k != "XCODEBUILD_WRAPPER"}
        env.update({"PATH": f"{self.root}/bin:{env['PATH']}", "STUB_ROOT": str(self.root), "STUB_SHOTS": " ".join(shots)})
        env.update(extra)
        return subprocess.run(["zsh", str(SCRIPTS / "capture_asc_screenshots.sh"), "--device", "TEST",
                               "--out", str(out or self.out)], env=env, cwd=self.root, capture_output=True, text=True)

    def converted(self):
        log = self.root / "magick-calls"
        return [Path(line) for line in log.read_text().splitlines()] if log.exists() else []

    def assert_unchanged(self, result):
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.files(), self.before)
        self.assertEqual(sorted(path.name for path in self.out.iterdir()), ["ipad", "iphone", "old"])

    def test_the_expected_set_is_the_one_the_ui_test_takes(self):
        source = (REPO_ROOT / "TermexUITests/MarketingScreenshotTests.swift").read_text()
        body = source.split("func testAppStoreScreenshots()")[1].split("\n    }\n")[0]
        self.assertEqual(sorted(f"{name}.png" for name in re.findall(r'saveScreenshot\(named: "([^"]+)"', body)), self.SHOTS)

    def test_only_the_new_set_is_converted_and_replaced(self):
        result = self.capture([f"ipad/{shot}" for shot in self.SHOTS])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([path.name for path in self.converted()], self.SHOTS)
        self.assertFalse(any(path.is_relative_to(self.out / name) for path in self.converted()
                             for name in ("iphone", "ipad", "old")))
        self.assertEqual(self.files(), {**self.before, **{f"ipad/{shot}": "converted" for shot in self.SHOTS}})
        self.assertEqual(sorted(path.name for path in self.out.iterdir()), ["ipad", "iphone", "old"])
        self.assertEqual(result.stdout.splitlines(), [str(self.out / "ipad" / shot) for shot in self.SHOTS])

    def test_a_new_relative_folder_is_filled(self):
        result = self.capture([f"iphone/{shot}" for shot in self.SHOTS], out="fresh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(path.name for path in (self.root / "fresh/iphone").iterdir()), self.SHOTS)

    def test_an_incomplete_capture_fails_and_keeps_the_earlier_output(self):
        full = [f"iphone/{shot}" for shot in self.SHOTS]
        cases = {
            "skipped": ([], {}),
            "one missing": (full[:-1], {}),
            "one empty": (full, {"STUB_EMPTY": full[0]}),
            "one unknown": (full + ["iphone/09-new.png"], {}),
            "two families": (full + ["ipad/" + self.SHOTS[0]], {}),
            "unknown family": ([f"watch/{shot}" for shot in self.SHOTS], {}),
        }
        for name, (shots, extra) in cases.items():
            with self.subTest(name):
                result = self.capture(shots, **extra)
                self.assert_unchanged(result)
                self.assertIn("The earlier output is unchanged", result.stderr)
                self.assertEqual(self.converted(), [])

    def test_an_incomplete_capture_names_the_pictures(self):
        result = self.capture([f"iphone/{shot}" for shot in self.SHOTS[1:]] + ["iphone/09-new.png"])
        self.assertIn(f"Missing or empty: {self.SHOTS[0]}. Not expected: 09-new.png.", result.stderr)

    def test_a_failed_replacement_puts_the_earlier_set_back(self):
        (self.root / "bin" / "mv").write_text(
            f'#!/bin/sh\necho >> "$STUB_ROOT/moves"\n[ "$(wc -l < "$STUB_ROOT/moves")" -ne 2 ] || exit 9\n'
            f'exec {shutil.which("mv")} "$@"\n')
        (self.root / "bin" / "mv").chmod(0o755)
        result = self.capture([f"iphone/{shot}" for shot in self.SHOTS])
        self.assertEqual(result.returncode, 9, result.stderr)
        self.assert_unchanged(result)

    def test_a_set_published_by_another_capture_is_left_alone(self):
        (self.root / "bin" / "mv").write_text(
            f'#!/bin/sh\n{shutil.which("mv")} "$@"\n'
            '[ -e "$2/other.png" ] || { mkdir -p "$OUT/iphone" && echo other > "$OUT/iphone/other.png"; }\n')
        (self.root / "bin" / "mv").chmod(0o755)
        result = self.capture([f"iphone/{shot}" for shot in self.SHOTS], OUT=str(self.out))
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("Another capture", result.stderr)
        self.assertEqual([path.name for path in (self.out / "iphone").iterdir()], ["other.png"])

    def test_a_failed_test_run_or_conversion_keeps_the_earlier_output(self):
        full = [f"iphone/{shot}" for shot in self.SHOTS]
        result = self.capture(full, STUB_STATUS="65")
        self.assertEqual(result.returncode, 65, result.stderr)
        self.assert_unchanged(result)
        self.assertEqual(self.converted(), [])

        result = self.capture(full, STUB_MAGICK_FAIL_CALL="4")
        self.assertEqual(result.returncode, 4, result.stderr)
        self.assert_unchanged(result)
        self.assertEqual(len(self.converted()), 4)


if __name__ == "__main__":
    unittest.main()
