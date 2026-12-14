#!/usr/bin/env python3
"""Unit tests for localization validators and their plutil-free .strings fallback."""

import os
import plistlib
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


if __name__ == "__main__":
    unittest.main()
