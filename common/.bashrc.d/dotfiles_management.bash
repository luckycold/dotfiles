#!/bin/bash
# Dotfiles Management and Update Checker (merged)

_dotfiles_dir() {
    printf '%s\n' "${DOTFILES_DIR:-$HOME/dotfiles}"
}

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

# --- Portable agent skills (skills.sh) ---
#
# Portable skills come from two upstream GitHub sources, installed with the
# official skills.sh CLI (https://skills.sh/docs/cli, source and flag
# reference: https://github.com/vercel-labs/skills docs/commands.md):
#   skills add luckycold/agent-skills --skill '*' --global --yes --agent ...
#   skills add t3dotgg/tstack --skill '*' --global --yes --agent ...
# That writes real copies to ~/.agents/skills/<skill>, which Codex, Cursor,
# OpenCode and Gemini CLI read directly, links ~/.claude/skills/<skill> to
# ../../.agents/skills/<skill> for Claude Code, and records each skill in
# ~/.agents/.skill-lock.json ($XDG_STATE_HOME/skills/ when that is set).
# Existing extra Claude Code profile directories ($HOME/.claude_*) get the
# same per-skill links under skills/; those profile directories are never
# created here, and ~/.claude_*/skills itself is never replaced with a symlink.
# Luke-authored skills stay in luckycold/agent-skills. t3dotgg/tstack stays
# upstream: this repo never vendors or edits those SKILL.md files.
# Entries from other sources (cua-driver, Claude's synced/ and .trash/) are not
# touched. Nothing is deleted: anything replaced moves to
# ${XDG_STATE_HOME:-~/.local/state}/agent-skills/replaced-<timestamp>/.
# A skill slug used by more than one configured source is refused.

# Pinned skills.sh CLI. Renovate proposes bumps (renovate.json); set
# AGENT_SKILLS_CLI_VERSION to try another version on one host.
_AGENT_SKILLS_CLI_PIN=1.7.4 # renovate: datasource=npm depName=skills

_agent_skills_source() {
    printf '%s\n' "${AGENT_SKILLS_SOURCE:-luckycold/agent-skills}"
}

_agent_tstack_source() {
    printf '%s\n' "${AGENT_TSTACK_SOURCE:-t3dotgg/tstack}"
}

# Configured skill sources, one GitHub owner/repo per line. Personal skills
# first so a later source cannot silently replace a Luke-authored slug.
_agent_skills_sources() {
    _agent_skills_source
    _agent_tstack_source
}

# Agents skills.sh should install for. Codex, Cursor, OpenCode and Gemini CLI
# read ~/.agents/skills; Claude Code needs the ~/.claude/skills links.
_agent_skills_cli_agents() {
    printf '%s\n' codex claude-code cursor opencode gemini-cli
}

_agent_skills_state_dir() {
    printf '%s\n' "${XDG_STATE_HOME:-$HOME/.local/state}/agent-skills"
}

_agent_skills_lock_file() {
    if [ -n "${XDG_STATE_HOME-}" ]; then
        printf '%s\n' "$XDG_STATE_HOME/skills/.skill-lock.json"
    else
        printf '%s\n' "$HOME/.agents/.skill-lock.json"
    fi
}

# The git clone that commit 5f71da0 used instead of skills.sh.
_agent_skills_old_clone_dir() {
    printf '%s\n' "${XDG_DATA_HOME:-$HOME/.local/share}/agent-skills"
}

# Succeeds when PATH=$1 has node >= 22.20 (the CLI's engines floor) and npm.
_agent_skills_node_ok() {
    PATH="$1" node -e 'const [a, b] = process.versions.node.split(".").map(Number);
process.exit(a > 22 || (a === 22 && b >= 20) ? 0 : 1)' >/dev/null 2>&1 &&
        PATH="$1" npm --version >/dev/null 2>&1
}

# Print a PATH with a usable node and npm. Non-interactive SSH shells often
# lack the host-local agent-tools prefix, so look for mise there too.
_agent_skills_node_path() {
    local mise_bin="" candidate node_bin

    if _agent_skills_node_ok "$PATH"; then
        printf '%s\n' "$PATH"
        return 0
    fi
    for candidate in "$(command -v mise 2>/dev/null)" \
        "$HOME/.local/share/agent-tools/bin/mise" "$HOME/.local/bin/mise"; do
        if [ -n "$candidate" ] && [ -x "$candidate" ]; then
            mise_bin="$candidate"
            break
        fi
    done
    if [ -n "$mise_bin" ]; then
        # The node mise already resolves for $HOME (global, system or local config).
        node_bin=$(cd "$HOME" && "$mise_bin" which node 2>/dev/null)
        if [ -n "$node_bin" ] && _agent_skills_node_ok "${node_bin%/*}:$PATH"; then
            printf '%s\n' "${node_bin%/*}:$PATH"
            return 0
        fi
        # None configured: install a contained runtime, as documented in the README.
        echo "Installing node@latest with mise for the skills.sh CLI..." >&2
        if "$mise_bin" install --quiet node@latest >&2 &&
            node_bin="$("$mise_bin" where node@latest)/bin/node" &&
            _agent_skills_node_ok "${node_bin%/*}:$PATH"; then
            printf '%s\n' "${node_bin%/*}:$PATH"
            return 0
        fi
    fi
    {
        echo "update-agent-skills: the skills.sh CLI needs Node.js >= 22.20 and npm; none found."
        echo "  Hint: install mise to ~/.local/share/agent-tools/bin and run 'mise use -g node@lts',"
        echo "  or install Node.js 22.20+ from the system package manager, then re-run."
        echo "  Installed skills were left as they are."
    } >&2
    return 1
}

# Run the pinned skills.sh CLI through Node from $HOME, without prompts or
# telemetry. Calling cli.mjs through node also works where npm's cache is
# mounted noexec and the generated `skills` shim cannot run.
_run_agent_skills_cli() {
    local node_path="${_AGENT_SKILLS_NODE_PATH-}"
    [ -n "$node_path" ] || node_path=$(_agent_skills_node_path) || return 1
    # shellcheck disable=SC2016 # the inner sh expands $cli and $@
    (
        cd "$HOME" || exit 1
        PATH="$node_path" DISABLE_TELEMETRY=1 DO_NOT_TRACK=1 NO_COLOR=1 \
            npm_config_update_notifier=false npm_config_fund=false npm_config_audit=false \
            npm exec --yes --package="skills@${AGENT_SKILLS_CLI_VERSION:-$_AGENT_SKILLS_CLI_PIN}" -- sh -c '
                cli=$(command -v skills) || exit 127
                exec node "$(dirname "$cli")/../skills/bin/cli.mjs" "$@"
            ' sh "$@" </dev/null
    )
}

_remove_legacy_agent_skills_link() {
    local link_path="$1"
    local expected_suffix="$2"
    local link_target

    [ -L "$link_path" ] || return 0
    link_target=$(readlink "$link_path") || return 1

    case "$link_target" in
        *"$expected_suffix")
            unlink "$link_path"
            ;;
        *)
            echo "Refusing to replace unexpected skill link: $link_path -> $link_target" >&2
            return 1
            ;;
    esac
}

# True for link targets that older installers managed: the 5f71da0 clone,
# other agent-skills checkouts, or the vendored dotfiles skills trees.
_agent_skills_managed_target() {
    case "$1" in
        "$(_agent_skills_old_clone_dir)"/skills/* | */agent-skills/skills/* | \
            */agent-skills-*/skills/* | */dotfiles/common/.agents/skills/* | \
            */dotfiles/common/.claude/skills/*)
            return 0 ;;
    esac
    return 1
}

# Print the per-skill links that still point into old managed locations.
_agent_skills_old_links() {
    local kind path
    for kind in agents claude; do
        for path in "$HOME/.$kind/skills"/* "$HOME/.$kind/skills"/.[!.]*; do
            [ -L "$path" ] || continue
            _agent_skills_managed_target "$(readlink "$path")" && printf '%s\n' "$path"
        done
    done
}

# Move per-skill links into old managed locations to $1/<dir>-links and print
# "moved-path<TAB>backup-path" for each. skills.sh needs real directories there.
_agent_skills_move_old_links() {
    local backup_dir="$1" kind path
    while IFS= read -r path; do
        [ -n "$path" ] || continue
        kind="${path#"$HOME"/.}"
        kind="${kind%%/*}"
        mkdir -p "$backup_dir/$kind-links" || return 1
        mv -- "$path" "$backup_dir/$kind-links/" || return 1
        printf '%s\t%s\n' "$path" "$backup_dir/$kind-links/${path##*/}"
    done <<< "$(_agent_skills_old_links)"
}

# Undo _agent_skills_move_old_links ($2) after a failed or interrupted
# install. Anything skills.sh already wrote in a link's place is a partial copy
# of upstream content; it moves to $1/partial/ so the old link can go back.
_agent_skills_restore_links() {
    local backup_dir="$1" moved backup partial
    while IFS=$'\t' read -r moved backup; do
        if [ -z "$moved" ] || { [ ! -e "$backup" ] && [ ! -L "$backup" ]; }; then
            continue
        fi
        if [ -e "$moved" ] || [ -L "$moved" ]; then
            partial="$backup_dir/partial/${moved#"$HOME"/}"
            if ! mkdir -p "${partial%/*}" || ! mv -- "$moved" "$partial"; then
                echo "Left $backup in place; could not move $moved aside." >&2
                continue
            fi
        fi
        mv -- "$backup" "$moved"
    done <<< "$2"
    rmdir "$backup_dir"/*-links "$backup_dir" 2>/dev/null
    return 0
}

# Move the 5f71da0 clone aside once nothing links into it any more. A clone
# with another origin is reported and left alone; it never forces a reinstall.
_agent_skills_retire_old_clone() {
    local backup_dir="$1" clone_dir origin path
    clone_dir="$(_agent_skills_old_clone_dir)"
    [ -e "$clone_dir" ] || return 0
    origin=$(git -C "$clone_dir" remote get-url origin 2>/dev/null)
    case "$origin" in
        *github.com[:/]luckycold/agent-skills | *github.com[:/]luckycold/agent-skills.git | \
            *github.com[:/]luckycold/agent-skills/ | *github.com[:/]luckycold/agent-skills.git/) ;;
        *)
            echo "Leaving $clone_dir in place: it is not a luckycold/agent-skills clone (origin: ${origin:-none}). Remove it by hand if it is unused."
            return 0 ;;
    esac
    for path in "$HOME"/.agents/skills/* "$HOME"/.claude/skills/*; do
        [ -L "$path" ] || continue
        case "$(readlink -f -- "$path")" in
            "$(readlink -f -- "$clone_dir")"/*)
                echo "Keeping $clone_dir: $path still links into it." >&2
                return 0 ;;
        esac
    done
    mkdir -p "$backup_dir" || return 1
    mv -- "$clone_dir" "$backup_dir/agent-skills-clone" || return 1
    echo "Moved the old agent-skills git clone to $backup_dir/agent-skills-clone"
}

# Refuse layouts where skills.sh would write into a git checkout: a folded
# ~/.agents or ~/.claude (a link into the dotfiles tree, left by a plain
# `stow common` on a host without them), or a clone at ~/.agents (the box).
_agent_skills_check_home() {
    local dotfiles_real dir real top
    if [ -L "$HOME/.agents/skills" ]; then
        echo "update-agent-skills: ~/.agents/skills is a link ($(readlink "$HOME/.agents/skills")); move it aside first." >&2
        return 1
    fi
    dotfiles_real=$(cd "$(_dotfiles_dir)" 2>/dev/null && pwd -P)
    for dir in .agents .claude; do
        real=$(cd "$HOME/$dir" 2>/dev/null && pwd -P) || continue
        case "$real" in
            "$dotfiles_real" | "$dotfiles_real"/*)
                [ -n "$dotfiles_real" ] || continue
                echo "update-agent-skills: ~/$dir resolves into the dotfiles checkout ($real); skills.sh would write into it." >&2
                echo "  Unfold it: rm ~/$dir && mkdir ~/$dir && (cd \"$(_dotfiles_dir)\" && stow -R -t ~ common), then re-run." >&2
                return 1 ;;
        esac
    done
    top=$(git -C "$HOME/.agents" rev-parse --show-toplevel 2>/dev/null) || return 0
    [ "$top" = "$(cd "$HOME/.agents" && pwd -P)" ] || return 0
    echo "update-agent-skills: ~/.agents is a git checkout; skills.sh would write into it." >&2
    echo "  Migrate once: mv ~/.agents ~/.agents.pre-skills-sh && mkdir ~/.agents &&" >&2
    echo "    (cd \"$(_dotfiles_dir)\" && stow -R -t ~ common) && init-env-secrets --all && update-agent-skills" >&2
    echo "  (scoped agents: render only their authorized selector instead of --all)." >&2
    return 1
}

# Hold the updater lock until the calling subshell exits: flock where it
# exists, otherwise (macOS) an atomic mkdir lock that is reclaimed when the
# process that took it is gone.
_agent_skills_take_lock() {
    local lock="$1" waited=0 owner
    if command -v flock >/dev/null 2>&1; then
        exec 9>>"$lock" || return 1
        flock -w 300 9 && return 0
    else
        until mkdir "$lock.d" 2>/dev/null; do
            owner=$(cat "$lock.d/pid" 2>/dev/null)
            if [ -n "$owner" ] && ! kill -0 "$owner" 2>/dev/null; then
                rm -rf "$lock.d"
                continue
            fi
            if [ "$waited" -ge 300 ]; then
                echo "update-agent-skills: another refresh is still running." >&2
                return 1
            fi
            sleep 1
            waited=$((waited + 1))
        done
        echo "${BASHPID:-$$}" >"$lock.d/pid"
        # shellcheck disable=SC2064 # expand the path now
        trap "rm -rf '$lock.d'" EXIT
        return 0
    fi
    echo "update-agent-skills: another refresh is still running." >&2
    return 1
}

# Upstream commit for $1 (default: the personal source), or nothing when it
# cannot be checked.
_agent_skills_remote_head() {
    local source repo_url
    source="${1:-$(_agent_skills_source)}"
    case "$source" in
        */*) repo_url="https://github.com/$source.git" ;;
        *) return 0 ;;
    esac
    if command -v timeout >/dev/null 2>&1; then
        GIT_TERMINAL_PROMPT=0 timeout 30s git ls-remote "$repo_url" HEAD 2>/dev/null | cut -f1
    else
        GIT_TERMINAL_PROMPT=0 git ls-remote "$repo_url" HEAD 2>/dev/null | cut -f1
    fi
}

# Print "source<TAB>head" for every configured source. head is empty when
# GitHub cannot be reached for that source.
_agent_skills_remote_heads() {
    local source
    while IFS= read -r source; do
        [ -n "$source" ] || continue
        printf '%s\t%s\n' "$source" "$(_agent_skills_remote_head "$source")"
    done <<< "$(_agent_skills_sources)"
}

# Skill directory names in a GitHub source at optional commit $2.
_agent_skills_source_skill_names() {
    local source="$1" head="${2-}" tmp repo_url skill_dir
    case "$source" in
        */*) repo_url="https://github.com/$source.git" ;;
        *) return 1 ;;
    esac
    tmp=$(mktemp -d) || return 1
    if [ -n "$head" ]; then
        if ! git clone --quiet --no-checkout "$repo_url" "$tmp/repo" ||
            ! git -C "$tmp/repo" checkout --quiet "$head"; then
            rm -rf "$tmp"
            return 1
        fi
    elif ! git clone --quiet --depth 1 "$repo_url" "$tmp/repo"; then
        rm -rf "$tmp"
        return 1
    fi
    for skill_dir in "$tmp/repo/skills"/*/; do
        [ -f "${skill_dir}SKILL.md" ] || continue
        basename "$skill_dir"
    done
    rm -rf "$tmp"
}

# Fail when two configured sources share a skill slug, or when a configured
# slug is already installed from a different lock source.
_agent_skills_check_collisions() {
    local heads="$1" source head name existing
    local names_file lock_file source_names
    names_file=$(mktemp) || return 1
    lock_file="$(_agent_skills_lock_file)"

    while IFS=$'\t' read -r source head; do
        [ -n "$source" ] || continue
        source_names=$(mktemp) || {
            rm -f "$names_file"
            return 1
        }
        if ! _agent_skills_source_skill_names "$source" "$head" >"$source_names"; then
            echo "update-agent-skills: could not list skills in $source." >&2
            rm -f "$names_file" "$source_names"
            return 1
        fi
        while IFS= read -r name; do
            [ -n "$name" ] || continue
            printf '%s\t%s\n' "$name" "$source"
        done < "$source_names" >> "$names_file"
        rm -f "$source_names"
    done <<< "$heads"

    if awk -F '\t' '
        { if (seen[$1] && seen[$1] != $2) { print $1 "\t" seen[$1] "\t" $2; bad=1 } else seen[$1]=$2 }
        END { exit bad+0 }
    ' "$names_file" >"$names_file.dups"; then
        :
    else
        echo "update-agent-skills: skill slug collision across configured sources:" >&2
        while IFS=$'\t' read -r name existing source; do
            echo "  $name is in both $existing and $source" >&2
        done < "$names_file.dups"
        rm -f "$names_file" "$names_file.dups"
        return 1
    fi
    rm -f "$names_file.dups"

    if [ -f "$lock_file" ] && command -v node >/dev/null 2>&1; then
        # shellcheck disable=SC2016 # JavaScript template literals, not shell
        if ! PATH="${_AGENT_SKILLS_NODE_PATH:-$PATH}" node -e '
const fs = require("fs");
const [lockPath, namesPath] = process.argv.slice(1);
let locked = {};
try { locked = JSON.parse(fs.readFileSync(lockPath, "utf8")).skills || {}; } catch {}
const wanted = fs.readFileSync(namesPath, "utf8").trim().split("\n").filter(Boolean);
let bad = false;
for (const line of wanted) {
  const [name, source] = line.split("\t");
  const entry = locked[name];
  if (entry && entry.source && entry.source !== source) {
    console.error(`update-agent-skills: ${name} is already installed from ${entry.source}, not ${source}`);
    bad = true;
  }
}
process.exit(bad ? 1 : 0);' "$lock_file" "$names_file"; then
            rm -f "$names_file"
            return 1
        fi
    fi
    rm -f "$names_file"
}

# Stamp of the last complete sync: CLI version, then each source, its
# upstream commit, and the skills installed from it.
_agent_skills_stamp_file() {
    printf '%s\n' "$(_agent_skills_state_dir)/last-sync"
}

# Existing extra Claude Code profile directories. Unmatched globs and files
# such as ~/.claude.json are skipped; missing profiles are never created.
_agent_skills_extra_claude_dirs() {
    local profile
    for profile in "$HOME"/.claude_*; do
        [ -d "$profile" ] || continue
        printf '%s\n' "$profile"
    done
}

# Skill names currently in the shared store, plus any default Claude links
# that still resolve to a real ~/.agents/skills/<skill> directory.
_agent_skills_installed_names() {
    local skill_dir name path
    if [ -d "$HOME/.agents/skills" ] && [ ! -L "$HOME/.agents/skills" ]; then
        for skill_dir in "$HOME/.agents/skills"/*/; do
            [ -d "$skill_dir" ] || continue
            name="${skill_dir%/}"
            name="${name##*/}"
            [ -L "$HOME/.agents/skills/$name" ] && continue
            [ -f "$HOME/.agents/skills/$name/SKILL.md" ] || continue
            printf '%s\n' "$name"
        done
    fi
    if [ -d "$HOME/.claude/skills" ]; then
        for path in "$HOME/.claude/skills"/*; do
            [ -e "$path" ] || continue
            name="${path##*/}"
            [ -f "$HOME/.agents/skills/$name/SKILL.md" ] || continue
            [ -L "$HOME/.agents/skills/$name" ] && continue
            printf '%s\n' "$name"
        done
    fi
}

# Skill name when $1 is a compatibility symlink into the shared store.
_agent_skills_shared_store_link_name() {
    local link="$1" target name
    [ -L "$link" ] || return 1
    target=$(readlink "$link") || return 1
    case "$target" in
        ../../.agents/skills/*)
            name="${target#../../.agents/skills/}"
            ;;
        "$HOME/.agents/skills/"*)
            name="${target#"$HOME/.agents/skills/"}"
            ;;
        *)
            return 1
            ;;
    esac
    name="${name%/}"
    [ -n "$name" ] || return 1
    case "$name" in
        */* | . | ..) return 1 ;;
    esac
    printf '%s\n' "$name"
}

# Mirror per-skill compatibility links into existing $HOME/.claude_*/skills
# directories. Leaves synced/, .trash/, and any non-symlink or foreign-target
# entry untouched. Runs even when the upstream stamp is current so a newly
# created profile is linked on the next update-agent-skills run.
_agent_skills_sync_extra_claude_links() {
    local profile skills_dir name dest want names linked=0 removed=0
    names="$(_agent_skills_installed_names | sort -u)"

    while IFS= read -r profile; do
        [ -n "$profile" ] || continue
        skills_dir="$profile/skills"
        if [ -L "$skills_dir" ]; then
            echo "update-agent-skills: skipping $skills_dir because it is a symlink." >&2
            continue
        fi
        if [ -e "$skills_dir" ] && [ ! -d "$skills_dir" ]; then
            echo "update-agent-skills: skipping $skills_dir because it is not a directory." >&2
            continue
        fi
        mkdir -p "$skills_dir" || return 1

        while IFS= read -r name; do
            [ -n "$name" ] || continue
            dest="$skills_dir/$name"
            want="../../.agents/skills/$name"
            if [ -L "$dest" ] || [ -e "$dest" ]; then
                continue
            fi
            ln -s -- "$want" "$dest" || return 1
            linked=$((linked + 1))
        done <<< "$names"

        for dest in "$skills_dir"/* "$skills_dir"/.[!.]*; do
            name="$(_agent_skills_shared_store_link_name "$dest")" || continue
            if [ -f "$HOME/.agents/skills/$name/SKILL.md" ] && [ ! -L "$HOME/.agents/skills/$name" ]; then
                continue
            fi
            unlink "$dest" || return 1
            removed=$((removed + 1))
        done
    done <<< "$(_agent_skills_extra_claude_dirs)"

    if [ "$linked" -gt 0 ] || [ "$removed" -gt 0 ]; then
        echo "Mirrored agent skills into extra Claude profile directories ($linked linked, $removed retired)."
    fi
}

# Head recorded for $1 in the "source<TAB>head" list $2.
_agent_skills_head_for() {
    local want="$1" source head
    while IFS=$'\t' read -r source head; do
        [ "$source" = "$want" ] || continue
        printf '%s\n' "$head"
        return 0
    done <<< "$2"
}

# Succeeds when the last complete sync is still in place: same sources and CLI,
# the same upstream commit for each source whose head is known in $1 (heads
# are not compared when GitHub could not be reached), every skill it installed
# still a real directory, and no links left from an older layout. Then no
# network install is needed. Extra $HOME/.claude_* skill links are repaired by
# _agent_skills_sync_extra_claude_links even when this check succeeds.
_agent_skills_current() {
    local heads="$1" stamp key value name source head want_cli
    local stamp_sources want_sources current_source=""
    stamp="$(_agent_skills_stamp_file)"
    want_cli="${AGENT_SKILLS_CLI_VERSION:-$_AGENT_SKILLS_CLI_PIN}"
    [ -f "$stamp" ] && [ -f "$(_agent_skills_lock_file)" ] || return 1
    [ -z "$(_agent_skills_old_links)" ] || return 1
    grep -q '^cli ' "$stamp" || return 1
    grep -q '^skill ' "$stamp" || return 1
    stamp_sources=$(awk '$1 == "source" { print $2 }' "$stamp" | sort)
    want_sources=$(_agent_skills_sources | sort)
    [ "$stamp_sources" = "$want_sources" ] || return 1
    while read -r key value; do
        case "$key" in
            source) current_source="$value" ;;
            head)
                head="$(_agent_skills_head_for "$current_source" "$heads")"
                [ -z "$head" ] || [ "$value" = "$head" ] || return 1
                ;;
            cli) [ "$value" = "$want_cli" ] || return 1 ;;
            skill)
                name="$value"
                [ -f "$HOME/.agents/skills/$name/SKILL.md" ] && [ ! -L "$HOME/.agents/skills/$name" ] || return 1
                if [ -d "$HOME/.claude" ]; then
                    [ -f "$HOME/.claude/skills/$name/SKILL.md" ] || return 1
                fi
                ;;
        esac
    done < "$stamp"
}

# Read the CLI's --json result ($1) for source $2 and the lock file; print
# "installed <name>" and "retired <name>" (locked for this source, no longer
# upstream). Fails if any skill failed to install.
_agent_skills_classify() {
    # shellcheck disable=SC2016 # JavaScript template literals, not shell
    PATH="$_AGENT_SKILLS_NODE_PATH" node -e '
const fs = require("fs");
const [jsonPath, lockPath, source] = process.argv.slice(1);
const text = fs.readFileSync(jsonPath, "utf8");
const results = JSON.parse(text.slice(text.indexOf("[")));
let ok = results.length > 0;
const installed = new Set();
for (const r of results) {
  if (r.status === "installed" && r.source === source) installed.add(r.name);
  else { ok = false; console.error(`skills.sh: ${r.name || "?"}: ${r.status} ${r.error || ""}`); }
}
let locked = {};
try { locked = JSON.parse(fs.readFileSync(lockPath, "utf8")).skills || {}; } catch {}
for (const n of [...installed].sort()) console.log(`installed ${n}`);
for (const n of Object.keys(locked).sort())
  if (locked[n].source === source && !installed.has(n)) console.log(`retired ${n}`);
process.exit(ok ? 0 : 1);' "$1" "$(_agent_skills_lock_file)" "$2"
}

# Exit status of update-agent-skills when Node.js is unavailable: a skipped
# refresh (installed skills kept), which callers report without failing.
_AGENT_SKILLS_NO_NODE=69

# Install or refresh portable skills through skills.sh. Idempotent: a run
# with nothing new upstream checks each remote and prints one line.
update-agent-skills() (
    local source state_dir backup_dir heads moved="" classes kind name status=0
    local head current_summary="" installed_total=0 reached=0
    local -a retired=() agent_args=()
    local agent
    state_dir="$(_agent_skills_state_dir)"
    backup_dir="$state_dir/replaced-$(date +%Y%m%d-%H%M%S)"

    mkdir -p "$state_dir" || exit 1
    # One updater at a time (startup job vs update-dotfiles), before any change.
    _agent_skills_take_lock "$state_dir/update.lock" || exit 1

    _remove_legacy_agent_skills_link \
        "$HOME/.agents/skills" "dotfiles/common/.agents/skills" || exit 1
    _remove_legacy_agent_skills_link \
        "$HOME/.claude/skills" "dotfiles/common/.claude/skills" || exit 1
    _agent_skills_check_home || exit 1

    if [ "$(_agent_skills_source)" = "$(_agent_tstack_source)" ]; then
        echo "update-agent-skills: configured skill sources must be distinct ($(_agent_skills_source))." >&2
        exit 1
    fi

    # Local extra-profile mirroring does not need Node or a new upstream commit.
    _agent_skills_sync_extra_claude_links || exit 1

    heads="$(_agent_skills_remote_heads)"
    if _agent_skills_current "$heads"; then
        while IFS=$'\t' read -r source head; do
            [ -n "$source" ] || continue
            if [ -n "$head" ]; then
                reached=1
                current_summary="${current_summary:+$current_summary, }$source@${head:0:7}"
            fi
        done <<< "$heads"
        if [ "$reached" -eq 1 ]; then
            echo "Agent skills are current ($current_summary)."
        else
            echo "Could not reach skill sources; keeping the installed agent skills."
        fi
        exit 0
    fi

    _AGENT_SKILLS_NODE_PATH="$(_agent_skills_node_path)" || exit "$_AGENT_SKILLS_NO_NODE"

    if ! _agent_skills_check_collisions "$heads"; then
        exit 1
    fi

    for agent in $(_agent_skills_cli_agents); do
        agent_args+=(--agent "$agent")
    done

    # Put old links back if the install is interrupted; the startup job's
    # timeout sends TERM to the whole process group.
    trap '_agent_skills_restore_links "$backup_dir" "$moved"; exit 143' TERM INT HUP
    moved="$(_agent_skills_move_old_links "$backup_dir")" || {
        _agent_skills_restore_links "$backup_dir" "$moved"
        exit 1
    }
    [ -n "$moved" ] && echo "Moved $(wc -l <<< "$moved") old skill links to $backup_dir"

    : >"$state_dir/last-add.log"
    {
        printf 'cli %s\n' "${AGENT_SKILLS_CLI_VERSION:-$_AGENT_SKILLS_CLI_PIN}"
    } >"$state_dir/last-sync.tmp"

    while IFS=$'\t' read -r source head; do
        [ -n "$source" ] || continue
        retired=()
        # Install the commit just checked, so the stamp names what is on disk.
        echo "Installing agent skills from $source${head:+@${head:0:7}} with skills.sh..."
        if ! _run_agent_skills_cli add "$source${head:+#$head}" --skill '*' --global --yes --json \
            "${agent_args[@]}" \
            >"$state_dir/last-add.json" 2>>"$state_dir/last-add.log" ||
            ! classes="$(_agent_skills_classify "$state_dir/last-add.json" "$source")"; then
            echo "update-agent-skills: skills.sh install failed for $source; see $state_dir/last-add.log" >&2
            tail -n 5 "$state_dir/last-add.log" >&2
            _agent_skills_restore_links "$backup_dir" "$moved"
            rm -f "$state_dir/last-sync.tmp"
            exit 1
        fi

        # Skills deleted upstream: keep a copy, then let skills.sh drop them from
        # the lock file and the Claude links.
        while read -r kind name; do
            [ "$kind" = retired ] || continue
            retired+=("$name")
            if [ -d "$HOME/.agents/skills/$name" ] && [ ! -L "$HOME/.agents/skills/$name" ]; then
                mkdir -p "$backup_dir/retired" && mv -- "$HOME/.agents/skills/$name" "$backup_dir/retired/" || status=1
            fi
        done <<< "$classes"
        if [ "${#retired[@]}" -gt 0 ]; then
            if _run_agent_skills_cli remove --global --yes "${retired[@]}" >>"$state_dir/last-add.log" 2>&1; then
                echo "Retired skills no longer in $source: ${retired[*]} (copies in $backup_dir/retired)"
            else
                echo "update-agent-skills: could not retire ${retired[*]}; see $state_dir/last-add.log" >&2
                status=1
            fi
        fi

        {
            printf 'source %s\nhead %s\n' "$source" "$head"
            sed -n 's/^installed /skill /p' <<< "$classes"
        } >>"$state_dir/last-sync.tmp"
        installed_total=$((installed_total + $(grep -c '^installed ' <<< "$classes")))
        echo "Installed $(grep -c '^installed ' <<< "$classes") agent skills from $source${head:+@${head:0:7}}."
    done <<< "$heads"

    trap - TERM INT HUP

    _agent_skills_retire_old_clone "$backup_dir" || status=1
    _agent_skills_sync_extra_claude_links || status=1

    # Stamp only a clean sync, so anything left undone is retried next run.
    if [ "$status" -eq 0 ]; then
        mv -f "$state_dir/last-sync.tmp" "$(_agent_skills_stamp_file)"
    else
        rm -f "$state_dir/last-sync.tmp" "$(_agent_skills_stamp_file)"
    fi

    echo "Installed $installed_total agent skills from $(_agent_skills_sources | paste -sd, -)."
    exit "$status"
)

# Bound background refreshes so they cannot run indefinitely.
# Keep the manual update-agent-skills command unchanged.
_dotfiles_auto_update_agent_skills() {
    [ "${AGENT_SKILLS_AUTO_UPDATE:-1}" = 1 ] || return 0

    local timeout_cmd
    if command -v timeout >/dev/null 2>&1; then
        timeout_cmd=timeout
    elif command -v gtimeout >/dev/null 2>&1; then
        timeout_cmd=gtimeout
    else
        echo "Skipping automatic agent skill refresh: timeout or gtimeout is required." >&2
        return 0
    fi

    # Pass only the required functions and settings (including unexported
    # AGENT_SKILLS_* overrides); never source shell startup files here.
    local -a skill_funcs=()
    mapfile -t skill_funcs < <(
        declare -F | awk '$3 ~ /^(_agent_skills_|_run_agent_skills_cli$|_remove_legacy_agent_skills_link$|update-agent-skills$)/ {print $3}'
    )
    "$timeout_cmd" --kill-after=5s 180s env -u BASH_ENV bash --noprofile --norc -c \
        "_AGENT_SKILLS_CLI_PIN=$_AGENT_SKILLS_CLI_PIN
_AGENT_SKILLS_NO_NODE=$_AGENT_SKILLS_NO_NODE
$(declare -p AGENT_SKILLS_CLI_VERSION AGENT_SKILLS_SOURCE AGENT_TSTACK_SOURCE DOTFILES_DIR 2>/dev/null)
$(declare -f _dotfiles_dir "${skill_funcs[@]}")
update-agent-skills"
}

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

    if ! canon=$(cd -- "$repo" && pwd -P); then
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

_dotfiles_realpath() {
    if command -v realpath >/dev/null 2>&1; then
        realpath -m -- "$1"
    else
        python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$1"
    fi
}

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

# Live state directories that the repo adds a few files to (for example
# ~/.grok/AGENTS.md) while tools write their own state there (skills.sh into
# ~/.agents, Claude Code into ~/.claude, mcporter into ~/.mcporter). Create
# them first, so a folding `stow -R` links only the files and never turns the
# whole directory into a link into the checkout.
_dotfiles_live_state_dirs=(.agents .claude .grok .mcporter)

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

# Also detect a linked agent profile when a noninteractive shell loads only
# this file, without loading the agent's startup environment first.
_dotfiles_bulk_secrets_allowed() {
    [ "${DOTFILES_SCOPED_AGENT:-0}" != 1 ] &&
        [ "$(_dotfiles_linked_persona)" != agent ]
}

_dotfiles_refresh_secrets_noninteractive() {
    if ! _dotfiles_bulk_secrets_allowed; then
        echo "Skipping bulk secret refresh for scoped agent; render only an authorized selector manually."
        return 0
    fi
    if ! declare -F init-env-secrets >/dev/null; then
        local secrets_file
        secrets_file="$(_dotfiles_dir)/common/.bashrc.d/secrets.bash"
        # Suppress startup jobs only while sourcing; preserve the caller's guard state.
        # shellcheck disable=SC1090
        [ -f "$secrets_file" ] && _SECRET_AUTO_REFRESH_STARTED=1 source "$secrets_file"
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

# Steps after a fast-forward: restow, secrets, skills. A restow conflict is
# reported but does not skip the other steps.
_dotfiles_post_update_noninteractive() {
    local status=0
    if ! (cd "$(_dotfiles_dir)" && _dotfiles_restow_active); then
        echo "Warning: restow failed; resolve the conflicts above, then run update-dotfiles --yes again." >&2
        status=1
    fi
    (cd "$(_dotfiles_dir)" && _dotfiles_refresh_secrets_noninteractive)
    _dotfiles_update_agent_skills_noninteractive || status=1
    return "$status"
}

# Run the post-update steps from the file on disk, not from the definitions
# this shell loaded before the pull, so an updated updater takes effect at once.
_dotfiles_post_update_from_disk() {
    # shellcheck disable=SC2016 # inner bash expands $1
    env -u BASH_ENV DOTFILES_DIR="$(_dotfiles_dir)" \
        DOTFILES_SCOPED_AGENT="${DOTFILES_SCOPED_AGENT:-0}" \
        DOTFILES_ASSUME_YES=1 \
        bash --noprofile --norc -c "$(declare -p AGENT_SKILLS_CLI_VERSION AGENT_SKILLS_SOURCE AGENT_TSTACK_SOURCE AGENT_SKILLS_AUTO_UPDATE 2>/dev/null)
"'source "$1" && _dotfiles_post_update_noninteractive' \
        bash "$(_dotfiles_dir)/common/.bashrc.d/dotfiles_management.bash"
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
      local secrets_file saved_secret_guard=0
      secrets_file="$dotfiles_dir/common/.bashrc.d/secrets.bash"
      [ -n "${_SECRET_AUTO_REFRESH_STARTED+x}" ] && saved_secret_guard=1
      # shellcheck disable=SC1090
      if [ -f "$secrets_file" ]; then
        _SECRET_AUTO_REFRESH_STARTED=1
        source "$secrets_file"
      fi
      [ "$saved_secret_guard" -eq 0 ] && unset _SECRET_AUTO_REFRESH_STARTED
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

  echo "Profile switch complete."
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

background_dotfiles_check
