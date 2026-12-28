#!/usr/bin/env bash
set -euo pipefail

repo_root="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"
management="$repo_root/common/.local/share/dotfiles/update.bash"
skills_lib="$repo_root/common/.local/share/dotfiles/agent-skills.bash"
management_wrapper="$repo_root/common/.bashrc.d/dotfiles_management.bash"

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

# Install a current skills stamp in $1 so update-agent-skills can repair local
# Claude profile links without Node or a network install.
setup_current_agent_skills_home() {
  local home_dir="$1"
  local state_dir="$home_dir/state"
  local cli_pin
  cli_pin="$(awk '/^_AGENT_SKILLS_CLI_PIN=/ { print $1 }' "$skills_lib")"
  cli_pin="${cli_pin#_AGENT_SKILLS_CLI_PIN=}"
  cli_pin="${cli_pin%% *}"
  mkdir -p \
    "$home_dir/.agents/skills/example-skill" \
    "$home_dir/.agents/skills/tstack-skill" \
    "$home_dir/.claude/skills" \
    "$state_dir/agent-skills" \
    "$state_dir/skills"
  printf 'name: example-skill\n' > "$home_dir/.agents/skills/example-skill/SKILL.md"
  printf 'name: tstack-skill\n' > "$home_dir/.agents/skills/tstack-skill/SKILL.md"
  ln -s ../../.agents/skills/example-skill "$home_dir/.claude/skills/example-skill"
  ln -s ../../.agents/skills/tstack-skill "$home_dir/.claude/skills/tstack-skill"
  printf '{}\n' > "$state_dir/skills/.skill-lock.json"
  cat > "$state_dir/agent-skills/last-sync" <<EOF
cli $cli_pin
source test-personal-skills
head
skill example-skill
source test-tstack-skills
head
skill tstack-skill
EOF
}

run_update_agent_skills() {
  local home_dir="$1"
  HOME="$home_dir" \
    XDG_STATE_HOME="$home_dir/state" \
    AGENT_SKILLS_SOURCE=test-personal-skills \
    AGENT_TSTACK_SOURCE=test-tstack-skills \
    bash --noprofile --norc -c '
      source "$1"
      source "$2"
      update-agent-skills
    ' bash "$repo_root/common/.local/share/dotfiles/common.bash" "$skills_lib"
}

# Test 8: Existing ~/.claude_hydra gets per-skill links and keeps synced/.
test_extra_claude_profile_gets_skill_links() {
  local home_dir="$tmp_root/t8/home"
  local hydra_skills="$home_dir/.claude_hydra/skills"
  mkdir -p "$home_dir" "$hydra_skills/synced" "$hydra_skills/.trash" \
    "$hydra_skills/profile-local"
  printf 'cloud\n' > "$hydra_skills/synced/keep.txt"
  printf 'trashed\n' > "$hydra_skills/.trash/old.txt"
  printf 'local\n' > "$hydra_skills/profile-local/SKILL.md"
  ln -s /tmp/foreign-skill "$hydra_skills/foreign-skill"
  setup_current_agent_skills_home "$home_dir"

  if ! run_update_agent_skills "$home_dir" >/dev/null; then
    fail "t8: update-agent-skills failed while linking ~/.claude_hydra"
    return
  fi
  if [ -L "$hydra_skills" ] || [ ! -d "$hydra_skills" ]; then
    fail "t8: ~/.claude_hydra/skills must stay a real directory"
    return
  fi
  if [ ! -L "$hydra_skills/example-skill" ] ||
    [ "$(readlink "$hydra_skills/example-skill")" != "../../.agents/skills/example-skill" ]; then
    fail "t8: expected ~/.claude_hydra/skills/example-skill -> ../../.agents/skills/example-skill"
    return
  fi
  if [ ! -L "$hydra_skills/tstack-skill" ] ||
    [ "$(readlink "$hydra_skills/tstack-skill")" != "../../.agents/skills/tstack-skill" ]; then
    fail "t8: expected ~/.claude_hydra/skills/tstack-skill -> ../../.agents/skills/tstack-skill"
    return
  fi
  if [ ! -f "$hydra_skills/synced/keep.txt" ] || [ ! -f "$hydra_skills/.trash/old.txt" ]; then
    fail "t8: synced/ and .trash/ were not preserved"
    return
  fi
  if [ ! -f "$hydra_skills/profile-local/SKILL.md" ]; then
    fail "t8: profile-local skill directory was replaced"
    return
  fi
  if [ ! -L "$hydra_skills/foreign-skill" ] ||
    [ "$(readlink "$hydra_skills/foreign-skill")" != "/tmp/foreign-skill" ]; then
    fail "t8: foreign-target skill entry was not preserved"
    return
  fi
  if ! run_update_agent_skills "$home_dir" >/dev/null; then
    fail "t8: second update-agent-skills run was not idempotent"
    return
  fi
  pass "t8: existing ~/.claude_hydra gets per-skill links and keeps synced/"
}

# Test 9: Retired shared-store links are removed from extra Claude profiles.
test_extra_claude_profile_retires_stale_links() {
  local home_dir="$tmp_root/t9/home"
  local hydra_skills="$home_dir/.claude_hydra/skills"
  mkdir -p "$home_dir" "$hydra_skills/synced"
  setup_current_agent_skills_home "$home_dir"
  ln -s ../../.agents/skills/retired-skill "$hydra_skills/retired-skill"
  ln -s "$home_dir/.agents/skills/retired-abs" "$hydra_skills/retired-abs"
  printf 'cloud\n' > "$hydra_skills/synced/keep.txt"

  if ! run_update_agent_skills "$home_dir" >/dev/null; then
    fail "t9: update-agent-skills failed while retiring extra-profile links"
    return
  fi
  if [ -e "$hydra_skills/retired-skill" ] || [ -L "$hydra_skills/retired-skill" ]; then
    fail "t9: stale relative link ~/.claude_hydra/skills/retired-skill was not removed"
    return
  fi
  if [ -e "$hydra_skills/retired-abs" ] || [ -L "$hydra_skills/retired-abs" ]; then
    fail "t9: stale absolute link ~/.claude_hydra/skills/retired-abs was not removed"
    return
  fi
  if [ ! -L "$hydra_skills/example-skill" ]; then
    fail "t9: current skill link was removed while retiring stale links"
    return
  fi
  if [ ! -f "$hydra_skills/synced/keep.txt" ]; then
    fail "t9: synced/ was not preserved while retiring stale links"
    return
  fi
  pass "t9: extra Claude profile retires stale shared-store skill links"
}

# Test 10: Missing ~/.claude_hydra is not created.
test_absent_extra_claude_profile_is_not_created() {
  local home_dir="$tmp_root/t10/home"
  mkdir -p "$home_dir"
  setup_current_agent_skills_home "$home_dir"

  if ! run_update_agent_skills "$home_dir" >/dev/null; then
    fail "t10: update-agent-skills failed on a host without ~/.claude_hydra"
    return
  fi
  if [ -e "$home_dir/.claude_hydra" ] || [ -L "$home_dir/.claude_hydra" ]; then
    fail "t10: ~/.claude_hydra was created even though it was absent"
    return
  fi
  pass "t10: update-agent-skills does not create ~/.claude_hydra when absent"
}

# Test 11: A newly created extra profile is linked even when the stamp is current.
test_new_extra_claude_profile_links_without_upstream_change() {
  local home_dir="$tmp_root/t11/home"
  mkdir -p "$home_dir"
  setup_current_agent_skills_home "$home_dir"

  if ! run_update_agent_skills "$home_dir" >/dev/null; then
    fail "t11: initial current update-agent-skills failed"
    return
  fi
  mkdir -p "$home_dir/.claude_hydra/skills/synced"
  if ! run_update_agent_skills "$home_dir" >/dev/null; then
    fail "t11: update-agent-skills failed after creating ~/.claude_hydra"
    return
  fi
  if [ ! -L "$home_dir/.claude_hydra/skills/example-skill" ] ||
    [ "$(readlink "$home_dir/.claude_hydra/skills/example-skill")" != "../../.agents/skills/example-skill" ]; then
    fail "t11: newly created ~/.claude_hydra was not linked on a current stamp"
    return
  fi
  pass "t11: newly created ~/.claude_hydra is linked without an upstream commit"
}

# The interactive wrapper still exposes the public commands after sourcing.
test_wrapper_exposes_public_commands() {
  local out
  out="$(
    bash --noprofile --norc -c '
      source "$1"
      declare -F update-dotfiles stow-profile update-agent-skills ensure_git_safe_directory >/dev/null
      update-dotfiles --help
    ' bash "$management_wrapper"
  )"
  if ! grep -q "Usage: update-dotfiles" <<< "$out"; then
    fail "wrapper: sourcing dotfiles_management.bash did not provide update-dotfiles"
    return
  fi
  pass "wrapper: sourcing the thin management module still provides update-dotfiles"
}

# Test 12: The timeout child must retain both unexported source overrides.
test_background_skills_keep_both_sources() {
  local home_dir="$tmp_root/t12/home" output
  setup_current_agent_skills_home "$home_dir"
  if ! output=$(HOME="$home_dir" XDG_STATE_HOME="$home_dir/state" \
    AGENT_SKILLS_AUTO_UPDATE=1 bash --noprofile --norc -c '
      source "$1"
      source "$2"
      AGENT_SKILLS_SOURCE=test-personal-skills
      AGENT_TSTACK_SOURCE=test-tstack-skills
      _dotfiles_auto_update_agent_skills
    ' bash "$repo_root/common/.local/share/dotfiles/common.bash" "$skills_lib" 2>&1) ||
    [[ "$output" != "Could not reach skill sources; keeping the installed agent skills." ]]; then
    fail "t12: background refresh did not reuse both offline sources ($output)"
    return
  fi
  pass "t12: background refresh keeps both sources on a current stamp"
}


# Test 13: Omarchy aliases cd to zd, which treats "--" as a zoxide query and
# prints an icon plus pwd. Library lookups must use builtin cd so interactive
# shells can still find the split libraries.
test_interactive_cd_alias_keeps_libraries() {
  local home_dir="$tmp_root/t13/home" output
  mkdir -p "$home_dir/.bashrc.d" "$home_dir/.local/share"
  ln -s "$repo_root/common/.bashrc.d/dotfiles_management.bash" "$home_dir/.bashrc.d/dotfiles_management.bash"
  ln -s "$repo_root/common/.bashrc.d/secrets.bash" "$home_dir/.bashrc.d/secrets.bash"
  ln -s "$repo_root/common/.local/share/dotfiles" "$home_dir/.local/share/dotfiles"
  if ! output=$(HOME="$home_dir" DOTFILES_DIR="$repo_root" bash --noprofile --norc -ic '
      zd() {
        if [[ -d ${1-} ]]; then
          builtin cd "$1" || return
        else
          printf "\\U000F17A9 "
          pwd
          return 1
        fi
      }
      alias cd=zd
      source "$HOME/.bashrc.d/dotfiles_management.bash"
      source "$HOME/.bashrc.d/secrets.bash"
      _dotfiles_load_update_lib || exit 11
      _dotfiles_load_skills_lib || exit 12
      _secret_load_lib || exit 13
      declare -F update-dotfiles update-agent-skills init-env-secrets >/dev/null || exit 14
      update-dotfiles --help >/dev/null || exit 15
    ' 2>&1); then
    fail "t13: interactive cd alias broke library lookup ($output)"
    return
  fi
  if grep -q "No such file or directory" <<< "$output"; then
    fail "t13: interactive cd alias printed a missing library error ($output)"
    return
  fi
  pass "t13: interactive cd=zd alias still finds the split libraries"
}

# A scoped shell returns early, but must still release the startup lock.
test_startup_refresh_releases_lock() {
  local runtime="$tmp_root/t14 runtime" lock
  mkdir -p "$runtime"
  lock="$runtime/dotfiles-startup-refresh.lock"
  if ! XDG_RUNTIME_DIR="$runtime" AGENT_SKILLS_AUTO_UPDATE=0 DOTFILES_SCOPED_AGENT=1 \
    bash --noprofile --norc -c '
      source "$1" || exit 1
      (_secret_startup_refresh_job && test -f "$2")
    ' bash "$repo_root/common/.local/share/dotfiles/secrets.bash" "$lock" || [ -e "$lock" ]; then
    fail "t14: startup refresh did not acquire and release its lock"
    return
  fi
  pass "t14: startup refresh releases its lock after returning"
}

test_startup_refresh_releases_lock
test_wrapper_exposes_public_commands
test_background_clean_auto_ff
test_dirty_default_enter_ff_reapply
test_dirty_skip_option_c
test_conflict_uses_omarchy_default_agent
test_non_omarchy_agent_picker
test_dirty_triage_option_b
test_background_dirty_notifies_without_mutating
test_extra_claude_profile_gets_skill_links
test_extra_claude_profile_retires_stale_links
test_absent_extra_claude_profile_is_not_created
test_new_extra_claude_profile_links_without_upstream_change

test_background_skills_keep_both_sources
test_interactive_cd_alias_keeps_libraries

if [ "$failures" -ne 0 ]; then
  echo "Dotfiles update tests failed ($failures failure(s))." >&2
  exit 1
fi

echo "All dotfiles update tests passed."
