"""Shared `.stringsdict` CLDR plural validation and specifier helpers."""

import plistlib
import re
import sys
from pathlib import Path
from typing import Iterable, List, Optional, Sequence, Tuple


SPECIFIER_REGEX = re.compile(r"%(?:\d+\$)?[@dfs]|%%")
STRINGSDICT_VAR_REGEX = re.compile(r"%(?:\d+\$)?#@([^@]+)@")
PLURAL_META_KEYS = {"NSStringFormatSpecTypeKey", "NSStringFormatValueTypeKey"}
VALID_PLURAL_CATEGORIES = {"zero", "one", "two", "few", "many", "other"}
REQUIRED_PLURAL_CATEGORIES = {
    "ar": {"zero", "one", "two", "few", "many", "other"},
    "pl": {"one", "few", "many", "other"},
    "ru": {"one", "few", "many", "other"},
    "en": {"one", "other"},
    "es": {"one", "other"},
    "fil": {"one", "other"},
    "fr": {"one", "other"},
    "it": {"one", "other"},
    "pt-BR": {"one", "other"},
    "ko": {"other"},
    "vi": {"other"},
    "zh-Hans": {"other"},
    "zh-Hant": {"other"},
}

# Locales whose `one` category also covers numbers other than 1 (ru: 21, 31, 41...),
# so the `one` template must keep the count specifier. Polish `one` is only 1, so a
# literal "1" is correct there and `pl` is intentionally not listed.
ONE_COVERS_MORE_THAN_ONE = {"ru"}


def extract_specifiers(value: str) -> List[str]:
    specifiers = []
    implicit_index = 1
    for match in SPECIFIER_REGEX.finditer(value):
        token = match.group(0)
        if token == "%%":
            specifiers.append("%%")
        elif "$" in token:
            specifiers.append(token)
        else:
            arg_type = token[1:]
            specifiers.append(f"%{implicit_index}${arg_type}")
            implicit_index += 1
    return sorted(specifiers)


def parse_stringsdict_file(file_path: Path) -> Optional[dict]:
    if not file_path.exists():
        return None
    try:
        with open(file_path, "rb") as f:
            data = plistlib.load(f)
        if not isinstance(data, dict):
            print(f"[WARN] Stringsdict root must be a dictionary: {file_path}", file=sys.stderr)
            return None
        return data
    except Exception as e:
        print(f"[WARN] Failed to parse {file_path} as plist: {e}", file=sys.stderr)
        return None


def validate_stringsdict_tables(
    repo_root: Path,
    stringsdict_tables: Sequence[Tuple[str, str]],
    locales: Iterable[str],
    failures: list,
) -> int:
    """Validates `.stringsdict` key parity, format specifiers, and CLDR plural categories."""
    plural_checks = 0
    locale_list = list(locales)

    for directory, table_name in stringsdict_tables:
        en_rel = f"{directory}/en.lproj/{table_name}.stringsdict"
        en_path = repo_root / directory / "en.lproj" / f"{table_name}.stringsdict"
        en_dict = parse_stringsdict_file(en_path)
        if not en_dict:
            failures.append(f"File: {en_rel}: Base English stringsdict missing or empty")
            continue

        for key in sorted(en_dict.keys()):
            en_entry = en_dict[key]
            if isinstance(en_entry, dict) and not isinstance(en_entry.get("NSStringLocalizedFormatKey"), str):
                failures.append(f"File: {en_rel}, Key: '{key}': Missing NSStringLocalizedFormatKey in English base stringsdict")

        for locale in locale_list:
            rel_file = f"{directory}/{locale}.lproj/{table_name}.stringsdict"
            loc_path = repo_root / directory / f"{locale}.lproj" / f"{table_name}.stringsdict"
            loc_dict = parse_stringsdict_file(loc_path)
            if loc_dict is None:
                failures.append(f"File: {rel_file}, Locale: {locale}: Stringsdict file not found or invalid")
                continue

            required_cats = REQUIRED_PLURAL_CATEGORIES.get(locale, {"other"})

            for key in sorted(en_dict.keys()):
                plural_checks += 1
                en_entry = en_dict[key]
                if key not in loc_dict:
                    failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Missing plural key from English base stringsdict")
                    continue

                loc_entry = loc_dict[key]
                if not isinstance(en_entry, dict) or not isinstance(loc_entry, dict):
                    failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Plural entry must be a dictionary")
                    continue

                en_fmt = en_entry.get("NSStringLocalizedFormatKey")
                if not isinstance(en_fmt, str):
                    continue
                loc_fmt = loc_entry.get("NSStringLocalizedFormatKey")
                if not isinstance(loc_fmt, str) or not loc_fmt.strip():
                    failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Missing or empty NSStringLocalizedFormatKey")
                    continue

                en_vars = sorted(STRINGSDICT_VAR_REGEX.findall(en_fmt))
                loc_vars = sorted(STRINGSDICT_VAR_REGEX.findall(loc_fmt))
                if en_vars != loc_vars:
                    failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Plural variable placeholders differ (expected {en_vars}, got {loc_vars})")
                    continue

                en_top_specs = extract_specifiers(STRINGSDICT_VAR_REGEX.sub("", en_fmt))
                loc_top_specs = extract_specifiers(STRINGSDICT_VAR_REGEX.sub("", loc_fmt))
                if en_top_specs != loc_top_specs:
                    failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Top-level format arguments differ (expected {en_top_specs}, got {loc_top_specs})")

                for var_name in en_vars:
                    en_var = en_entry.get(var_name)
                    loc_var = loc_entry.get(var_name)
                    if not isinstance(en_var, dict) or not isinstance(loc_var, dict):
                        failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Missing plural rule dictionary for variable '{var_name}'")
                        continue

                    if loc_var.get("NSStringFormatSpecTypeKey") != "NSStringPluralRuleType":
                        failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Variable '{var_name}' must specify NSStringFormatSpecTypeKey = NSStringPluralRuleType")

                    if loc_var.get("NSStringFormatValueTypeKey") != en_var.get("NSStringFormatValueTypeKey"):
                        failures.append(
                            f"File: {rel_file}, Locale: {locale}, Key: '{key}': Variable '{var_name}' NSStringFormatValueTypeKey mismatch "
                            f"(expected {en_var.get('NSStringFormatValueTypeKey')!r}, got {loc_var.get('NSStringFormatValueTypeKey')!r})"
                        )

                    present_cats = {k for k in loc_var.keys() if k not in PLURAL_META_KEYS}
                    unknown_cats = present_cats - VALID_PLURAL_CATEGORIES
                    if unknown_cats:
                        failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Unknown plural category {sorted(unknown_cats)} in variable '{var_name}'")

                    missing_cats = required_cats - present_cats
                    if missing_cats:
                        failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Missing required plural categories {sorted(missing_cats)} for locale '{locale}' in variable '{var_name}'")

                    en_other = en_var.get("other", "")
                    en_other_specs = extract_specifiers(en_other) if isinstance(en_other, str) else []
                    for cat in sorted(present_cats & VALID_PLURAL_CATEGORIES):
                        tmpl = loc_var.get(cat)
                        if not isinstance(tmpl, str) or not tmpl.strip():
                            failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Empty plural template for '{var_name}.{cat}'")
                            continue
                        loc_specs = extract_specifiers(tmpl)
                        if cat in ("other", "few", "many"):
                            if loc_specs != en_other_specs:
                                failures.append(
                                    f"File: {rel_file}, Locale: {locale}, Key: '{key}': Format arguments differ in '{var_name}.{cat}' "
                                    f"(expected {en_other_specs}, got {loc_specs})"
                                )
                        elif cat == "one" and locale in ONE_COVERS_MORE_THAN_ONE:
                            if loc_specs != en_other_specs:
                                failures.append(
                                    f"File: {rel_file}, Locale: {locale}, Key: '{key}': Format arguments differ in '{var_name}.{cat}' "
                                    f"(expected {en_other_specs}, got {loc_specs}); '{cat}' also covers numbers other than 1 in '{locale}'"
                                )
                        else:
                            if loc_specs and loc_specs != en_other_specs:
                                failures.append(
                                    f"File: {rel_file}, Locale: {locale}, Key: '{key}': Format arguments differ in '{var_name}.{cat}' "
                                    f"(expected {en_other_specs} or omitted count, got {loc_specs})"
                                )

            for key in sorted(loc_dict.keys()):
                if key not in en_dict:
                    failures.append(f"File: {rel_file}, Locale: {locale}, Key: '{key}': Extra plural key not in English base stringsdict")

    return plural_checks
