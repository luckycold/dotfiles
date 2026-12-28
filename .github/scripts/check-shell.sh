#!/usr/bin/env bash
set -euo pipefail

repo_root="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"

if ! command -v shellcheck >/dev/null 2>&1; then
  echo "ERROR: shellcheck is required (install shellcheck)." >&2
  exit 1
fi

mapfile -d '' -t tracked_files < <(git -C "$repo_root" ls-files -z)

declare -a shell_files=()
for rel in "${tracked_files[@]}"; do
  # Skip vendor-generated envman shims.
  case "$rel" in
    common/.config/envman/*) continue ;;
  esac

  full="$repo_root/$rel"
  [ -L "$full" ] && continue
  [ -f "$full" ] || continue

  case "$rel" in
    *.sh|*.bash|common/.bashrc|common/.bash_aliases)
      shell_files+=("$rel")
      continue
      ;;
  esac

  first_line=""
  IFS= read -r first_line < "$full" || true
  case "$first_line" in
    '#!'*bash*|'#!'*/sh|'#!'*' sh'|'#!'*' sh '*)
      shell_files+=("$rel")
      ;;
  esac
done

status=0

for rel in "${shell_files[@]}"; do
  full="$repo_root/$rel"
  first_line=""
  IFS= read -r first_line < "$full" || true

  shell_kind="bash"
  case "$first_line" in
    '#!'*/sh|'#!'*' sh'|'#!'*' sh '*)
      shell_kind="sh"
      ;;
  esac

  if [ "$shell_kind" = "sh" ]; then
    sh -n "$full" || status=1
  else
    bash -n "$full" || status=1
  fi

  sc_args=(-x -e SC1090 -e SC1091)
  if [[ "$first_line" != '#!'* ]]; then
    sc_args+=(-s "$shell_kind")
  fi
  if ! (cd "$repo_root" && shellcheck "${sc_args[@]}" "$rel"); then
    status=1
  fi

  [ "$rel" = ".github/scripts/check-shell.sh" ] && continue

  # Ignore comment-only lines when checking for banned code patterns.
  non_comments=$(awk '!/^[[:space:]]*#/ { printf "%d:%s\n", NR, $0 }' "$full")

  if grep -E '\(\([[:space:]]*[A-Za-z_][A-Za-z0-9_]*(\+\+|--)[[:space:]]*\)\)' <<< "$non_comments" >/dev/null; then
    while IFS= read -r hit; do
      echo "ERROR: $rel:$hit: avoid postfix ((var++))/((var--)); it exits 1 when 0 under set -e. Use ((var+=1)) or ((var-=1))." >&2
    done < <(grep -E '\(\([[:space:]]*[A-Za-z_][A-Za-z0-9_]*(\+\+|--)[[:space:]]*\)\)' <<< "$non_comments")
    status=1
  fi

  if grep -E '(^|[^A-Za-z0-9_/-])pass-cli[[:space:]]+test([^A-Za-z0-9_-]|$)' <<< "$non_comments" >/dev/null; then
    while IFS= read -r hit; do
      echo "ERROR: $rel:$hit: 'pass-cli test' was removed in pass-cli 2.2.4; use 'pass-cli info'." >&2
    done < <(grep -E '(^|[^A-Za-z0-9_/-])pass-cli[[:space:]]+test([^A-Za-z0-9_-]|$)' <<< "$non_comments")
    status=1
  fi
done

# Interactive startup files must stay small, and sourced modules must not carry
# a shebang. Command implementations live under common/.local/bin.
bashrc_budget=250
for bashrc_file in "$repo_root"/common/.bashrc.d/*.bash "$repo_root"/agent/.bashrc.d/*.bash; do
  [ -f "$bashrc_file" ] || continue
  rel="${bashrc_file#"$repo_root"/}"
  line_count=$(wc -l < "$bashrc_file" | tr -d ' ')
  if [ "$line_count" -gt "$bashrc_budget" ]; then
    echo "ERROR: $rel: $line_count lines exceeds the ${bashrc_budget}-line interactive startup budget." >&2
    status=1
  fi
  first_line=""
  IFS= read -r first_line < "$bashrc_file" || true
  case "$first_line" in
    '#!'*)
      echo "ERROR: $rel: sourced .bashrc.d files must not start with a shebang." >&2
      status=1
      ;;
  esac
done

if [ "$status" -ne 0 ]; then
  exit 1
fi

echo "Shell lint check passed (${#shell_files[@]} files)."

if ! bash "$repo_root/.github/scripts/test-mcporter-browse.sh" "$repo_root"; then
  exit 1
fi

if ! bash "$repo_root/.github/scripts/test-mcporter-runtime.sh" "$repo_root"; then
  exit 1
fi
