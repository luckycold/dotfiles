#!/usr/bin/env bash
set -euo pipefail

repo_root="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"
proton_login="$repo_root/common/Applications/proton-login"
monitor="$repo_root/common/.local/bin/proton-pass-cli-autologin-monitor"

tmp_root=$(mktemp -d)
cleanup() {
  pkill -u "$(id -u)" -f "$monitor" >/dev/null 2>&1 || true
  if [ -n "${tmp_root:-}" ]; then
    pkill -u "$(id -u)" -f "$tmp_root" >/dev/null 2>&1 || true
    rm -rf "$tmp_root"
  fi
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

make_stub_bin() {
  local dir="$1"
  mkdir -p "$dir"

  cat > "$dir/nmcli" <<'EOF'
#!/usr/bin/env bash
echo "ethernet:connected"
EOF
  cat > "$dir/ping" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  # Exit immediately so the monitor's resume read returns and the healthcheck
  # loop can run. A long-lived gdbus blocks `read -t 5` and hides retry bugs.
  cat > "$dir/gdbus" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  cat > "$dir/systemctl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  cat > "$dir/busctl" <<'EOF'
#!/usr/bin/env bash
if [ "${STUB_KEYRING_LOCKED:-false}" = "true" ]; then
  echo "b true"
else
  echo "b false"
fi
EOF
  cat > "$dir/secret-tool" <<'EOF'
#!/usr/bin/env bash
if [ -n "${STUB_SECRET_TOOL_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$STUB_SECRET_TOOL_LOG"
fi
exit 1
EOF
  cat > "$dir/notify-send" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${STUB_NOTIFY_LOG:?}"
if [[ "$*" == *"--wait"* ]] && [ "${STUB_NOTIFY_HOLD_SECONDS:-0}" -gt 0 ]; then
  sleep "$STUB_NOTIFY_HOLD_SECONDS"
fi
EOF
  cat > "$dir/pass-cli" <<'EOF'
#!/usr/bin/env bash
case "${1:-}" in
  info)
    if [ -n "${STUB_PASS_LOGGED_IN_FILE:-}" ] && [ -f "$STUB_PASS_LOGGED_IN_FILE" ]; then
      exit 0
    fi
    echo "no active session" >&2
    exit 1
    ;;
  logout)
    [ -n "${STUB_PASS_LOGGED_IN_FILE:-}" ] && rm -f "$STUB_PASS_LOGGED_IN_FILE"
    exit 0
    ;;
  login)
    if [ "${PROTON_PASS_PERSONAL_ACCESS_TOKEN:-}" = "pst_test123::abc456" ]; then
      [ -n "${STUB_PASS_LOGGED_IN_FILE:-}" ] && : > "$STUB_PASS_LOGGED_IN_FILE"
      echo "Logged in"
      exit 0
    fi
    echo "Invalid token" >&2
    exit 1
    ;;
  vault)
    echo '{"vaults":[{"id":"v1"}]}'
    exit 0
    ;;
  share)
    echo '{"shares":[]}'
    exit 0
    ;;
esac
exit 1
EOF
  chmod +x "$dir"/*
}

# Note: both proton-login and proton-pass-cli-autologin-monitor prepend
# "$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin" to PATH, so place stubs in
# a temp HOME's "$HOME/.local/bin" so they override any system binaries cleanly.
setup_fake_home() {
  local name="$1"
  local home_dir="$tmp_root/$name"
  mkdir -p "$home_dir/.local/bin" "$home_dir/Applications"
  make_stub_bin "$home_dir/.local/bin"
  printf '%s\n' "$home_dir"
}

# Test 1: missing PAT in proton-login must return 5 without emitting a duplicate critical toast.
test_missing_pat_no_duplicate_toast() {
  local home_dir notify_log rc=0
  home_dir=$(setup_fake_home t1)
  notify_log="$home_dir/notify.log"
  : > "$notify_log"

  HOME="$home_dir" \
    STUB_NOTIFY_LOG="$notify_log" \
    KEYRING_WAIT_SECONDS=0 \
    PROTON_PASS_ENV_FILE="$home_dir/nonexistent-env" \
    "$proton_login" >/dev/null 2>&1 || rc=$?

  if [ "$rc" -ne 5 ]; then
    fail "t1: expected proton-login exit 5 when PAT is missing, got $rc"
    return
  fi
  if [ -s "$notify_log" ]; then
    fail "t1: proton-login emitted a toast when PAT was missing (duplicates monitor toast): $(cat "$notify_log")"
    return
  fi
  pass "t1: proton-login exits 5 without sending a duplicate toast when PAT is missing"
}

# Test 2: proton-login falls back to PROTON_PASS_ENV_FILE without blocking on KEYRING_WAIT_SECONDS.
test_env_file_pat_fallback() {
  local home_dir notify_log env_file state_file start elapsed rc=0
  home_dir=$(setup_fake_home t2)
  notify_log="$home_dir/notify.log"
  env_file="$home_dir/pass.env"
  state_file="$home_dir/logged-in"
  : > "$notify_log"
  printf 'PROTON_PASS_PAT="pst_test123::abc456"\n' > "$env_file"

  start=$(date +%s)
  HOME="$home_dir" \
    STUB_NOTIFY_LOG="$notify_log" \
    STUB_PASS_LOGGED_IN_FILE="$state_file" \
    KEYRING_WAIT_SECONDS=10 \
    LOGIN_VERIFY_WAIT_SECONDS=2 \
    PROTON_PASS_ENV_FILE="$env_file" \
    "$proton_login" >/dev/null 2>&1 || rc=$?
  elapsed=$(( $(date +%s) - start ))

  if [ "$rc" -ne 0 ]; then
    fail "t2: expected proton-login exit 0 with PROTON_PASS_ENV_FILE fallback, got $rc"
    return
  fi
  if [ "$elapsed" -ge 5 ]; then
    fail "t2: proton-login blocked ${elapsed}s waiting on empty keyring despite readable env file"
    return
  fi
  pass "t2: proton-login falls back to PROTON_PASS_ENV_FILE in ${elapsed}s without blocking"
}

# Test 3: monitor backs off hard auth failures (rc=5) by AUTH_FAILURE_RETRY_INTERVAL,
# not LOGIN_RETRY_INTERVAL.
test_monitor_hard_auth_backoff() {
  local home_dir notify_log login_log fake_login fake_web mon_pid login_count notify_count
  home_dir=$(setup_fake_home t3)
  notify_log="$home_dir/notify.log"
  login_log="$home_dir/login.log"
  fake_login="$home_dir/Applications/proton-login"
  fake_web="$home_dir/Applications/proton-pass-web-login"
  : > "$notify_log"
  : > "$login_log"

  cat > "$fake_login" <<'EOF'
#!/usr/bin/env bash
echo "attempt" >> "${STUB_LOGIN_LOG:?}"
exit 5
EOF
  cat > "$fake_web" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$fake_login" "$fake_web"

  HOME="$home_dir" \
    STUB_NOTIFY_LOG="$notify_log" \
    STUB_LOGIN_LOG="$login_log" \
    STUB_NOTIFY_HOLD_SECONDS=0 \
    PROTON_LOGIN="$fake_login" \
    WEB_LOGIN_HELPER="$fake_web" \
    HEALTHCHECK_INTERVAL=1 \
    LOGIN_RETRY_INTERVAL=1 \
    AUTH_FAILURE_RETRY_INTERVAL=60 \
    "$monitor" >/dev/null 2>&1 &
  mon_pid=$!

  sleep 3
  kill "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true

  login_count=$(wc -l < "$login_log")
  notify_count=$(wc -l < "$notify_log")

  if [ "$login_count" -ne 1 ]; then
    fail "t3: expected 1 login attempt under AUTH_FAILURE_RETRY_INTERVAL=60, got $login_count"
    return
  fi
  if [ "$notify_count" -ne 1 ]; then
    fail "t3: expected 1 auth notification under hard-auth backoff, got $notify_count"
    return
  fi
  pass "t3: monitor backs off hard auth failure (1 login attempt, 1 notification in 3s)"
}

# Test 4: monitor debounces duplicate critical --wait toasts when one is already pending.
test_monitor_debounces_pending_auth_toast() {
  local home_dir notify_log login_log fake_login fake_web mon_pid login_count notify_count
  home_dir=$(setup_fake_home t4)
  notify_log="$home_dir/notify.log"
  login_log="$home_dir/login.log"
  fake_login="$home_dir/Applications/proton-login"
  fake_web="$home_dir/Applications/proton-pass-web-login"
  : > "$notify_log"
  : > "$login_log"

  cat > "$fake_login" <<'EOF'
#!/usr/bin/env bash
echo "attempt" >> "${STUB_LOGIN_LOG:?}"
exit 5
EOF
  cat > "$fake_web" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$fake_login" "$fake_web"

  # Set AUTH_FAILURE_RETRY_INTERVAL=1 so the monitor retries multiple times while the
  # first --wait notify-send process is still open (held for 6s).
  HOME="$home_dir" \
    STUB_NOTIFY_LOG="$notify_log" \
    STUB_LOGIN_LOG="$login_log" \
    STUB_NOTIFY_HOLD_SECONDS=6 \
    PROTON_LOGIN="$fake_login" \
    WEB_LOGIN_HELPER="$fake_web" \
    HEALTHCHECK_INTERVAL=1 \
    LOGIN_RETRY_INTERVAL=1 \
    AUTH_FAILURE_RETRY_INTERVAL=1 \
    "$monitor" >/dev/null 2>&1 &
  mon_pid=$!

  sleep 4
  pkill -P "$mon_pid" 2>/dev/null || true
  kill "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true

  login_count=$(wc -l < "$login_log")
  notify_count=$(wc -l < "$notify_log")

  if [ "$login_count" -lt 2 ]; then
    fail "t4: expected >=2 login attempts with AUTH_FAILURE_RETRY_INTERVAL=1, got $login_count"
    return
  fi
  if [ "$notify_count" -ne 1 ]; then
    fail "t4: expected 1 pending critical toast across $login_count retries, got $notify_count"
    return
  fi
  pass "t4: monitor debounces duplicate critical --wait toasts ($login_count retries -> 1 toast)"
}

# Test 5: locked keyring in proton-login must exit 6 (not 5) without calling secret-tool or emitting a toast.
test_locked_keyring_exits_6() {
  local home_dir notify_log secret_log rc=0
  home_dir=$(setup_fake_home t5)
  notify_log="$home_dir/notify.log"
  secret_log="$home_dir/secret-tool.log"
  : > "$notify_log"
  : > "$secret_log"

  HOME="$home_dir" \
    STUB_NOTIFY_LOG="$notify_log" \
    STUB_SECRET_TOOL_LOG="$secret_log" \
    STUB_KEYRING_LOCKED=true \
    KEYRING_WAIT_SECONDS=0 \
    PROTON_PASS_ENV_FILE="$home_dir/nonexistent-env" \
    "$proton_login" >/dev/null 2>&1 || rc=$?

  if [ "$rc" -ne 6 ]; then
    fail "t5: expected proton-login exit 6 when keyring is locked, got $rc"
    return
  fi
  if [ -s "$secret_log" ]; then
    fail "t5: proton-login called secret-tool while keyring was locked: $(cat "$secret_log")"
    return
  fi
  if [ -s "$notify_log" ]; then
    fail "t5: proton-login emitted a toast while keyring was locked: $(cat "$notify_log")"
    return
  fi
  pass "t5: proton-login exits 6 without calling secret-tool or sending a toast when keyring is locked"
}

# Test 6: monitor retries rc=6 (locked keyring) on LOGIN_RETRY_INTERVAL without notifying
# or applying the long AUTH_FAILURE_RETRY_INTERVAL backoff.
test_monitor_locked_keyring_retries_silently() {
  local home_dir notify_log login_log fake_login fake_web mon_pid login_count notify_count
  home_dir=$(setup_fake_home t6)
  notify_log="$home_dir/notify.log"
  login_log="$home_dir/login.log"
  fake_login="$home_dir/Applications/proton-login"
  fake_web="$home_dir/Applications/proton-pass-web-login"
  : > "$notify_log"
  : > "$login_log"

  cat > "$fake_login" <<'EOF'
#!/usr/bin/env bash
echo "attempt" >> "${STUB_LOGIN_LOG:?}"
exit 6
EOF
  cat > "$fake_web" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$fake_login" "$fake_web"

  HOME="$home_dir" \
    STUB_NOTIFY_LOG="$notify_log" \
    STUB_LOGIN_LOG="$login_log" \
    STUB_NOTIFY_HOLD_SECONDS=0 \
    PROTON_LOGIN="$fake_login" \
    WEB_LOGIN_HELPER="$fake_web" \
    HEALTHCHECK_INTERVAL=10 \
    LOGIN_RETRY_INTERVAL=1 \
    AUTH_FAILURE_RETRY_INTERVAL=60 \
    "$monitor" >/dev/null 2>&1 &
  mon_pid=$!

  sleep 3
  kill "$mon_pid" 2>/dev/null || true
  wait "$mon_pid" 2>/dev/null || true

  login_count=$(wc -l < "$login_log")
  notify_count=$(wc -l < "$notify_log")

  if [ "$login_count" -lt 2 ]; then
    fail "t6: expected >=2 retries under LOGIN_RETRY_INTERVAL=1 for locked keyring, got $login_count"
    return
  fi
  if [ "$notify_count" -ne 0 ]; then
    fail "t6: expected 0 notifications while keyring is locked, got $notify_count"
    return
  fi
  pass "t6: monitor retries locked keyring silently ($login_count attempts, 0 notifications in 3s)"
}

test_missing_pat_no_duplicate_toast
test_env_file_pat_fallback
test_monitor_hard_auth_backoff
test_monitor_debounces_pending_auth_toast
test_locked_keyring_exits_6
test_monitor_locked_keyring_retries_silently

if [ "$failures" -ne 0 ]; then
  echo "Proton autologin tests failed ($failures failure(s))." >&2
  exit 1
fi

echo "All Proton Pass autologin tests passed."
