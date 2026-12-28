# Interactive wrappers for dotfiles update commands.
# The command implementations live in ~/.local/bin and ~/.local/share/dotfiles
# so interactive shell startup does not source the full updater.

_dotfiles_wrapper_share() {
    local here candidate
    here="$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    for candidate in \
        "$here/../.local/share/dotfiles" \
        "${DOTFILES_DIR:-$HOME/dotfiles}/common/.local/share/dotfiles" \
        "$HOME/.local/share/dotfiles"
    do
        if [ -f "$candidate/common.bash" ]; then
            (builtin cd -- "$candidate" && pwd)
            return 0
        fi
    done
    return 1
}

_dotfiles_wrapper_bin() {
    local name="$1" candidate
    for candidate in \
        "${DOTFILES_DIR:-$HOME/dotfiles}/common/.local/bin/$name" \
        "$HOME/.local/bin/$name"
    do
        if [ -x "$candidate" ]; then
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

_dotfiles_load_update_lib() {
    local share
    [ -n "${_DOTFILES_UPDATE_LIB_LOADED-}" ] && return 0
    share="$(_dotfiles_wrapper_share)" || {
        echo "dotfiles update library not found." >&2
        return 1
    }
    # shellcheck disable=SC1090
    source "$share/update.bash"
}

_dotfiles_load_skills_lib() {
    local share
    [ -n "${_DOTFILES_AGENT_SKILLS_LIB_LOADED-}" ] && return 0
    share="$(_dotfiles_wrapper_share)" || {
        echo "agent skills library not found." >&2
        return 1
    }
    # shellcheck disable=SC1090
    source "$share/common.bash"
    # shellcheck disable=SC1090
    source "$share/agent-skills.bash"
}

_dotfiles_load_safe_directory_lib() {
    local share
    [ -n "${_DOTFILES_SAFE_DIRECTORY_LIB_LOADED-}" ] && return 0
    share="$(_dotfiles_wrapper_share)" || {
        echo "git safe.directory helper not found." >&2
        return 1
    }
    # shellcheck disable=SC1090
    source "$share/git-safe-directory.bash"
}

update-dotfiles() {
    _dotfiles_load_update_lib || return 1
    update-dotfiles "$@"
}

stow-profile() {
    _dotfiles_load_update_lib || return 1
    stow-profile "$@"
}

update-agent-skills() {
    _dotfiles_load_skills_lib || return 1
    update-agent-skills "$@"
}

ensure_git_safe_directory() {
    _dotfiles_load_safe_directory_lib || return 1
    ensure_git_safe_directory "$@"
}

# Compatibility shims for notification actions and older post-update callers
# that source this file and invoke the previous helper names.
_dotfiles_post_update_noninteractive() {
    local bin
    bin="$(_dotfiles_wrapper_bin update-dotfiles)" || return 1
    "$bin" --post-update
}

_dotfiles_background_ff_dirty() {
    local bin
    bin="$(_dotfiles_wrapper_bin update-dotfiles)" || return 1
    "$bin" --background-ff-dirty
}

_dotfiles_dispatch_triage_agent() {
    local bin
    bin="$(_dotfiles_wrapper_bin update-dotfiles)" || return 1
    "$bin" --triage
}

_dotfiles_background_fetch_and_notify() {
    local bin
    bin="$(_dotfiles_wrapper_bin update-dotfiles)" || return 1
    "$bin" --background-check
}

# Background check for updates: once per interactive shell. Non-interactive
# shells (agents over SSH sourcing this file for update-dotfiles) skip it, so
# sourcing never starts a fetch behind update-dotfiles' back.
background_dotfiles_check() {
    [ -n "${_DOTFILES_CHECKED-}" ] && return 0
    case $- in
        *i*) ;;
        *) return 0 ;;
    esac
    export _DOTFILES_CHECKED=1

    local dotfiles_dir bin
    dotfiles_dir="${DOTFILES_DIR:-$HOME/dotfiles}"
    [ ! -d "$dotfiles_dir/.git" ] && return 0
    bin="$(_dotfiles_wrapper_bin update-dotfiles)" || return 0

    (
        cd "$dotfiles_dir" 2>/dev/null || exit 0
        "$bin" --background-check
    ) &
    disown 2>/dev/null || true
}

background_dotfiles_check
