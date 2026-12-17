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
            for rel in ("OBAKit/Strings", "OBAKitCore/Strings", "Apps/OneBusAway"):
                dst = root / rel
                dst.parent.mkdir(parents=True, exist_ok=True)
                shutil.copytree(REPO_ROOT / rel, dst, dirs_exist_ok=True)

            # Minimal Swift sources referencing live keys plus one commented-out orphaned key
            swift_dir = root / "OBAKit" / "Sources"
            swift_dir.mkdir(parents=True, exist_ok=True)
            en_oba = parse_strings_file(root / "OBAKit" / "Strings" / "en.lproj" / "Localizable.strings")
            en_core = parse_strings_file(root / "OBAKitCore" / "Strings" / "en.lproj" / "Localizable.strings")
            with open(root / "OBAKit" / "Strings" / "en.lproj" / "Localizable.stringsdict", "rb") as f:
                dict_oba = plistlib.load(f)
            with open(root / "OBAKitCore" / "Strings" / "en.lproj" / "Localizable.stringsdict", "rb") as f:
                dict_core = plistlib.load(f)

            live_literals = sorted(set(en_oba) | set(en_core) | set(dict_oba) | set(dict_core))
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

            script_path = REPO_ROOT / "scripts" / "validate_app_localizations"
            without_flag = subprocess.run(
                [sys.executable, str(script_path), "--repo-root", str(root)],
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
            self.assertEqual(without_flag.returncode, 0, without_flag.stdout)

            with_flag = subprocess.run(
                [sys.executable, str(script_path), "--repo-root", str(root), "--unused-keys"],
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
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


if __name__ == "__main__":
    unittest.main()
