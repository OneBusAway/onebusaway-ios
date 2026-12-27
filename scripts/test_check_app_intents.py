#!/usr/bin/env python3
"""Unit tests for scripts/check_app_intents."""

import json
import plistlib
import subprocess
import sys
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "check_app_intents"
checker = SourceFileLoader("check_app_intents", str(_script_path)).load_module()


class CheckAppIntentsTests(unittest.TestCase):
    def _create_app_bundle(
        self,
        root: Path,
        brand: str,
        bundle_id: str,
        platform: str = "iPhoneOS",
        actions=None,
        entities=None,
        queries=None,
        auto_shortcuts=None,
        table: str = "AppIntents",
        include_strings: bool = True,
        packagedata_includes=None,
    ) -> Path:
        app = root / brand / "App.app"
        meta = app / "Metadata.appintents"
        meta.mkdir(parents=True, exist_ok=True)

        with (app / "Info.plist").open("wb") as f:
            plistlib.dump(
                {
                    "CFBundleIdentifier": bundle_id,
                    "CFBundleDisplayName": brand,
                    "CFBundleSupportedPlatforms": [platform],
                },
                f,
            )

        actions_set = sorted(checker.EXPECTED["actions"] if actions is None else actions)
        entities_set = sorted(checker.EXPECTED["entities"] if entities is None else entities)
        queries_set = sorted(checker.EXPECTED["queries"] if queries is None else queries)
        shortcuts_set = sorted(checker.EXPECTED["autoShortcuts"] if auto_shortcuts is None else auto_shortcuts)

        actionsdata = {
            "actions": {
                name: {"title": {"key": f"{name}.title", "table": table}}
                for name in actions_set
            },
            "entities": {name: {"identifier": name} for name in entities_set},
            "queries": {name: {"identifier": name} for name in queries_set},
            "autoShortcuts": [
                {"actionIdentifier": name, "phrases": [{"key": f"{name}.phrase", "table": table}]}
                for name in shortcuts_set
            ],
        }
        (meta / "extract.actionsdata").write_text(json.dumps(actionsdata), encoding="utf-8")

        if packagedata_includes is not None:
            (meta / "extract.packagedata").write_text(
                json.dumps({"includes": packagedata_includes}),
                encoding="utf-8",
            )

        if include_strings:
            lproj = app / "en.lproj"
            lproj.mkdir(parents=True, exist_ok=True)
            (lproj / f"{table}.strings").write_text('"k" = "v";\n', encoding="utf-8")

        return app

    def test_single_valid_app_passes(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(Path(tmpdir), "OneBusAway", "org.onebusaway.iphone")
            res = subprocess.run([sys.executable, str(_script_path), str(app)], capture_output=True, text=True)
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("App Intents metadata OK", res.stdout)

    def test_missing_action_and_missing_strings_table_fail(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "KiedyBus",
                "pl.kiedybus.iphone",
                actions=checker.EXPECTED["actions"] - {"OpenRouteIntent"},
                include_strings=False,
            )
            res = subprocess.run([sys.executable, str(_script_path), str(app)], capture_output=True, text=True)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("missing action: OpenRouteIntent", res.stderr)
            self.assertIn("en.lproj/AppIntents.strings does not exist", res.stderr)

    def test_missing_packagedata_framework_fails(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "OneBusAway",
                "org.onebusaway.iphone",
                packagedata_includes=["6OBAKit0A17AppIntentsPackageV"],
            )
            res = subprocess.run([sys.executable, str(_script_path), str(app)], capture_output=True, text=True)
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("no OBAKit.framework carries Metadata.appintents", res.stderr)

    def test_multi_brand_parity_passes_when_matching(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            oba = self._create_app_bundle(root, "OneBusAway", "org.onebusaway.iphone")
            kiedybus = self._create_app_bundle(root, "KiedyBus", "pl.kiedybus.iphone")
            res = subprocess.run(
                [sys.executable, str(_script_path), str(oba), str(kiedybus)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("parity verified across 2 apps", res.stdout)

    def test_multi_brand_parity_detects_extra_query_on_same_platform(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            oba = self._create_app_bundle(
                root,
                "OneBusAway",
                "org.onebusaway.iphone",
                queries=checker.EXPECTED["queries"] | {"StopVisualIntelligenceQuery"},
            )
            kiedybus = self._create_app_bundle(
                root,
                "KiedyBus",
                "pl.kiedybus.iphone",
                queries=checker.EXPECTED["queries"],
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(oba), str(kiedybus)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("parity mismatch", res.stderr)
            self.assertIn("StopVisualIntelligenceQuery", res.stderr)

    def test_multi_brand_parity_allows_sdk_conditional_query_across_platforms(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            sim = self._create_app_bundle(
                root,
                "OneBusAway",
                "org.onebusaway.iphone",
                platform="iPhoneSimulator",
                queries=checker.EXPECTED["queries"],
            )
            device = self._create_app_bundle(
                root,
                "KiedyBus",
                "pl.kiedybus.iphone",
                platform="iPhoneOS",
                queries=checker.EXPECTED["queries"] | {"StopVisualIntelligenceQuery"},
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(sim), str(device)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)

    def test_multi_brand_parity_detects_table_mismatch(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            oba = self._create_app_bundle(root, "OneBusAway", "org.onebusaway.iphone", table="AppIntents")
            kiedybus = self._create_app_bundle(root, "KiedyBus", "pl.kiedybus.iphone", table="BrandIntents")
            res = subprocess.run(
                [sys.executable, str(_script_path), str(oba), str(kiedybus)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("missing strings tables: AppIntents", res.stderr)


if __name__ == "__main__":
    unittest.main()
