#!/usr/bin/env python3
"""Unit tests for scripts/validate_watch_localizations."""

import contextlib
import importlib.util
import io
import json
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
_script_path = REPO_ROOT / "scripts" / "validate_watch_localizations"
_loader = SourceFileLoader("validate_watch_localizations", str(_script_path))
_spec = importlib.util.spec_from_loader(_loader.name, _loader)
validator = importlib.util.module_from_spec(_spec)
_loader.exec_module(validator)


def _write_allowlist(repo_root: Path, payload: object) -> Path:
    path = repo_root / "OBAKitWatch" / "Strings" / "fallback_allowlist.json"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload), encoding="utf-8")
    return path


def _valid_allowlist() -> dict:
    return {
        "intentional_fallbacks": {
            "all": ["brand_name"],
            "by_locale": {"fr": ["route_label"]},
        },
        "allowed_missing": {
            "by_locale": {"es": ["beta_notice"]},
        },
    }


class ExtractSpecifiersTests(unittest.TestCase):
    def test_normalizes_implicit_and_explicit_positional_specifiers(self):
        self.assertEqual(
            validator.extract_specifiers("Route %@ arrives in %d min"),
            ["%1$@", "%2$d"],
        )
        self.assertEqual(
            validator.extract_specifiers("In %2$d min arrives route %1$@"),
            ["%1$@", "%2$d"],
        )

    def test_preserves_escaped_percent_without_consuming_argument_index(self):
        self.assertEqual(
            validator.extract_specifiers("100%% of %s in %f km"),
            ["%%", "%1$s", "%2$f"],
        )

    def test_returns_empty_list_when_no_specifiers_present(self):
        self.assertEqual(validator.extract_specifiers("No placeholders here"), [])


class LoadAllowlistTests(unittest.TestCase):
    def test_loads_valid_allowlist(self):
        payload = _valid_allowlist()
        with tempfile.TemporaryDirectory() as tmpdir:
            _write_allowlist(Path(tmpdir), payload)
            loaded = validator.load_allowlist(Path(tmpdir))
        self.assertEqual(loaded, payload)

    def test_missing_file_exits_with_error(self):
        stderr = io.StringIO()
        with tempfile.TemporaryDirectory() as tmpdir, contextlib.redirect_stderr(stderr):
            with self.assertRaises(SystemExit) as ctx:
                validator.load_allowlist(Path(tmpdir))
        self.assertEqual(ctx.exception.code, 1)
        self.assertIn("not found", stderr.getvalue())

    def test_malformed_json_exits_with_error(self):
        stderr = io.StringIO()
        with tempfile.TemporaryDirectory() as tmpdir, contextlib.redirect_stderr(stderr):
            path = Path(tmpdir) / "OBAKitWatch" / "Strings" / "fallback_allowlist.json"
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("{invalid json", encoding="utf-8")
            with self.assertRaises(SystemExit) as ctx:
                validator.load_allowlist(Path(tmpdir))
        self.assertEqual(ctx.exception.code, 1)
        self.assertIn("Malformed JSON", stderr.getvalue())

    def test_invalid_schema_variants_exit_with_error(self):
        invalid_payloads = [
            [],
            {"intentional_fallbacks": {}},
            {"intentional_fallbacks": {"all": [123], "by_locale": {}}, "allowed_missing": {"by_locale": {}}},
            {"intentional_fallbacks": {"all": [], "by_locale": {"fr": "bad"}}, "allowed_missing": {"by_locale": {}}},
            {"intentional_fallbacks": {"all": [], "by_locale": {}}, "allowed_missing": {}},
            {"intentional_fallbacks": {"all": [], "by_locale": {}}, "allowed_missing": {"by_locale": {"es": [9]}}},
        ]
        for payload in invalid_payloads:
            with self.subTest(payload=payload):
                stderr = io.StringIO()
                with tempfile.TemporaryDirectory() as tmpdir, contextlib.redirect_stderr(stderr):
                    _write_allowlist(Path(tmpdir), payload)
                    with self.assertRaises(SystemExit) as ctx:
                        validator.load_allowlist(Path(tmpdir))
                self.assertEqual(ctx.exception.code, 1)
                self.assertIn("[ERROR]", stderr.getvalue())


class AllowlistLookupAndValidationTests(unittest.TestCase):
    def test_intentional_fallback_checks_global_and_locale_lists(self):
        allowlist = _valid_allowlist()
        self.assertTrue(validator.is_intentional_fallback(allowlist, "brand_name", "fr"))
        self.assertTrue(validator.is_intentional_fallback(allowlist, "brand_name", "es"))
        self.assertTrue(validator.is_intentional_fallback(allowlist, "route_label", "fr"))
        self.assertFalse(validator.is_intentional_fallback(allowlist, "route_label", "es"))
        self.assertFalse(validator.is_intentional_fallback(allowlist, "other_key", "fr"))

    def test_allowed_missing_is_scoped_by_locale(self):
        allowlist = _valid_allowlist()
        self.assertTrue(validator.is_allowed_missing(allowlist, "beta_notice", "es"))
        self.assertFalse(validator.is_allowed_missing(allowlist, "beta_notice", "fr"))
        self.assertFalse(validator.is_allowed_missing(allowlist, "other_key", "es"))

    def test_validate_allowlist_passes_for_known_locales_and_keys(self):
        failures = []
        validator.validate_allowlist(
            _valid_allowlist(),
            {"brand_name", "route_label", "beta_notice"},
            failures,
        )
        self.assertEqual(failures, [])

    def test_validate_allowlist_reports_unknown_locales_and_stale_keys(self):
        allowlist = {
            "intentional_fallbacks": {
                "all": ["stale_all_key"],
                "by_locale": {"xx": ["known_key"], "fr": ["stale_fr_key"]},
            },
            "allowed_missing": {
                "by_locale": {"yy": ["stale_yy_key"]},
            },
        }
        failures = []
        validator.validate_allowlist(allowlist, {"known_key"}, failures)
        self.assertEqual(len(failures), 5)
        joined = "\n".join(failures)
        self.assertIn("stale_all_key", joined)
        self.assertIn("Unknown locale 'xx' in intentional_fallbacks", joined)
        self.assertIn("stale_fr_key", joined)
        self.assertIn("Unknown locale 'yy' in allowed_missing", joined)
        self.assertIn("stale_yy_key", joined)


if __name__ == "__main__":
    unittest.main()
