#!/usr/bin/env python3
"""Unit tests for scripts/verify_spm_consumer."""

import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "verify_spm_consumer"
verifier = SourceFileLoader("verify_spm_consumer", str(_script_path)).load_module()


class VerifySPMConsumerTests(unittest.TestCase):
    def test_self_test_flag_succeeds(self):
        res = subprocess.run(
            [sys.executable, str(_script_path), "--self-test"],
            capture_output=True,
            text=True,
            encoding="utf-8",
        )
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_generated_package_references_all_three_products(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            verifier.write_consumer_package(tmp, REPO_ROOT)
            manifest = (tmp / "Package.swift").read_text(encoding="utf-8")
            self.assertIn('.product(name: "OBAKitCore"', manifest)
            self.assertIn('.product(name: "OBAKit"', manifest)
            self.assertIn('.product(name: "OBAKitWatch"', manifest)
            self.assertIn('.swiftLanguageMode(.v6)', manifest)
            self.assertFalse((tmp / "Package.resolved").exists())

    def test_build_command_enables_cas_and_omits_resolved_pinning(self):
        cmd = verifier.build_command("ConsumeriOS", "generic/platform=iOS", "DerivedData-Consumer", "/tmp/spm", "/tmp/cas")
        self.assertIn("COMPILATION_CACHE_ENABLE_CACHING=YES", cmd)
        self.assertTrue(any(arg.startswith("COMPILATION_CACHE_CAS_PATH=") for arg in cmd))
        self.assertNotIn("-onlyUsePackageVersionsFromResolvedFile", cmd)


if __name__ == "__main__":
    unittest.main()
