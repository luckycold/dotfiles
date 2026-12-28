# Shared path helpers for the dotfiles commands.
# Sourced by the command libraries. Not loaded at shell startup.

if [ -n "${_DOTFILES_COMMON_LIB_LOADED-}" ]; then
    # shellcheck disable=SC2317
    return 0 2>/dev/null || exit 0
fi
_DOTFILES_COMMON_LIB_LOADED=1
_DOTFILES_SHARE_DIR="$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

_dotfiles_dir() {
    printf '%s\n' "${DOTFILES_DIR:-$HOME/dotfiles}"
}

_dotfiles_share_dir() {
    local candidate
    if [ -n "${_DOTFILES_SHARE_DIR-}" ] && [ -f "$_DOTFILES_SHARE_DIR/common.bash" ]; then
        printf '%s\n' "$_DOTFILES_SHARE_DIR"
        return 0
    fi
    for candidate in \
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

_dotfiles_bin() {
    local name="$1" share candidate
    share="$(_dotfiles_share_dir)" || return 1
    candidate="$(builtin cd -- "$share/../../bin" && pwd)/$name"
    if [ -x "$candidate" ]; then
        printf '%s\n' "$candidate"
        return 0
    fi
    candidate="${DOTFILES_DIR:-$HOME/dotfiles}/common/.local/bin/$name"
    if [ -x "$candidate" ]; then
        printf '%s\n' "$candidate"
        return 0
    fi
    candidate="$HOME/.local/bin/$name"
    if [ -x "$candidate" ]; then
        printf '%s\n' "$candidate"
        return 0
    fi
    return 1
}

_dotfiles_source_lib() {
    local name="$1" share
    share="$(_dotfiles_share_dir)" || {
        echo "dotfiles library directory not found." >&2
        return 1
    }
    # shellcheck disable=SC1090
    source "$share/$name"
}

_dotfiles_realpath() {
    if command -v realpath >/dev/null 2>&1; then
        realpath -m -- "$1"
    else
        python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"
    fi
}

# A path whose canonical location is inside the dotfiles checkout.
_dotfiles_path_in_checkout() {
    local path="$1" root real
    [ -n "$path" ] || return 1
    root="$(_dotfiles_realpath "$(_dotfiles_dir)")" || return 1
    real="$(_dotfiles_realpath "$path")" || return 1
    case "$real/" in
        "$root/"*) return 0 ;;
    esac
    return 1
}

_dotfiles_linked_persona() {
    local dotfiles_dir
    dotfiles_dir="$(_dotfiles_dir)"
    local profile profile_dir link target
    for profile in agent personal steamos; do
        [ -d "$dotfiles_dir/$profile" ] || continue
        profile_dir=$(realpath -m -- "$dotfiles_dir/$profile" 2>/dev/null) || continue
        while IFS= read -r -d '' link; do
            target=$(readlink -n "$link" 2>/dev/null) || continue
            # Relative symlink targets are relative to the link's parent, not CWD.
            case "$target" in
                /*) ;;
                *) target="${link%/*}/$target" ;;
            esac
            target=$(realpath -m -- "$target" 2>/dev/null) || continue
            case "$target" in
                "$profile_dir"|"$profile_dir"/*)
                    printf '%s\n' "$profile"
                    return 0
                    ;;
            esac
        done < <(find "$HOME/.config" "$HOME/.bashrc.d" "$HOME/.local" "$HOME/.agents" -maxdepth 3 -type l -print0 2>/dev/null)
    done
    return 1
}

# Also detect a linked agent profile when a noninteractive shell loads only
# this file, without loading the agent's startup environment first.
_dotfiles_bulk_secrets_allowed() {
    [ "${DOTFILES_SCOPED_AGENT:-0}" != 1 ] &&
        [ "$(_dotfiles_linked_persona)" != agent ]
}
