"""Shared Apple `.strings` parser fallback and stdio helpers for localization validators."""

import json
import plistlib
import shutil
import subprocess
import sys
from pathlib import Path
from typing import Dict, Optional


def configure_utf8_stdio() -> None:
    """Configure stdout/stderr for UTF-8 with replacement fallback on non-UTF-8 consoles."""
    for stream in (sys.stdout, sys.stderr):
        reconfigure = getattr(stream, "reconfigure", None)
        if callable(reconfigure):
            reconfigure(encoding="utf-8", errors="replace")


_NEXTSTEP_HIGH = (
    0x00A0, 0x00C0, 0x00C1, 0x00C2, 0x00C3, 0x00C4, 0x00C5, 0x00C7,
    0x00C8, 0x00C9, 0x00CA, 0x00CB, 0x00CC, 0x00CD, 0x00CE, 0x00CF,
    0x00D0, 0x00D1, 0x00D2, 0x00D3, 0x00D4, 0x00D5, 0x00D6, 0x00D9,
    0x00DA, 0x00DB, 0x00DC, 0x00DD, 0x00DE, 0x00B5, 0x00D7, 0x00F7,
    0x00A9, 0x00A1, 0x00A2, 0x00A3, 0x2044, 0x00A5, 0x0192, 0x00A7,
    0x00A4, 0x2019, 0x201C, 0x00AB, 0x2039, 0x203A, 0xFB01, 0xFB02,
    0x00AE, 0x2013, 0x2020, 0x2021, 0x00B7, 0x00A6, 0x00B6, 0x2022,
    0x201A, 0x201E, 0x201D, 0x00BB, 0x2026, 0x2030, 0x00AC, 0x00BF,
    0x00B9, 0x02CB, 0x00B4, 0x02C6, 0x02DC, 0x00AF, 0x02D8, 0x02D9,
    0x00A8, 0x00B2, 0x02DA, 0x00B8, 0x00B3, 0x02DD, 0x02DB, 0x02C7,
    0x2014, 0x00B1, 0x00BC, 0x00BD, 0x00BE, 0x00E0, 0x00E1, 0x00E2,
    0x00E3, 0x00E4, 0x00E5, 0x00E7, 0x00E8, 0x00E9, 0x00EA, 0x00EB,
    0x00EC, 0x00C6, 0x00ED, 0x00AA, 0x00EE, 0x00EF, 0x00F0, 0x00F1,
    0x0141, 0x00D8, 0x0152, 0x00BA, 0x00F2, 0x00F3, 0x00F4, 0x00F5,
    0x00F6, 0x00E6, 0x00F9, 0x00FA, 0x00FB, 0x0131, 0x00FC, 0x00FD,
    0x0142, 0x00F8, 0x0153, 0x00DF, 0x00FE, 0x00FF, 0xFFFD, 0xFFFD,
)


def _decode_nextstep_byte(byte_val: int) -> str:
    if byte_val < 0x80:
        return chr(byte_val)
    return chr(_NEXTSTEP_HIGH[byte_val - 0x80])


def _decode_strings_bytes(raw: bytes) -> str:
    if raw.startswith((b"\xff\xfe", b"\xfe\xff")):
        return raw.decode("utf-16")
    if raw.startswith(b"\xef\xbb\xbf"):
        return raw.decode("utf-8-sig")
    try:
        return raw.decode("utf-8")
    except UnicodeDecodeError:
        return raw.decode("utf-16")


def parse_strings_text(text: str) -> Dict[str, str]:
    """Parse an Apple `.strings` text table into a `{key: value}` dictionary."""
    i = 0
    n = len(text)
    result: Dict[str, str] = {}

    def skip_ws_and_comments() -> None:
        nonlocal i
        while i < n:
            if text[i].isspace():
                i += 1
            elif text.startswith("/*", i):
                end = text.find("*/", i + 2)
                if end == -1:
                    raise ValueError("Unterminated block comment")
                i = end + 2
            elif text.startswith("//", i):
                i += 2
                while i < n and text[i] not in "\n\r\u2028\u2029":
                    i += 1
            else:
                break

    def read_quoted() -> str:
        nonlocal i
        i += 1  # consume opening '"'
        chars = []
        while i < n:
            c = text[i]
            if c == '"':
                i += 1
                return "".join(chars)
            if c == "\\":
                i += 1
                if i >= n:
                    raise ValueError("Unterminated escape sequence")
                esc = text[i]
                i += 1
                if esc == "n":
                    chars.append("\n")
                elif esc == "r":
                    chars.append("\r")
                elif esc == "t":
                    chars.append("\t")
                elif esc == "a":
                    chars.append("\a")
                elif esc == "b":
                    chars.append("\b")
                elif esc == "f":
                    chars.append("\f")
                elif esc == "v":
                    chars.append("\v")
                elif esc in ('"', "'", "\\", "/"):
                    chars.append(esc)
                elif esc in ("u", "U"):
                    hex4 = text[i : i + 4]
                    if len(hex4) < 4 or not all(ch in "0123456789abcdefABCDEF" for ch in hex4):
                        raise ValueError(f"Invalid unicode escape: \\{esc}{hex4}")
                    code = int(hex4, 16)
                    i += 4
                    if (
                        0xD800 <= code <= 0xDBFF
                        and i + 5 < n
                        and text[i] == "\\"
                        and text[i + 1] in ("u", "U")
                    ):
                        low_hex4 = text[i + 2 : i + 6]
                        if all(ch in "0123456789abcdefABCDEF" for ch in low_hex4):
                            low_code = int(low_hex4, 16)
                            if 0xDC00 <= low_code <= 0xDFFF:
                                code = 0x10000 + ((code - 0xD800) << 10) + (low_code - 0xDC00)
                                i += 6
                    chars.append(chr(code))
                elif esc in "01234567":
                    octal = esc
                    while len(octal) < 3 and i < n and text[i] in "01234567":
                        octal += text[i]
                        i += 1
                    chars.append(_decode_nextstep_byte(int(octal, 8) & 0xFF))
                else:
                    chars.append(esc)
            else:
                chars.append(c)
                i += 1
        raise ValueError("Unterminated string literal")

    def read_token() -> Optional[str]:
        nonlocal i
        skip_ws_and_comments()
        if i >= n:
            return None
        if text[i] == '"':
            return read_quoted()
        start = i
        while i < n and (text[i].isalnum() or text[i] in "_.-$/:"):
            if text[i] == "/" and (text.startswith("//", i) or text.startswith("/*", i)):
                break
            i += 1
        if i == start:
            raise ValueError(f"Unexpected character {text[i]!r} at offset {i}")
        return text[start:i]

    while True:
        skip_ws_and_comments()
        if i >= n:
            break
        key = read_token()
        if key is None:
            break
        skip_ws_and_comments()
        if i < n and text[i] == ";":
            i += 1
            result[key] = key
            continue
        if i >= n or text[i] != "=":
            raise ValueError(f"Expected '=' or ';' after key {key!r} at offset {i}")
        i += 1
        val = read_token()
        if val is None:
            raise ValueError(f"Expected value after '=' for key {key!r}")
        skip_ws_and_comments()
        if i >= n or text[i] != ";":
            raise ValueError(f"Expected ';' after value for key {key!r} at offset {i}")
        i += 1
        result[key] = val

    return result


def parse_strings_file(file_path: Path) -> Optional[Dict[str, str]]:
    """Parse an Apple `.strings` file via `plutil` when available, else in pure Python."""
    if not file_path.exists():
        return None

    plutil_path = shutil.which("plutil")
    if plutil_path:
        try:
            proc = subprocess.run(
                [plutil_path, "-convert", "json", "-o", "-", str(file_path)],
                capture_output=True,
                text=True,
                check=True,
            )
            data = json.loads(proc.stdout)
            if not isinstance(data, dict) or not all(
                isinstance(k, str) and isinstance(v, str) for k, v in data.items()
            ):
                print(
                    f"[WARN] Invalid format or non-string values in strings file: {file_path}",
                    file=sys.stderr,
                )
                return None
            return data
        except Exception as exc:
            print(f"[WARN] Failed to parse {file_path} with plutil: {exc}", file=sys.stderr)
            return None

    try:
        raw = file_path.read_bytes()
        if raw.startswith(b"bplist"):
            data = plistlib.loads(raw)
        else:
            data = parse_strings_text(_decode_strings_bytes(raw))
        if not isinstance(data, dict) or not all(
            isinstance(k, str) and isinstance(v, str) for k, v in data.items()
        ):
            print(
                f"[WARN] Invalid format or non-string values in strings file: {file_path}",
                file=sys.stderr,
            )
            return None
        return data
    except Exception as exc:
        print(f"[WARN] Failed to parse {file_path}: {exc}", file=sys.stderr)
        return None
