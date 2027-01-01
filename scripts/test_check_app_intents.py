#!/usr/bin/env python3
"""Unit and fixture tests for scripts/check_app_intents."""

import json
import os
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
    def _write_bundle_metadata(
        self,
        bundle: Path,
        expected_defaults,
        *,
        actions=None,
        entities=None,
        queries=None,
        auto_shortcuts=None,
        table: str = "AppIntents",
        include_strings: bool = True,
        packagedata_includes=None,
        write_metadata: bool = True,
    ):
        if write_metadata:
            meta = bundle / "Metadata.appintents"
            meta.mkdir(parents=True, exist_ok=True)

            actions_set = sorted(expected_defaults["actions"] if actions is None else actions)
            entities_set = sorted(expected_defaults["entities"] if entities is None else entities)
            queries_set = sorted(expected_defaults["queries"] if queries is None else queries)
            shortcuts_set = sorted(
                expected_defaults["autoShortcuts"] if auto_shortcuts is None else auto_shortcuts
            )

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
            lproj = bundle / "en.lproj"
            lproj.mkdir(parents=True, exist_ok=True)
            (lproj / f"{table}.strings").write_text('"k" = "v";\n', encoding="utf-8")

    def _create_widget_bundle(
        self,
        widget: Path,
        brand: str,
        bundle_id: str,
        *,
        platform: str = "iPhoneOS",
        actions=None,
        entities=None,
        queries=None,
        auto_shortcuts=None,
        table: str = "AppIntents",
        include_strings: bool = True,
        packagedata_includes=None,
        write_metadata: bool = True,
    ) -> Path:
        widget.mkdir(parents=True, exist_ok=True)
        with (widget / "Info.plist").open("wb") as f:
            plistlib.dump(
                {
                    "CFBundleIdentifier": f"{bundle_id}.OBAWidget",
                    "CFBundleDisplayName": brand,
                    "CFBundleSupportedPlatforms": [platform],
                    "NSExtension": {
                        "NSExtensionPointIdentifier": "com.apple.widgetkit-extension",
                    },
                },
                f,
            )

        self._write_bundle_metadata(
            widget,
            checker.EXPECTED_WIDGET,
            actions=actions,
            entities=entities,
            queries=queries,
            auto_shortcuts=auto_shortcuts,
            table=table,
            include_strings=include_strings,
            packagedata_includes=packagedata_includes,
            write_metadata=write_metadata,
        )
        return widget

    def _create_app_bundle(
        self,
        root: Path,
        brand: str,
        bundle_id: str,
        *,
        platform: str = "iPhoneOS",
        app_actions=None,
        app_entities=None,
        app_queries=None,
        app_auto_shortcuts=None,
        app_table: str = "AppIntents",
        include_app_strings: bool = True,
        app_packagedata_includes=None,
        include_widget: bool = True,
        widget_actions=None,
        widget_entities=None,
        widget_queries=None,
        widget_auto_shortcuts=None,
        widget_table: str = "AppIntents",
        include_widget_strings: bool = True,
        widget_packagedata_includes=None,
        write_widget_metadata: bool = True,
        include_xctest: bool = False,
    ) -> Path:
        """Creates a realistic built App.app with separate App.app and PlugIns/OBAWidget.appex metadata."""
        app = root / brand / "App.app"
        app.mkdir(parents=True, exist_ok=True)

        with (app / "Info.plist").open("wb") as f:
            plistlib.dump(
                {
                    "CFBundleIdentifier": bundle_id,
                    "CFBundleDisplayName": brand,
                    "CFBundleSupportedPlatforms": [platform],
                },
                f,
            )

        self._write_bundle_metadata(
            app,
            checker.EXPECTED_APP,
            actions=app_actions,
            entities=app_entities,
            queries=app_queries,
            auto_shortcuts=app_auto_shortcuts,
            table=app_table,
            include_strings=include_app_strings,
            packagedata_includes=app_packagedata_includes,
        )

        if include_widget:
            self._create_widget_bundle(
                app / "PlugIns" / "OBAWidget.appex",
                brand,
                bundle_id,
                platform=platform,
                actions=widget_actions,
                entities=widget_entities,
                queries=widget_queries,
                auto_shortcuts=widget_auto_shortcuts,
                table=widget_table,
                include_strings=include_widget_strings,
                packagedata_includes=widget_packagedata_includes,
                write_metadata=write_widget_metadata,
            )

        if include_xctest:
            xctest = app / "PlugIns" / "OBAKitTests.xctest"
            self._write_bundle_metadata(
                xctest,
                checker.EXPECTED_APP,
                actions=checker.EXPECTED_APP["actions"] | checker.EXPECTED_WIDGET["actions"],
                entities=checker.EXPECTED_APP["entities"] | checker.EXPECTED_WIDGET["entities"],
                queries=checker.EXPECTED_APP["queries"] | checker.EXPECTED_WIDGET["queries"],
                auto_shortcuts=checker.EXPECTED_APP["autoShortcuts"],
                include_strings=False,
            )

        return app

    def test_valid_app_with_embedded_widget_passes(self):
        """Realistic layout: App.app holds app+OBAKit intents, OBAWidget.appex holds widget intents."""
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "OneBusAway",
                "org.onebusaway.iphone",
                include_xctest=True,
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), "--require-widget", str(app)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("[app] read App.app/Metadata.appintents/extract.actionsdata", res.stdout)
            self.assertIn(
                "[widget] read App.app/PlugIns/OBAWidget.appex/Metadata.appintents/extract.actionsdata",
                res.stdout,
            )
            self.assertIn("App Intents metadata OK", res.stdout)

    def test_app_only_bundle_has_no_widget_false_positives(self):
        """App.app containing only app+OBAKit intents must not fail expecting widget-only intents."""
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "OneBusAway",
                "org.onebusaway.iphone",
                include_widget=False,
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(app)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("App Intents metadata OK", res.stdout)

    def test_require_widget_fails_when_widget_extension_not_embedded(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "OneBusAway",
                "org.onebusaway.iphone",
                include_widget=False,
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), "--require-widget", str(app)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("missing embedded widget extension", res.stderr)

    def test_standalone_widget_bundle_passes(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            widget = self._create_widget_bundle(
                Path(tmpdir) / "OBAWidget.appex",
                "OneBusAway",
                "org.onebusaway.iphone",
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(widget)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("[widget] read OBAWidget.appex/Metadata.appintents/extract.actionsdata", res.stdout)
            self.assertIn("App Intents metadata OK", res.stdout)

    def test_missing_app_action_entity_and_strings_table_fail_with_correct_singular(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "KiedyBus",
                "pl.kiedybus.iphone",
                app_actions=checker.EXPECTED_APP["actions"] - {"OpenRouteIntent"},
                app_entities=checker.EXPECTED_APP["entities"] - {"StopEntity"},
                include_app_strings=False,
                include_xctest=True,
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(app)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("missing action: OpenRouteIntent", res.stderr)
            self.assertIn("missing entity: StopEntity", res.stderr)
            self.assertNotIn("entitie", res.stderr)
            self.assertIn("App.app/en.lproj/AppIntents.strings does not exist", res.stderr)

    def test_missing_widget_intents_entities_queries_and_strings_fail(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "OneBusAway",
                "org.onebusaway.iphone",
                widget_actions=checker.EXPECTED_WIDGET["actions"] - {"ConfigurationAppIntent"},
                widget_entities=checker.EXPECTED_WIDGET["entities"] - {"ControlBookmarkEntity"},
                widget_queries=checker.EXPECTED_WIDGET["queries"] - {"WidgetBookmarkGroupEntityQuery"},
                include_widget_strings=False,
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(app)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("[widget] (OBAWidget.appex): missing action: ConfigurationAppIntent", res.stderr)
            self.assertIn("[widget] (OBAWidget.appex): missing entity: ControlBookmarkEntity", res.stderr)
            self.assertIn("[widget] (OBAWidget.appex): missing query: WidgetBookmarkGroupEntityQuery", res.stderr)
            self.assertNotIn("entitie", res.stderr)
            self.assertIn("OBAWidget.appex/en.lproj/AppIntents.strings does not exist", res.stderr)

    def test_shared_intent_dropped_from_only_one_bundle_is_caught(self):
        """Per-bundle validation catches a shared intent dropped from App while still in OBAWidget (and vice versa)."""
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            missing_in_app = self._create_app_bundle(
                root / "case1",
                "OneBusAway",
                "org.onebusaway.iphone",
                app_actions=checker.EXPECTED_APP["actions"] - {"OpenBookmarkControlIntent"},
            )
            res_app = subprocess.run(
                [sys.executable, str(_script_path), str(missing_in_app)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res_app.returncode, 0)
            self.assertIn("[app] (App.app): missing action: OpenBookmarkControlIntent", res_app.stderr)

            missing_in_widget = self._create_app_bundle(
                root / "case2",
                "OneBusAway",
                "org.onebusaway.iphone",
                widget_actions=checker.EXPECTED_WIDGET["actions"] - {"TrackTripControlIntent"},
            )
            res_widget = subprocess.run(
                [sys.executable, str(_script_path), str(missing_in_widget)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res_widget.returncode, 0)
            self.assertIn("[widget] (OBAWidget.appex): missing action: TrackTripControlIntent", res_widget.stderr)

    def test_embedded_widget_without_metadata_fails(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "OneBusAway",
                "org.onebusaway.iphone",
                write_widget_metadata=False,
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(app)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn(
                "[widget] (App.app/PlugIns/OBAWidget.appex): missing Metadata.appintents/extract.actionsdata",
                res.stderr,
            )

    def test_missing_packagedata_framework_fails(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            app = self._create_app_bundle(
                Path(tmpdir),
                "OneBusAway",
                "org.onebusaway.iphone",
                app_packagedata_includes=["6OBAKit0A17AppIntentsPackageV"],
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(app)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("no OBAKit.framework carries Metadata.appintents", res.stderr)

    def test_multi_brand_parity_passes_when_matching(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            oba = self._create_app_bundle(root, "OneBusAway", "org.onebusaway.iphone")
            kiedybus = self._create_app_bundle(root, "KiedyBus", "pl.kiedybus.iphone")
            res = subprocess.run(
                [sys.executable, str(_script_path), "--require-widget", str(oba), str(kiedybus)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)
            self.assertIn("parity verified across 2 bundles", res.stdout)

    def test_multi_brand_parity_detects_extra_query_on_same_platform(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            oba = self._create_app_bundle(
                root,
                "OneBusAway",
                "org.onebusaway.iphone",
                app_queries=checker.EXPECTED_APP["queries"] | {"StopVisualIntelligenceQuery"},
            )
            kiedybus = self._create_app_bundle(
                root,
                "KiedyBus",
                "pl.kiedybus.iphone",
                app_queries=checker.EXPECTED_APP["queries"],
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(oba), str(kiedybus)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("parity mismatch [app]", res.stderr)
            self.assertIn("StopVisualIntelligenceQuery", res.stderr)

    def test_multi_brand_parity_allows_sdk_conditional_query_across_platforms(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            sim = self._create_app_bundle(
                root,
                "OneBusAway",
                "org.onebusaway.iphone",
                platform="iPhoneSimulator",
                app_queries=checker.EXPECTED_APP["queries"],
            )
            device = self._create_app_bundle(
                root,
                "KiedyBus",
                "pl.kiedybus.iphone",
                platform="iPhoneOS",
                app_queries=checker.EXPECTED_APP["queries"] | {"StopVisualIntelligenceQuery"},
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(sim), str(device)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, res.stderr)

    def test_multi_brand_parity_detects_app_and_widget_table_mismatch(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            oba = self._create_app_bundle(
                root,
                "OneBusAway",
                "org.onebusaway.iphone",
                app_table="AppIntents",
                widget_table="AppIntents",
            )
            kiedybus = self._create_app_bundle(
                root,
                "KiedyBus",
                "pl.kiedybus.iphone",
                app_table="BrandIntents",
                widget_table="WidgetBrandIntents",
            )
            res = subprocess.run(
                [sys.executable, str(_script_path), str(oba), str(kiedybus)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("parity mismatch [app]", res.stderr)
            self.assertIn("parity mismatch [widget]", res.stderr)
            self.assertIn("missing strings tables: AppIntents", res.stderr)

    def test_multi_brand_parity_detects_missing_widget_bundle_in_one_brand(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            oba = self._create_app_bundle(root, "OneBusAway", "org.onebusaway.iphone", include_widget=True)
            kiedybus = self._create_app_bundle(root, "KiedyBus", "pl.kiedybus.iphone", include_widget=False)
            res = subprocess.run(
                [sys.executable, str(_script_path), str(oba), str(kiedybus)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(res.returncode, 0)
            self.assertIn("is missing bundle(s): widget", res.stderr)

    @unittest.skipIf(os.environ.get("_CHECK_APP_INTENTS_SELF_TEST") == "1", "avoid self-test recursion")
    def test_cli_self_test_flag_succeeds(self):
        res = subprocess.run(
            [sys.executable, str(_script_path), "--test"],
            capture_output=True,
            text=True,
        )
        self.assertEqual(res.returncode, 0, res.stderr + res.stdout)

    def test_keys_supports_none_and_empty_list(self):
        self.assertEqual(checker.keys(None), set())
        self.assertEqual(checker.keys([]), set())
        self.assertEqual(checker.keys({"A": {}}), {"A"})
        self.assertEqual(checker.keys([{"identifier": "B"}]), {"B"})

    def test_string_tables_ignores_non_string_table_values(self):
        payload = {
            "table": "AppIntents",
            "nested": {
                "ignored": {"table": 42},
                "items": [{"table": "AppShortcuts"}],
            },
        }
        self.assertEqual(checker.string_tables(payload, set()), {"AppIntents", "AppShortcuts"})

    def test_module_name_decodes_two_digit_length_prefix(self):
        self.assertEqual(checker.module_name("6OBAKit0A17AppIntentsPackageV"), "OBAKit")
        self.assertEqual(checker.module_name("11OBAKitWatch0B7PackageV"), "OBAKitWatch")

    def test_no_arguments_exits_with_usage(self):
        res = subprocess.run(
            [sys.executable, str(_script_path)],
            capture_output=True,
            text=True,
        )
        self.assertNotEqual(res.returncode, 0)
        self.assertIn("Usage: scripts/check_app_intents", res.stderr)

    def test_extension_packagedata_accepts_host_app_framework_metadata(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            app = self._create_app_bundle(
                root,
                "OneBusAway",
                "org.onebusaway.iphone",
                include_widget=True,
                widget_packagedata_includes=["9OBAWidget0C10ExtensionsV"],
            )
            missing = subprocess.run(
                [sys.executable, str(_script_path), str(app)],
                capture_output=True,
                text=True,
            )
            self.assertNotEqual(missing.returncode, 0)
            self.assertIn("no OBAWidget.framework carries Metadata.appintents", missing.stderr)

            (app / "Frameworks" / "OBAWidget.framework" / "Metadata.appintents").mkdir(parents=True)
            present = subprocess.run(
                [sys.executable, str(_script_path), str(app)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(present.returncode, 0, present.stderr)


if __name__ == "__main__":
    unittest.main()
