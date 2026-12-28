# Interactive wrappers for secret rendering and the startup refresh job.
# The renderer lives in ~/.local/bin/init-env-secrets so shell startup stays thin.

_secret_wrapper_share() {
    local here candidate
    here="$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
    for candidate in \
        "$here/../.local/share/dotfiles" \
        "${DOTFILES_DIR:-$HOME/dotfiles}/common/.local/share/dotfiles" \
        "$HOME/.local/share/dotfiles"
    do
        if [ -f "$candidate/secrets.bash" ]; then
            (builtin cd -- "$candidate" && pwd)
            return 0
        fi
    done
    return 1
}

_secret_load_lib() {
    local share
    [ -n "${_DOTFILES_SECRETS_LIB_LOADED-}" ] && return 0
    share="$(_secret_wrapper_share)" || {
        echo "secret renderer library not found." >&2
        return 1
    }
    # shellcheck disable=SC1090
    source "$share/secrets.bash"
}

init-env-secrets() {
    _secret_load_lib || return 1
    init-env-secrets "$@"
}

# Refresh stale secrets and portable skills once per shell, in the background.
background_secret_refresh() {
    [ -n "${_SECRET_AUTO_REFRESH_STARTED-}" ] && return 0
    export _SECRET_AUTO_REFRESH_STARTED=1

    (
        local share
        share="$(_secret_wrapper_share)" || exit 0
        # shellcheck disable=SC1090
        source "$share/secrets.bash" || exit 0
        # The library defines the job body; run it in this already-backgrounded
        # subshell without forking a second time.
        _secret_startup_refresh_job
    ) &
    disown 2>/dev/null || true
}

background_secret_refresh
