# Dotfiles Update Notification System
# Provides action-based notifications for dotfile updates with fallback for headless environments

_dotfiles_notify_daemon_running() {
  # Omarchy 4 uses omarchy-shell as the notification daemon (not mako).
  command -v notify-send >/dev/null 2>&1 &&
    (pgrep -x omarchy-shell >/dev/null 2>&1 || pgrep -x mako >/dev/null 2>&1)
}

_dotfiles_launch_terminal_cmd() {
  local title="$1"
  local cmd="$2"
  if command -v omarchy-launch-floating-terminal-with-presentation >/dev/null 2>&1; then
    omarchy-launch-floating-terminal-with-presentation "$cmd" &
  elif command -v xdg-terminal-exec >/dev/null 2>&1; then
    xdg-terminal-exec --title="$title" -e bash -c "$cmd" &
  else
    return 1
  fi
  sleep 1
}

send_dotfiles_notification() {
  local summary="${1:-Dotfiles Update Available}"
  local body="${2:-Run 'update-dotfiles' to update your configuration}"
  local dotfiles_dir="${DOTFILES_DIR:-$HOME/dotfiles}"
  local management_script="$dotfiles_dir/common/.bashrc.d/dotfiles_management.bash"
  local update_command
  printf -v update_command 'source %q && update-dotfiles' "$management_script"

  if _dotfiles_notify_daemon_running; then
    local action
    action=$(notify-send -u normal -i dialog-information \
      -A "default=Update Now" \
      -A "dismiss=Dismiss" \
      -t 30000 \
      -w \
      "$summary" "$body")

    case "$action" in
      default)
        _dotfiles_launch_terminal_cmd "Dotfiles Update" "$update_command" || true
        ;;
      dismiss|"")
        ;;
    esac
  else
    # Backup notifier for headless environments
    # \r\033[K clears the current line (prompt) to avoid visual glitching
    printf '\r\033[K\n\033[1;33m━━━ %s ━━━\033[0m\n' "$summary"
    printf '\033[0;33m%s\033[0m\n' "$body"
  fi
}

# Warn when upstream updates exist alongside uncommitted local changes,
# offering fast-forward + reapply (default), LLM scan & triage, or skip.
send_dotfiles_dirty_notification() {
  local change_count="${1:-some}"
  local files_preview="${2:-}"
  local summary="Dotfiles Update Available (Uncommitted Changes)"
  local body="$change_count uncommitted change(s) in dotfiles."
  if [ -n "$files_preview" ]; then
    body="$body ($files_preview)"
  fi
  local dotfiles_dir="${DOTFILES_DIR:-$HOME/dotfiles}"
  local management_script="$dotfiles_dir/common/.bashrc.d/dotfiles_management.bash"

  if _dotfiles_notify_daemon_running; then
    local action
    action=$(notify-send -u normal -i dialog-warning \
      -A "default=Fast-forward & reapply" \
      -A "ff=Fast-forward & reapply" \
      -A "triage=Scan & triage with agent" \
      -A "skip=Skip this time" \
      -t 60000 \
      -w \
      "$summary" "$body")

    case "$action" in
      default|ff)
        (
          # shellcheck disable=SC1090
          source "$management_script" && _dotfiles_background_ff_dirty
        ) </dev/null >/dev/null 2>&1 &
        disown 2>/dev/null || true
        ;;
      triage)
        (
          # shellcheck disable=SC1090
          source "$management_script" && _dotfiles_dispatch_triage_agent
        ) </dev/null >/dev/null 2>&1 &
        disown 2>/dev/null || true
        ;;
      skip|"")
        ;;
    esac
  else
    printf '\r\033[K\n\033[1;33m━━━ %s ━━━\033[0m\n' "$summary"
    printf '\033[0;33m%s\nRun '\''update-dotfiles'\'' to fast-forward & reapply [Enter], triage with an agent, or skip.\033[0m\n' "$body"
  fi
}
