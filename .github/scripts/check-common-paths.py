#!/usr/bin/env python3
"""Reject user-specific and root-only home paths in the shared common/ package."""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

FORBIDDEN_HOME_RE = re.compile(
    r"(?<![A-Za-z0-9._-])("
    r"/home/(?!linuxbrew(?:/|$))[A-Za-z0-9._-]+(?:/|(?=$|[\s\"':;,)]))|"
    r"/Users/[A-Za-z0-9._-]+(?:/|(?=$|[\s\"':;,)]))|"
    r"/root(?:/|(?=$|[\s\"':;,)]))"
    r")"
)


def is_binary(data: bytes) -> bool:
    return b"\0" in data[:8192]


def check_repo(repo_root: Path) -> list[str]:
    errors: list[str] = []
    tracked_raw = subprocess.check_output(
        ["git", "-C", str(repo_root), "ls-files", "-z", "--", "common"],
        text=True,
    )
    for rel in (p for p in tracked_raw.split("\0") if p):
        path = repo_root / rel
        if path.is_symlink() or not path.is_file():
            continue
        raw = path.read_bytes()
        if is_binary(raw):
            continue
        text = raw.decode("utf-8", errors="replace")
        for lineno, line in enumerate(text.splitlines(), start=1):
            for match in FORBIDDEN_HOME_RE.finditer(line):
                errors.append(
                    f"{rel}:{lineno}: hardcoded home path '{match.group(1)}' in common/. "
                    "Use $HOME, ~, or %h (systemd), or move host-specific paths out of common/."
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

    print("Common package path portability check passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
