#!/usr/bin/env python3
"""Checks the UI test scripts with a stand-in for xcodebuild. Needs no Xcode."""
import json
import os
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
(root / "environment.json").write_text(json.dumps(dict(os.environ)))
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

XCRUN = """#!/usr/bin/env bash
if [[ "$1" == xcresulttool ]]; then cat "${@: -1}/tests.json"; fi
"""


class UITestScriptTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="termex-ui-scripts-"))
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "bin").mkdir()
        for name, text in (("xcodebuild", XCODEBUILD), ("xcrun", XCRUN)):
            (self.root / "bin" / name).write_text(text)
            (self.root / "bin" / name).chmod(0o755)
        (self.root / "build-env.sh").write_text(
            f"XCODE_DERIVED_DATA_PATH='{self.root}/derived'\nSWIFTPM_SHARED_CACHE='{self.root}/packages'\n")
        (self.root / "scripts").mkdir()
        for name in ("ui_test_common.sh", "ui_test_results.py", "run_live_ui_tests.sh"):
            text = (SCRIPTS / name).read_text()
            text = text.replace("/tmp/termex-ui-test-config.plist", f"{self.root}/config.plist")
            (self.root / "scripts" / name).write_text(text)
        self.live = {
            "TERMEX_UI_TEST_LIVE_HOST": "192.0.2.1", "TERMEX_UI_TEST_LIVE_USERNAME": "demo",
            "TERMEX_UI_TEST_PASSWORD_HOST": "192.0.2.1", "TERMEX_UI_TEST_PASSWORD_USERNAME": "demo",
            "TERMEX_UI_TEST_PASSWORD": "example",
        }

    def run_live(self, **extra):
        env = {k: v for k, v in os.environ.items() if not k.startswith(("TERMEX_", "TEST_RUNNER_"))}
        env.update({"PATH": f"{self.root}/bin:{env['PATH']}", "STUB_ROOT": str(self.root), "TMPDIR": str(self.root),
                    "TERMEX_BUILD_ENV": str(self.root / "build-env.sh"), "TERMEX_UI_TEST_SET": "smoke",
                    "TERMEX_UI_TEST_DESTINATION": "platform=iOS Simulator,id=TEST"})
        env.update(extra)
        return subprocess.run(["bash", str(self.root / "scripts" / "run_live_ui_tests.sh")],
                              env=env, capture_output=True, text=True)

    def calls(self):
        path = self.root / "calls"
        return path.read_text().count("call") if path.exists() else 0

    def common(self, command, *arguments, root=None):
        return subprocess.run(["bash", "-euo", "pipefail", "-c", f'source "{SCRIPTS}/ui_test_common.sh"; {command}',
                               "test", *map(str, arguments), str(root or REPO_ROOT)], capture_output=True, text=True)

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
        skipped = "testOnboardingCreatesServerAgainstLiveSSHWhenConfigured"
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
        self.assertNotIn(f"{CLASS}/testOnboardingCreatesServerAgainstLiveSSHWhenConfigured", gate)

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


if __name__ == "__main__":
    unittest.main()
