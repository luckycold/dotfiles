#!/usr/bin/env python3
"""Validate secret template files, .gitignore coverage, and pass:// URIs."""

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

TEMPLATE_RE = re.compile(r"\.template(\.[^.]+)?$")
PASS_URI_RE = re.compile(r"\{\{pass://([^}]*)\}\}")
PASS_SINGLE_SLASH_RE = re.compile(r"\{\{pass:/(?!/)")


def rendered_path_for(template_rel: str) -> str:
    pkg, rel_in_pkg = template_rel.split("/", 1)
    if rel_in_pkg.endswith(".template"):
        out_rel = rel_in_pkg[: -len(".template")]
    else:
        out_rel = rel_in_pkg.replace(".template.", ".", 1)
    return f"{pkg}/{out_rel}"


def check_repo(repo_root: Path) -> list[str]:
    errors: list[str] = []
    tracked_raw = subprocess.check_output(
        ["git", "-C", str(repo_root), "ls-files", "-z"],
        text=True,
    )
    tracked = [p for p in tracked_raw.split("\0") if p]
    tracked_set = set(tracked)

    templates = [p for p in tracked if "/" in p and TEMPLATE_RE.search(p)]
    for tpl in templates:
        rendered = rendered_path_for(tpl)
        if rendered in tracked_set:
            errors.append(
                f"{tpl}: rendered output '{rendered}' is tracked in git. "
                f"Remove it with 'git rm --cached {rendered}' and ignore '/{rendered}' in .gitignore."
            )
        else:
            ignored = subprocess.run(
                ["git", "-C", str(repo_root), "check-ignore", "-q", "--no-index", rendered],
                check=False,
            )
            if ignored.returncode != 0:
                errors.append(
                    f"{tpl}: rendered output '{rendered}' is not gitignored. "
                    f"Add '/{rendered}' to .gitignore so rendered secrets cannot be committed."
                )

        content = (repo_root / tpl).read_text(encoding="utf-8", errors="replace")
        for lineno, line in enumerate(content.splitlines(), start=1):
            if PASS_SINGLE_SLASH_RE.search(line):
                errors.append(
                    f"{tpl}:{lineno}: malformed pass URI (single slash). "
                    "Use '{{pass://Vault/Item/Field}}'."
                )
            stripped = PASS_URI_RE.sub("", line)
            if "{{pass://" in stripped:
                errors.append(
                    f"{tpl}:{lineno}: unclosed '{{{{pass://' placeholder. "
                    "Close it with '}}' using '{{pass://Vault/Item/Field}}'."
                )
            for match in PASS_URI_RE.finditer(line):
                inner = match.group(1)
                parts = inner.split("/")
                if len(parts) < 3 or any(not part.strip() for part in parts):
                    errors.append(
                        f"{tpl}:{lineno}: malformed pass URI '{{{{pass://{inner}}}}}'. "
                        "Expected at least 3 segments: '{{pass://Vault/Item/Field}}'."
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

    print("Secret template check passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
