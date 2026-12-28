#!/usr/bin/env bash
# Simulate git "dubious ownership" and the profile-switch secret refresh.
set -euo pipefail

repo_root="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"
management="$repo_root/common/.bashrc.d/dotfiles_management.bash"
secrets="$repo_root/common/.bashrc.d/secrets.bash"
update_lib="$repo_root/common/.local/share/dotfiles/update.bash"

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

export HOME="$work/home"
mkdir -p "$HOME"
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_SYSTEM=/dev/null
export XDG_CONFIG_HOME="$HOME/.config"
export AGENT_SKILLS_AUTO_UPDATE=0
export _DOTFILES_CHECKED=1
export _SECRET_AUTO_REFRESH_STARTED=1
unset DOTFILES_ASSUME_YES DOTFILES_SAFE_DIRECTORY_NO_PROMPT GIT_CONFIG_COUNT GIT_CONFIG_PARAMETERS || true

# shellcheck disable=SC1090
source "$management"
# shellcheck disable=SC1090
source "$secrets"

safe_entries() {
  git config --global --get-all safe.directory 2>/dev/null || true
}

canon_of() {
  (cd -- "$1" && pwd -P)
}

new_repo() {
  local dir="$1"
  mkdir -p "$dir"
  git -C "$dir" init -q
  printf '%s\n' "$dir"
}

# Owned by us: no prompt and no config change.
plain=$(new_repo "$work/plain")
plain_status=0
plain_out=$(ensure_git_safe_directory "$plain" 2>&1) || plain_status=$?
if [ "$plain_status" -eq 0 ] && [ -z "$plain_out" ] && [ -z "$(safe_entries)" ]; then
  pass "owned checkout is left unchanged"
else
  fail "owned checkout status=$plain_status out=$plain_out entries=$(safe_entries)"
fi

# Not a repository: surface git's error, do not offer safe.directory.
bad="$work/not-a-repo"
mkdir -p "$bad/.git"
bad_status=0
bad_out=$(ensure_git_safe_directory "$bad" 2>&1) || bad_status=$?
if [ "$bad_status" -ne 0 ] && [[ "$bad_out" == *"not a git repository"* ]] && [[ "$bad_out" != *"Add "* ]]; then
  pass "non-ownership git errors are printed"
else
  fail "bad repo status=$bad_status out=$bad_out"
fi

bad_init_status=0
bad_init_out=$(DOTFILES_DIR="$bad" init-env-secrets --all </dev/null 2>&1) || bad_init_status=$?
if [ "$bad_init_status" -ne 0 ] && [[ "$bad_init_out" != *"No active secret templates"* ]] && [[ "$bad_init_out" == *"not a git repository"* ]]; then
  pass "a failing git call is not reported as missing templates"
else
  fail "bad init status=$bad_init_status out=$bad_init_out"
fi

# Dubious ownership, no TTY, no --yes: print the command and do not write config.
dub=$(new_repo "$work/dubious")
dub_canon=$(canon_of "$dub")
dub_cmd=$(printf 'git config --global --add safe.directory %q' "$dub_canon")
dub_status=0
dub_out=$(
  GIT_TEST_ASSUME_DIFFERENT_OWNER=1 ensure_git_safe_directory "$dub" 2>&1
  GIT_TEST_ASSUME_DIFFERENT_OWNER=1 ensure_git_safe_directory "$dub" 2>&1
) || dub_status=$?
dub_count=$(grep -c -F "$dub_cmd" <<<"$dub_out" || true)
if [ "$dub_status" -eq 0 ] && [ "$dub_count" -eq 1 ] && [ -z "$(safe_entries)" ]; then
  pass "non-TTY prints the safe.directory command once and continues"
else
  fail "non-TTY status=$dub_status count=$dub_count out=$dub_out entries=$(safe_entries)"
fi

dub_init_status=0
dub_init_out=$(DOTFILES_DIR="$dub" GIT_TEST_ASSUME_DIFFERENT_OWNER=1 init-env-secrets --all </dev/null 2>&1) || dub_init_status=$?
if [ "$dub_init_status" -ne 0 ] && [[ "$dub_init_out" == *"dubious ownership"* ]] && [[ "$dub_init_out" != *"No active secret templates"* ]]; then
  pass "dubious ownership does not fall through to the empty-template message"
else
  fail "dubious init status=$dub_init_status out=$dub_init_out"
fi

# --yes adds the canonical path once, including when the path is a symlink.
link_real=$(new_repo "$work/link-real")
ln -s "$link_real" "$work/link-repo"
link_canon=$(canon_of "$work/link-repo")
yes_status=0
yes_out=$(
  DOTFILES_ASSUME_YES=1 GIT_TEST_ASSUME_DIFFERENT_OWNER=1 ensure_git_safe_directory "$work/link-repo" 2>&1
  DOTFILES_ASSUME_YES=1 GIT_TEST_ASSUME_DIFFERENT_OWNER=1 ensure_git_safe_directory "$work/link-repo" 2>&1
) || yes_status=$?
mapfile -t yes_entries < <(safe_entries)
if [ "$yes_status" -eq 0 ] && [ "${#yes_entries[@]}" -eq 1 ] && [ "${yes_entries[0]}" = "$link_canon" ] && [[ "$yes_out" != *"Add "* ]]; then
  pass "--yes adds the canonical path once without prompting"
else
  fail "--yes status=$yes_status entries=${yes_entries[*]-} out=$yes_out"
fi
if GIT_TEST_ASSUME_DIFFERENT_OWNER=1 git -C "$work/link-repo" rev-parse --git-dir >/dev/null 2>&1; then
  pass "canonical safe.directory lets git use the linked checkout"
else
  fail "git still rejects $work/link-repo after safe.directory"
fi

# A readable repo with no stowed templates still reports that, not a git error.
empty=$(new_repo "$work/empty")
empty_status=0
empty_out=$(DOTFILES_DIR="$empty" init-env-secrets --all </dev/null 2>&1) || empty_status=$?
if [ "$empty_status" -eq 0 ] && [[ "$empty_out" == *"No active secret templates found"* ]]; then
  pass "an empty template list is unchanged when git succeeds"
else
  fail "empty list status=$empty_status out=$empty_out"
fi

# Real template discovery still works after the git status check.
listed=$(new_repo "$work/listed")
mkdir -p "$listed/common/.config" "$HOME/.config"
printf '%s\n' 'token={{pass://example}}' >"$listed/common/.config/foo.template.json"
ln -s "$listed/common/.config/foo.template.json" "$HOME/.config/foo.template.json"
list_status=0
list_out=$(DOTFILES_DIR="$listed" init-env-secrets --list </dev/null 2>&1) || list_status=$?
if [ "$list_status" -eq 0 ] && [[ "$list_out" == *"common/.config/foo.template.json"* ]]; then
  pass "template discovery still lists a stowed template"
else
  fail "list status=$list_status out=$list_out"
fi

# secrets.bash sourced alone still finds the helper in the management lib.
solo=$(new_repo "$work/solo")
solo_canon=$(canon_of "$solo")
solo_status=0
solo_out=$(
  HOME="$HOME" \
    GIT_CONFIG_GLOBAL="$GIT_CONFIG_GLOBAL" \
    GIT_CONFIG_NOSYSTEM=1 \
    DOTFILES_DIR="$solo" \
    DOTFILES_ASSUME_YES=1 \
    GIT_TEST_ASSUME_DIFFERENT_OWNER=1 \
    _SECRET_AUTO_REFRESH_STARTED=1 \
    AGENT_SKILLS_AUTO_UPDATE=0 \
    bash --noprofile --norc -c 'source "$1"; init-env-secrets --all' bash "$secrets" 2>&1
) || solo_status=$?
if [ "$solo_status" -eq 0 ] && safe_entries | grep -Fxq -- "$solo_canon"; then
  pass "secret refresh loads the shared helper on its own"
else
  fail "solo source status=$solo_status out=$solo_out entries=$(safe_entries)"
fi

# Interactive update offers the secret refresh once.
stubs="$work/stubs"
mkdir -p "$stubs"
cat >"$stubs/git" <<'EOF'
#!/bin/bash
case "$*" in
  *--git-dir*) printf '%s\n' .git ;;
  *'@{u}'*) printf '%s\n' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb ;;
  "rev-parse HEAD") printf '%s\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa ;;
  fetch*) ;;
  pull*) ;;
  *) printf 'unexpected git: %s\n' "$*" >&2; exit 1 ;;
esac
EOF
cat >"$stubs/stow" <<'EOF'
#!/bin/bash
exit 0
EOF
cat >"$stubs/systemctl" <<'EOF'
#!/bin/bash
exit 0
EOF
cat >"$stubs/notify-send" <<'EOF'
#!/bin/bash
exit 0
EOF
chmod +x "$stubs/git" "$stubs/stow" "$stubs/systemctl" "$stubs/notify-send"

switch_repo=$(new_repo "$work/switch")
mkdir -p "$switch_repo/common" "$switch_repo/personal"
count_file="$work/refresh-count"
: >"$count_file"
switch_script="$work/switch.sh"
cat >"$switch_script" <<EOF
#!/bin/bash
export HOME='$HOME'
export DOTFILES_DIR='$switch_repo'
export PATH='$stubs':\$PATH
export _DOTFILES_CHECKED=1
export _SECRET_AUTO_REFRESH_STARTED=1
export AGENT_SKILLS_AUTO_UPDATE=0
export GIT_CONFIG_GLOBAL='$GIT_CONFIG_GLOBAL'
export GIT_CONFIG_NOSYSTEM=1
export XDG_CONFIG_HOME='$HOME/.config'
source '$update_lib'
init-env-secrets() {
  printf 'REFRESH\\n' >> '$count_file'
}
update-dotfiles
EOF
chmod +x "$switch_script"

pty_out="$work/pty.out"
pty_status=0
python3 - "$switch_script" "$pty_out" <<'PY' || pty_status=$?
import os, pty, select, subprocess, sys, time
script, out_path = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
proc = subprocess.Popen(
    ["bash", script],
    stdin=slave,
    stdout=slave,
    stderr=slave,
    close_fds=True,
)
os.close(slave)
os.write(master, b"2\ny\nn\n")
chunks = []
deadline = time.time() + 8
try:
    while time.time() < deadline:
        if proc.poll() is not None:
            while True:
                ready, _, _ = select.select([master], [], [], 0.1)
                if not ready:
                    break
                try:
                    data = os.read(master, 4096)
                except OSError:
                    data = b""
                if not data:
                    break
                chunks.append(data)
            break
        ready, _, _ = select.select([master], [], [], 0.2)
        if not ready:
            continue
        try:
            data = os.read(master, 4096)
        except OSError:
            break
        if not data:
            break
        chunks.append(data)
    else:
        proc.kill()
finally:
    rc = proc.wait()
    os.close(master)
    text = b"".join(chunks).decode(errors="replace")
    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write(text)
sys.exit(rc)
PY
pty_text=$(cat "$pty_out" 2>/dev/null || true)
refresh_count=$(wc -l <"$count_file" | tr -d '[:space:]')
prompt_count=$(grep -c -F "Refresh all generated secrets now?" <<<"$pty_text" || true)
again_count=$(grep -c -F "Refreshing template-generated secrets" <<<"$pty_text" || true)
if [ "$pty_status" -eq 0 ] && [ "$refresh_count" -eq 1 ] && [ "$prompt_count" -eq 1 ] && [ "$again_count" -eq 0 ] && [[ "$pty_text" == *"Profile switch complete."* ]]; then
  pass "profile switch refreshes secrets once"
else
  fail "switch pty=$pty_status refreshes=$refresh_count prompts=$prompt_count again=$again_count output=$pty_text"
fi

# Default answer on a TTY is yes. Explicit n leaves config unchanged.
tty_repo=$(new_repo "$work/tty")
tty_canon=$(canon_of "$tty_repo")
tty_script="$work/tty.sh"
cat >"$tty_script" <<EOF
#!/bin/bash
export HOME='$HOME'
export GIT_CONFIG_GLOBAL='$GIT_CONFIG_GLOBAL'
export GIT_CONFIG_NOSYSTEM=1
export GIT_TEST_ASSUME_DIFFERENT_OWNER=1
export _DOTFILES_CHECKED=1
export AGENT_SKILLS_AUTO_UPDATE=0
source '$management'
ensure_git_safe_directory '$tty_repo'
printf 'STATUS:%s\\n' \$?
EOF
chmod +x "$tty_script"

run_pty_feed() {
  local feed="$1" out_file="$2" script="${3:-$tty_script}"
  python3 - "$script" "$out_file" "$feed" <<'PY'
import os, pty, select, subprocess, sys, time
script, out_path, feed = sys.argv[1], sys.argv[2], sys.argv[3]
master, slave = pty.openpty()
proc = subprocess.Popen(["bash", script], stdin=slave, stdout=slave, stderr=slave, close_fds=True)
os.close(slave)
os.write(master, feed.encode())
chunks = []
deadline = time.time() + 8
try:
    while time.time() < deadline:
        if proc.poll() is not None:
            while True:
                ready, _, _ = select.select([master], [], [], 0.1)
                if not ready:
                    break
                try:
                    data = os.read(master, 4096)
                except OSError:
                    data = b""
                if not data:
                    break
                chunks.append(data)
            break
        ready, _, _ = select.select([master], [], [], 0.2)
        if not ready:
            continue
        try:
            data = os.read(master, 4096)
        except OSError:
            break
        if not data:
            break
        chunks.append(data)
    else:
        proc.kill()
finally:
    rc = proc.wait()
    os.close(master)
    with open(out_path, "w", encoding="utf-8") as handle:
        handle.write(b"".join(chunks).decode(errors="replace"))
sys.exit(rc)
PY
}

# Drop the earlier --yes entry so this repo starts unlisted.
git config --global --unset-all safe.directory || true

tty_yes_out="$work/tty-yes.out"
tty_yes_status=0
run_pty_feed $'\n' "$tty_yes_out" || tty_yes_status=$?
tty_yes_text=$(cat "$tty_yes_out")
if [ "$tty_yes_status" -eq 0 ] && [[ "$tty_yes_text" == *"Add $tty_canon to git safe.directory now? (Y/n)"* ]] && [[ "$tty_yes_text" == *"STATUS:0"* ]] && safe_entries | grep -Fxq -- "$tty_canon"; then
  pass "TTY default adds the checkout to safe.directory"
else
  fail "tty yes status=$tty_yes_status out=$tty_yes_text entries=$(safe_entries)"
fi

git config --global --unset-all safe.directory || true
tty_no_out="$work/tty-no.out"
tty_no_status=0
run_pty_feed $'n\n' "$tty_no_out" || tty_no_status=$?
tty_no_text=$(cat "$tty_no_out")
if [ "$tty_no_status" -eq 0 ] && [[ "$tty_no_text" == *"STATUS:0"* ]] && [ -z "$(safe_entries)" ]; then
  pass "TTY n leaves safe.directory unchanged"
else
  fail "tty no status=$tty_no_status out=$tty_no_text entries=$(safe_entries)"
fi

# init-env-secrets captures discovery stdout. The ownership prompt must still appear.
captured=$(new_repo "$work/captured")
captured_canon=$(canon_of "$captured")
captured_script="$work/captured.sh"
cat >"$captured_script" <<EOF
#!/bin/bash
export HOME='$HOME'
export GIT_CONFIG_GLOBAL='$GIT_CONFIG_GLOBAL'
export GIT_CONFIG_NOSYSTEM=1
export GIT_TEST_ASSUME_DIFFERENT_OWNER=1
export DOTFILES_DIR='$captured'
export _SECRET_AUTO_REFRESH_STARTED=1
export AGENT_SKILLS_AUTO_UPDATE=0
source '$secrets'
init-env-secrets --all
printf 'STATUS:%s\\n' \$?
EOF
chmod +x "$captured_script"
git config --global --unset-all safe.directory || true
captured_out="$work/captured.out"
captured_status=0
run_pty_feed $'\n' "$captured_out" "$captured_script" || captured_status=$?
captured_text=$(cat "$captured_out")
captured_prompts=$(grep -c -F "Add $captured_canon to git safe.directory now? (Y/n)" <<<"$captured_text" || true)
if [ "$captured_status" -eq 0 ] && [ "$captured_prompts" -eq 1 ] && [[ "$captured_text" == *"STATUS:0"* ]] && [[ "$captured_text" == *"No active secret templates found"* ]] && safe_entries | grep -Fxq -- "$captured_canon"; then
  pass "init-env-secrets prompts for safe.directory before capturing discovery"
else
  fail "captured prompt status=$captured_status prompts=$captured_prompts out=$captured_text entries=$(safe_entries)"
fi

if [ "$failures" -ne 0 ]; then
  echo "$failures test(s) failed." >&2
  exit 1
fi

echo "git safe.directory tests passed."
