#!/usr/bin/env python3
"""Unit tests for scripts/audit_resources."""

import importlib.util
import json
import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "audit_resources"
_loader = SourceFileLoader("audit_resources", str(_script_path))
auditor = importlib.util.module_from_spec(importlib.util.spec_from_loader(_loader.name, _loader))
_loader.exec_module(auditor)


def _run_cli(*args: str) -> subprocess.CompletedProcess:
    return subprocess.run(
        [sys.executable, str(_script_path), *args],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )


class AuditResourcesTests(unittest.TestCase):
    def test_package_resources_all_exist(self):
        missing = auditor.verify_package_resources(REPO_ROOT)
        self.assertEqual(missing, [], f"Missing Package.swift resources: {missing}")

    def test_assets_xcassets_catalog_is_scanned_once(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "Apps" / "Assets.xcassets" / "icon.imageset").mkdir(parents=True)
            assets = auditor.collect_asset_sets(root)
        self.assertEqual(assets, {"icon": ["Apps/Assets.xcassets/icon.imageset"]})

    def test_cli_self_test_passes(self):
        res = _run_cli("--self-test")
        self.assertEqual(res.returncode, 0, res.stderr)

    def test_find_package_resources_handles_missing_and_both_directives(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self.assertEqual(auditor.find_package_resources(root), [])
            (root / "Package.swift").write_text(
                'resources: [.process("A/foo.plist"), .copy("B/bar.json")]\n',
                encoding="utf-8",
            )
            self.assertEqual(
                auditor.find_package_resources(root),
                ["A/foo.plist", "B/bar.json"],
            )

    def test_verify_package_resources_checks_all_supported_roots(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            for rel in (
                "OBAKit/r1.plist",
                "OBAKitCore/r2.plist",
                "OBAKitWatch/r3.plist",
                "r4.plist",
            ):
                target = root / rel
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text("<plist/>", encoding="utf-8")
            (root / "Package.swift").write_text(
                'resources: [.process("r1.plist"), .process("r2.plist"), .copy("r3.plist"), .copy("r4.plist"), .process("missing.plist")]\n',
                encoding="utf-8",
            )
            self.assertEqual(auditor.verify_package_resources(root), ["missing.plist"])

    def test_collect_asset_sets_includes_colorsets_and_skips_build_dirs(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "OBAKit" / "Theme.xcassets" / "brand.colorset").mkdir(parents=True)
            (root / "OBAWidget" / "Widget.xcassets" / "brand.colorset").mkdir(parents=True)
            (root / ".build" / "Ignorable.xcassets" / "ghost.imageset").mkdir(parents=True)
            (root / "DerivedData" / "Ignorable.xcassets" / "ghost2.imageset").mkdir(parents=True)
            assets = auditor.collect_asset_sets(root)
        self.assertEqual(
            assets,
            {
                "brand": [
                    "OBAKit/Theme.xcassets/brand.colorset",
                    "OBAWidget/Widget.xcassets/brand.colorset",
                ]
            },
        )

    def test_collect_source_corpus_filters_extensions_and_xcassets(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "OBAKit" / "Assets.xcassets").mkdir(parents=True)
            (root / "OBAKit" / "Assets.xcassets" / "inside.swift").write_text("from_xcassets", encoding="utf-8")
            (root / "OBAKit" / "notes.md").write_text("from_markdown", encoding="utf-8")
            (root / "OBAKit" / "View.swift").write_text("from_swift", encoding="utf-8")
            (root / "OBAWidget").mkdir(parents=True)
            (root / "OBAWidget" / "Info.plist").write_text("from_plist", encoding="utf-8")
            corpus = auditor.collect_source_corpus(root)
        self.assertIn("from_swift", corpus)
        self.assertIn("from_plist", corpus)
        self.assertNotIn("from_xcassets", corpus)
        self.assertNotIn("from_markdown", corpus)

    def test_audit_tree_ignores_accent_color(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "OBAKit" / "Assets.xcassets" / "AccentColor.colorset").mkdir(parents=True)
            (root / "OBAKit" / "Assets.xcassets" / "unused_badge.imageset").mkdir(parents=True)
            report = auditor.audit_tree(root)
        self.assertEqual(report["total_asset_sets"], 2)
        self.assertNotIn("AccentColor", report["unused_assets"])
        self.assertIn("unused_badge", report["unused_assets"])

    def test_cli_json_and_strict_flags_for_unused_assets(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "OBAKit" / "Assets.xcassets" / "orphan.imageset").mkdir(parents=True)

            non_strict = _run_cli(str(root), "--json")
            self.assertEqual(non_strict.returncode, 0, non_strict.stderr)
            payload = json.loads(non_strict.stdout)
            self.assertEqual(payload["missing_package_resources"], [])
            self.assertEqual(payload["total_asset_sets"], 1)
            self.assertIn("orphan", payload["unused_assets"])

            strict = _run_cli(str(root), "--strict", "--json")
            self.assertEqual(strict.returncode, 1)

    def test_cli_exits_nonzero_on_missing_package_resource_without_strict(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            (root / "Package.swift").write_text('resources: [.process("Missing/file.plist")]\n', encoding="utf-8")
            res = _run_cli(str(root))
        self.assertEqual(res.returncode, 1)
        self.assertIn("Missing/file.plist", res.stderr)


if __name__ == "__main__":
    unittest.main()
