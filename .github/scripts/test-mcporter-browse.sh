#!/usr/bin/env bash
# Browse is added to the rendered mcporter registry only when the CLI is installed.
set -euo pipefail

repo_root="${1:-$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)}"
secrets="$repo_root/common/.local/share/dotfiles/secrets.bash"
fragment="$repo_root/common/.mcporter/browse.mcp.json"
template="$repo_root/common/.mcporter/mcporter.template.json"
wrapper="$repo_root/common/.local/bin/mcporter-mcp"

work=$(mktemp -d)
cleanup() {
  rm -rf "$work"
}
trap cleanup EXIT

failures=0
fail() {
  echo "FAIL: $*" >&2
  failures=$((failures + 1))
}
pass() {
  echo "PASS: $*"
}

tools_bin="$work/tools"
mkdir -p "$tools_bin"
for tool in python3 git mktemp chmod mkdir cp rm cat tr ln stat grep dirname basename readlink env sh; do
  tool_path="$(command -v "$tool" || true)"
  if [ -n "$tool_path" ]; then
    ln -s "$tool_path" "$tools_bin/$tool"
  fi
done

export HOME="$work/home"
export DOTFILES_DIR="$repo_root"
export GIT_CONFIG_GLOBAL="$work/gitconfig"
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_SYSTEM=/dev/null
export _SECRET_AUTO_REFRESH_STARTED=1
export _DOTFILES_CHECKED=1
export AGENT_SKILLS_AUTO_UPDATE=0
export DOTFILES_ASSUME_YES=1
unset MCPORTER_SERVERS MCPORTER_CONFIG || true
mkdir -p "$HOME"

# shellcheck disable=SC1090
source "$secrets"

token='Bearer token/with+chars= and spaces'
registry="$work/mcporter.json"

write_registry() {
  REGISTRY="$registry" TOKEN="$token" python3 - <<'PY'
import json
import os

with open(os.environ["REGISTRY"], "w", encoding="utf-8") as handle:
    json.dump(
        {
            "mcpServers": {
                "context7": {
                    "baseUrl": "https://mcp.context7.com/mcp",
                    "headers": {"Authorization": os.environ["TOKEN"]},
                }
            },
            "imports": [],
        },
        handle,
        indent=2,
    )
    handle.write("\n")
PY
}

assert_browse() {
  local expected_command="$1"
  REGISTRY="$registry" TOKEN="$token" EXPECTED="$expected_command" python3 - <<'PY'
import json
import os
import sys

with open(os.environ["REGISTRY"], encoding="utf-8") as handle:
    config = json.load(handle)
servers = config["mcpServers"]
browse = servers.get("browse")
expected = os.environ["EXPECTED"]
if expected == "":
    if "browse" in servers:
        sys.exit("browse server is present")
else:
    if not isinstance(browse, dict):
        sys.exit("browse server is missing")
    if browse.get("command") != expected:
        sys.exit(f"command is {browse.get('command')!r}")
    if browse.get("args") != ["mcp"]:
        sys.exit(f"args are {browse.get('args')!r}")
    if browse.get("lifecycle") != "keep-alive":
        sys.exit("lifecycle is not keep-alive")
    if "tools" in browse or any(str(arg).startswith("--tools") for arg in browse.get("args", [])):
        sys.exit("browse server overrides the CLI tool default")
context7 = servers.get("context7")
if not isinstance(context7, dict) or context7.get("headers", {}).get("Authorization") != os.environ["TOKEN"]:
    sys.exit("context7 entry changed")
if config.get("imports") != []:
    sys.exit("imports changed")
PY
}

sync_browse() {
  _mcporter_sync_browse_server "$registry" "$fragment"
}

install_browse() {
  local path="$1"
  mkdir -p "$(dirname "$path")"
  printf '%s\n' '#!/bin/sh' 'exit 0' >"$path"
  chmod 755 "$path"
}

python3 - "$fragment" "$template" <<'PY'
import json
import pathlib
import sys

fragment = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
entry = fragment["browse"]
if list(fragment) != ["browse"]:
    sys.exit("fragment must define only browse")
if entry.get("command") != "browse" or entry.get("args") != ["mcp"]:
    sys.exit("fragment must run browse mcp with no extra arguments")
if entry.get("lifecycle") != "keep-alive":
    sys.exit("fragment must be keep-alive so mcporter serve exposes it")
if "tools" in entry:
    sys.exit("fragment must not set --tools")
text = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
if "0.0.0.0" in text or "/home/" in text:
    sys.exit("fragment publishes a network bind or a hardcoded home path")
template = json.loads(pathlib.Path(sys.argv[2]).read_text(encoding="utf-8"))
if "browse" in template.get("mcpServers", {}):
    sys.exit("shared mcporter template must not list browse")
PY
pass "tracked browse fragment stays out of the shared template"

for agent_config in \
  "$repo_root/common/.config/opencode/opencode.json" \
  "$repo_root/common/.config/zed/settings.template.json"
do
  if grep -q 'browse' "$agent_config"; then
    fail "agent config mentions browse: $agent_config"
  fi
done
if [ "$failures" -eq 0 ]; then
  pass "OpenCode and Zed configs do not register browse"
fi

write_registry
mkdir -p "$work/empty-bin"
if HOME="$HOME" PATH="$tools_bin" sync_browse | grep -qx 'removed\|unchanged'; then
  :
else
  fail "missing browse CLI did not leave the server unset"
fi
if assert_browse ""; then
  pass "no installed browse CLI means no browse server"
else
  fail "browse server leaked into a host without the CLI"
fi

install_browse "$HOME/.local/bin/browse"
install_browse "$work/path-bin/browse"
added="$(HOME="$HOME" PATH="$work/path-bin:$tools_bin" sync_browse)"
if [ "$added" = "added $HOME/.local/bin/browse" ] && assert_browse "$HOME/.local/bin/browse"; then
  pass "executable \$HOME/.local/bin/browse wins over PATH"
else
  fail "local browse was not selected: $added"
fi
mode=$(stat -c %a "$registry")
if [ "$mode" = "600" ]; then
  pass "rendered registry stays mode 600"
else
  fail "rendered registry mode is $mode"
fi
before=$(cat "$registry")
again="$(HOME="$HOME" PATH="$work/path-bin:$tools_bin" sync_browse)"
after=$(cat "$registry")
if [ "$again" = "unchanged" ] && [ "$before" = "$after" ]; then
  pass "a second sync leaves the registry untouched"
else
  fail "second sync was not idempotent: $again"
fi

touch -d '2020-01-01 00:00:00' "$registry"
stamped=$(stat -c %Y "$registry")
rm -f "$HOME/.local/bin/browse"
added="$(HOME="$HOME" PATH="$work/path-bin:$tools_bin" sync_browse)"
if [ "$added" = "added $work/path-bin/browse" ] && assert_browse "$work/path-bin/browse"; then
  pass "browse on PATH is used when ~/.local/bin/browse is absent"
else
  fail "PATH browse was not selected: $added"
fi
template_ref="$work/stale-template.json"
printf '{}\n' >"$template_ref"
touch -d '2024-06-01 00:00:00' "$template_ref"
if [ "$(stat -c %Y "$registry")" = "$stamped" ] && [ "$template_ref" -nt "$registry" ]; then
  pass "browse sync keeps the registry timestamp used for secret freshness"
else
  fail "browse sync refreshed the registry timestamp"
fi

# Codex: the temporary registry is created mode 0600, including under umask 000.
install_browse "$HOME/.local/bin/browse"
(
  umask 000
  HOME="$HOME" PATH="$work/path-bin:$tools_bin" sync_browse >/dev/null
)
mode=$(stat -c %a "$registry")
if [ "$mode" = "600" ] && [ "$template_ref" -nt "$registry" ] && assert_browse "$HOME/.local/bin/browse"; then
  pass "browse sync keeps mode 600 and the stale timestamp under umask 000"
else
  fail "browse sync under umask 000 left mode $mode"
fi
if compgen -G "$(dirname "$registry")/.mcporter-browse-*" >/dev/null; then
  fail "browse sync left a temporary registry"
else
  pass "browse sync leaves no temporary registry"
fi

# A non-executable file in ~/.local/bin does not count as installed.
rm -f "$work/path-bin/browse"
printf '%s\n' '#!/bin/sh' >"$HOME/.local/bin/browse"
chmod 644 "$HOME/.local/bin/browse"
removed="$(HOME="$HOME" PATH="$tools_bin" sync_browse)"
if [ "$removed" = "removed" ] && assert_browse ""; then
  pass "removing browse drops the server and keeps the other entries"
else
  fail "browse server remained after the CLI was removed: $removed"
fi

# Debian names its xdg-open alternative "browse". That is not OpenCode Browse.
xdg_dir="$work/xdg-utils"
mkdir -p "$xdg_dir"
printf '%s\n' '#!/bin/sh' 'exit 0' >"$xdg_dir/xdg-open"
chmod 755 "$xdg_dir/xdg-open"
ln -s "$xdg_dir/xdg-open" "$xdg_dir/browse"
write_registry
xdg_status="$(HOME="$HOME" PATH="$xdg_dir:$tools_bin" sync_browse)"
if [ "$xdg_status" = "unchanged" ] && assert_browse ""; then
  pass "xdg-open's browse name is not treated as the CLI"
else
  fail "xdg-open browse was registered: $xdg_status"
fi

# init-env-secrets applies the same gate, including when the template render is skipped.
int_repo="$work/repo"
mkdir -p "$int_repo/common/.mcporter" "$work/bin" "$HOME/.mcporter"
python3 - "$int_repo/common/.mcporter/mcporter.template.json" "$token" <<'PY'
import json
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
path.write_text(
    json.dumps(
        {
            "mcpServers": {
                "context7": {
                    "baseUrl": "https://mcp.context7.com/mcp",
                    "headers": {"Authorization": sys.argv[2]},
                }
            },
            "imports": [],
        },
        indent=2,
    )
    + "\n",
    encoding="utf-8",
)
PY
git -C "$int_repo" init -q
git -C "$int_repo" add common/.mcporter/mcporter.template.json
ln -s "$int_repo/common/.mcporter/mcporter.template.json" "$HOME/.mcporter/mcporter.template.json"
ln -s "$fragment" "$HOME/.mcporter/browse.mcp.json"
cat >"$work/bin/pass-cli" <<'EOF'
#!/bin/sh
input=""
output=""
if [ "${1-}" = "inject" ]; then
  shift
fi
while [ "$#" -gt 0 ]; do
  case "$1" in
    -f) shift ;;
    -i)
      input="$2"
      shift 2
      ;;
    -o)
      output="$2"
      shift 2
      ;;
    *)
      printf 'unexpected pass-cli arg: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done
cp "$input" "$output"
EOF
chmod 755 "$work/bin/pass-cli"
install_browse "$HOME/.local/bin/browse"

first_out="$(
  HOME="$HOME" \
    PATH="$work/bin:$tools_bin" \
    DOTFILES_DIR="$int_repo" \
    init-env-secrets --all </dev/null 2>&1
)" || fail "init-env-secrets failed with browse installed: $first_out"
registry="$HOME/.mcporter/mcporter.json"
if [[ "$first_out" == *"Added browse MCP server ($HOME/.local/bin/browse)"* ]] && assert_browse "$HOME/.local/bin/browse"; then
  pass "init-env-secrets adds browse after rendering"
else
  fail "init-env-secrets did not add browse: $first_out"
fi

rm -f "$HOME/.local/bin/browse"
second_out="$(
  HOME="$HOME" \
    PATH="$work/bin:$tools_bin" \
    DOTFILES_DIR="$int_repo" \
    init-env-secrets --all </dev/null 2>&1
)" || fail "init-env-secrets failed after browse was removed: $second_out"
if [[ "$second_out" == *"Skipped (up to date)"* ]] &&
  [[ "$second_out" == *"Removed browse MCP server"* ]] &&
  assert_browse ""; then
  pass "init-env-secrets removes browse even when secret rendering is skipped"
else
  fail "stale render did not drop browse: $second_out"
fi

run_wrapper() {
  local config="$1"
  shift
  OUT="$work/mcporter-args" \
    HOME="$HOME" \
    PATH="$work/bin:$tools_bin" \
    MCPORTER_CONFIG="$config" \
    "$@" \
    "$wrapper"
  cat "$work/mcporter-args"
}

cat >"$work/bin/mcporter" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >"${OUT:?}"
EOF
chmod 755 "$work/bin/mcporter"

install_browse "$HOME/.local/bin/browse"
registry="$work/bridge.json"
write_registry
HOME="$HOME" PATH="$tools_bin" sync_browse >/dev/null
bridge_args="$(run_wrapper "$registry")"
if [ "$bridge_args" = "--config $registry serve --stdio --servers kagi-ken,context7,gh_grep,gitlab,mem0,browse" ]; then
  pass "the bridge adds browse when the registry defines it"
else
  fail "bridge args were: $bridge_args"
fi

bridge_args="$(MCPORTER_SERVERS="kagi-ken" run_wrapper "$registry")"
if [ "$bridge_args" = "--config $registry serve --stdio --servers kagi-ken,browse" ]; then
  pass "an explicit MCPORTER_SERVERS list still includes browse"
else
  fail "explicit server list args were: $bridge_args"
fi

bridge_args="$(MCPORTER_SERVERS="browse,kagi-ken" run_wrapper "$registry")"
if [ "$bridge_args" = "--config $registry serve --stdio --servers browse,kagi-ken" ]; then
  pass "browse is not duplicated when the list already names it"
else
  fail "duplicate browse args were: $bridge_args"
fi

rm -f "$HOME/.local/bin/browse"
HOME="$HOME" PATH="$tools_bin" sync_browse >/dev/null
bridge_args="$(run_wrapper "$registry")"
if [ "$bridge_args" = "--config $registry serve --stdio --servers kagi-ken,context7,gh_grep,gitlab,mem0" ]; then
  pass "the bridge omits browse when the registry does not define it"
else
  fail "bridge without browse args were: $bridge_args"
fi

if [ "$failures" -eq 0 ]; then
  echo "mcporter browse gating checks passed."
else
  echo "$failures mcporter browse gating check(s) failed." >&2
  exit 1
fi
