# Portable agent skills installer (skills.sh).
# Single owner of _agent_skills_* and update-agent-skills.
# Sourced by the update-agent-skills command. Not loaded at shell startup.

if [ -n "${_DOTFILES_AGENT_SKILLS_LIB_LOADED-}" ]; then
    # shellcheck disable=SC2317
    return 0 2>/dev/null || exit 0
fi
_DOTFILES_AGENT_SKILLS_LIB_LOADED=1

# shellcheck disable=SC1091
source "$(builtin cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/common.bash"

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

    # Pass only the required settings (including unexported AGENT_SKILLS_*
    # overrides); never source shell startup files here.
    local share
    share="$(_dotfiles_share_dir)" || return 0
    # shellcheck disable=SC2016 # inner bash expands $1
    "$timeout_cmd" --kill-after=5s 180s env -u BASH_ENV bash --noprofile --norc -c \
        "$(declare -p AGENT_SKILLS_CLI_VERSION AGENT_SKILLS_SOURCE AGENT_TSTACK_SOURCE DOTFILES_DIR 2>/dev/null)
"'source "$1/common.bash" && source "$1/agent-skills.bash" && update-agent-skills' \
        bash "$share"
}

_agent_skills_notify() {
    local summary="$1"
    local body="$2"
    local urgency="${3:-normal}"

    if declare -F _startup_send_refresh_notification >/dev/null; then
        _startup_send_refresh_notification "$summary" "$body" "$urgency"
        return 0
    fi
    if command -v notify-send >/dev/null 2>&1; then
        notify-send -u "$urgency" -i dialog-information "$summary" "$body" >/dev/null 2>&1 || true
    fi
}

# Refresh portable agent skills as part of the background startup job.
# Keep output quiet in the terminal and notify only when content changes
# or the refresh fails.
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
        _agent_skills_notify \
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

    _agent_skills_notify \
        "Agent Skills Refresh Failed" \
        "$failure_body" \
        "critical"
    return 1
}
