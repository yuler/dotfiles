#!/usr/bin/env python3
"""Idempotently register a workspace directory as trusted for agy or codex.

Usage:
  agent-trust-workspace.py agy <settings_json_path> [dir]
  agent-trust-workspace.py codex <config_toml_path> [dir]

Set AGENT_NO_AUTO_TRUST=1 to disable.
"""

import json
import os
import re
import subprocess
import sys
import tempfile

try:
    import tomllib
except ImportError:  # pragma: no cover - Python < 3.11 fallback
    tomllib = None


def is_disabled() -> bool:
    val = os.environ.get("AGENT_NO_AUTO_TRUST", "").strip().lower()
    return val in ("1", "true", "yes", "on")


def collect_target_dirs(raw_dir: str) -> list[str]:
    """Return unique candidate workspace paths (cwd, realpath, git toplevel), skipping '/'."""
    candidates: list[str] = []
    expanded = os.path.expanduser(raw_dir)
    abs_dir = os.path.abspath(expanded)
    real_dir = os.path.realpath(abs_dir)

    for path in (abs_dir, real_dir):
        if path and path != "/" and path not in candidates:
            candidates.append(path)

    if os.path.isdir(abs_dir):
        try:
            proc = subprocess.run(
                ["git", "-C", abs_dir, "rev-parse", "--show-toplevel"],
                stdout=subprocess.PIPE,
                stderr=subprocess.DEVNULL,
                text=True,
                timeout=2,
                check=False,
            )
            if proc.returncode == 0:
                git_root = proc.stdout.strip()
                if git_root and git_root != "/" and git_root not in candidates:
                    candidates.append(git_root)
        except (OSError, subprocess.SubprocessError):
            pass

    return candidates


def atomic_write(path: str, content: str, default_mode: int = 0o600) -> None:
    parent = os.path.dirname(os.path.abspath(path))
    os.makedirs(parent, exist_ok=True)
    mode = default_mode
    try:
        mode = os.stat(path).st_mode & 0o777
    except FileNotFoundError:
        pass

    fd, tmp_path = tempfile.mkstemp(prefix=".trust-", dir=parent)
    try:
        os.fchmod(fd, mode)
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(content)
        os.replace(tmp_path, path)
    except Exception:
        try:
            os.unlink(tmp_path)
        except OSError:
            pass
        raise


def trust_agy(settings_path: str, dirs: list[str]) -> None:
    try:
        with open(settings_path, encoding="utf-8") as f:
            raw = f.read()
        data = json.loads(raw) if raw.strip() else {}
    except FileNotFoundError:
        data = {}
    except (json.JSONDecodeError, OSError):
        # Do not clobber a corrupted or unreadable settings file.
        return

    if not isinstance(data, dict):
        return

    trusted = data.get("trustedWorkspaces")
    if trusted is None:
        trusted = []
        data["trustedWorkspaces"] = trusted
    elif not isinstance(trusted, list):
        return

    changed = False
    for path in dirs:
        if path not in trusted:
            trusted.append(path)
            changed = True

    if changed:
        atomic_write(settings_path, json.dumps(data, indent=2) + "\n", default_mode=0o600)


def escape_toml_basic_string(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def codex_is_trusted(content: str, path: str) -> bool:
    if tomllib is not None:
        try:
            data = tomllib.loads(content)
            projects = data.get("projects")
            if isinstance(projects, dict):
                entry = projects.get(path)
                if isinstance(entry, dict) and entry.get("trust_level") == "trusted":
                    return True
            return False
        except Exception:
            pass

    escaped = re.escape(escape_toml_basic_string(path))
    pattern = re.compile(
        rf'^\[projects\."{escaped}"\]\s*$(.*?)(?=^\[|\Z)',
        re.MULTILINE | re.DOTALL,
    )
    match = pattern.search(content)
    if not match:
        return False
    return bool(re.search(r'^\s*trust_level\s*=\s*"trusted"\s*(#.*)?$', match.group(1), re.MULTILINE))


def upsert_codex_project(content: str, path: str) -> str:
    escaped_toml = escape_toml_basic_string(path)
    header_re = re.compile(
        rf'^(\[projects\."{re.escape(escaped_toml)}"\][ \t]*(?:#[^\n]*)?\n?)(.*?)(?=^\[|\Z)',
        re.MULTILINE | re.DOTALL,
    )
    match = header_re.search(content)
    if match:
        header = match.group(1)
        body = match.group(2)
        if not header.endswith("\n"):
            header += "\n"
        trust_re = re.compile(r'^([ \t]*trust_level[ \t]*=[ \t]*)[^\n#]+', re.MULTILINE)
        if trust_re.search(body):
            new_body = trust_re.sub(r'\1"trusted"', body, count=1)
        else:
            new_body = 'trust_level = "trusted"\n' + body
        return content[: match.start()] + header + new_body + content[match.end() :]

    sep = ""
    if content:
        sep = "\n" if content.endswith("\n") else "\n\n"
    return f'{content}{sep}[projects."{escaped_toml}"]\ntrust_level = "trusted"\n'


def trust_codex(config_path: str, dirs: list[str]) -> None:
    try:
        with open(config_path, encoding="utf-8") as f:
            content = f.read()
    except FileNotFoundError:
        content = ""
    except OSError:
        return

    updated = content
    for path in dirs:
        if not codex_is_trusted(updated, path):
            updated = upsert_codex_project(updated, path)

    if updated != content:
        atomic_write(config_path, updated, default_mode=0o644)


def main(argv: list[str]) -> int:
    if is_disabled():
        return 0
    if len(argv) < 3 or argv[1] not in ("agy", "codex"):
        return 2

    kind = argv[1]
    config_path = os.path.expanduser(argv[2])
    raw_dir = argv[3] if len(argv) >= 4 and argv[3] else os.getcwd()
    dirs = collect_target_dirs(raw_dir)
    if not dirs:
        return 0

    if kind == "agy":
        trust_agy(config_path, dirs)
    else:
        trust_codex(config_path, dirs)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
