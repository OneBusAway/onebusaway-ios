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


if __name__ == "__main__":
    unittest.main()
