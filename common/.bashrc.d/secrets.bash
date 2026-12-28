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

# Load ensure_git_safe_directory from the management lib when this file was
# sourced on its own, then run it before any git command against the checkout.
_secret_use_safe_directory() {
  local dotfiles_dir="$1" lib saved_checked_set=0 saved_checked=""

  if ! declare -F ensure_git_safe_directory >/dev/null; then
    # The helper lives beside this file. Fall back to the checkout path when
    # this file was copied somewhere else.
    lib="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/dotfiles_management.bash"
    if [ ! -f "$lib" ]; then
      lib="$dotfiles_dir/common/.bashrc.d/dotfiles_management.bash"
    fi
    if [ -f "$lib" ]; then
      [ -n "${_DOTFILES_CHECKED+x}" ] && saved_checked_set=1
      [ "$saved_checked_set" -eq 1 ] && saved_checked="$_DOTFILES_CHECKED"
      # Skip the management file's startup fetch while borrowing the helper.
      _DOTFILES_CHECKED=1
      # shellcheck disable=SC1090
      source "$lib"
      if [ "$saved_checked_set" -eq 1 ]; then
        _DOTFILES_CHECKED="$saved_checked"
      else
        unset _DOTFILES_CHECKED
      fi
    fi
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

# OpenCode Browse is local to hosts that have the CLI installed. The shared
# registry template stays free of it; this sync adds or removes the server
# after secret rendering. Prefer $HOME/.local/bin/browse, then browse on PATH.
# Debian's xdg-utils alternative is also named browse and is not this CLI.
_mcporter_browse_acceptable() {
  local candidate="$1"
  local resolved=""

  [ -n "$candidate" ] && [ -f "$candidate" ] && [ -x "$candidate" ] || return 1

  resolved="$candidate"
  if command -v python3 >/dev/null 2>&1; then
    resolved="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$candidate" 2>/dev/null || printf '%s\n' "$candidate")"
  fi
  case "$resolved" in
    */xdg-open|xdg-open) return 1 ;;
  esac
  return 0
}

_mcporter_browse_bin() {
  local candidate="$HOME/.local/bin/browse"

  if _mcporter_browse_acceptable "$candidate"; then
    printf '%s\n' "$candidate"
    return 0
  fi

  candidate="$(type -P browse 2>/dev/null || true)"
  if _mcporter_browse_acceptable "$candidate"; then
    printf '%s\n' "$candidate"
    return 0
  fi

  return 1
}

_mcporter_browse_fragment() {
  local dotfiles_dir="${DOTFILES_DIR:-$HOME/dotfiles}"
  local candidate

  for candidate in \
    "$HOME/.mcporter/browse.mcp.json" \
    "$dotfiles_dir/common/.mcporter/browse.mcp.json"
  do
    if [ -f "$candidate" ]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done

  return 1
}

# Print "added <path>", "removed", or "unchanged". Rewrites only the browse
# server in an already rendered registry.
_mcporter_sync_browse_server() {
  local rendered="$1"
  local fragment="$2"
  local browse_bin=""

  if [ ! -f "$rendered" ]; then
    echo "mcporter registry is not rendered: $rendered" >&2
    return 1
  fi
  if [ ! -f "$fragment" ]; then
    echo "browse MCP fragment not found: $fragment" >&2
    return 1
  fi
  if ! command -v python3 >/dev/null 2>&1; then
    echo "python3 is required to update the browse MCP server." >&2
    return 1
  fi

  if ! browse_bin="$(_mcporter_browse_bin)"; then
    browse_bin=""
  fi

  python3 - "$rendered" "$fragment" "$browse_bin" <<'PY'
import json
import os
import sys
import tempfile

rendered, fragment, browse_bin = sys.argv[1], sys.argv[2], sys.argv[3]

def fail(message):
    sys.stderr.write(message + "\n")
    sys.exit(1)

try:
    with open(rendered, encoding="utf-8") as handle:
        config = json.load(handle)
except (OSError, json.JSONDecodeError) as exc:
    fail(f"cannot read mcporter registry {rendered}: {exc}")

if not isinstance(config, dict) or not isinstance(config.get("mcpServers"), dict):
    fail(f"mcporter registry has no mcpServers object: {rendered}")

servers = config["mcpServers"]
changed = False

if browse_bin:
    try:
        with open(fragment, encoding="utf-8") as handle:
            extra = json.load(handle)
    except (OSError, json.JSONDecodeError) as exc:
        fail(f"cannot read browse MCP fragment {fragment}: {exc}")
    if not isinstance(extra, dict) or list(extra) != ["browse"] or not isinstance(extra["browse"], dict):
        fail("browse MCP fragment must be an object whose only server is browse")
    entry = dict(extra["browse"])
    entry["command"] = browse_bin
    if servers.get("browse") != entry:
        servers["browse"] = entry
        changed = True
        action = f"added {browse_bin}"
    else:
        action = "unchanged"
else:
    if "browse" in servers:
        del servers["browse"]
        changed = True
        action = "removed"
    else:
        action = "unchanged"

if changed:
    # Keep the rendered file's mtime. init-env-secrets treats a newer output
    # as already rendered, so a browse-only rewrite must not hide a stale template.
    original = os.stat(rendered)
    directory = os.path.dirname(rendered) or "."
    fd = None
    temporary = ""
    try:
        fd, temporary = tempfile.mkstemp(prefix=".mcporter-browse-", dir=directory)
        # mkstemp's mode is still filtered by umask. fchmod before any secret
        # bytes are written, so the file is never group- or world-readable.
        os.fchmod(fd, 0o600)
        stream = os.fdopen(fd, "w", encoding="utf-8")
        fd = None
        with stream:
            json.dump(config, stream, indent=2, ensure_ascii=False)
            stream.write("\n")
        os.replace(temporary, rendered)
        temporary = ""
        os.utime(rendered, ns=(original.st_atime_ns, original.st_mtime_ns))
    except OSError as exc:
        if fd is not None:
            try:
                os.close(fd)
            except OSError:
                pass
        if temporary:
            try:
                os.unlink(temporary)
            except OSError:
                pass
        fail(f"cannot update mcporter registry {rendered}: {exc}")

print(action)
PY
}

# Render the registry at ~/.mcporter/mcporter.json. A folded ~/.mcporter symlink
# would make that path land inside the stow package; migrate first, then refuse
# to write if the destination is still inside the checkout.
_secret_prepare_mcporter_registry_output() {
  local output="$1"
  local parent real root dotfiles_dir

  [ "$output" = "$HOME/.mcporter/mcporter.json" ] || return 0

  if declare -F _dotfiles_migrate_mcporter_runtime >/dev/null; then
    _dotfiles_migrate_mcporter_runtime || return 1
  fi

  if [ -L "$output" ]; then
    dotfiles_dir="${DOTFILES_DIR:-$HOME/dotfiles}"
    if command -v realpath >/dev/null 2>&1; then
      real="$(realpath -m -- "$output")"
      root="$(realpath -m -- "$dotfiles_dir")"
    else
      real="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$output")"
      root="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$dotfiles_dir")"
    fi
    case "$real/" in
      "$root/"*) rm -- "$output" ;;
    esac
  fi

  mkdir -p -- "$(dirname -- "$output")"
  parent="$(dirname -- "$output")"
  dotfiles_dir="${DOTFILES_DIR:-$HOME/dotfiles}"
  if command -v realpath >/dev/null 2>&1; then
    real="$(realpath -m -- "$parent")"
    root="$(realpath -m -- "$dotfiles_dir")"
  else
    real="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$parent")"
    root="$(python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$dotfiles_dir")"
  fi
  case "$real/" in
    "$root/"*)
      printf 'Refusing to render the mcporter registry inside the dotfiles checkout: %s\n' "$output" >&2
      return 1
      ;;
  esac
}

_mcporter_apply_browse_server() {
  local rendered="$HOME/.mcporter/mcporter.json"
  local fragment=""
  local status_line=""

  if ! _secret_prepare_mcporter_registry_output "$rendered"; then
    return 1
  fi

  if [ ! -f "$rendered" ]; then
    return 0
  fi

  if ! fragment="$(_mcporter_browse_fragment)"; then
    echo "browse MCP fragment not found." >&2
    return 1
  fi

  if ! status_line="$(_mcporter_sync_browse_server "$rendered" "$fragment")"; then
    return 1
  fi

  case "$status_line" in
    "added "*)
      echo "Added browse MCP server (${status_line#added })."
      ;;
    removed)
      echo "Removed browse MCP server (browse is not installed)."
      ;;
    unchanged)
      ;;
    *)
      echo "Unexpected browse MCP sync status." >&2
      return 1
      ;;
  esac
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

_agent_skills_lock_state() {
  local lock_file source_repos

  if declare -F _agent_skills_lock_file >/dev/null; then
    lock_file="$(_agent_skills_lock_file)"
  elif [ -n "${XDG_STATE_HOME-}" ]; then
    lock_file="$XDG_STATE_HOME/skills/.skill-lock.json"
  else
    lock_file="$HOME/.agents/.skill-lock.json"
  fi

  if declare -F _agent_skills_sources >/dev/null; then
    source_repos="$(_agent_skills_sources)"
  else
    source_repos="${AGENT_SKILLS_SOURCE:-luckycold/agent-skills}"$'\n'"${AGENT_TSTACK_SOURCE:-t3dotgg/tstack}"
  fi

  [ -f "$lock_file" ] || return 0
  command -v node >/dev/null 2>&1 || return 1

  node -e '
    const fs = require("fs");
    const lock = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
    const sourceRepos = new Set(process.argv[2].split(/\n/).filter(Boolean));
    const skills = lock.skills || {};

    for (const name of Object.keys(skills).sort()) {
      const skill = skills[name];
      if (sourceRepos.has(skill.source)) {
        process.stdout.write(name + "\t" + (skill.skillFolderHash || "") + "\n");
      }
    }
  ' "$lock_file" "$source_repos"
}

# Refresh portable agent skills as part of the same background startup job used
# for stale template-generated secrets. Keep output quiet in the terminal and
# notify only when content changes or the refresh fails.
_agent_skills_refresh_on_startup() {
  local before_state after_state refresh_status failure_body
  local state_available=1

  [ "${AGENT_SKILLS_AUTO_UPDATE:-1}" = 1 ] || return 0
  declare -F _dotfiles_auto_update_agent_skills >/dev/null || return 0

  before_state="$(_agent_skills_lock_state 2>/dev/null)" || state_available=0

  if _dotfiles_auto_update_agent_skills </dev/null >/dev/null 2>&1; then
    refresh_status=0
  else
    refresh_status=$?
  fi

  after_state="$(_agent_skills_lock_state 2>/dev/null)" || state_available=0

  if (( state_available > 0 )) && [[ "$before_state" != "$after_state" ]]; then
    _startup_send_refresh_notification \
      "Agent Skills Updated" \
      "Installed or updated portable agent skill content."
  fi

  (( refresh_status == 0 )) && return 0
  # No Node.js: the refresh was skipped and the installed skills stay in use.
  (( refresh_status == ${_AGENT_SKILLS_NO_NODE:-69} )) && return 0

  failure_body="Exited with status $refresh_status. Run update-agent-skills for details."
  if (( refresh_status == 124 )); then
    failure_body="The refresh timed out. Run update-agent-skills for details."
  fi

  _startup_send_refresh_notification \
    "Agent Skills Refresh Failed" \
    "$failure_body" \
    "critical"
  return 1
}

background_secret_refresh() {
  [ -n "${_SECRET_AUTO_REFRESH_STARTED-}" ] && return 0
  export _SECRET_AUTO_REFRESH_STARTED=1

  (
    local stale_count refresh_output refresh_status summary_line line
    local updated failed
    local lock_file="${XDG_RUNTIME_DIR:-/tmp}/dotfiles-startup-refresh.lock"
    # This job shares the terminal. Never prompt to change safe.directory here.
    export DOTFILES_SAFE_DIRECTORY_NO_PROMPT=1

    if ! ( set -o noclobber; : > "$lock_file" ) 2>/dev/null; then
      exit 0
    fi
    trap 'rm -f "$lock_file"' EXIT

    _agent_skills_refresh_on_startup || true

    # Scoped agents refresh skills, but never automatic bulk secrets.
    [ "${DOTFILES_SCOPED_AGENT:-0}" = 1 ] && exit 0
    if declare -F _dotfiles_bulk_secrets_allowed >/dev/null &&
      ! _dotfiles_bulk_secrets_allowed; then
      exit 0
    fi

    if ! stale_count="$(_secret_count_stale_mappings 2>/dev/null)" ||
      [[ ! "$stale_count" =~ ^[0-9]+$ ]]; then
      _startup_send_refresh_notification \
        "Secrets Refresh Check Failed" \
        "Run init-env-secrets --list for details." \
        "critical"
      exit 0
    fi

    (( stale_count > 0 )) || exit 0

    if ! command -v pass-cli >/dev/null 2>&1; then
      _startup_send_refresh_notification \
        "Secrets Refresh Failed" \
        "Detected $stale_count stale file(s), but pass-cli is unavailable." \
        "critical"
      exit 0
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
  ) &
  disown 2>/dev/null || true
}

background_secret_refresh
