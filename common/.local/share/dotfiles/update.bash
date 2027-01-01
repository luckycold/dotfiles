# Dotfiles update, profile switch, and background update check.
# Sourced by update-dotfiles and stow-profile. Not loaded at shell startup.

if [ -n "${_DOTFILES_UPDATE_LIB_LOADED-}" ]; then
    # shellcheck disable=SC2317
    return 0 2>/dev/null || exit 0
fi
_DOTFILES_UPDATE_LIB_LOADED=1

# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.bash"
# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/git-safe-directory.bash"
# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/mcporter.bash"
# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/agent-skills.bash"
# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/secrets.bash"

# Desktop notification helper (freedesktop.org spec)
_can_send_desktop_notification() {
    command -v notify-send &>/dev/null || return 1
    [ -n "${DBUS_SESSION_BUS_ADDRESS-}" ] || return 1

    # Probe for a running notification service if possible
    if command -v gdbus &>/dev/null; then
        gdbus call --session \
            --dest org.freedesktop.Notifications \
            --object-path /org/freedesktop/Notifications \
            --method org.freedesktop.Notifications.GetServerInformation \
            >/dev/null 2>&1 || return 1
    fi

    return 0
}

_notify_desktop() {
    _can_send_desktop_notification || return 1
    notify-send "$@" 2>/dev/null
}

send_update_notification() {
    local summary="${1:-Dotfiles Update Available}"
    local body="${2:-Run 'update-dotfiles' to update your configuration}"
    if command -v send_dotfiles_notification &>/dev/null; then
        send_dotfiles_notification "$summary" "$body"
        return $?
    fi

    local dotfiles_dir
    dotfiles_dir="$(_dotfiles_dir)"
    if [ -f "$dotfiles_dir/common/.bashrc.d/dotfiles_notify.bash" ]; then
        source "$dotfiles_dir/common/.bashrc.d/dotfiles_notify.bash"
        if command -v send_dotfiles_notification &>/dev/null; then
            send_dotfiles_notification "$summary" "$body"
            return $?
        fi
    fi

    if command -v osascript &>/dev/null; then
        osascript -e "display notification \"$body\" with title \"$summary\"" 2>/dev/null || return 1
    elif _notify_desktop "$summary" "$body"; then
        return 0
    else
        return 1
    fi
}

send_dirty_update_notification() {
    local change_count="${1:-some}"
    local files_preview="${2:-}"
    if command -v send_dotfiles_dirty_notification &>/dev/null; then
        send_dotfiles_dirty_notification "$change_count" "$files_preview"
        return $?
    fi

    local dotfiles_dir
    dotfiles_dir="$(_dotfiles_dir)"
    if [ -f "$dotfiles_dir/common/.bashrc.d/dotfiles_notify.bash" ]; then
        source "$dotfiles_dir/common/.bashrc.d/dotfiles_notify.bash"
        if command -v send_dotfiles_dirty_notification &>/dev/null; then
            send_dotfiles_dirty_notification "$change_count" "$files_preview"
            return $?
        fi
    fi

    send_update_notification \
        "Dotfiles Update Available (Uncommitted Changes)" \
        "$change_count uncommitted change(s) in dotfiles. Run 'update-dotfiles' to fast-forward & reapply, triage with an agent, or skip."
}

# The background check and update-dotfiles both fetch. Run them under one
# lock so they cannot race ("cannot lock ref ..."). $1 is how long to wait in
# seconds; 0 skips when another fetch holds the lock. Without flock, run as is.
_dotfiles_git_locked() {
    local wait="$1" lock_file
    shift
    lock_file="$(_dotfiles_dir)/.git/dotfiles-fetch.flock"
    if ! command -v flock >/dev/null 2>&1; then
        git "$@"
    elif [ "$wait" = 0 ]; then
        flock -n "$lock_file" git "$@"
    else
        flock -w "$wait" "$lock_file" git "$@"
    fi
}

# Background check for updates: once per interactive shell. Non-interactive
# shells (agents over SSH sourcing this file for update-dotfiles) skip it, so
# sourcing never starts a fetch behind update-dotfiles' back.
background_dotfiles_check() {
    # Only check once per shell session
    [ -n "${_DOTFILES_CHECKED-}" ] && return 0
    case $- in
        *i*) ;;
        *) return 0 ;;
    esac
    export _DOTFILES_CHECKED=1

    local dotfiles_dir
    dotfiles_dir="$(_dotfiles_dir)"
    [ ! -d "$dotfiles_dir/.git" ] && return 0

    # Run the check in the background so it never delays the prompt.
    (
        cd "$dotfiles_dir" 2>/dev/null || exit 0
        _dotfiles_background_fetch_and_notify
    ) &
    disown
}

_dotfiles_state_dir() {
    printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/dotfiles"
}

_dotfiles_has_uncommitted_changes() {
    [ -n "$(git status --porcelain 2>/dev/null)" ]
}

_dotfiles_uncommitted_summary() {
    local status_lines count preview
    status_lines="$(git status --porcelain 2>/dev/null)"
    count="$(printf '%s\n' "$status_lines" | sed '/^$/d' | wc -l | tr -d ' ')"
    preview="$(printf '%s\n' "$status_lines" | head -n 3 | awk '{print $NF}' | paste -sd ', ' -)"
    if [ "$count" -gt 3 ]; then
        preview="$preview, ..."
    fi
    printf '%s\t%s\n' "$count" "$preview"
}

_dotfiles_detect_agents() {
    local candidate
    for candidate in agy claude codex cursor-agent opencode copilot pi; do
        if command -v "$candidate" >/dev/null 2>&1; then
            printf '%s\n' "$candidate"
        fi
    done
}

# On Omarchy, return the configured default agent without prompting.
_dotfiles_omarchy_default_agent() {
    [ "${DOTFILES_DISABLE_OMARCHY_AGENT:-0}" = "1" ] && return 1
    command -v omarchy-default-agent >/dev/null 2>&1 || return 1

    local agent
    agent="$(omarchy-default-agent 2>/dev/null)" || return 1
    [ -n "$agent" ] || return 1
    [ "$agent" = "local" ] && agent="pi"

    if [ -n "${DOTFILES_AGENT_RUNNER-}" ] || command -v "$agent" >/dev/null 2>&1; then
        printf '%s\n' "$agent"
        return 0
    fi
    return 1
}

# Select a coding agent: explicit override -> Omarchy default -> interactive picker (or first installed).
_dotfiles_select_agent() {
    local purpose="${1:-resolve dotfiles conflicts}"
    local default_agent agent choice
    local -a agents=()
    local i=0

    if [ -n "${DOTFILES_AGENT-}" ]; then
        printf '%s\n' "$DOTFILES_AGENT"
        return 0
    fi

    if default_agent="$(_dotfiles_omarchy_default_agent)"; then
        printf '%s\n' "$default_agent"
        return 0
    fi

    while IFS= read -r agent; do
        [ -n "$agent" ] && agents+=("$agent")
    done < <(_dotfiles_detect_agents)

    if [ "${#agents[@]}" -eq 0 ]; then
        echo "Warning: no recognized coding agent found on PATH (agy, claude, codex, cursor-agent, opencode, copilot, pi)." >&2
        return 1
    fi

    if [ "${#agents[@]}" -eq 1 ]; then
        printf '%s\n' "${agents[0]}"
        return 0
    fi

    if [ -t 0 ] && [ -t 2 ]; then
        echo "Select an agent to $purpose:" >&2
        for agent in "${agents[@]}"; do
            i=$((i + 1))
            if [ "$i" -eq 1 ]; then
                echo "  $i) $agent [default]" >&2
            else
                echo "  $i) $agent" >&2
            fi
        done
        printf 'Enter choice [1-%d] (Enter for 1): ' "${#agents[@]}" >&2
        read -r choice
        if [ -z "$choice" ]; then
            printf '%s\n' "${agents[0]}"
            return 0
        fi
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#agents[@]} )); then
            printf '%s\n' "${agents[$((choice - 1))]}"
            return 0
        fi
        echo "Invalid choice; using ${agents[0]}." >&2
        printf '%s\n' "${agents[0]}"
        return 0
    fi

    if _can_send_desktop_notification; then
        local -a notify_args=(-u normal -i dialog-question -t 60000 -w)
        local action
        for agent in "${agents[@]}"; do
            notify_args+=(-A "${agent}=${agent}")
        done
        action="$(notify-send "${notify_args[@]}" "Choose Dotfiles Agent" "Pick an agent to $purpose" 2>/dev/null || true)"
        for agent in "${agents[@]}"; do
            if [ "$action" = "$agent" ]; then
                printf '%s\n' "$agent"
                return 0
            fi
        done
        [ -z "$action" ] && return 1
    fi

    printf '%s\n' "${agents[0]}"
    return 0
}

_dotfiles_conflict_prompt() {
    local dotfiles_dir="$1"
    local stash_oid="${2:-}"
    local reason="${3:-update hit merge conflicts}"
    local stash_note=""
    if [ -n "$stash_oid" ]; then
        stash_note=" A safety backup stash ($stash_oid) is preserved in git stash list; drop it ONLY after all conflict markers are resolved and checks pass."
    fi
    printf '%s\n' "Resolve git conflicts in $dotfiles_dir ($reason).$stash_note Inspect git status and conflicted files, preserve both upstream improvements and local changes cleanly, never run git reset --hard or force-push, keep resolved local edits on top of the updated branch without creating unwanted commits, verify syntax (bash -n) and any relevant .github/scripts/ checks, and dry-run stow (--no-folding -n -t ~ common) to confirm everything stays clean."
}

_dotfiles_triage_prompt() {
    local dotfiles_dir="$1"
    printf '%s\n' "Scan and triage the uncommitted changes in $dotfiles_dir before updating from upstream. Run git status, git diff, and git log --oneline HEAD..@{u}. Summarize in plain English what each uncommitted change functionally does, note any files that overlap with incoming upstream commits, and ask me which changes to commit/push, carry forward on top of upstream, or discard before finishing the update."
}

_dotfiles_exec_agent_headless() {
    local agent="$1"
    local prompt="$2"
    case "$agent" in
        agy)
            agy --dangerously-skip-permissions --print "$prompt"
            ;;
        claude)
            claude --print --permission-mode auto -- "$prompt"
            ;;
        codex)
            codex exec --approve-for-me -- "$prompt"
            ;;
        cursor-agent)
            cursor-agent --print --yolo --trust agent -- "$prompt"
            ;;
        opencode)
            opencode run "$prompt"
            ;;
        copilot)
            copilot --allow-all --prompt "$prompt"
            ;;
        pi)
            pi -p -- "$prompt"
            ;;
        *)
            echo "Unsupported agent for background execution: $agent" >&2
            return 1
            ;;
    esac
}

_dotfiles_exec_agent_interactive() {
    local agent="$1"
    local prompt="$2"
    case "$agent" in
        agy)
            agy --dangerously-skip-permissions --prompt-interactive "$prompt"
            ;;
        claude)
            claude --permission-mode auto -- "$prompt"
            ;;
        codex)
            codex --approve-for-me -- "$prompt"
            ;;
        cursor-agent)
            cursor-agent --yolo --trust agent -- "$prompt"
            ;;
        opencode)
            opencode --auto --prompt "$prompt"
            ;;
        copilot)
            copilot --allow-all --interactive "$prompt"
            ;;
        pi)
            pi -- "$prompt"
            ;;
        *)
            echo "Unsupported agent for interactive execution: $agent" >&2
            return 1
            ;;
    esac
}

_dotfiles_run_agent_background() {
    local agent="$1"
    local mode="$2"
    local prompt="$3"
    local dotfiles_dir state_dir log_file
    dotfiles_dir="$(_dotfiles_dir)"
    state_dir="$(_dotfiles_state_dir)"
    mkdir -p "$state_dir" || return 1
    log_file="$state_dir/agent-${mode}-$(date +%Y%m%d-%H%M%S).log"

    echo "Starting '$agent' in the background ($mode). Log: $log_file"

    if [ "${DOTFILES_AGENT_FOREGROUND:-0}" = "1" ]; then
        local rc=0
        if [ -n "${DOTFILES_AGENT_RUNNER-}" ]; then
            (cd "$dotfiles_dir" && "$DOTFILES_AGENT_RUNNER" "$agent" "$mode" "$prompt") >"$log_file" 2>&1 || rc=$?
        else
            (cd "$dotfiles_dir" && _dotfiles_exec_agent_headless "$agent" "$prompt") >"$log_file" 2>&1 || rc=$?
        fi
        return "$rc"
    fi

    (
        cd "$dotfiles_dir" || exit 1
        local rc=0
        if [ -n "${DOTFILES_AGENT_RUNNER-}" ]; then
            "$DOTFILES_AGENT_RUNNER" "$agent" "$mode" "$prompt" >"$log_file" 2>&1 || rc=$?
        else
            _dotfiles_exec_agent_headless "$agent" "$prompt" >"$log_file" 2>&1 || rc=$?
        fi
        if [ "$rc" -eq 0 ]; then
            _notify_desktop -u normal -i dialog-information \
                "Dotfiles Agent Finished" \
                "$agent resolved dotfiles ($mode). Log: $log_file" || true
        else
            _notify_desktop -u critical -i dialog-error \
                "Dotfiles Agent Failed" \
                "$agent exited $rc ($mode). See: $log_file" || true
        fi
    ) </dev/null >/dev/null 2>&1 &
    disown 2>/dev/null || true
    return 0
}

_dotfiles_dispatch_conflict_agent() {
    local stash_oid="${1:-}"
    local reason="${2:-update hit merge conflicts}"
    local dotfiles_dir agent prompt
    dotfiles_dir="$(_dotfiles_dir)"

    agent="$(_dotfiles_select_agent "resolve dotfiles conflicts in the background")" || {
        echo "Conflicts remain in $dotfiles_dir; resolve them manually or run an agent there." >&2
        return 1
    }
    prompt="$(_dotfiles_conflict_prompt "$dotfiles_dir" "$stash_oid" "$reason")"
    _dotfiles_run_agent_background "$agent" "conflict" "$prompt"
}

_dotfiles_dispatch_triage_agent() {
    local dotfiles_dir agent prompt
    dotfiles_dir="$(_dotfiles_dir)"
    prompt="$(_dotfiles_triage_prompt "$dotfiles_dir")"

    agent="$(_dotfiles_select_agent "scan and triage uncommitted dotfiles changes")" || return 1

    if [ -n "${DOTFILES_AGENT_RUNNER-}" ]; then
        (cd "$dotfiles_dir" && "$DOTFILES_AGENT_RUNNER" "$agent" "triage" "$prompt")
        return $?
    fi

    if [ "${DOTFILES_DISABLE_OMARCHY_AGENT:-0}" != "1" ] && command -v omarchy-agent-prompt >/dev/null 2>&1; then
        if [ -t 0 ] && [ -t 1 ]; then
            (cd "$dotfiles_dir" && omarchy-agent-prompt --inline "$prompt")
            return $?
        fi
        (cd "$dotfiles_dir" && omarchy-agent-prompt "$prompt") </dev/null >/dev/null 2>&1 &
        disown 2>/dev/null || true
        return 0
    fi

    if [ -t 0 ] && [ -t 1 ]; then
        (cd "$dotfiles_dir" && _dotfiles_exec_agent_interactive "$agent" "$prompt")
        return $?
    fi

    _dotfiles_run_agent_background "$agent" "triage" "$prompt"
}

_dotfiles_drop_stash_by_oid() {
    local target_oid="$1"
    local entry ref oid
    [ -n "$target_oid" ] || return 0
    while IFS= read -r entry; do
        ref="${entry%% *}"
        oid="${entry#* }"
        if [ "$oid" = "$target_oid" ]; then
            git stash drop "$ref" >/dev/null 2>&1 || true
            return 0
        fi
    done < <(git stash list --format='%gd %H' 2>/dev/null)
    return 0
}

# Stash uncommitted changes if present, fast-forward (or rebase) onto upstream,
# and reapply local changes on top.
# Returns: 0 = updated cleanly, 1 = failed, 2 = conflict handed off to background agent.
_dotfiles_fast_forward_with_local_changes() {
    local allow_bg_agent="${1:-1}"
    local had_dirty=0 stash_before="" stash_oid="" stash_msg=""
    local conflicts

    if _dotfiles_has_uncommitted_changes; then
        had_dirty=1
        echo "Warning: uncommitted changes in $(_dotfiles_dir) will be stashed, fast-forwarded onto upstream, and reapplied on top:"
        git status --short
        stash_before="$(git rev-parse --verify -q refs/stash 2>/dev/null || true)"
        stash_msg="update-dotfiles-autostash-$(date +%Y%m%d-%H%M%S)"
        if ! git stash push --include-untracked -m "$stash_msg" >/dev/null; then
            echo "Error: could not stash uncommitted changes; aborting update." >&2
            return 1
        fi
        stash_oid="$(git rev-parse --verify -q refs/stash 2>/dev/null || true)"
        if [ "$stash_oid" = "$stash_before" ]; then
            stash_oid=""
        fi
    fi

    echo "Fast-forwarding dotfiles onto upstream..."
    if ! _dotfiles_git_locked 60 pull --ff-only; then
        echo "Fast-forward was not possible (local commits diverged); attempting rebase onto upstream..."
        if ! _dotfiles_git_locked 60 rebase '@{u}'; then
            echo "Warning: rebasing local commits onto upstream hit conflicts." >&2
            if [ "$allow_bg_agent" -eq 1 ]; then
                _dotfiles_dispatch_conflict_agent "$stash_oid" "git rebase onto @{u} hit conflicts" || return 1
                return 2
            fi
            return 1
        fi
    fi

    if [ "$had_dirty" -eq 1 ] && [ -n "$stash_oid" ]; then
        echo "Reapplying uncommitted changes on top of upstream..."
        if git stash apply "$stash_oid" >/dev/null 2>&1; then
            _dotfiles_drop_stash_by_oid "$stash_oid"
            echo "Warning: your uncommitted local changes were reapplied cleanly on top of the update."
            return 0
        fi

        conflicts="$(git diff --name-only --diff-filter=U 2>/dev/null || true)"
        echo "Warning: reapplying uncommitted changes hit merge conflicts (backup stash preserved: $stash_oid)." >&2
        if [ -n "$conflicts" ]; then
            echo "Conflicting files:" >&2
            printf '  %s\n' "$conflicts" >&2
        fi
        if [ "$allow_bg_agent" -eq 1 ]; then
            _dotfiles_dispatch_conflict_agent "$stash_oid" "reapplying stashed local changes onto upstream hit merge conflicts" || return 1
            return 2
        fi
        return 1
    fi

    return 0
}

# Prompt the user when upstream updates exist alongside uncommitted changes.
# Default on Enter is option a (ff).
_dotfiles_prompt_dirty_action() {
    local choice=""
    echo "Warning: $(_dotfiles_dir) has uncommitted changes:" >&2
    git status --short >&2
    echo "" >&2
    echo "How would you like to proceed?" >&2
    echo "  a) Fast-forward on top and pop changes back on top [default]" >&2
    echo "  b) Scan & triage uncommitted changes with a recognized agent" >&2
    echo "  c) Skip update this time" >&2
    printf 'Enter choice [A/b/c]: ' >&2
    read -r choice

    case "$choice" in
        ""|a|A|1)
            printf 'ff\n'
            ;;
        b|B|2)
            printf 'triage\n'
            ;;
        c|C|3)
            printf 'skip\n'
            ;;
        *)
            echo "Unrecognized choice '$choice'; skipping update this time." >&2
            printf 'skip\n'
            ;;
    esac
}

# Invoked from the desktop dirty-update notification when the user clicks "Fast-forward & reapply".
_dotfiles_background_ff_dirty() {
    local dotfiles_dir rc=0
    dotfiles_dir="$(_dotfiles_dir)"
    [ -d "$dotfiles_dir/.git" ] || return 1
    cd "$dotfiles_dir" || return 1

    _dotfiles_fast_forward_with_local_changes 1 || rc=$?
    case "$rc" in
        0)
            _dotfiles_post_update_from_disk >/dev/null 2>&1 || true
            _notify_desktop -u normal -i dialog-information \
                "Dotfiles Updated" \
                "Fast-forwarded and reapplied your uncommitted changes on top." || true
            return 0
            ;;
        2)
            _notify_desktop -u normal -i dialog-warning \
                "Dotfiles Conflict — Agent Running" \
                "Conflict detected while reapplying local changes; an agent is resolving it in the background." || true
            return 0
            ;;
        *)
            _notify_desktop -u critical -i dialog-error \
                "Dotfiles Update Failed" \
                "Could not fast-forward dotfiles. Run 'update-dotfiles' for details." || true
            return 1
            ;;
    esac
}

# Fetch with a 10 s limit (skipped while update-dotfiles holds the fetch lock).
# Clean checkouts behind upstream fast-forward automatically; dirty checkouts warn
# and offer fast-forward + reapply (default), LLM triage, or skip.
_dotfiles_background_fetch_and_notify() {
    local local_head remote_head rc=0 summary_line change_count files_preview
    local -a lock_cmd=()
    if command -v flock &>/dev/null; then
        lock_cmd=(flock -n "$(_dotfiles_dir)/.git/dotfiles-fetch.flock")
    fi

    if command -v timeout &>/dev/null; then
        timeout 10s "${lock_cmd[@]}" git fetch --quiet 2>/dev/null
    elif command -v gtimeout &>/dev/null; then
        gtimeout 10s "${lock_cmd[@]}" git fetch --quiet 2>/dev/null
    else
        "${lock_cmd[@]}" git fetch --quiet 2>/dev/null
    fi || return 0

    local_head=$(git rev-parse HEAD 2>/dev/null)
    remote_head=$(git rev-parse '@{u}' 2>/dev/null)
    if [ -n "$remote_head" ] && [ "$local_head" != "$remote_head" ]; then
        if ! git merge-base --is-ancestor "$remote_head" "$local_head" 2>/dev/null; then
            if _dotfiles_has_uncommitted_changes; then
                summary_line="$(_dotfiles_uncommitted_summary)"
                change_count="${summary_line%%$'\t'*}"
                files_preview="${summary_line#*$'\t'}"
                send_dirty_update_notification "$change_count" "$files_preview"
            else
                _dotfiles_fast_forward_with_local_changes 1 >/dev/null 2>&1 || rc=$?
                case "$rc" in
                    0)
                        _dotfiles_post_update_from_disk >/dev/null 2>&1 || true
                        _notify_desktop -u normal -i dialog-information \
                            "Dotfiles Updated" \
                            "Automatically fast-forwarded to latest upstream." || true
                        ;;
                    2)
                        _notify_desktop -u normal -i dialog-warning \
                            "Dotfiles Conflict — Agent Running" \
                            "Diverged commits hit a conflict; an agent is resolving it in the background." || true
                        ;;
                    *)
                        send_update_notification
                        ;;
                esac
            fi
        fi
    fi
}


# Live state directories that the repo adds a few files to (for example
# ~/.grok/AGENTS.md or ~/.gemini/config/AGENTS.md) while tools write their own
# state there (skills.sh into ~/.agents, Claude Code into ~/.claude,
# Antigravity/Gemini into ~/.gemini, mcporter into ~/.mcporter). Create them
# first, so a folding `stow -R` links only the files and never turns the whole
# directory into a link into the checkout.
_dotfiles_live_state_dirs=(.agents .claude .gemini .gemini/config .grok .mcporter)

_dotfiles_restow_active() {
    local dotfiles_dir persona dir
    dotfiles_dir="$(_dotfiles_dir)"
    _dotfiles_migrate_mcporter_runtime || return 1
    for dir in "${_dotfiles_live_state_dirs[@]}"; do
        [ -e "$HOME/$dir" ] || [ -L "$HOME/$dir" ] || mkdir -p "$HOME/$dir" || return 1
    done
    pushd "$dotfiles_dir" >/dev/null || return 1
    echo "Restowing 'common' profile..."
    if ! stow --no-folding -R -t ~ common; then
        popd >/dev/null || true
        return 1
    fi
    if persona="$(_dotfiles_linked_persona)"; then
        echo "Restowing '$persona' profile..."
        if ! stow --no-folding -R -t ~ "$persona"; then
            popd >/dev/null || true
            return 1
        fi
    fi
    popd >/dev/null || return 1
}

_dotfiles_refresh_secrets_noninteractive() {
    if ! _dotfiles_bulk_secrets_allowed; then
        echo "Skipping bulk secret refresh for scoped agent; render only an authorized selector manually."
        return 0
    fi
    if ! declare -F init-env-secrets >/dev/null; then
        _dotfiles_source_lib secrets.bash || true
    fi
    if declare -F init-env-secrets >/dev/null; then
        echo "Refreshing template-generated secrets..."
        init-env-secrets --all || echo "Warning: secret refresh failed; run init-env-secrets --all"
    fi
}

# update-dotfiles --yes also refreshes skills. A failure is reported but does
# not undo the dotfiles update; a host without Node.js only gets a warning.
_dotfiles_update_agent_skills_noninteractive() {
    local status=0
    echo "Refreshing agent skills..."
    update-agent-skills || status=$?
    case "$status" in
        0) ;;
        "$_AGENT_SKILLS_NO_NODE")
            echo "Warning: agent skills were not refreshed (no Node.js); the installed skills stay in use." >&2 ;;
        *)
            echo "Warning: agent skill refresh failed; run update-agent-skills for details." >&2
            return 1 ;;
    esac
}

# Codex and Claude Code configs remain host-local. Merge only the settings
# that disable cross-session memory.
_dotfiles_disable_agent_memory() {
    local script
    script="$(_dotfiles_dir)/common/.local/bin/disable-agent-memory"
    if [ ! -f "$script" ]; then
        script="$(_dotfiles_bin disable-agent-memory 2>/dev/null)" || {
            echo "Warning: disable-agent-memory not found; agent memory settings were not applied." >&2
            return 1
        }
    fi
    if ! command -v python3 >/dev/null 2>&1; then
        echo "Warning: python3 not found; run disable-agent-memory after installing it." >&2
        return 1
    fi
    if ! python3 "$script"; then
        echo "Warning: could not disable agent memory in every profile; run disable-agent-memory --check." >&2
        return 1
    fi
}

# Steps after a fast-forward: restow, secrets, skills. A restow conflict is
# reported but does not skip the other steps.
_dotfiles_post_update_noninteractive() {
    local status=0
    if ! (cd "$(_dotfiles_dir)" && _dotfiles_restow_active); then
        echo "Warning: restow failed; resolve the conflicts above, then run update-dotfiles --yes again." >&2
        status=1
    fi
    _dotfiles_disable_agent_memory || status=1
    (cd "$(_dotfiles_dir)" && _dotfiles_refresh_secrets_noninteractive)
    _dotfiles_update_agent_skills_noninteractive || status=1
    return "$status"
}

# Run the post-update steps from the file on disk, not from the definitions
# this shell loaded before the pull, so an updated updater takes effect at once.
_dotfiles_post_update_from_disk() {
    local updater
    updater="$(_dotfiles_dir)/common/.local/bin/update-dotfiles"
    if [ ! -x "$updater" ]; then
        updater="$(_dotfiles_bin update-dotfiles)" || return 1
    fi
    # shellcheck disable=SC2016 # inner bash expands $1
    env -u BASH_ENV DOTFILES_DIR="$(_dotfiles_dir)" \
        DOTFILES_SCOPED_AGENT="${DOTFILES_SCOPED_AGENT:-0}" \
        DOTFILES_ASSUME_YES=1 \
        bash --noprofile --norc -c "$(declare -p AGENT_SKILLS_CLI_VERSION AGENT_SKILLS_SOURCE AGENT_TSTACK_SOURCE AGENT_SKILLS_AUTO_UPDATE 2>/dev/null)
"'"$1" --post-update' \
        bash "$updater"
}

# Agents should use: source this file, then `update-dotfiles --yes`.
update-dotfiles() {
    local dotfiles_dir original_dir local_head remote_head
    dotfiles_dir="$(_dotfiles_dir)"
    original_dir="$(pwd)"
    local noninteractive=0

    while [ $# -gt 0 ]; do
        case "$1" in
            --yes|-y|--non-interactive)
                noninteractive=1
                ;;
            --post-update)
                _dotfiles_post_update_noninteractive
                return $?
                ;;
            --background-check)
                _dotfiles_background_fetch_and_notify
                return $?
                ;;
            --background-ff-dirty)
                _dotfiles_background_ff_dirty
                return $?
                ;;
            --triage)
                _dotfiles_dispatch_triage_agent
                return $?
                ;;
            -h|--help)
                echo "Usage: update-dotfiles [--yes]"
                echo "  --yes  Fast-forward and restow the active profile, then run update-agent-skills; no prompts."
                echo "         Refresh secrets except for scoped agents; use an authorized selector manually."
                return 0
                ;;
            *)
                echo "Unknown option: $1" >&2
                echo "Usage: update-dotfiles [--yes]" >&2
                return 1
                ;;
        esac
        shift
    done

    [ ! -d "$dotfiles_dir/.git" ] && echo "Error: Dotfiles not found at $dotfiles_dir" && return 1
    if [ "$noninteractive" -eq 1 ]; then
        DOTFILES_ASSUME_YES=1 ensure_git_safe_directory "$dotfiles_dir" || return 1
    else
        ensure_git_safe_directory "$dotfiles_dir" || return 1
    fi

    cd "$dotfiles_dir" || return 1

    echo "Checking for updates..."
    if ! _dotfiles_git_locked 60 fetch --quiet; then
        echo "Failed to check for updates"
        cd "$original_dir" || true
        return 1
    fi

    local_head="$(git rev-parse HEAD)"
    remote_head="$(git rev-parse '@{u}' 2>/dev/null)"

    if [ "$local_head" = "$remote_head" ] ||
        { [ -n "$remote_head" ] && git merge-base --is-ancestor "$remote_head" "$local_head" 2>/dev/null; }; then
        if [ "$local_head" = "$remote_head" ]; then
            echo "Already up to date!"
        else
            echo "Already up to date with upstream (local branch has unpushed commits)."
        fi
        if _dotfiles_has_uncommitted_changes; then
            echo "Note: $dotfiles_dir has uncommitted local changes:"
            git status --short
        fi
        if [ "$noninteractive" -eq 1 ]; then
            cd "$original_dir" || return 1
            _dotfiles_post_update_from_disk
            return $?
        fi
        cd "$original_dir" || return 1
        return 0
    fi

    if [ "$noninteractive" -eq 1 ]; then
        local ff_rc=0
        _dotfiles_fast_forward_with_local_changes 0 || ff_rc=$?
        if [ "$ff_rc" -ne 0 ]; then
            echo "Fast-forward failed. Report the divergence or conflict; do not reset or force-push." >&2
            cd "$original_dir" || true
            return 1
        fi
        cd "$original_dir" || return 1
        _dotfiles_post_update_from_disk || return 1
        echo "Update complete. Re-read ~/.agents/AGENTS.md and any skills this task needs."
        return 0
    fi

    local dirty_action="ff" ff_rc=0
    if _dotfiles_has_uncommitted_changes; then
        dirty_action="$(_dotfiles_prompt_dirty_action)"
    fi

    case "$dirty_action" in
        skip)
            echo "Skipping dotfiles update this time."
            cd "$original_dir" || return 1
            return 0
            ;;
        triage)
            _dotfiles_dispatch_triage_agent
            local triage_rc=$?
            cd "$original_dir" || return 1
            return "$triage_rc"
            ;;
        ff)
            _dotfiles_fast_forward_with_local_changes 1 || ff_rc=$?
            if [ "$ff_rc" -eq 2 ]; then
                echo "Conflict resolution was handed off to the background agent; skipping profile restow until it finishes."
                cd "$original_dir" || return 1
                return 0
            elif [ "$ff_rc" -ne 0 ]; then
                echo "Failed to update dotfiles." >&2
                cd "$original_dir" || true
                return 1
            fi
            ;;
    esac

    local target_profile
    target_profile="$(_dotfiles_prompt_profile "Which profile would you like?" --default-none)"

    # The switch offers secret refresh once. Do not refresh again here.
    # Skills refresh in the background shell-startup job; --yes runs them directly.
    _switch_dotfiles_profile "$target_profile"

    echo -n "Reload shell configuration? (y/n): "
    read -r reload

    if [[ "$reload" =~ ^[yY]$ ]]; then
        source ~/.bashrc
        echo "Configuration reloaded"
    fi

    if command -v notify-send &>/dev/null; then
        if ! notify-send -u normal -i dialog-information "Update Complete" "Restart your terminals to apply changes" 2>/dev/null; then
            echo "Update complete. Restart your terminals to apply changes."
        fi
    else
        echo "Update complete. Restart your terminals to apply changes."
    fi

    cd "$original_dir" || return 1
}

_skip_dotfiles_profile() {
  local dir="$1"
  [[ "$dir" == .* || "$dir" == "common" || "$dir" == "bootstrap" || "$dir" == "root" || "$dir" == *-root ]]
}

_switch_dotfiles_profile() {
  local target_profile="$1"
  local dotfiles_dir
  local dir
  local -a stow_args=(--no-folding -t "$HOME")
  local -a inactive_profiles=()
  dotfiles_dir="$(_dotfiles_dir)"

  if [ ! -d "$dotfiles_dir" ]; then
    echo "Error: Dotfiles directory '$dotfiles_dir' not found." >&2
    return 1
  fi

  ensure_git_safe_directory "$dotfiles_dir" || return 1
  _dotfiles_migrate_mcporter_runtime || return 1

  echo "Switching profile in $dotfiles_dir..."
  pushd "$dotfiles_dir" >/dev/null || return 1

  if [[ -n "$target_profile" && "$target_profile" != "none" && "$target_profile" != "common" ]] && _skip_dotfiles_profile "$target_profile"; then
    echo "Error: '$target_profile' is not a home profile. Root-target packages must be applied explicitly with sudo stow -t /." >&2
    popd >/dev/null || true
    return 1
  fi

  if [[ -n "$target_profile" && "$target_profile" != "none" && "$target_profile" != "common" && ! -d "$target_profile" ]]; then
    echo "Error: Profile directory '$target_profile' not found." >&2
    popd >/dev/null || true
    return 1
  fi

  # Plan the whole switch together so a conflict cannot remove active links.
  # Disable folding to keep shared directories stable while switching profiles.
  for dir in */; do
    dir="${dir%/}"
    _skip_dotfiles_profile "$dir" && continue
    [[ "$dir" == "$target_profile" ]] && continue
    inactive_profiles+=("$dir")
  done
  if (( ${#inactive_profiles[@]} )); then
    stow_args+=(-D "${inactive_profiles[@]}")
  fi

  # Restow (-R) rather than stow (-S): it also removes links left dangling by
  # files deleted from the repo, such as a retired template.
  if [ -d "common" ]; then
    stow_args+=(-R common)
  fi
  if [[ -n "$target_profile" && "$target_profile" != "none" && "$target_profile" != "common" ]]; then
    stow_args+=(-R "$target_profile")
  fi

  echo "Checking profile switch for conflicts..."
  if ! stow -n "${stow_args[@]}"; then
    echo "Profile switch aborted; existing links are unchanged." >&2
    popd >/dev/null || true
    return 1
  fi
  if ! stow "${stow_args[@]}"; then
    echo "Error applying profile switch." >&2
    popd >/dev/null || true
    return 1
  fi

  if [[ -z "$target_profile" || "$target_profile" == "none" || "$target_profile" == "common" ]]; then
    echo "Only 'common' profile is now active."
  else
    echo "Profile '$target_profile' stowed successfully."
  fi

  popd >/dev/null || return 1

  if command -v hyprctl &>/dev/null && pgrep -x Hyprland &>/dev/null; then
    echo "Reloading Hyprland configuration..."
    if ! hyprctl reload; then
      echo "Profile applied, but Hyprland could not reload." >&2
      return 1
    fi
    local config_errors
    if ! config_errors=$(hyprctl configerrors 2>&1) || [[ -n "$config_errors" ]]; then
      printf 'Profile applied, but Hyprland reported errors:\n%s\n' "$config_errors" >&2
      return 1
    fi
  fi

  if command -v systemctl &>/dev/null; then
    echo "Reloading systemd user units..."
    systemctl --user daemon-reload >/dev/null 2>&1
  fi

  if [[ "$target_profile" != agent ]] && _dotfiles_bulk_secrets_allowed &&
    [ -t 0 ] && [ -t 1 ]; then
    if ! declare -F init-env-secrets >/dev/null; then
      _dotfiles_source_lib secrets.bash || true
    fi
    if declare -F init-env-secrets >/dev/null; then
      local refresh_secrets=""
      echo -n "Refresh all generated secrets now? (y/N): "
      read -r refresh_secrets

      if [[ "$refresh_secrets" =~ ^[yY]$ ]]; then
        init-env-secrets --all
      fi
    fi
  fi

  local memory_status=0
  _dotfiles_disable_agent_memory || memory_status=1
  echo "Profile switch complete."
  return "$memory_status"
}

_list_dotfiles_profiles() {
  local dotfiles_dir
  dotfiles_dir="$(_dotfiles_dir)"
  local profiles=()

  for dir in "$dotfiles_dir"/*/; do
    dir="${dir%/}"
    dir="${dir##*/}"
    _skip_dotfiles_profile "$dir" && continue
    profiles+=("$dir")
  done

  printf '%s\n' "${profiles[@]}"
}

_dotfiles_prompt_profile() {
  local header="$1"
  local default_none=0
  [ "${2:-}" = "--default-none" ] && default_none=1

  local profiles=() profile choice
  local i=1

  echo "$header" >&2
  echo "  1) none (common only)" >&2
  while IFS= read -r profile; do
    [ -n "$profile" ] || continue
    ((i+=1))
    profiles+=("$profile")
    echo "  $i) $profile" >&2
  done < <(_list_dotfiles_profiles)
  echo "" >&2
  printf 'Enter choice [1-%d]: ' "$i" >&2
  read -r choice

  if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 2 && choice <= i )); then
    printf '%s\n' "${profiles[$((choice - 2))]}"
    return 0
  fi

  if [ "$default_none" -eq 1 ] || [ "$choice" = "1" ]; then
    printf 'none\n'
    return 0
  fi

  if [ -z "$choice" ]; then
    echo "No selection made. Aborting." >&2
  else
    echo "Invalid choice. Aborting." >&2
  fi
  return 1
}

stow-profile() {
  local target_profile="$1"

  if [[ -z "$target_profile" ]]; then
    target_profile="$(_dotfiles_prompt_profile "Available profiles:")" || return 1
  fi

  _switch_dotfiles_profile "$target_profile"
}

