#!/usr/bin/env bash
set -euo pipefail

repo_root="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"
management="$repo_root/common/.bashrc.d/dotfiles_management.bash"

tmp_root="$(mktemp -d)"
cleanup() {
  rm -rf "$tmp_root"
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

# Create a bare remote + working clone with an initial commit, then push a
# second commit to the remote so the clone is 1 commit behind origin/main.
setup_repo_pair() {
  local name="$1"
  local base="$tmp_root/$name"
  local remote="$base/remote.git"
  local seed="$base/seed"
  local clone="$base/dotfiles"
  local home_dir="$base/home"
  mkdir -p "$base" "$home_dir"

  git init --bare -q -b main "$remote"
  git init -q -b main "$seed"
  git -C "$seed" config user.name "Test User"
  git -C "$seed" config user.email "test@example.com"
  git -C "$seed" config commit.gpgsign false
  printf 'line1\nline2\n' > "$seed/shared.txt"
  printf 'keep-me\n' > "$seed/local.txt"
  git -C "$seed" add shared.txt local.txt
  git -C "$seed" commit -q -m "initial"
  git -C "$seed" remote add origin "$remote"
  git -C "$seed" push -q -u origin main

  git clone -q "$remote" "$clone"
  git -C "$clone" config user.name "Test User"
  git -C "$clone" config user.email "test@example.com"
  git -C "$clone" config commit.gpgsign false

  # Advance remote by 1 commit touching shared.txt
  printf 'line1-upstream\nline2\n' > "$seed/shared.txt"
  git -C "$seed" add shared.txt
  git -C "$seed" commit -q -m "upstream update"
  git -C "$seed" push -q origin main

  printf '%s\t%s\n' "$clone" "$home_dir"
}

make_fake_agent_bin() {
  local dir="$1"
  shift
  mkdir -p "$dir"
  local cmd
  for cmd in "$@"; do
    cat > "$dir/$cmd" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$dir/$cmd"
  done
}

# Test 1: Clean background fetch auto-fast-forwards to origin/main.
test_background_clean_auto_ff() {
  local pair clone home_dir head_after remote_head
  pair="$(setup_repo_pair t1)"
  clone="${pair%%$'\t'*}"
  home_dir="${pair#*$'\t'}"

  # shellcheck disable=SC2016 # inner bash expands $1 and $DOTFILES_DIR
  HOME="$home_dir" DOTFILES_DIR="$clone" XDG_STATE_HOME="$home_dir/state" \
    bash --noprofile --norc -c '
      source "$1"
      _dotfiles_post_update_from_disk() { return 0; }
      _notify_desktop() { return 0; }
      cd "$DOTFILES_DIR"
      _dotfiles_background_fetch_and_notify
    ' bash "$management"

  head_after="$(git -C "$clone" rev-parse HEAD)"
  remote_head="$(git -C "$clone" rev-parse origin/main)"
  if [ "$head_after" != "$remote_head" ]; then
    fail "t1: expected HEAD ($head_after) == origin/main ($remote_head)"
    return
  fi
  pass "t1: clean background check auto-fast-forwards to origin/main"
}

# Test 2: Dirty checkout behind upstream + Enter (default = option a) stashes,
# fast-forwards, reapplies local changes on top, and drops the temporary stash.
test_dirty_default_enter_ff_reapply() {
  local pair clone home_dir out head_after remote_head stash_count
  pair="$(setup_repo_pair t2)"
  clone="${pair%%$'\t'*}"
  home_dir="${pair#*$'\t'}"

  printf 'local-edit\n' >> "$clone/local.txt"

  out="$(
    # shellcheck disable=SC2016 # inner bash expands $1
    HOME="$home_dir" DOTFILES_DIR="$clone" XDG_STATE_HOME="$home_dir/state" \
      bash --noprofile --norc -c '
        source "$1"
        _switch_dotfiles_profile() { return 0; }
        _dotfiles_prompt_profile() { printf "none\n"; }
        _notify_desktop() { return 0; }
        # Enter for dirty prompt (option a default), then n for reload shell
        printf "\nn\n" | update-dotfiles
      ' bash "$management" 2>&1
  )"

  head_after="$(git -C "$clone" rev-parse HEAD)"
  remote_head="$(git -C "$clone" rev-parse origin/main)"
  stash_count="$(git -C "$clone" stash list | wc -l | tr -d ' ')"

  if [ "$head_after" != "$remote_head" ]; then
    fail "t2: expected fast-forward to $remote_head, got $head_after ($out)"
    return
  fi
  if ! grep -q "local-edit" "$clone/local.txt"; then
    fail "t2: local edit was not reapplied on top of upstream"
    return
  fi
  if ! grep -q "line1-upstream" "$clone/shared.txt"; then
    fail "t2: upstream change missing after fast-forward"
    return
  fi
  if [ "$stash_count" -ne 0 ]; then
    fail "t2: expected temporary stash dropped after clean reapply, got $stash_count stash(es)"
    return
  fi
  if ! grep -q "Warning:" <<< "$out"; then
    fail "t2: expected dirty-tree warning in output"
    return
  fi
  pass "t2: dirty checkout + Enter defaults to option a (warn, fast-forward, reapply, drop stash)"
}

# Test 3: Dirty checkout + option c skips update and leaves repo untouched.
test_dirty_skip_option_c() {
  local pair clone home_dir head_before head_after
  pair="$(setup_repo_pair t3)"
  clone="${pair%%$'\t'*}"
  home_dir="${pair#*$'\t'}"

  printf 'local-edit\n' >> "$clone/local.txt"
  head_before="$(git -C "$clone" rev-parse HEAD)"

  # shellcheck disable=SC2016 # inner bash expands $1 and $DOTFILES_DIR
  HOME="$home_dir" DOTFILES_DIR="$clone" XDG_STATE_HOME="$home_dir/state" \
    bash --noprofile --norc -c '
      source "$1"
      printf "c\n" | update-dotfiles >/dev/null 2>&1
    ' bash "$management"

  head_after="$(git -C "$clone" rev-parse HEAD)"
  if [ "$head_before" != "$head_after" ]; then
    fail "t3: option c should not move HEAD ($head_before -> $head_after)"
    return
  fi
  if ! grep -q "local-edit" "$clone/local.txt"; then
    fail "t3: local edit was lost after option c"
    return
  fi
  pass "t3: dirty checkout + option c skips update cleanly"
}

# Test 4: Conflicting local change + option a preserves backup stash and
# launches Omarchy's default agent automatically when on Omarchy.
test_conflict_uses_omarchy_default_agent() {
  local pair clone home_dir fake_bin runner log_out stash_count
  pair="$(setup_repo_pair t4)"
  clone="${pair%%$'\t'*}"
  home_dir="${pair#*$'\t'}"
  fake_bin="$home_dir/fake-bin"
  runner="$home_dir/agent-runner.sh"
  log_out="$home_dir/agent-calls.log"

  make_fake_agent_bin "$fake_bin" agy claude codex
  cat > "$fake_bin/omarchy-default-agent" <<'EOF'
#!/usr/bin/env bash
echo "agy"
EOF
  chmod +x "$fake_bin/omarchy-default-agent"

  cat > "$runner" <<EOF
#!/usr/bin/env bash
printf '%s|%s|%s\n' "\$1" "\$2" "\$3" >> "$log_out"
EOF
  chmod +x "$runner"

  # Conflict with upstream change to shared.txt
  printf 'line1-local-conflict\nline2\n' > "$clone/shared.txt"

  # shellcheck disable=SC2016 # inner bash expands $1
  HOME="$home_dir" DOTFILES_DIR="$clone" XDG_STATE_HOME="$home_dir/state" \
    PATH="$fake_bin:$PATH" \
    DOTFILES_AGENT_RUNNER="$runner" \
    DOTFILES_AGENT_FOREGROUND=1 \
    bash --noprofile --norc -c '
      source "$1"
      printf "\n" | update-dotfiles >/dev/null 2>&1
    ' bash "$management"

  stash_count="$(git -C "$clone" stash list | wc -l | tr -d ' ')"
  if [ "$stash_count" -ne 1 ]; then
    fail "t4: expected backup stash preserved on conflict, got $stash_count"
    return
  fi
  if [ ! -s "$log_out" ] || ! grep -q '^agy|conflict|' "$log_out"; then
    fail "t4: expected omarchy default agent 'agy' invoked in conflict mode, got: $(cat "$log_out" 2>/dev/null || echo none)"
    return
  fi
  pass "t4: conflict on Omarchy preserves backup stash and invokes default agent automatically"
}

# Test 5: Outside Omarchy, _dotfiles_select_agent shows a picker when >1 agents
# are installed (tested via PTY) and respects the user's numeric selection.
test_non_omarchy_agent_picker() {
  local base fake_bin picked
  base="$tmp_root/t5"
  fake_bin="$base/bin"
  make_fake_agent_bin "$fake_bin" claude codex

  # Run inside a real PTY via python3 so [ -t 0 ] && [ -t 2 ] is true.
  # Restrict PATH to fake_bin only so host-installed agent CLIs in /usr/bin do not leak in.
  ln -sf "$(command -v bash)" "$fake_bin/bash"
  picked="$(
    python3 - "$management" "$fake_bin" <<'PY'
import os, pty, select, subprocess, sys, time
mgmt, fake_bin = sys.argv[1], sys.argv[2]
master, slave = pty.openpty()
env = os.environ.copy()
env["PATH"] = fake_bin
env["DOTFILES_DISABLE_OMARCHY_AGENT"] = "1"
env.pop("DOTFILES_AGENT", None)
proc = subprocess.Popen(
    [os.path.join(fake_bin, "bash"), "--noprofile", "--norc", "-c",
     f'source "{mgmt}"; sel="$(_dotfiles_select_agent "fix conflicts")"; printf "SELECTED=%s\\n" "$sel"'],
    stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True
)
os.close(slave)
buf = b""
sent = False
deadline = time.time() + 10
while time.time() < deadline:
    r, _, _ = select.select([master], [], [], 0.2)
    if r:
        try:
            chunk = os.read(master, 4096)
            if not chunk:
                break
            buf += chunk
            if not sent and b"Enter choice" in buf:
                os.write(master, b"2\n")
                sent = True
        except OSError:
            break
    if proc.poll() is not None and not r:
        break
os.close(master)
proc.wait(timeout=5)
print(buf.decode("utf-8", errors="replace"))
PY
  )"

  if ! grep -q "1) claude \[default\]" <<< "$picked" || ! grep -q "2) codex" <<< "$picked"; then
    fail "t5: expected picker listing claude and codex, got: $picked"
    return
  fi
  if ! grep -q "SELECTED=codex" <<< "$picked"; then
    fail "t5: expected choice '2' to pick codex, got: $picked"
    return
  fi
  pass "t5: non-Omarchy host shows agent picker and respects chosen agent"
}

# Test 6: Dirty checkout + option b invokes triage agent with triage prompt.
test_dirty_triage_option_b() {
  local pair clone home_dir fake_bin runner log_out head_before head_after
  pair="$(setup_repo_pair t6)"
  clone="${pair%%$'\t'*}"
  home_dir="${pair#*$'\t'}"
  fake_bin="$home_dir/fake-bin"
  runner="$home_dir/agent-runner.sh"
  log_out="$home_dir/agent-calls.log"

  make_fake_agent_bin "$fake_bin" agy
  cat > "$fake_bin/omarchy-default-agent" <<'EOF'
#!/usr/bin/env bash
echo "agy"
EOF
  chmod +x "$fake_bin/omarchy-default-agent"

  cat > "$runner" <<EOF
#!/usr/bin/env bash
printf '%s|%s|%s\n' "\$1" "\$2" "\$3" >> "$log_out"
EOF
  chmod +x "$runner"

  printf 'triage-me\n' >> "$clone/local.txt"
  head_before="$(git -C "$clone" rev-parse HEAD)"

  # shellcheck disable=SC2016 # inner bash expands $1
  HOME="$home_dir" DOTFILES_DIR="$clone" XDG_STATE_HOME="$home_dir/state" \
    PATH="$fake_bin:$PATH" \
    DOTFILES_AGENT_RUNNER="$runner" \
    bash --noprofile --norc -c '
      source "$1"
      printf "b\n" | update-dotfiles >/dev/null 2>&1
    ' bash "$management"

  head_after="$(git -C "$clone" rev-parse HEAD)"
  if [ "$head_before" != "$head_after" ]; then
    fail "t6: triage option b should not fast-forward before user triages"
    return
  fi
  if [ ! -s "$log_out" ] || ! grep -q '^agy|triage|' "$log_out"; then
    fail "t6: expected triage agent invoked, got: $(cat "$log_out" 2>/dev/null || echo none)"
    return
  fi
  pass "t6: dirty checkout + option b invokes triage agent without mutating HEAD"
}

# Test 7: Background fetch on dirty checkout calls send_dirty_update_notification
# instead of silently modifying the dirty working tree.
test_background_dirty_notifies_without_mutating() {
  local pair clone home_dir marker head_before head_after
  pair="$(setup_repo_pair t7)"
  clone="${pair%%$'\t'*}"
  home_dir="${pair#*$'\t'}"
  marker="$home_dir/dirty-notified.txt"

  printf 'dirty-bg\n' >> "$clone/local.txt"
  head_before="$(git -C "$clone" rev-parse HEAD)"

  # shellcheck disable=SC2016 # inner bash expands $1, $2, $MARKER_FILE, $DOTFILES_DIR
  HOME="$home_dir" DOTFILES_DIR="$clone" XDG_STATE_HOME="$home_dir/state" \
    MARKER_FILE="$marker" \
    bash --noprofile --norc -c '
      source "$1"
      send_dirty_update_notification() {
        printf "%s|%s\n" "$1" "$2" > "$MARKER_FILE"
      }
      cd "$DOTFILES_DIR"
      _dotfiles_background_fetch_and_notify
    ' bash "$management"

  head_after="$(git -C "$clone" rev-parse HEAD)"
  if [ "$head_before" != "$head_after" ]; then
    fail "t7: background check should warn first on dirty tree rather than mutating HEAD"
    return
  fi
  if [ ! -s "$marker" ] || ! grep -q '^1|local.txt$' "$marker"; then
    fail "t7: expected dirty notification with count=1 and local.txt, got: $(cat "$marker" 2>/dev/null || echo none)"
    return
  fi
  pass "t7: background check warns via dirty notification when uncommitted changes exist"
}

test_background_clean_auto_ff
test_dirty_default_enter_ff_reapply
test_dirty_skip_option_c
test_conflict_uses_omarchy_default_agent
test_non_omarchy_agent_picker
test_dirty_triage_option_b
test_background_dirty_notifies_without_mutating

if [ "$failures" -ne 0 ]; then
  echo "Dotfiles update tests failed ($failures failure(s))." >&2
  exit 1
fi

echo "All dotfiles update tests passed."
