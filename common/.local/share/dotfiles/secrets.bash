# Secret-template renderer.
# Sourced by the init-env-secrets command. Not loaded at shell startup.

if [ -n "${_DOTFILES_SECRETS_LIB_LOADED-}" ]; then
    # shellcheck disable=SC2317
    return 0 2>/dev/null || exit 0
fi
_DOTFILES_SECRETS_LIB_LOADED=1

# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.bash"
# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/git-safe-directory.bash"
# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/mcporter.bash"
# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/agent-skills.bash"

_secret_usage() {
  printf '%s\n' "Usage: init-env-secrets [options]"
  printf '%s\n' ""
  printf '%s\n' "Options:"
  printf '%s\n' "  -f, --force            Regenerate even when output looks up to date"
  printf '%s\n' "  -r, --retry [selector] Retry selector and re-inject even if up to date"
  printf '%s\n' "  -a, --all              Process all matched secrets (skip interactive picker)"
  printf '%s\n' "  -l, --list             List active secrets and status, then exit"
  printf '%s\n' "  -h, --help             Show this help"
}

# Run the shared safe.directory helper before any git command against the checkout.
_secret_use_safe_directory() {
  local dotfiles_dir="$1"

  if ! declare -F ensure_git_safe_directory >/dev/null; then
    _dotfiles_source_lib git-safe-directory.bash || true
  fi

  if ! declare -F ensure_git_safe_directory >/dev/null; then
    echo "git safe.directory helper is unavailable; cannot read $dotfiles_dir." >&2
    return 1
  fi

  ensure_git_safe_directory "$dotfiles_dir"
}

_secret_discover_active_mappings() {
  local dotfiles_dir="${DOTFILES_DIR:-$HOME/dotfiles}"
  local rel rel_in_package repo_template home_template output_rel output template_source
  local key score record
  local -a key_order=()
  declare -A chosen_score=()
  declare -A chosen_record=()

  if ! command -v git >/dev/null 2>&1; then
    echo "git is required to discover secret templates." >&2
    return 1
  fi

  if [ ! -d "$dotfiles_dir/.git" ]; then
    echo "Dotfiles git repo not found: $dotfiles_dir" >&2
    return 1
  fi

  if ! _secret_use_safe_directory "$dotfiles_dir"; then
    return 1
  fi

  local git_err_file git_status_file git_status
  git_err_file=$(mktemp) || return 1
  git_status_file=$(mktemp) || {
    rm -f "$git_err_file"
    return 1
  }

  while IFS= read -r -d '' rel; do
    [[ "$rel" =~ \.template(\.[^.]+)?$ ]] || continue
    [[ "$rel" == */* ]] || continue

    rel_in_package="${rel#*/}"
    repo_template="$dotfiles_dir/$rel"
    home_template="$HOME/$rel_in_package"

    # Only include templates that exist in HOME (stowed or local override).
    [ -e "$home_template" ] || continue

    if [[ "$rel_in_package" == *.template ]]; then
      output_rel="${rel_in_package%.template}"
    else
      output_rel="${rel_in_package/.template./.}"
    fi
    output="$HOME/$output_rel"

    template_source="$home_template"
    score=0
    if [ "$home_template" -ef "$repo_template" ]; then
      template_source="$repo_template"
      score=2
    elif [ ! -L "$home_template" ]; then
      score=1
    fi

    key="$rel_in_package"
    record="$rel"$'\t'"$template_source"$'\t'"$output"

    if [ -z "${chosen_record[$key]+x}" ]; then
      key_order+=("$key")
      chosen_score[$key]="$score"
      chosen_record[$key]="$record"
    elif (( score > chosen_score[$key] )); then
      chosen_score[$key]="$score"
      chosen_record[$key]="$record"
    fi
  done < <(git -C "$dotfiles_dir" ls-files -z --cached --others --exclude-standard 2>"$git_err_file"; printf '%s\n' "$?" >"$git_status_file")

  git_status=$(tr -d '[:space:]' <"$git_status_file" || true)
  if [ "$git_status" != 0 ]; then
    if [ -s "$git_err_file" ]; then
      cat "$git_err_file" >&2
    else
      echo "Error: git failed to list files in $dotfiles_dir." >&2
    fi
    rm -f "$git_err_file" "$git_status_file"
    return 1
  fi
  rm -f "$git_err_file" "$git_status_file"

  for key in "${key_order[@]}"; do
    printf '%s\n' "${chosen_record[$key]}"
  done
}

_secret_matches_selector() {
  local selector="$1"
  local id="$2"
  local template="$3"
  local output="$4"

  [[ "$id" == "$selector" ]] && return 0
  [[ "$template" == "$selector" ]] && return 0
  [[ "$output" == "$selector" ]] && return 0

  [[ "$id" == *"$selector"* ]] && return 0
  [[ "$template" == *"$selector"* ]] && return 0
  [[ "$output" == *"$selector"* ]] && return 0

  return 1
}

_secret_record_selected() {
  local needle="$1"
  local selected

  for selected in "${_SECRET_SELECTED_RECORDS[@]}"; do
    [[ "$selected" == "$needle" ]] && return 0
  done

  return 1
}

_secret_select_records_fallback() {
  local selection token idx record

  echo "Select secrets by number (comma-separated), 'a' for all, or Enter to cancel:"
  printf '> '
  read -r selection

  if [ -z "$selection" ]; then
    return 1
  fi

  if [[ "$selection" =~ ^[aA]$ ]]; then
    _SECRET_SELECTED_RECORDS=("${_SECRET_DISCOVERED_RECORDS[@]}")
    return 0
  fi

  selection="${selection//,/ }"
  for token in $selection; do
    if ! [[ "$token" =~ ^[0-9]+$ ]]; then
      echo "Invalid selection: $token" >&2
      return 1
    fi

    idx=$((token - 1))
    if (( idx < 0 || idx >= ${#_SECRET_DISCOVERED_RECORDS[@]} )); then
      echo "Selection out of range: $token" >&2
      return 1
    fi

    record="${_SECRET_DISCOVERED_RECORDS[$idx]}"
    if ! _secret_record_selected "$record"; then
      _SECRET_SELECTED_RECORDS+=("$record")
    fi
  done

  return 0
}

_secret_select_records() {
  local -a ids selected_ids
  local record id template output selected_id

  _SECRET_SELECTED_RECORDS=()

  for record in "${_SECRET_DISCOVERED_RECORDS[@]}"; do
    IFS=$'\t' read -r id template output <<< "$record"
    ids+=("$id")
  done

  if command -v fzf >/dev/null 2>&1; then
    while IFS= read -r selected_id; do
      [ -n "$selected_id" ] && selected_ids+=("$selected_id")
    done < <(printf '%s\n' "${ids[@]}" | fzf --multi --prompt="Select secret(s) > " --height=40% --reverse)

    if (( ${#selected_ids[@]} == 0 )); then
      return 1
    fi

    for selected_id in "${selected_ids[@]}"; do
      for record in "${_SECRET_DISCOVERED_RECORDS[@]}"; do
        IFS=$'\t' read -r id template output <<< "$record"
        [[ "$id" == "$selected_id" ]] || continue
        _SECRET_SELECTED_RECORDS+=("$record")
        break
      done
    done

    return 0
  fi

  local i=0
  echo "Available secrets:"
  for record in "${_SECRET_DISCOVERED_RECORDS[@]}"; do
    IFS=$'\t' read -r id template output <<< "$record"
    ((i+=1))
    printf '  %d) %s -> %s\n' "$i" "$id" "$output"
  done

  _secret_select_records_fallback
}


init-env-secrets() {
  local force=0
  local list_only=0
  local all=0
  local retry_picker=0
  local retry_mode=0
  local -a selectors=()
  local -a matched_records=()
  local record id template output selector
  local updated=0 skipped=0 failed=0

  while (( $# > 0 )); do
    case "$1" in
      -f|--force)
        force=1
        ;;
      -r|--retry)
        retry_mode=1
        if [ -n "${2-}" ] && [[ "${2}" != -* ]]; then
          selectors+=("$2")
          shift
        else
          retry_picker=1
        fi
        ;;
      --retry=*)
        retry_mode=1
        selectors+=("${1#--retry=}")
        ;;
      -a|--all)
        all=1
        ;;
      -l|--list)
        list_only=1
        ;;
      -h|--help)
        _secret_usage
        return 0
        ;;
      --)
        shift
        selectors+=("$@")
        break
        ;;
      *)
        selectors+=("$1")
        ;;
    esac
    shift
  done

  # Ask about dubious ownership before discovery's stdout is captured, so the
  # prompt still reaches the terminal.
  local dotfiles_dir="${DOTFILES_DIR:-$HOME/dotfiles}"
  if [ -d "$dotfiles_dir/.git" ]; then
    _secret_use_safe_directory "$dotfiles_dir" || return 1
  fi

  local discover_output discover_status
  discover_status=0
  discover_output="$(_secret_discover_active_mappings)" || discover_status=$?
  if [ "$discover_status" -ne 0 ]; then
    return "$discover_status"
  fi

  _SECRET_DISCOVERED_RECORDS=()
  while IFS= read -r record; do
    [ -n "$record" ] && _SECRET_DISCOVERED_RECORDS+=("$record")
  done <<< "$discover_output"

  if (( ${#_SECRET_DISCOVERED_RECORDS[@]} == 0 )); then
    echo "No active secret templates found in $HOME."
    echo "Expected files like: ~/.template.* or ~/.config/**/.template.*"
    return 0
  fi

  if (( ${#selectors[@]} > 0 )); then
    for record in "${_SECRET_DISCOVERED_RECORDS[@]}"; do
      IFS=$'\t' read -r id template output <<< "$record"
      for selector in "${selectors[@]}"; do
        if _secret_matches_selector "$selector" "$id" "$template" "$output"; then
          matched_records+=("$record")
          break
        fi
      done
    done
  elif (( all == 1 )); then
    matched_records=("${_SECRET_DISCOVERED_RECORDS[@]}")
  elif (( retry_picker == 1 )); then
    if [ ! -t 0 ] || [ ! -t 1 ]; then
      echo "--retry without selector requires an interactive terminal." >&2
      return 1
    fi
    if ! _secret_select_records; then
      echo "No secrets selected."
      return 1
    fi
    matched_records=("${_SECRET_SELECTED_RECORDS[@]}")
  elif (( list_only == 1 )) || [ ! -t 0 ] || [ ! -t 1 ]; then
    matched_records=("${_SECRET_DISCOVERED_RECORDS[@]}")
  else
    if ! _secret_select_records; then
      echo "No secrets selected."
      return 1
    fi
    matched_records=("${_SECRET_SELECTED_RECORDS[@]}")
  fi

  if (( ${#matched_records[@]} == 0 )); then
    echo "No secrets matched the provided selector(s)." >&2
    return 1
  fi

  if (( list_only == 1 )); then
    echo "Active secrets:"
    for record in "${matched_records[@]}"; do
      IFS=$'\t' read -r id template output <<< "$record"
      if [ -f "$output" ] && ! [ "$template" -nt "$output" ]; then
        printf '  - %s -> %s [fresh]\n' "$id" "$output"
      else
        printf '  - %s -> %s [stale]\n' "$id" "$output"
      fi
    done
    return 0
  fi

  if ! command -v pass-cli >/dev/null 2>&1; then
    echo "pass-cli is required to inject secrets." >&2
    _mcporter_apply_browse_server || echo "Failed: browse MCP server" >&2
    return 1
  fi

  for record in "${matched_records[@]}"; do
    IFS=$'\t' read -r id template output <<< "$record"

    if [ ! -f "$template" ]; then
      echo "Template not found: $template" >&2
      ((failed+=1))
      continue
    fi

    if ! _secret_prepare_mcporter_registry_output "$output"; then
      echo "Failed: $id" >&2
      ((failed+=1))
      continue
    fi

    if (( force == 0 )) && (( retry_mode == 0 )) && [ -f "$output" ] && ! [ "$template" -nt "$output" ]; then
      echo "Skipped (up to date): $id"
      ((skipped+=1))
      continue
    fi

    mkdir -p "$(dirname "$output")"

    if pass-cli inject -f -i "$template" -o "$output"; then
      chmod 600 "$output" 2>/dev/null || true
      echo "Updated: $id -> $output"
      ((updated+=1))
    else
      echo "Failed: $id" >&2
      ((failed+=1))
    fi
  done

  if ! _mcporter_apply_browse_server; then
    echo "Failed: browse MCP server" >&2
    ((failed+=1))
  fi

  echo "Secrets refresh complete: updated=$updated skipped=$skipped failed=$failed selected=${#matched_records[@]}"
  (( failed == 0 ))
}

_secret_count_stale_mappings() {
  local discovered record
  local id template output
  local stale=0

  discovered="$(_secret_discover_active_mappings)" || return 1

  while IFS= read -r record; do
    [ -n "$record" ] || continue
    IFS=$'\t' read -r id template output <<< "$record"

    if [ ! -f "$output" ] || [ "$template" -nt "$output" ]; then
      ((stale+=1))
    fi
  done <<< "$discovered"

  printf '%s\n' "$stale"
}

_secret_extract_refresh_count() {
  local summary_line="$1"
  local key="$2"

  if [[ "$summary_line" =~ ${key}=([0-9]+) ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  else
    printf '0\n'
  fi
}

_startup_send_refresh_notification() {
  local summary="$1"
  local body="$2"
  local urgency="${3:-normal}"

  if command -v notify-send >/dev/null 2>&1; then
    notify-send -u "$urgency" -i dialog-information "$summary" "$body" >/dev/null 2>&1 || true
  fi
}

# Startup refresh body. Callers run this in a background subshell.
_secret_startup_refresh_job() {
  local stale_count refresh_output refresh_status summary_line line
  local updated failed
  local lock_file="${XDG_RUNTIME_DIR:-/tmp}/dotfiles-startup-refresh.lock"
  # This job shares the terminal. Never prompt to change safe.directory here.
  export DOTFILES_SAFE_DIRECTORY_NO_PROMPT=1

  if ! ( set -o noclobber; : > "$lock_file" ) 2>/dev/null; then
    return 0
  fi
  # EXIT runs after the function's locals have gone out of scope.
  local cleanup
  printf -v cleanup 'rm -f -- %q' "$lock_file"
  # shellcheck disable=SC2064 # Capture the quoted path while lock_file is in scope.
  trap "$cleanup" EXIT

  _agent_skills_refresh_on_startup || true

  # Scoped agents refresh skills, but never automatic bulk secrets.
  [ "${DOTFILES_SCOPED_AGENT:-0}" = 1 ] && return 0
  if declare -F _dotfiles_bulk_secrets_allowed >/dev/null &&
    ! _dotfiles_bulk_secrets_allowed; then
    return 0
  fi

  if ! stale_count="$(_secret_count_stale_mappings 2>/dev/null)" ||
    [[ ! "$stale_count" =~ ^[0-9]+$ ]]; then
    _startup_send_refresh_notification \
      "Secrets Refresh Check Failed" \
      "Run init-env-secrets --list for details." \
      "critical"
    return 0
  fi

  (( stale_count > 0 )) || return 0

  if ! command -v pass-cli >/dev/null 2>&1; then
    _startup_send_refresh_notification \
      "Secrets Refresh Failed" \
      "Detected $stale_count stale file(s), but pass-cli is unavailable." \
      "critical"
    return 0
  fi

  refresh_output="$(init-env-secrets --all 2>&1)"
  refresh_status=$?

  while IFS= read -r line; do
    case "$line" in
      "Secrets refresh complete:"*)
        summary_line="$line"
        ;;
    esac
  done <<< "$refresh_output"

  updated="$(_secret_extract_refresh_count "$summary_line" "updated")"
  failed="$(_secret_extract_refresh_count "$summary_line" "failed")"

  if (( refresh_status == 0 && updated > 0 )); then
    _startup_send_refresh_notification \
      "Secrets Updated" \
      "Refreshed $updated template-generated secret file(s)."
  elif (( refresh_status != 0 && (updated > 0 || failed > 0) )); then
    _startup_send_refresh_notification \
      "Secrets Refresh Issues" \
      "Detected $stale_count stale file(s): updated $updated, failed $failed. Run init-env-secrets --all." \
      "critical"
  elif (( refresh_status != 0 )); then
    _startup_send_refresh_notification \
      "Secrets Refresh Failed" \
      "Detected $stale_count stale file(s). Run init-env-secrets --all for details." \
      "critical"
  fi
}

