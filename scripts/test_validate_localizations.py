#!/usr/bin/env python3
"""Unit tests for localization validators and their plutil-free .strings fallback."""

import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO_ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(REPO_ROOT / "scripts"))

from lib.strings_parser import parse_strings_file, parse_strings_text  # noqa: E402


class StringsParserTests(unittest.TestCase):
    def test_parses_comments_escapes_and_bare_keys(self):
        sample = r'''
        /* Leading block comment
           with // inside */
        // Line comment
        "url_key" = "https://example.com//path";
        bare_key = "Line1\nLine2\t\"quoted\"\\slash\u2026\U00A0end";
        "shorthand_key";
        "octal_key" = "A\040B";
        '''
        parsed = parse_strings_text(sample)
        self.assertEqual(parsed["url_key"], "https://example.com//path")
        self.assertEqual(parsed["bare_key"], 'Line1\nLine2\t"quoted"\\slash\u2026\u00a0end')
        self.assertEqual(parsed["shorthand_key"], "shorthand_key")
        self.assertEqual(parsed["octal_key"], "A B")

    def test_line_comments_handle_cr_and_unicode_separators(self):
        sample = (
            '// cr comment\r"k_cr" = "v1";\r'
            '// ls comment\u2028"k_ls" = "v2";\u2028'
            '// ps comment\u2029"k_ps" = "v3";'
        )
        self.assertEqual(
            parse_strings_text(sample),
            {"k_cr": "v1", "k_ls": "v2", "k_ps": "v3"},
        )

    def test_combines_escaped_utf16_surrogate_pairs(self):
        sample = r'"siren" = "\UD83D\UDEA8 %@"; "literal" = "🚨";'
        parsed = parse_strings_text(sample)
        self.assertEqual(parsed["siren"], "🚨 %@")
        self.assertEqual(parsed["literal"], "🚨")

    def test_decodes_nextstep_octal_escapes(self):
        sample = r'"nbsp" = "\200"; "ellipsis" = "\274"; "space" = "A\040B";'
        parsed = parse_strings_text(sample)
        self.assertEqual(parsed["nbsp"], "\u00a0")
        self.assertEqual(parsed["nbsp"].strip(), "")
        self.assertEqual(parsed["ellipsis"], "\u2026")
        self.assertEqual(parsed["space"], "A B")

    def test_parses_extended_bare_tokens_preserving_comments(self):
        sample = (
            "$price/unit:v1 = route/name;\n"
            "bare_a/b/*mid*/ = /*lead*/val:1//tail\n;"
        )
        self.assertEqual(
            parse_strings_text(sample),
            {"$price/unit:v1": "route/name", "bare_a/b": "val:1"},
        )

    def test_parse_strings_file_utf16_without_plutil(self):
        content = '"greeting" = "Hello\\nWorld";\n'
        with tempfile.TemporaryDirectory() as tmpdir:
            path = Path(tmpdir) / "Localizable.strings"
            path.write_bytes(content.encode("utf-16"))
            with mock.patch("lib.strings_parser.shutil.which", return_value=None):
                parsed = parse_strings_file(path)
        self.assertEqual(parsed, {"greeting": "Hello\nWorld"})

    def test_parse_strings_file_binary_plist_without_plutil(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            path = Path(tmpdir) / "Localizable.strings"
            path.write_bytes(plistlib.dumps({"k": "v"}, fmt=plistlib.FMT_BINARY))
            with mock.patch("lib.strings_parser.shutil.which", return_value=None):
                parsed = parse_strings_file(path)
        self.assertEqual(parsed, {"k": "v"})

    def test_parse_strings_file_malformed_returns_none_without_plutil(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            path = Path(tmpdir) / "Broken.strings"
            path.write_text('"broken" = "unterminated;', encoding="utf-8")
            with mock.patch("lib.strings_parser.shutil.which", return_value=None):
                parsed = parse_strings_file(path)
        self.assertIsNone(parsed)


class LocalizationValidatorsCLITests(unittest.TestCase):
    def test_app_and_watch_validators_pass_without_plutil(self):
        # Clear PATH so `shutil.which("plutil")` returns None even on macOS hosts,
        # exercising the pure-Python fallback end to end.
        env = {**os.environ, "PATH": "", "PYTHONIOENCODING": "cp1252"}
        for script_name in ("validate_app_localizations", "validate_watch_localizations"):
            script_path = REPO_ROOT / "scripts" / script_name
            res = subprocess.run(
                [sys.executable, str(script_path)],
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
                env=env,
            )
            self.assertEqual(
                res.returncode,
                0,
                f"{script_name} failed without plutil:\nSTDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}",
            )
            self.assertIn("[PASS]", res.stdout)

    def _run_app_validator(self, repo_root: Path, *extra_args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(REPO_ROOT / "scripts" / "validate_app_localizations"), "--repo-root", str(repo_root), *extra_args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )

    def _run_watch_validator(self, repo_root: Path, *extra_args: str) -> subprocess.CompletedProcess:
        return subprocess.run(
            [sys.executable, str(REPO_ROOT / "scripts" / "validate_watch_localizations"), "--repo-root", str(repo_root), *extra_args],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )

    def _copy_watch_localization_tree(self, dst: Path):
        for rel in (
            "OBAKitWatch/Strings",
            "Apps/Shared/HealthKit/Sources",
            "WatchApp",
        ):
            src_dir = REPO_ROOT / rel
            dst_dir = dst / rel
            dst_dir.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(src_dir, dst_dir, dirs_exist_ok=True)

    def _copy_localization_tree(self, dst: Path):
        for rel in (
            "OBAKit/Strings",
            "OBAKitCore/Strings",
            "OBAWidget/Strings",
            "Apps/Shared/CommonClient",
            "Apps/OneBusAway",
        ):
            src_dir = REPO_ROOT / rel
            dst_dir = dst / rel
            dst_dir.parent.mkdir(parents=True, exist_ok=True)
            shutil.copytree(src_dir, dst_dir, dirs_exist_ok=True)

    def test_unused_keys_flag_passes_on_repository_tree(self):
        script_path = REPO_ROOT / "scripts" / "validate_app_localizations"
        res = subprocess.run(
            [sys.executable, str(script_path), "--unused-keys"],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        self.assertEqual(res.returncode, 0, f"STDOUT:\n{res.stdout}\nSTDERR:\n{res.stderr}")
        self.assertIn("[PASS]", res.stdout)

    def test_unused_keys_flag_catches_orphaned_and_commented_keys(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._copy_localization_tree(root)

            # Minimal Swift sources referencing live keys plus one commented-out orphaned key
            swift_dir = root / "OBAKit" / "Sources"
            swift_dir.mkdir(parents=True, exist_ok=True)
            en_oba = parse_strings_file(root / "OBAKit" / "Strings" / "en.lproj" / "Localizable.strings")
            en_core = parse_strings_file(root / "OBAKitCore" / "Strings" / "en.lproj" / "Localizable.strings")
            en_widget_intents = parse_strings_file(root / "OBAWidget" / "Strings" / "en.lproj" / "AppIntents.strings")
            en_app_intents = parse_strings_file(root / "Apps" / "Shared" / "CommonClient" / "en.lproj" / "AppIntents.strings")
            en_app_shortcuts = parse_strings_file(root / "Apps" / "Shared" / "CommonClient" / "en.lproj" / "AppShortcuts.strings")
            with open(root / "OBAKit" / "Strings" / "en.lproj" / "Localizable.stringsdict", "rb") as f:
                dict_oba = plistlib.load(f)
            with open(root / "OBAKitCore" / "Strings" / "en.lproj" / "Localizable.stringsdict", "rb") as f:
                dict_core = plistlib.load(f)

            live_literals = sorted(
                set(en_oba)
                | set(en_core)
                | set(en_widget_intents)
                | set(en_app_intents)
                | set(en_app_shortcuts)
                | set(dict_oba)
                | set(dict_core)
            )
            refs = "\n".join(f'let _ = "{k}"' for k in live_literals)
            (swift_dir / "LiveRefs.swift").write_text(
                refs + '\n// OBALoc("orphaned.commented_key", value: "Dead", comment: "")\n',
                encoding="utf-8",
            )

            for loc_dir in (root / "OBAKit" / "Strings").glob("*.lproj"):
                table = loc_dir / "Localizable.strings"
                val = "Dead" if loc_dir.name == "en.lproj" else f"Mort {loc_dir.name}"
                with open(table, "a", encoding="utf-8") as f:
                    f.write(f'\n"orphaned.commented_key" = "{val}";\n')

            without_flag = self._run_app_validator(root)
            self.assertEqual(without_flag.returncode, 0, without_flag.stdout)

            with_flag = self._run_app_validator(root, "--unused-keys")
            self.assertEqual(with_flag.returncode, 1)
            self.assertIn("orphaned.commented_key", with_flag.stdout)

    def test_unused_keys_normalizes_app_shortcuts_interpolations(self):
        import importlib.machinery
        import importlib.util

        loader = importlib.machinery.SourceFileLoader(
            "validate_app_localizations",
            str(REPO_ROOT / "scripts" / "validate_app_localizations"),
        )
        spec = importlib.util.spec_from_loader(loader.name, loader)
        validator = importlib.util.module_from_spec(spec)
        loader.exec_module(validator)

        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            common_dir = root / "Apps" / "Shared" / "CommonClient"
            en_dir = common_dir / "en.lproj"
            en_dir.mkdir(parents=True, exist_ok=True)
            shutil.copy2(
                REPO_ROOT / "Apps" / "Shared" / "CommonClient" / "OBAAppShortcuts.swift",
                common_dir / "OBAAppShortcuts.swift",
            )
            shutil.copy2(
                REPO_ROOT / "Apps" / "Shared" / "CommonClient" / "en.lproj" / "AppShortcuts.strings",
                en_dir / "AppShortcuts.strings",
            )

            shortcuts = parse_strings_file(en_dir / "AppShortcuts.strings")
            failures = []
            checked = validator.validate_unused_keys(
                root,
                {("Apps/Shared/CommonClient", "AppShortcuts"): shortcuts},
                failures,
            )
            self.assertEqual(checked, len(shortcuts))
            self.assertEqual(failures, [])
            corpus = validator.collect_production_source_corpus(root)
            self.assertIn('"Track ${bookmark} with ${applicationName}"', corpus)
            self.assertIn('"When is the next bus at ${stop} in ${applicationName}"', corpus)

    def test_catches_missing_app_intents_key(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._copy_localization_tree(root)
            target = root / "OBAWidget" / "Strings" / "fr.lproj" / "AppIntents.strings"
            text = target.read_text(encoding="utf-8")
            filtered = "\n".join(line for line in text.splitlines() if "refresh_widget_intent.title" not in line) + "\n"
            target.write_text(filtered, encoding="utf-8")

            res = self._run_app_validator(root)
            self.assertEqual(res.returncode, 1)
            self.assertIn("OBAWidget/Strings/fr.lproj/AppIntents.strings", res.stdout)
            self.assertIn("refresh_widget_intent.title", res.stdout)

    def test_catches_missing_application_name_token_in_app_shortcuts(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._copy_localization_tree(root)
            target = root / "Apps" / "Shared" / "CommonClient" / "fr.lproj" / "AppShortcuts.strings"
            lines = target.read_text(encoding="utf-8").splitlines()
            mutated = []
            replaced = False
            for line in lines:
                if not replaced and "=" in line and "${applicationName}" in line:
                    lhs, rhs = line.split("=", 1)
                    mutated.append(lhs + "=" + rhs.replace("${applicationName}", "OneBusAway", 1))
                    replaced = True
                else:
                    mutated.append(line)
            self.assertTrue(replaced)
            target.write_text("\n".join(mutated) + "\n", encoding="utf-8")

            res = self._run_app_validator(root)
            self.assertEqual(res.returncode, 1)
            self.assertIn("Apps/Shared/CommonClient/fr.lproj/AppShortcuts.strings", res.stdout)
            self.assertIn("${applicationName}", res.stdout)

    def test_catches_missing_app_shortcuts_key(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._copy_localization_tree(root)
            target = root / "Apps" / "Shared" / "CommonClient" / "es.lproj" / "AppShortcuts.strings"
            text = target.read_text(encoding="utf-8")
            filtered = "\n".join(line for line in text.splitlines() if "Start ${applicationName} Live Activity" not in line) + "\n"
            target.write_text(filtered, encoding="utf-8")

            res = self._run_app_validator(root)
            self.assertEqual(res.returncode, 1)
            self.assertIn("Apps/Shared/CommonClient/es.lproj/AppShortcuts.strings", res.stdout)
            self.assertIn("Start ${applicationName} Live Activity", res.stdout)

    def test_watch_validator_catches_missing_plural_category(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._copy_watch_localization_tree(root)
            target = root / "OBAKitWatch" / "Strings" / "pl.lproj" / "Localizable.stringsdict"
            with open(target, "rb") as f:
                data = plistlib.load(f)
            del data["trip.run_passed_fmt"]["count"]["many"]
            with open(target, "wb") as f:
                plistlib.dump(data, f)

            res = self._run_watch_validator(root)
            self.assertEqual(res.returncode, 1)
            self.assertIn("OBAKitWatch/Strings/pl.lproj/Localizable.stringsdict", res.stdout)
            self.assertIn("many", res.stdout)

    def test_watch_validator_catches_missing_arabic_zero_and_two(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._copy_watch_localization_tree(root)
            target = root / "OBAKitWatch" / "Strings" / "ar.lproj" / "Localizable.stringsdict"
            with open(target, "rb") as f:
                data = plistlib.load(f)
            del data["alerts.banner_count_fmt"]["count"]["zero"]
            del data["alerts.banner_count_fmt"]["count"]["two"]
            with open(target, "wb") as f:
                plistlib.dump(data, f)

            res = self._run_watch_validator(root)
            self.assertEqual(res.returncode, 1)
            self.assertIn("OBAKitWatch/Strings/ar.lproj/Localizable.stringsdict", res.stdout)
            self.assertIn("zero", res.stdout)
            self.assertIn("two", res.stdout)

    def test_watch_validator_catches_missing_ru_one_specifier(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._copy_watch_localization_tree(root)
            target = root / "OBAKitWatch" / "Strings" / "ru.lproj" / "Localizable.stringsdict"
            with open(target, "rb") as f:
                data = plistlib.load(f)
            data["trip.run_passed_fmt"]["count"]["one"] = "1 пройденная остановка"
            with open(target, "wb") as f:
                plistlib.dump(data, f)

            res = self._run_watch_validator(root)
            self.assertEqual(res.returncode, 1)
            self.assertIn("OBAKitWatch/Strings/ru.lproj/Localizable.stringsdict", res.stdout)
            self.assertIn("trip.run_passed_fmt", res.stdout)

    def test_watch_validator_catches_missing_plural_key(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            self._copy_watch_localization_tree(root)
            target = root / "OBAKitWatch" / "Strings" / "fr.lproj" / "Localizable.stringsdict"
            with open(target, "rb") as f:
                data = plistlib.load(f)
            del data["trip.run_approaching_fmt"]
            with open(target, "wb") as f:
                plistlib.dump(data, f)

            res = self._run_watch_validator(root)
            self.assertEqual(res.returncode, 1)
            self.assertIn("OBAKitWatch/Strings/fr.lproj/Localizable.stringsdict", res.stdout)
            self.assertIn("trip.run_approaching_fmt", res.stdout)


if __name__ == "__main__":
    unittest.main()
