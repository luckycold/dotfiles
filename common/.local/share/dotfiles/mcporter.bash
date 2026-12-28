# mcporter runtime migration and Browse registry sync.
# Single owner of mcporter checkout/runtime helpers.
# Sourced by update-dotfiles, init-env-secrets, and mcporter-sync.

if [ -n "${_DOTFILES_MCPORTER_LIB_LOADED-}" ]; then
    # shellcheck disable=SC2317
    return 0 2>/dev/null || exit 0
fi
_DOTFILES_MCPORTER_LIB_LOADED=1

# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.bash"

# mcporter's `daemon migrate` repairs a real mode-0755 directory only.
# Symlinks need this replacement; the command leaves them in place.
_dotfiles_report_mcporter_daemon_replacement() {
    printf '%s\n' "Replaced symlinked mcporter daemon state with an empty $HOME/.mcporter/daemon (mode 0700). mcporter regenerates the daemon key."
    printf '%s\n' "If mcporter reports 'Previous daemon exited unexpectedly', verify the old daemon's transports have exited, then remove ~/.mcporter/daemon/user.json and ~/.mcporter/daemon/user.sock."
    printf '%s\n' "A real daemon directory at mode 0755: inspect with 'mcporter daemon migrate', then 'mcporter daemon migrate --stop-legacy --confirmed-drained'."
}

_dotfiles_backup_rendered_mcporter() {
    local package_json="$1" backup_dir stamp dest profile n
    [ -e "$package_json" ] || [ -L "$package_json" ] || return 0
    if [ -d "$package_json" ] && [ ! -L "$package_json" ]; then
        printf 'Rendered mcporter path is a directory: %s\n' "$package_json" >&2
        return 1
    fi
    backup_dir="$HOME/dotfiles-local-backups"
    mkdir -p -- "$backup_dir"
    chmod 700 "$backup_dir" || return 1
    profile="$(basename -- "$(dirname -- "$(dirname -- "$package_json")")")"
    stamp="$(date +%Y%m%d-%H%M%S)"
    dest="$backup_dir/mcporter.json.${profile}.${stamp}"
    n=2
    while [ -e "$dest" ] || [ -L "$dest" ]; do
        dest="$backup_dir/mcporter.json.${profile}.${stamp}-$n"
        n=$((n + 1))
    done
    mv -- "$package_json" "$dest"
    if [ ! -L "$dest" ]; then
        chmod 600 "$dest" || return 1
    fi
    printf 'Moved rendered mcporter registry out of the stow package to %s\n' "$dest"
}

# The live registry can be the file inside the package when ~/.mcporter is
# folded. Copy it out before the package file is moved, then put it back as a
# regular mode-0600 file. A later secret refresh is not guaranteed: scoped
# agents skip it, and a browse-only sync does not render the template.
_dotfiles_capture_active_mcporter_registry() {
    local dotfiles_dir="$1" home_registry package_json home_real package_real captured
    home_registry="$HOME/.mcporter/mcporter.json"
    [ -e "$home_registry" ] || [ -L "$home_registry" ] || return 0
    home_real="$(_dotfiles_realpath "$home_registry")" || return 1
    for package_json in "$dotfiles_dir"/*/.mcporter/mcporter.json; do
        [ -e "$package_json" ] || [ -L "$package_json" ] || continue
        package_real="$(_dotfiles_realpath "$package_json")" || return 1
        [ "$package_real" = "$home_real" ] || continue
        captured="$(mktemp)" || return 1
        if ! cp -L -- "$package_json" "$captured"; then
            rm -f -- "$captured"
            return 1
        fi
        chmod 600 "$captured" || {
            rm -f -- "$captured"
            return 1
        }
        touch -r "$package_json" "$captured" 2>/dev/null || true
        printf '%s\n' "$captured"
        return 0
    done
}

_dotfiles_restore_active_mcporter_registry() {
    local captured="$1" home_dir home_registry
    [ -n "$captured" ] || return 0
    home_dir="$HOME/.mcporter"
    home_registry="$home_dir/mcporter.json"
    if [ -L "$home_dir" ] || [ ! -d "$home_dir" ]; then
        rm -f -- "$captured"
        printf 'mcporter home is not a real directory; the registry remains in ~/dotfiles-local-backups.\n' >&2
        return 1
    fi
    if [ -L "$home_registry" ]; then
        rm -- "$home_registry"
    fi
    if [ ! -e "$home_registry" ]; then
        cp -- "$captured" "$home_registry" || {
            rm -f -- "$captured"
            return 1
        }
        chmod 600 "$home_registry" || {
            rm -f -- "$captured"
            return 1
        }
        touch -r "$captured" "$home_registry" 2>/dev/null || true
        printf 'Kept the active mcporter registry at %s\n' "$home_registry"
    fi
    rm -f -- "$captured"
}

# Move a rendered registry that was written into a stow package, and replace
# daemon symlinks that point into the checkout with an empty mode-0700 directory.
# Key files stay where they are; mcporter creates a new key. Idempotent.
_dotfiles_migrate_mcporter_runtime() {
    local dotfiles_dir package_json home_dir target child name had_daemon rel
    local daemon entry replaced captured
    dotfiles_dir="$(_dotfiles_dir)"
    [ -d "$dotfiles_dir" ] || return 0

    captured="$(_dotfiles_capture_active_mcporter_registry "$dotfiles_dir")" || return 1

    for package_json in "$dotfiles_dir"/*/.mcporter/mcporter.json; do
        [ -e "$package_json" ] || [ -L "$package_json" ] || continue
        if ! _dotfiles_backup_rendered_mcporter "$package_json"; then
            rm -f -- "$captured"
            return 1
        fi
    done

    home_dir="$HOME/.mcporter"
    if [ -L "$home_dir" ] && _dotfiles_path_in_checkout "$home_dir"; then
        target="$(_dotfiles_realpath "$home_dir")" || {
            rm -f -- "$captured"
            return 1
        }
        had_daemon=0
        if [ -e "$target/daemon" ] || [ -L "$target/daemon" ]; then
            had_daemon=1
        fi
        rm -- "$home_dir"
        mkdir -m 0700 -- "$home_dir" || {
            rm -f -- "$captured"
            return 1
        }
        if [ -d "$target" ]; then
            for child in "$target"/* "$target"/.[!.]* "$target"/..?*; do
                [ -e "$child" ] || [ -L "$child" ] || continue
                name="${child##*/}"
                case "$name" in
                    mcporter.json|credentials.json|daemon) continue ;;
                esac
                if [ -e "$home_dir/$name" ] || [ -L "$home_dir/$name" ]; then
                    continue
                fi
                # Relative links match what Stow records as owned. Absolute
                # links make the following restow abort.
                if ! command -v python3 >/dev/null 2>&1; then
                    continue
                fi
                rel="$(python3 -c 'import os, sys; print(os.path.relpath(sys.argv[1], sys.argv[2]))' "$child" "$home_dir")"
                ln -s -- "$rel" "$home_dir/$name"
            done
        fi
        if [ "$had_daemon" -eq 1 ]; then
            mkdir -m 0700 -- "$home_dir/daemon"
            _dotfiles_report_mcporter_daemon_replacement
        fi
    fi

    if [ ! -L "$home_dir" ]; then
        daemon="$home_dir/daemon"
        replaced=0
        if [ -L "$daemon" ] && _dotfiles_path_in_checkout "$daemon"; then
            rm -- "$daemon"
            replaced=1
        elif [ -d "$daemon" ] && [ ! -L "$daemon" ]; then
            if _dotfiles_path_in_checkout "$daemon"; then
                printf 'Refusing to delete mcporter daemon state inside the dotfiles checkout: %s\n' "$daemon" >&2
                rm -f -- "$captured"
                return 1
            fi
            for entry in "$daemon"/* "$daemon"/.[!.]* "$daemon"/..?*; do
                [ -L "$entry" ] || continue
                if _dotfiles_path_in_checkout "$entry"; then
                    replaced=1
                    break
                fi
            done
            if [ "$replaced" -eq 1 ]; then
                rm -rf -- "$daemon"
            fi
        fi
        if [ "$replaced" -eq 1 ]; then
            if [ ! -d "$home_dir" ]; then
                mkdir -m 0700 -- "$home_dir"
            fi
            mkdir -m 0700 -- "$daemon"
            _dotfiles_report_mcporter_daemon_replacement
        fi
    fi

    if ! _dotfiles_restore_active_mcporter_registry "$captured"; then
        return 1
    fi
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
