#!/usr/bin/env bash
set -euo pipefail

repo_root="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"

if ! command -v stow >/dev/null 2>&1; then
  echo "ERROR: GNU stow is required (install stow)." >&2
  exit 1
fi

status=0

# 1. Verify no portable skills tree is tracked inside the dotfiles repo, and
# that common/.stow-local-ignore excludes runtime skill directories.
while IFS= read -r -d '' rel; do
  case "$rel" in
    common/.agents/skills/*|common/.claude/skills/*)
      echo "ERROR: $rel: portable agent skills belong in luckycold/agent-skills, not tracked in dotfiles (see AGENTS.md)." >&2
      status=1
      ;;
  esac
done < <(git -C "$repo_root" ls-files -z)

for skill_dir in '\.agents/skills' '\.claude/skills'; do
  if [ -f "$repo_root/common/.stow-local-ignore" ] &&
    ! grep -Eq "$skill_dir" "$repo_root/common/.stow-local-ignore"; then
    echo "ERROR: common/.stow-local-ignore must exclude $skill_dir so GNU Stow never owns runtime skills." >&2
    status=1
  fi
done

for mcporter_rule in '\.mcporter/daemon' '\.mcporter/mcporter\\.json' '\.mcporter/credentials\\.json'; do
  if [ -f "$repo_root/common/.stow-local-ignore" ] &&
    ! grep -Eq "$mcporter_rule" "$repo_root/common/.stow-local-ignore"; then
    echo "ERROR: common/.stow-local-ignore must exclude $mcporter_rule so GNU Stow never owns mcporter runtime state." >&2
    status=1
  fi
done

# 2. Verify every tracked symlink resolves to an existing target.
while IFS= read -r -d '' rel; do
  full="$repo_root/$rel"
  if [ -L "$full" ] && [ ! -e "$full" ]; then
    echo "ERROR: $rel: dangling symlink -> $(readlink "$full"). Fix or remove the target." >&2
    status=1
  fi
done < <(git -C "$repo_root" ls-files -z)

# 3. Reject duplicate patterns in .stow-local-ignore files.
while IFS= read -r -d '' rel; do
  case "$rel" in
    */.stow-local-ignore|.stow-local-ignore)
      dups=$(awk '!/^[[:space:]]*(#|$)/ { line=$0; sub(/[[:space:]]+#.*$/, "", line); if (seen[line]++) print NR ":" line }' "$repo_root/$rel")
      if [ -n "$dups" ]; then
        while IFS= read -r dup; do
          echo "ERROR: $rel:$dup: duplicate pattern in .stow-local-ignore. Remove the duplicate line." >&2
        done <<< "$dups"
        status=1
      fi
      ;;
  esac
done < <(git -C "$repo_root" ls-files -z)

# 4. Run Stow dry-runs across every valid profile combination, including
# pre-existing skills.sh runtime directories to catch skills-tree conflicts.
check_stow_combo() {
  local tmp_target
  tmp_target=$(mktemp -d)
  mkdir -p \
    "$tmp_target/.agents/skills/example-skill" \
    "$tmp_target/.claude/skills/example-skill" \
    "$tmp_target/.gemini/antigravity-cli" \
    "$tmp_target/.gemini/config/skills/example-skill" \
    "$tmp_target/.grok"
  : > "$tmp_target/.agents/skills/example-skill/SKILL.md"
  : > "$tmp_target/.claude/skills/example-skill/SKILL.md"
  : > "$tmp_target/.gemini/config/skills/example-skill/SKILL.md"
  printf '{}\n' > "$tmp_target/.gemini/config/config.json"

  local output
  if ! output=$(stow -n --no-folding -d "$repo_root" -t "$tmp_target" "$@" 2>&1); then
    echo "ERROR: stow dry-run failed for profile combination [$*]:" >&2
    printf '%s\n' "$output" >&2
    echo "Fix conflicting paths or add package-specific ignores to .stow-local-ignore." >&2
    status=1
  fi
  rm -rf "$tmp_target"
}

check_stow_combo common
for profile in personal steamos agent mac; do
  if [ -d "$repo_root/$profile" ]; then
    check_stow_combo common "$profile"
  fi
done

if [ -d "$repo_root/root" ]; then
  tmp_root=$(mktemp -d)
  if ! root_out=$(stow -n --no-folding -d "$repo_root" -t "$tmp_root" root 2>&1); then
    echo "ERROR: stow dry-run failed for [root]:" >&2
    printf '%s\n' "$root_out" >&2
    status=1
  fi
  rm -rf "$tmp_root"
fi

if [ "$status" -ne 0 ]; then
  exit 1
fi

if ! bash "$repo_root/.github/scripts/test-mcporter-runtime.sh" "$repo_root"; then
  exit 1
fi

echo "Stow profile dry-run and symlink check passed."
