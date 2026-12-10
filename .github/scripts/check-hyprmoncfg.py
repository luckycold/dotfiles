#!/usr/bin/env python3
"""Validate hyprmoncfg profile JSON and enforce shell-free exec commands."""

import argparse
import json
import os
import shlex
import subprocess
import sys
from pathlib import Path

SHELL_OPERATORS = {";", "&&", "||", "|", "&", ">", ">>", "<", "<<", "(", ")"}


def find_shell_operators(exec_str: str) -> list[str]:
    lexer = shlex.shlex(exec_str, posix=True, punctuation_chars=True)
    lexer.whitespace_split = False
    found: list[str] = []
    for token in lexer:
        if token in SHELL_OPERATORS or token.startswith((";", "|", "&", ">", "<")):
            found.append(token)
        elif "$(" in token or "`" in token:
            found.append(token)
    return found


def check_repo(repo_root: Path) -> list[str]:
    errors: list[str] = []
    tracked_raw = subprocess.check_output(
        ["git", "-C", str(repo_root), "ls-files", "-z"],
        text=True,
    )
    profiles = [
        p
        for p in tracked_raw.split("\0")
        if p and "/.config/hyprmoncfg/profiles/" in p and p.endswith(".json")
    ]

    for rel in profiles:
        path = repo_root / rel
        try:
            data = json.loads(path.read_text(encoding="utf-8"))
        except Exception as exc:
            errors.append(f"{rel}: invalid JSON: {exc}")
            continue

        exec_str = data.get("exec")
        if not exec_str:
            continue
        if not isinstance(exec_str, str):
            errors.append(f"{rel}: 'exec' must be a string, got {type(exec_str).__name__}.")
            continue

        try:
            tokens = shlex.split(exec_str, posix=True)
            ops = find_shell_operators(exec_str)
        except ValueError as exc:
            errors.append(f"{rel}: invalid quoting in 'exec': {exc}")
            continue

        if ops:
            uniq = ", ".join(dict.fromkeys(ops))
            errors.append(
                f"{rel}: 'exec' contains shell operator(s) ({uniq}). "
                "hyprmoncfg runs 'exec' directly without a shell, so operators are passed as literal arguments. "
                "Move multi-step commands into an executable script (e.g. ~/.local/bin/<name>) and invoke it here."
            )
            continue

        if not tokens:
            continue

        cmd = tokens[0]
        if cmd.startswith("~/"):
            rel_cmd = cmd[2:]
            pkg = rel.split("/", 1)[0]
            candidates = [repo_root / pkg / rel_cmd, repo_root / "common" / rel_cmd]
            existing = next((c for c in candidates if c.exists()), None)
            if existing is None:
                errors.append(
                    f"{rel}: 'exec' target '{cmd}' not found in '{pkg}/{rel_cmd}' or 'common/{rel_cmd}'."
                )
            elif not (existing.stat().st_mode & 0o111):
                errors.append(
                    f"{rel}: 'exec' target '{existing.relative_to(repo_root)}' is not executable. "
                    f"Run 'chmod +x {existing.relative_to(repo_root)}'."
                )

    return errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "repo",
        nargs="?",
        default=str(Path(__file__).resolve().parent.parent.parent),
        help="Path to the dotfiles git repository (default: repo root)",
    )
    args = parser.parse_args()
    repo_root = Path(os.path.abspath(args.repo))

    errors = check_repo(repo_root)
    if errors:
        for err in errors:
            print(f"ERROR: {err}", file=sys.stderr)
        return 1

    print("hyprmoncfg profile exec check passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
