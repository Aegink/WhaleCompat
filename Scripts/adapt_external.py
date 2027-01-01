#!/usr/bin/env python3
"""Adapt calls to parallel-module scripts whose argparse names may differ.

The Patcher and RootBridge owners may still adjust their CLI surface.  This
wrapper inspects `--help` and source-level add_argument() declarations, maps
our stable logical names to the first supported flag, and only passes flags
that the target script actually understands.

Examples:
  python3 adapt_external.py --script Scripts/roothelper/vendor_roothelper.py \
      --set src=/path/to/TrollStore --set output=build/roothelper --run
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Dict, List, Optional, Tuple

ALIASES: Dict[str, List[str]] = {
    "src": ["src", "source", "upstream", "trollstore", "trollstore-src", "vendor", "repo", "input", "root"],
    "output": ["output", "out", "destination", "dest", "target", "output-dir", "out-dir"],
    "work": ["work", "workdir", "work-dir", "temp", "tmp", "build-dir"],
    "engine_dir": ["engine-dir", "engine", "engine-pack", "engine-pack-dir", "engine_path"],
    "sdk": ["sdk", "sysroot"],
    "minos": ["minos", "min-os", "minimum-os", "deployment-target"],
    "archs": ["archs", "arches", "architectures", "arch"],
    "version": ["version", "engine-version", "engine_version"],
    "arch": ["arch", "architecture"],
    "packages_url": ["packages-url", "packages-url", "repo-base", "repository", "base-url", "url"],
    "packages_file": ["packages-file", "packages", "package-list", "index"],
    "deb_file": ["deb-file", "deb", "local-deb", "package-file"],
    "repo_base": ["repo-base", "repository-base", "base-url", "url"],
    "helper_dir": ["helper-dir", "helper-source", "helpers-dir", "source-dir", "sources-dir", "sources"],
    "fetch": ["fetch", "download", "clone", "update"],
    "fetch_choma": ["fetch-choma", "fetch-choma-src", "choma-fetch", "fetch-submodules"],
    "force": ["force", "clean", "rebuild"],
    "json": ["json", "output-json"],
}

BOOL_KEYS = {"fetch", "force", "json"}


def inspect_script(script: Path) -> Tuple[Dict[str, bool], List[str]]:
    """Return {flag: takes_value} and positional argument names."""
    flags: Dict[str, bool] = {}
    positionals: List[str] = []

    try:
        result = subprocess.run(
            [sys.executable, str(script), "--help"],
            text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=15,
            check=False,
        )
        text = result.stdout
        # Help lines look like:  --src SRC  ...
        for match in re.finditer(r"(?m)^\s*(?:(-[A-Za-z]),\s+)?(--[A-Za-z0-9][A-Za-z0-9_-]*)(?:\s+([A-Z0-9_<>-]+))?", text):
            flag = match.group(2).lstrip("-")
            metavar = match.group(3)
            flags[flag] = bool(metavar and not metavar.startswith("{"))
    except Exception:
        pass

    try:
        source = script.read_text(encoding="utf-8", errors="replace")
        for match in re.finditer(r"add_argument\(\s*['\"](--[A-Za-z0-9][A-Za-z0-9_-]*)['\"]", source):
            flag = match.group(1).lstrip("-")
            if flag not in flags:
                # If action="store_true" appears nearby, it takes no value.
                tail = source[match.end():match.end() + 500]
                flags[flag] = 'action="store_true"' not in tail and "action='store_true'" not in tail
        for match in re.finditer(r"add_argument\(\s*['\"]([a-z_][a-z0-9_]*)['\"]", source):
            name = match.group(1)
            if name not in positionals:
                positionals.append(name)
    except Exception:
        pass

    return flags, positionals


def choose_flag(logical: str, supported: Dict[str, bool]) -> Optional[str]:
    for candidate in ALIASES.get(logical, [logical.replace("_", "-")]):
        if candidate in supported:
            return candidate
    return None


def build_command(
    script: Path,
    values: Dict[str, str],
    booleans: Dict[str, bool],
    positionals: List[str],
    require: List[str],
) -> Tuple[List[str], List[str], List[str]]:
    supported, positional_names = inspect_script(script)
    command = [sys.executable, str(script)]
    skipped: List[str] = []
    missing: List[str] = []

    for logical, raw in values.items():
        flag = choose_flag(logical, supported)
        if not flag:
            skipped.append(f"{logical} (no supported option in {script.name})")
            continue
        takes_value = supported.get(flag, True)
        if raw == "__BOOL_TRUE__":
            if takes_value:
                command.extend([f"--{flag}", "true"])
            else:
                command.append(f"--{flag}")
        elif raw == "__BOOL_FALSE__":
            continue
        else:
            command.extend([f"--{flag}", raw])

    for logical, enabled in booleans.items():
        if not enabled:
            continue
        flag = choose_flag(logical, supported)
        if not flag:
            skipped.append(f"{logical} (no supported boolean option in {script.name})")
            continue
        if supported.get(flag, True):
            command.extend([f"--{flag}", "true"])
        else:
            command.append(f"--{flag}")

    if positionals:
        # Prefer explicit positional arguments when the parser has one.
        if not positional_names:
            skipped.append("positional arguments (script has no detected positional)")
        else:
            command.extend(positionals)

    for key in require:
        if key not in values and key not in booleans:
            missing.append(key)
        elif key in values and not values[key]:
            missing.append(key)

    return command, skipped, missing


def parse_kv(items: List[str]) -> Dict[str, str]:
    out: Dict[str, str] = {}
    for item in items:
        if "=" not in item:
            raise argparse.ArgumentTypeError(f"expected key=value, got {item!r}")
        key, value = item.split("=", 1)
        out[key.strip()] = value
    return out


def main(argv: Optional[List[str]] = None) -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--script", required=True, type=Path)
    p.add_argument("--set", dest="sets", action="append", default=[], type=str)
    p.add_argument("--bool", dest="bools", action="append", default=[], type=str)
    p.add_argument("--positional", dest="positionals", action="append", default=[])
    p.add_argument("--require", dest="required", action="append", default=[])
    p.add_argument("--run", action="store_true")
    p.add_argument("--print-json", action="store_true")
    args = p.parse_args(argv)

    script = args.script.resolve()
    if not script.exists():
        print(json.dumps({"ok": False, "error": f"script not found: {script}"}, ensure_ascii=False))
        return 2

    values = parse_kv(args.sets)
    booleans = {name: True for name in args.bools}
    command, skipped, missing = build_command(
        script, values, booleans, args.positionals, args.required
    )
    payload = {
        "ok": not missing,
        "command": command,
        "skipped": skipped,
        "missing": missing,
        "script": str(script),
    }
    if args.print_json or not args.run:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
    if missing:
        return 3
    if args.run:
        result = subprocess.run(command)
        return result.returncode
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
