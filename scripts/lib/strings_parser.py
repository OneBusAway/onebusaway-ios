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
                end = text.find("\n", i + 2)
                i = n if end == -1 else end + 1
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
                    chars.append(chr(int(hex4, 16)))
                    i += 4
                elif esc in "01234567":
                    octal = esc
                    while len(octal) < 3 and i < n and text[i] in "01234567":
                        octal += text[i]
                        i += 1
                    chars.append(chr(int(octal, 8)))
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
        while i < n and (text[i].isalnum() or text[i] in "_.-"):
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
