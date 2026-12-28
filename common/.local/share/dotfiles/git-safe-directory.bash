# Git safe.directory helper for the dotfiles checkout.
# Sourced by update, secret, and profile commands. Not loaded at shell startup.

if [ -n "${_DOTFILES_SAFE_DIRECTORY_LIB_LOADED-}" ]; then
    # shellcheck disable=SC2317
    return 0 2>/dev/null || exit 0
fi
_DOTFILES_SAFE_DIRECTORY_LIB_LOADED=1

# git refuses a checkout owned by another user ("dubious ownership").
# Offer to add that one path to safe.directory. Never add safe.directory '*'.
# DOTFILES_ASSUME_YES=1 (update-dotfiles --yes) adds it without asking.
# On a TTY, ask and default to yes. Stdout may be a pipe (secret discovery
# captures it), so the prompt is decided from stdin and stderr. With no TTY
# and without --yes, print the exact command and return 0 so the caller can
# show the git error.
# A declined or non-TTY answer is remembered for this shell so later steps do
# not ask again. DOTFILES_SAFE_DIRECTORY_NO_PROMPT=1 skips the question (the
# background secret job sets it; that job must not read the terminal).
ensure_git_safe_directory() {
    local repo="${1-}" err canon answer listed already=0

    [ -n "$repo" ] && [ -d "$repo" ] || return 0

    if err=$(git -C "$repo" rev-parse --git-dir 2>&1 >/dev/null); then
        return 0
    fi

    case "$err" in
        *"dubious ownership"*) ;;
        *)
            printf '%s\n' "$err" >&2
            return 1
            ;;
    esac

    if ! canon=$(builtin cd -- "$repo" && pwd -P); then
        printf '%s\n' "$err" >&2
        return 1
    fi

    if [ "${DOTFILES_ASSUME_YES:-0}" = 1 ]; then
        answer=y
    elif [ "${_DOTFILES_SAFE_DIRECTORY_ANSWERED-}" = "$canon" ]; then
        return 0
    elif [ "${DOTFILES_SAFE_DIRECTORY_NO_PROMPT:-0}" != 1 ] && [ -t 0 ] && [ -t 2 ]; then
        printf '%s\n' "git refuses $canon: dubious ownership (the checkout owner is not $(id -un))." >&2
        printf '%s\n' "Adding this path to safe.directory lets git use the checkout. This does not add safe.directory '*'." >&2
        printf 'Add %s to git safe.directory now? (Y/n): ' "$canon" >&2
        if ! read -r answer; then
            answer=n
        fi
    else
        printf '%s\n' "git refuses $canon: dubious ownership (the checkout owner is not $(id -un))." >&2
        printf '%s\n' "Adding this path to safe.directory lets git use the checkout. This does not add safe.directory '*'." >&2
        printf 'git config --global --add safe.directory %q\n' "$canon" >&2
        _DOTFILES_SAFE_DIRECTORY_ANSWERED=$canon
        return 0
    fi

    case "$answer" in
        ""|y|Y|yes|YES) ;;
        *)
            _DOTFILES_SAFE_DIRECTORY_ANSWERED=$canon
            return 0
            ;;
    esac

    while IFS= read -r listed; do
        if [ "$listed" = "$canon" ]; then
            already=1
            break
        fi
    done < <(git config --global --get-all safe.directory 2>/dev/null || true)

    if [ "$already" -eq 0 ]; then
        git config --global --add safe.directory "$canon" || return 1
    fi

    if err=$(git -C "$repo" rev-parse --git-dir 2>&1 >/dev/null); then
        return 0
    fi
    printf '%s\n' "$err" >&2
    return 1
}
