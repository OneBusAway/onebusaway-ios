#!/usr/bin/env python3
"""Unit tests for scripts/new_whitelabel_app."""

import shutil
import subprocess
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "new_whitelabel_app"
cli = SourceFileLoader("new_whitelabel_app", str(_script_path)).load_module()


class NewWhitelabelAppTests(unittest.TestCase):
    def _create_temp_workspace_with_widget(self, tmp: Path) -> Path:
        apps_dir = tmp / "Apps"
        apps_dir.mkdir(parents=True)
        widget_res = tmp / "OBAWidget" / "Resources"
        widget_res.mkdir(parents=True)
        shutil.copy2(REPO_ROOT / "OBAWidget" / "Resources" / "regions.json", widget_res / "regions.json")
        return apps_dir

    def test_scaffold_without_watch_passes_whitelabel_validator(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            apps_dir = self._create_temp_workspace_with_widget(tmp)

            created = cli.scaffold_app(
                repo_root=REPO_ROOT,
                brand_name="MetroTransit",
                bundle_prefix="org.metrotransit",
                regions_url="https://regions.metrotransit.org",
                with_watch=False,
                apps_dir=apps_dir,
            )
            self.assertTrue((created / "project.yml").is_file())
            self.assertFalse((created / "watch.yml").exists())

            res = subprocess.run(
                [str(REPO_ROOT / "scripts" / "validate_whitelabel_config"), "--apps-dir", str(apps_dir)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, f"Validator failed:\n{res.stdout}\n{res.stderr}")

    def test_scaffold_with_watch_passes_whitelabel_validator(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            apps_dir = self._create_temp_workspace_with_widget(tmp)

            created = cli.scaffold_app(
                repo_root=REPO_ROOT,
                brand_name="SoundBus",
                bundle_prefix="org.soundbus",
                regions_url="https://regions.soundbus.org",
                with_watch=True,
                apps_dir=apps_dir,
            )
            self.assertTrue((created / "watch.yml").is_file())

            res = subprocess.run(
                [str(REPO_ROOT / "scripts" / "validate_whitelabel_config"), "--apps-dir", str(apps_dir)],
                capture_output=True,
                text=True,
            )
            self.assertEqual(res.returncode, 0, f"Validator failed:\n{res.stdout}\n{res.stderr}")

    def test_rejects_reserved_or_invalid_inputs(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            apps_dir = Path(tmpdir)
            with self.assertRaises(ValueError):
                cli.scaffold_app(REPO_ROOT, "Shared", "org.bad", "https://example.org", apps_dir=apps_dir)
            with self.assertRaises(ValueError):
                cli.scaffold_app(REPO_ROOT, "GoodApp", "org.bad", "ftp://invalid", apps_dir=apps_dir)


if __name__ == "__main__":
    unittest.main()
