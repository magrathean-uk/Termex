#!/usr/bin/env python3
"""Checks sync_app_store_metadata.sh with a stand-in for the asc command."""
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parents[1]
FILES = ("description", "keywords", "promotional_text", "subtitle", "whats_new")

ASC = """#!/usr/bin/env bash
printf '%s\\n' "$1 $2 ${*:3}" >> "$STUB_CALLS"
case "$1 $2" in
  "versions list") echo '{"data": [{"id": "V", "versionString": "1.0"}]}' ;;
  "app-infos list") echo '{"data": [{"id": "I"}]}' ;;
  "app-info-localizations list"|"version-localizations list")
    echo '{"data": [{"id": "GB", "locale": "en-GB"}, {"id": "US", "locale": "en-US"}]}' ;;
  "app-info-localizations update") if [[ -n "$STUB_ERROR" ]]; then echo "$STUB_ERROR" >&2; exit 1; fi ;;
esac
"""


class MetadataSyncTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(tempfile.mkdtemp(prefix="termex-metadata-"))
        self.addCleanup(shutil.rmtree, self.root)
        (self.root / "scripts").mkdir()
        shutil.copy(REPO_ROOT / "scripts" / "sync_app_store_metadata.sh", self.root / "scripts")
        (self.root / "build-env.sh").write_text(
            f"XCODE_DERIVED_DATA_PATH='{self.root}/derived'\nSWIFTPM_SHARED_CACHE='{self.root}/packages'\n")
        (self.root / "asc").write_text(ASC)
        (self.root / "asc").chmod(0o755)
        self.metadata = self.root / "marketing/app-store/v1.0/metadata"
        for locale in ("en-GB", "en-US"):
            (self.metadata / locale).mkdir(parents=True)
            for name in FILES:
                (self.metadata / locale / f"{name}.txt").write_text(f"{name} {locale}\n")
            (self.metadata / locale / "description.txt").write_text(
                "Text\nTerms of Use (EULA): https://magrathean.uk/solutions/termex/terms/\n")

    def sync(self, *arguments, error=""):
        env = {k: v for k, v in os.environ.items() if not k.startswith("TERMEX_")}
        env.update({"TERMEX_BUILD_ENV": str(self.root / "build-env.sh"), "TERMEX_ASC_BIN": str(self.root / "asc"),
                    "STUB_CALLS": str(self.root / "calls"), "STUB_ERROR": error})
        return subprocess.run(["zsh", str(self.root / "scripts/sync_app_store_metadata.sh"),
                               "--marketing-version", "1.0", *arguments], env=env, capture_output=True, text=True)

    def test_every_locale_folder_is_sent(self):
        result = self.sync()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = (self.root / "calls").read_text()
        for name in ("GB", "US"):
            self.assertIn(f"version-localizations update --localization-id {name}", calls)

    def test_only_a_locked_field_is_a_warning(self):
        locked = self.sync(error="409 STATE_ERROR: Attribute 'subtitle' cannot be edited at this time")
        self.assertEqual(locked.returncode, 0, locked.stderr)
        self.assertIn("locked in App Store Connect", locked.stderr)

        refused = self.sync(error="403 This request is forbidden for security reasons")
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("403 This request is forbidden", refused.stderr)
        self.assertNotIn("synced App Store metadata", refused.stdout)

    def test_a_text_that_is_too_long_stops_before_any_call(self):
        (self.metadata / "en-US" / "subtitle.txt").write_text("x" * 31)
        result = self.sync()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("at most 30", result.stderr)
        self.assertFalse((self.root / "calls").exists())


if __name__ == "__main__":
    unittest.main()
