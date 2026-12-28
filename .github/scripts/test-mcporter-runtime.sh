#!/usr/bin/env bash
# Stow must not own mcporter's rendered registry or daemon, and update-dotfiles
# must replace daemon symlinks into the checkout with an empty mode-0700 directory.
set -euo pipefail

repo_root="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"
management="$repo_root/common/.local/share/dotfiles/update.bash"
secrets="$repo_root/common/.local/share/dotfiles/secrets.bash"
fragment="$repo_root/common/.mcporter/browse.mcp.json"

work=$(mktemp -d)
cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT

failures=0
fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}
pass() {
  echo "PASS: $*"
}

export GIT_CONFIG_GLOBAL="$work/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_SYSTEM=/dev/null
export _SECRET_AUTO_REFRESH_STARTED=1
export _DOTFILES_CHECKED=1
export AGENT_SKILLS_AUTO_UPDATE=0
export DOTFILES_ASSUME_YES=1
export HOME="$work/bootstrap-home"
mkdir -p "$HOME"
# shellcheck disable=SC1090
source "$management"
# shellcheck disable=SC1090
source "$secrets"

write_pass_cli() {
  local bin="$1"
  mkdir -p "$bin"
  cat >"$bin/pass-cli" <<'EOF'
#!/bin/sh
input=""
output=""
if [ "${1-}" = "inject" ]; then
  shift
fi
while [ "$#" -gt 0 ]; do
  case "$1" in
    -f) shift ;;
    -i)
      input="$2"
      shift 2
      ;;
    -o)
      output="$2"
      shift 2
      ;;
    *)
      printf 'unexpected pass-cli arg: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done
cp "$input" "$output"
EOF
  chmod 755 "$bin/pass-cli"
  cat >"$bin/mcporter" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"${MCPORTER_LOG:?}"
exit 99
EOF
  chmod 755 "$bin/mcporter"
}

init_repo() {
  local repo="$1"
  mkdir -p "$repo/common/.mcporter/daemon"
  cp "$repo_root/common/.stow-local-ignore" "$repo/common/.stow-local-ignore"
  cp "$fragment" "$repo/common/.mcporter/browse.mcp.json"
  cat >"$repo/common/.mcporter/mcporter.template.json" <<'EOF'
{
  "mcpServers": {},
  "imports": []
}
EOF
  printf 'DAEMON-KEY-MATERIAL\n' >"$repo/common/.mcporter/daemon/user.key"
  printf '{}\n' >"$repo/common/.mcporter/daemon/user.json"
  printf 'sock\n' >"$repo/common/.mcporter/daemon/user.sock"
  git -C "$repo" init -q -b main
  git -C "$repo" config user.email test@example.com
  git -C "$repo" config user.name Test
  git -C "$repo" config commit.gpgsign false
  git -C "$repo" add \
    common/.stow-local-ignore \
    common/.mcporter/mcporter.template.json \
    common/.mcporter/browse.mcp.json
  git -C "$repo" commit -q -m init
}

plant_stray() {
  local repo="$1"
  local marker="$2"
  printf '%s\n' "$marker" >"$repo/common/.mcporter/mcporter.json"
}

assert_daemon() {
  local home="$1"
  local daemon="$home/.mcporter/daemon"
  local mode
  if [ -L "$daemon" ] || [ ! -d "$daemon" ]; then
    echo "daemon directory is not a real directory" >&2
    return 1
  fi
  mode=$(stat -c %a "$daemon")
  if [ "$mode" != "700" ]; then
    echo "daemon mode is $mode" >&2
    return 1
  fi
  if [ -n "$(find "$daemon" -mindepth 1 -print -quit)" ]; then
    echo "daemon directory is not empty" >&2
    return 1
  fi
  return 0
}

assert_rendered_home() {
  local home="$1"
  local repo="$2"
  local rendered="$home/.mcporter/mcporter.json"
  local real
  if [ -L "$rendered" ] || [ ! -f "$rendered" ]; then
    echo "rendered registry is not a regular file at $rendered" >&2
    return 1
  fi
  real=$(realpath -- "$rendered")
  case "$real/" in
    "$home/"*) ;;
    *)
      echo "rendered registry resolved outside HOME: $real" >&2
      return 1
      ;;
  esac
  case "$real/" in
    "$repo/"*)
      echo "rendered registry resolved inside the stow package: $real" >&2
      return 1
      ;;
  esac
  if [ -e "$repo/common/.mcporter/mcporter.json" ] || [ -L "$repo/common/.mcporter/mcporter.json" ]; then
    echo "stow package still contains a rendered mcporter.json" >&2
    return 1
  fi
  if ! grep -q '"imports"' "$rendered"; then
    echo "rendered registry does not contain the template" >&2
    return 1
  fi
  if grep -q 'STRAY' "$rendered"; then
    echo "rendered registry kept stray package contents" >&2
    return 1
  fi
  if [ "$(stat -c %a "$rendered")" != "600" ]; then
    echo "rendered registry mode is $(stat -c %a "$rendered")" >&2
    return 1
  fi
  return 0
}

# Symlinked daemon files plus a rendered registry inside the package.
symlink_case="$work/symlink"
symlink_repo="$symlink_case/dotfiles"
symlink_home="$symlink_case/home"
mkdir -p "$symlink_home/.mcporter/daemon" "$symlink_home/bin"
write_pass_cli "$symlink_home/bin"
: >"$symlink_case/mcporter.log"
init_repo "$symlink_repo"
plant_stray "$symlink_repo" "STRAY-RENDERED-REGISTRY"
ln -r -s "$symlink_repo/common/.mcporter/daemon/user.key" "$symlink_home/.mcporter/daemon/user.key"
ln -s "$symlink_repo/common/.mcporter/daemon/user.json" "$symlink_home/.mcporter/daemon/user.json"
ln -s "$symlink_repo/common/.mcporter/daemon/user.sock" "$symlink_home/.mcporter/daemon/user.sock"

symlink_out=""
symlink_status=0
symlink_out=$(
  HOME="$symlink_home" \
    DOTFILES_DIR="$symlink_repo" \
    PATH="$symlink_home/bin:$PATH" \
    MCPORTER_LOG="$symlink_case/mcporter.log" \
    _dotfiles_restow_active 2>&1
) || symlink_status=$?
if [ "$symlink_status" -eq 0 ] && assert_daemon "$symlink_home"; then
  pass "restow replaces daemon symlinks and stows cleanly"
else
  fail "restow failed ($symlink_status): $symlink_out"
fi
if [[ "$symlink_out" == *"Moved rendered mcporter registry out of the stow package to $symlink_home/dotfiles-local-backups/mcporter.json.common."* ]] &&
  [[ "$symlink_out" == *"mode 0700"* ]] &&
  grep -q 'STRAY-RENDERED-REGISTRY' "$symlink_home"/dotfiles-local-backups/mcporter.json.common.*; then
  pass "stray rendered registry moved to ~/dotfiles-local-backups"
else
  fail "stray registry was not backed up: $symlink_out"
fi
if grep -q 'DAEMON-KEY-MATERIAL' "$symlink_repo/common/.mcporter/daemon/user.key" &&
  ! grep -R -q 'DAEMON-KEY-MATERIAL' "$symlink_home/.mcporter/daemon"; then
  pass "daemon key material stays out of the new directory"
else
  fail "daemon key material was copied or removed from the package"
fi
if [ -L "$symlink_home/.mcporter/mcporter.template.json" ]; then
  pass "stow linked the mcporter template"
else
  fail "mcporter template was not linked"
fi

render_out=""
render_status=0
render_out=$(
  HOME="$symlink_home" \
    DOTFILES_DIR="$symlink_repo" \
    PATH="$symlink_home/bin:$PATH" \
    MCPORTER_LOG="$symlink_case/mcporter.log" \
    init-env-secrets --all </dev/null 2>&1
) || render_status=$?
if [ "$render_status" -eq 0 ] && assert_rendered_home "$symlink_home" "$symlink_repo"; then
  pass "init-env-secrets renders the template into ~/.mcporter/mcporter.json"
else
  fail "render failed ($render_status): $render_out"
fi

plant_stray "$symlink_repo" "STRAY-AGAIN"
printf 'OLD-HOME\n' >"$symlink_home/.mcporter/mcporter.json"
if HOME="$symlink_home" DOTFILES_DIR="$symlink_repo" \
  stow --no-folding -d "$symlink_repo" -t "$symlink_home" -R common; then
  if [ ! -L "$symlink_home/.mcporter/mcporter.json" ] &&
    grep -q 'OLD-HOME' "$symlink_home/.mcporter/mcporter.json" &&
    assert_daemon "$symlink_home"; then
    pass "stow ignores a rendered registry and the daemon directory"
  else
    fail "stow adopted mcporter runtime files"
  fi
else
  fail "stow failed while a stray rendered registry was in the package"
fi
rm -f "$symlink_repo/common/.mcporter/mcporter.json"

second_out=""
second_status=0
second_out=$(
  HOME="$symlink_home" \
    DOTFILES_DIR="$symlink_repo" \
    PATH="$symlink_home/bin:$PATH" \
    MCPORTER_LOG="$symlink_case/mcporter.log" \
    _dotfiles_migrate_mcporter_runtime 2>&1
) || second_status=$?
if [ "$second_status" -eq 0 ] &&
  [[ "$second_out" != *"Moved rendered"* ]] &&
  [[ "$second_out" != *"Replaced symlinked"* ]] &&
  assert_daemon "$symlink_home"; then
  pass "mcporter migration is quiet when the home directory is already fixed"
else
  fail "second migration changed state: $second_out"
fi

# Folded ~/.mcporter symlink: rendering must not write into the package.
fold_case="$work/fold"
fold_repo="$fold_case/dotfiles"
fold_home="$fold_case/home"
mkdir -p "$fold_home/bin"
write_pass_cli "$fold_home/bin"
: >"$fold_case/mcporter.log"
init_repo "$fold_repo"
plant_stray "$fold_repo" "STRAY-FOLDED"
touch -d '2020-01-01 00:00:00' "$fold_repo/common/.mcporter/mcporter.json"
touch -d '2024-01-01 00:00:00' "$fold_repo/common/.mcporter/mcporter.template.json"
ln -s "$fold_repo/common/.mcporter" "$fold_home/.mcporter"
fold_out=""
fold_status=0
fold_out=$(
  HOME="$fold_home" \
    DOTFILES_DIR="$fold_repo" \
    PATH="$fold_home/bin:$PATH" \
    MCPORTER_LOG="$fold_case/mcporter.log" \
    init-env-secrets --all </dev/null 2>&1
) || fold_status=$?
if [ "$fold_status" -eq 0 ] &&
  [ ! -L "$fold_home/.mcporter" ] &&
  assert_daemon "$fold_home" &&
  assert_rendered_home "$fold_home" "$fold_repo" &&
  grep -q 'STRAY-FOLDED' "$fold_home"/dotfiles-local-backups/mcporter.json.common.*; then
  pass "folded ~/.mcporter renders outside the package"
else
  fail "folded mcporter home was not repaired ($fold_status): $fold_out"
fi
if HOME="$fold_home" DOTFILES_DIR="$fold_repo" \
  stow --no-folding -d "$fold_repo" -t "$fold_home" -R common &&
  [ -L "$fold_home/.mcporter/mcporter.template.json" ] &&
  assert_daemon "$fold_home" &&
  assert_rendered_home "$fold_home" "$fold_repo"; then
  pass "stow after unfolding leaves the daemon and rendered registry in place"
else
  fail "stow after unfolding adopted mcporter runtime files"
fi

# A folded registry is the only copy. Migration keeps it at ~/.mcporter even
# when secret rendering does not run (scoped agents, browse-only sync).
preserve_case="$work/preserve"
preserve_repo="$preserve_case/dotfiles"
preserve_home="$preserve_case/home"
mkdir -p "$preserve_home/bin"
write_pass_cli "$preserve_home/bin"
: >"$preserve_case/mcporter.log"
init_repo "$preserve_repo"
python3 - "$preserve_repo/common/.mcporter/mcporter.json" <<'PY'
import json
import pathlib
import sys
path = pathlib.Path(sys.argv[1])
path.write_text(json.dumps({"mcpServers": {"context7": {"baseUrl": "https://example.invalid"}}, "imports": []}) + "\n", encoding="utf-8")
PY
ln -s "$preserve_repo/common/.mcporter" "$preserve_home/.mcporter"
preserve_out=""
preserve_status=0
preserve_out=$(
  HOME="$preserve_home" \
    DOTFILES_DIR="$preserve_repo" \
    PATH="$preserve_home/bin:$PATH" \
    MCPORTER_LOG="$preserve_case/mcporter.log" \
    _dotfiles_migrate_mcporter_runtime 2>&1
) || preserve_status=$?
preserve_registry="$preserve_home/.mcporter/mcporter.json"
if [ "$preserve_status" -eq 0 ] &&
  [ ! -L "$preserve_home/.mcporter" ] &&
  [ ! -L "$preserve_registry" ] &&
  [ -f "$preserve_registry" ] &&
  [ "$(stat -c %a "$preserve_registry")" = "600" ] &&
  grep -q 'example.invalid' "$preserve_registry" &&
  [ ! -e "$preserve_repo/common/.mcporter/mcporter.json" ] &&
  grep -q 'example.invalid' "$preserve_home"/dotfiles-local-backups/mcporter.json.common.* &&
  [[ "$preserve_out" == *"Kept the active mcporter registry at $preserve_registry"* ]]; then
  pass "folded registry stays at ~/.mcporter/mcporter.json without a secret render"
else
  fail "folded registry was not preserved ($preserve_status): $preserve_out"
fi
browse_out=""
browse_status=0
browse_out=$(
  HOME="$preserve_home" \
    DOTFILES_DIR="$preserve_repo" \
    PATH="$preserve_home/bin:$PATH" \
    MCPORTER_LOG="$preserve_case/mcporter.log" \
    _mcporter_apply_browse_server 2>&1
) || browse_status=$?
if [ "$browse_status" -eq 0 ] && grep -q 'example.invalid' "$preserve_registry"; then
  pass "browse sync leaves the preserved registry in place"
else
  fail "browse sync dropped the preserved registry ($browse_status): $browse_out"
fi

# A separate home registry is not replaced by the package copy.
distinct_home="$work/distinct-home"
distinct_repo="$work/distinct-repo"
mkdir -p "$distinct_home/.mcporter" "$distinct_home/bin"
write_pass_cli "$distinct_home/bin"
: >"$work/distinct-mcporter.log"
init_repo "$distinct_repo"
plant_stray "$distinct_repo" "PACKAGE-STRAW"
printf 'HOME-REGISTRY\n' >"$distinct_home/.mcporter/mcporter.json"
distinct_out=""
distinct_status=0
distinct_out=$(
  HOME="$distinct_home" \
    DOTFILES_DIR="$distinct_repo" \
    PATH="$distinct_home/bin:$PATH" \
    MCPORTER_LOG="$work/distinct-mcporter.log" \
    _dotfiles_migrate_mcporter_runtime 2>&1
) || distinct_status=$?
if [ "$distinct_status" -eq 0 ] &&
  [ "$(cat "$distinct_home/.mcporter/mcporter.json")" = "HOME-REGISTRY" ] &&
  grep -q 'PACKAGE-STRAW' "$distinct_home"/dotfiles-local-backups/mcporter.json.common.* &&
  [[ "$distinct_out" != *"Kept the active mcporter registry"* ]]; then
  pass "a distinct home registry is left in place"
else
  fail "distinct home registry was replaced: $distinct_out"
fi

# The daemon directory itself is the symlink.
dirlink_case="$work/dirlink"
dirlink_repo="$dirlink_case/dotfiles"
dirlink_home="$dirlink_case/home"
mkdir -p "$dirlink_home/.mcporter" "$dirlink_home/bin"
write_pass_cli "$dirlink_home/bin"
: >"$dirlink_case/mcporter.log"
init_repo "$dirlink_repo"
ln -s "$dirlink_repo/common/.mcporter/daemon" "$dirlink_home/.mcporter/daemon"
dirlink_out=""
dirlink_status=0
dirlink_out=$(
  HOME="$dirlink_home" \
    DOTFILES_DIR="$dirlink_repo" \
    PATH="$dirlink_home/bin:$PATH" \
    MCPORTER_LOG="$dirlink_case/mcporter.log" \
    _dotfiles_migrate_mcporter_runtime 2>&1
) || dirlink_status=$?
if [ "$dirlink_status" -eq 0 ] &&
  assert_daemon "$dirlink_home" &&
  grep -q 'DAEMON-KEY-MATERIAL' "$dirlink_repo/common/.mcporter/daemon/user.key" &&
  [[ "$dirlink_out" == *"mcporter daemon migrate"* ]]; then
  pass "a symlinked daemon directory becomes an empty mode-0700 directory"
else
  fail "daemon directory symlink was not replaced: $dirlink_out"
fi

# A real daemon directory, including a symlink that leaves the checkout, stays.
keep_case="$work/keep"
keep_repo="$keep_case/dotfiles"
keep_home="$keep_case/home"
mkdir -p "$keep_home/.mcporter/daemon" "$keep_home/bin"
write_pass_cli "$keep_home/bin"
: >"$keep_case/mcporter.log"
init_repo "$keep_repo"
chmod 700 "$keep_home/.mcporter/daemon"
printf 'keep-me\n' >"$keep_home/.mcporter/daemon/keep"
ln -s /tmp "$keep_home/.mcporter/daemon/outside"
keep_out=""
keep_status=0
keep_out=$(
  HOME="$keep_home" \
    DOTFILES_DIR="$keep_repo" \
    PATH="$keep_home/bin:$PATH" \
    MCPORTER_LOG="$keep_case/mcporter.log" \
    _dotfiles_migrate_mcporter_runtime 2>&1
) || keep_status=$?
if [ "$keep_status" -eq 0 ] &&
  [ "$(stat -c %a "$keep_home/.mcporter/daemon")" = "700" ] &&
  [ "$(cat "$keep_home/.mcporter/daemon/keep")" = "keep-me" ] &&
  [ "$(readlink "$keep_home/.mcporter/daemon/outside")" = "/tmp" ] &&
  [ -z "$keep_out" ]; then
  pass "a real daemon directory is left in place"
else
  fail "real daemon directory was changed: $keep_out"
fi

if [ ! -s "$symlink_case/mcporter.log" ] &&
  [ ! -s "$fold_case/mcporter.log" ] &&
  [ ! -s "$preserve_case/mcporter.log" ] &&
  [ ! -s "$work/distinct-mcporter.log" ] &&
  [ ! -s "$dirlink_case/mcporter.log" ] &&
  [ ! -s "$keep_case/mcporter.log" ]; then
  pass "migration does not invoke mcporter"
else
  fail "migration invoked mcporter"
fi

if [ -z "$(git -C "$repo_root" ls-files 'common/.mcporter/daemon' 'common/.mcporter/daemon/**' 'common/.mcporter/mcporter.json')" ] &&
  git -C "$repo_root" check-ignore -q -- common/.mcporter/mcporter.json &&
  git -C "$repo_root" check-ignore -q -- common/.mcporter/daemon/user.key &&
  git -C "$repo_root" check-ignore -q -- common/.mcporter/credentials.json &&
  git -C "$repo_root" ls-files --error-unmatch common/.mcporter/mcporter.template.json >/dev/null 2>&1; then
  pass "daemon state and the rendered registry are gitignored; the template stays tracked"
else
  fail "mcporter gitignore or tracking does not match the runtime split"
fi

if [ "$failures" -eq 0 ]; then
  echo "mcporter runtime stow checks passed."
else
  echo "$failures mcporter runtime stow check(s) failed." >&2
  exit 1
fi
