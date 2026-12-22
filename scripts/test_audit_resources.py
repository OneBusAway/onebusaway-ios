#!/usr/bin/env python3
"""Unit tests for scripts/audit_resources."""

import subprocess
import sys
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "audit_resources"
auditor = SourceFileLoader("audit_resources", str(_script_path)).load_module()


class AuditResourcesTests(unittest.TestCase):
    def test_package_resources_all_exist(self):
        missing = auditor.verify_package_resources(REPO_ROOT)
        self.assertEqual(missing, [], f"Missing Package.swift resources: {missing}")

    def test_cli_self_test_passes(self):
        res = subprocess.run(
            [sys.executable, str(_script_path), "--self-test"],
            capture_output=True,
            text=True,
            encoding="utf-8",
        )
        self.assertEqual(res.returncode, 0, res.stderr)


if __name__ == "__main__":
    unittest.main()
