#!/usr/bin/env python3
"""Unit tests for scripts/audit_resources."""

import importlib.util
import subprocess
import sys
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "audit_resources"
# The script has no .py extension, so it needs an explicit source loader.
_loader = SourceFileLoader("audit_resources", str(_script_path))
_spec = importlib.util.spec_from_loader("audit_resources", _loader)
auditor = importlib.util.module_from_spec(_spec)
_loader.exec_module(auditor)


class AuditResourcesTests(unittest.TestCase):
    def test_package_resources_all_exist(self):
        missing = auditor.verify_package_resources(REPO_ROOT)
        self.assertEqual(missing, [], f"Missing Package.swift resources: {missing}")

    def test_each_asset_set_is_listed_once(self):
        assets = auditor.collect_asset_sets(REPO_ROOT)
        repeated = {name: paths for name, paths in assets.items() if len(paths) != len(set(paths))}
        self.assertEqual(repeated, {}, f"Asset sets listed more than once: {repeated}")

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
