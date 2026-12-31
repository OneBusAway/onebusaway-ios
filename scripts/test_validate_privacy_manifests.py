#!/usr/bin/env python3
"""Unit tests for scripts/validate_privacy_manifests."""

import plistlib
import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "validate_privacy_manifests"
auditor = SourceFileLoader("validate_privacy_manifests", str(_script_path)).load_module()


class PrivacyManifestAuditorTests(unittest.TestCase):
    def test_current_repository_passes(self):
        errors = auditor.validate_repo(REPO_ROOT)
        self.assertEqual(errors, [], f"Unexpected privacy manifest errors: {errors}")

    def test_cli_self_test_passes(self):
        res = subprocess.run(
            [sys.executable, str(_script_path), "--self-test"],
            capture_output=True,
            text=True,
            encoding="utf-8",
        )
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_missing_file_timestamp_reason_fails(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            for spec in auditor.DEFAULT_TARGETS:
                (root / spec.manifest_rel_path).parent.mkdir(parents=True, exist_ok=True)
                for sdir in spec.source_dirs:
                    (root / sdir).mkdir(parents=True, exist_ok=True)
                with (root / spec.manifest_rel_path).open("wb") as f:
                    plistlib.dump({"NSPrivacyAccessedAPITypes": []}, f)

            (root / "OBAKitCore" / "File.swift").write_text(
                "let date = attrs[.modificationDate]\n",
                encoding="utf-8",
            )
            errors = auditor.validate_repo(root)
            self.assertTrue(
                any("NSPrivacyAccessedAPICategoryFileTimestamp" in e for e in errors),
                f"Expected FileTimestamp violation, got {errors}",
            )

    def _create_empty_repo(self, root: Path) -> None:
        for spec in auditor.DEFAULT_TARGETS:
            (root / spec.manifest_rel_path).parent.mkdir(parents=True, exist_ok=True)
            for sdir in spec.source_dirs:
                (root / sdir).mkdir(parents=True, exist_ok=True)
            with (root / spec.manifest_rel_path).open("wb") as f:
                plistlib.dump({"NSPrivacyAccessedAPITypes": []}, f)

    def test_strip_comments_and_strings_handles_nested_comments_and_literals(self):
        source = (
            '/* outer /* nested UserDefaults */ still commented systemUptime */\n'
            'let msg = "UserDefaults \\"systemFreeSize\\""\n'
            'let block = """\n'
            'attrs[.modificationDate]\n'
            '"""\n'
            'let live = ProcessInfo.processInfo.systemUptime\n'
            '// trailing comment without newline UserDefaults'
        )
        stripped = auditor.strip_comments_and_strings(source)
        self.assertEqual(stripped.count("systemUptime"), 1)
        self.assertNotIn("still commented", stripped)
        self.assertNotIn("UserDefaults", stripped)
        self.assertNotIn("systemFreeSize", stripped)
        self.assertNotIn("modificationDate", stripped)

    def test_detect_required_categories_finds_boot_time_and_disk_space(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "OBAKit").mkdir()
            (root / "OBAKit" / "Metrics.swift").write_text(
                "let up = ProcessInfo.processInfo.systemUptime\n"
                "let key = URLResourceKey.volumeAvailableCapacityForImportantUsageKey\n",
                encoding="utf-8",
            )
            (root / "OBAKit" / "Ignored.swift").write_text(
                'let note = "UserDefaults.standard"\n',
                encoding="utf-8",
            )
            found = auditor.detect_required_categories(root, ("OBAKit",))
        self.assertEqual(found.get("NSPrivacyAccessedAPICategorySystemBootTime"), ["OBAKit/Metrics.swift"])
        self.assertEqual(found.get("NSPrivacyAccessedAPICategoryDiskSpace"), ["OBAKit/Metrics.swift"])
        self.assertNotIn("NSPrivacyAccessedAPICategoryUserDefaults", found)

    def test_empty_reason_list_fails_validation(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._create_empty_repo(root)
            with (root / "OBAKitCore" / "PrivacyInfo.xcprivacy").open("wb") as f:
                plistlib.dump({
                    "NSPrivacyAccessedAPITypes": [{
                        "NSPrivacyAccessedAPIType": "NSPrivacyAccessedAPICategoryDiskSpace",
                        "NSPrivacyAccessedAPITypeReasons": ["   "],
                    }]
                }, f)
            (root / "OBAKitCore" / "Disk.swift").write_text("let free = attrs[.systemFreeSize]\n", encoding="utf-8")
            errors = auditor.validate_repo(root)
        self.assertTrue(
            any("empty NSPrivacyAccessedAPITypeReasons" in e for e in errors),
            f"Expected empty reasons error, got {errors}",
        )

    def test_missing_and_malformed_manifests_report_errors(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._create_empty_repo(root)
            (root / "OBAKitWatch" / "PrivacyInfo.xcprivacy").unlink()
            (root / "OBAWidget" / "PrivacyInfo.xcprivacy").write_text("<not valid plist", encoding="utf-8")
            errors = auditor.validate_repo(root)
        self.assertTrue(any("[OBAKitWatch] Missing PrivacyInfo.xcprivacy" in e for e in errors), errors)
        self.assertTrue(any("[OBAWidget] Failed to parse" in e for e in errors), errors)


if __name__ == "__main__":
    unittest.main()
