# My dotfiles

These are the dotfiles for my system

Canonical repository: [github.com/luckycold/dotfiles](https://github.com/luckycold/dotfiles).

## Requirements

### Recommended

#### For Linux
##### Arch
```bash
sudo pacman -S yay stow git github-cli ghostty neovim lsof oath-toolkit solaar opencode
# yay -S ...
```
##### Debian/Ubuntu
```bash
sudo apt install stow git gh neovim ghostty lsof oathtool solaar opencode
```
##### Fedora
```bash
sudo dnf install stow git gh neovim ghostty lsof oathtool solaar
```

##### Steam on Hyprland (personal profile)

Launch Steam from the application menu using the package-provided
`/usr/share/applications/steam.desktop`. The personal profile provides no
Steam launcher wrapper, desktop-entry override, or autostart.
Use Steam's Accessibility UI Scale slider to adjust the client size.

##### SteamOS

SteamOS is immutable. The SteamOS bootstrap uses per-user Flatpaks and
user-local CLI tools only; it does not invoke `pacman`, `sudo`, or
`steamos-readonly`. From Desktop Mode, clone this repository to `~/dotfiles`
and run:

```bash
./bootstrap/steamos/apply.sh
```

It installs Brave, Proton Pass, Obsidian, ElectronMail, Zed,
Flatseal, and Solaar as per-user Flatpaks. Stow, Neovim, GitHub CLI, Lazygit,
Proton Pass CLI, and OpenCode are installed below `~/.local` (OpenCode uses
`~/.opencode`). Stow comes from Arch's prebuilt package and is extracted into
`~/.local`; no programs are compiled. A user-systemd timer checks for Flatpak
and CLI updates daily. Its `--update` path updates existing user-local tools
and Flatpaks without reapplying Stow packages or re-enabling services. Resilio
is intentionally not managed here. Beeper and Ghostty are not in Flathub, so
they are not installed on SteamOS.

##### Universal Extras
```bash
#Proton Pass CLI
curl -fsSL https://proton.me/download/pass-cli/install.sh | bash
#OpenCode
curl -fsSL https://opencode.ai/install | bash
#MCPorter (preferred when Homebrew is available)
brew install steipete/tap/mcporter
```

With mise and Node.js 24 or newer, install MCPorter with `mise use -g npm:mcporter@latest`. Without mise or Homebrew, use `npm install -g mcporter`.

###### Voxtype
Voxtype is recommended for local voice-to-text, but it is intentionally not
part of any default Stow profile. Opt in manually on Fedora/Nobara KDE systems
with the bootstrap script:

```bash
./bootstrap/voxtype-fedora-kde/apply.sh
```

The script installs the upstream RPM, Fedora runtime/build packages, and
upstream `dotool`; configures `ydotool` as a fallback; writes local-only
Voxtype config; sets hold-to-talk to `F9`; uses the `small.en` Whisper model;
and keeps output in real typing mode rather than clipboard/paste mode. Log out
and back in afterward if this is the first time adding the user to the `input`
group.

If `voxtype setup --download` leaves a too-small or corrupt `small.en` model,
replace it directly:

```bash
rm -f ~/.local/share/voxtype/models/ggml-small.en.bin
curl -L --fail -o ~/.local/share/voxtype/models/ggml-small.en.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small.en.bin
systemctl --user restart voxtype
```

Verify with:

```bash
YDOTOOL_SOCKET=/run/ydotoold/socket voxtype setup check
voxtype config
systemctl --user status voxtype
```

##### Universal Flatpaks
```bash
flatpak install io.github.pwr_solaar.solaar
```

#### For Mac (Mostly for work)
```bash
/usr/bin/ruby -e "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/master/install)"
brew install stow git neovim iterm2 karabiner-elements aerospace lsof opencode
```

##### Caveat for Mac
iTerm2's settings do not support symlinks. Stow the manually selected `mac`
package for its other items, then hard-link the ignored plist separately:

```bash
# Create directories that tools also write state into, so Stow links files
# inside them instead of folding the whole directory into this checkout.
mkdir -p ~/.agents ~/.claude ~/.gemini/config ~/.grok
stow -t ~ common
stow -t ~ mac
ln ~/dotfiles/mac/Library/Preferences/com.googlecode.iterm2.plist ~/Library/Preferences/com.googlecode.iterm2.plist
```


### Minimum
Make sure you have the these installed on your system

#### For Linux
##### Arch
```bash
sudo pacman -S git stow
```
##### Debian
```bash
sudo apt install git stow
```
##### Fedora
```bash
sudo dnf install git stow
```

#### For Mac (Mostly for work)
```bash
/usr/bin/ruby -e "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/master/install)"
brew install stow git
```

## Installation

First, "check out" (the meaning you use in git not "take a look at") the dotfiles repo in your $HOME directory using git.

```bash
cd
git clone git@github.com:luckycold/dotfiles.git
cd dotfiles
```

then use GNU stow to create symlinks

```bash
# Create directories that tools also write state into, so Stow links files
# inside them instead of folding the whole directory into this checkout.
mkdir -p ~/.agents ~/.claude ~/.gemini/config ~/.grok
stow -t ~ common
stow -t ~ personal

# For systems with my exclusive use
# sudo stow -t / root
```

For a headless agent host, use `common` plus `agent` instead:

```bash
mkdir -p ~/.agents ~/.claude ~/.gemini/config ~/.grok
stow -n -t ~ common agent
stow -t ~ common agent
```

See [the agent profile](agent/README.md) for scoped-secret handling and the
desktop-service exceptions. Do not enable the desktop Proton auto-login helper
for this profile.

### Post-stow: Enable systemd user services

On desktop profiles only, after stowing `common`, enable the Proton Pass service.
Skip this section for the headless `agent` profile:

```bash
systemctl --user daemon-reload
systemctl --user enable --now proton-pass-cli-autologin.service
```

This single service handles:
- Auto-login to Proton Pass at startup
- SSH agent bootstrap
- Periodic health checks (every 5 minutes)
- Re-authentication after waking from sleep/hibernate

View logs with:

```bash
journalctl --user -u proton-pass-cli-autologin.service -f
journalctl --user -u proton-pass-cli-ssh-agent.service -f
```

If SSH authentication or Git signing fails, check the services and loaded keys:

```bash
systemctl --user status proton-pass-cli-autologin.service proton-pass-cli-ssh-agent.service
SSH_AUTH_SOCK="$HOME/.ssh/proton-pass-agent.sock" ssh-add -l
```

A socket file alone does not mean the agent is running. If the login service is
stopped, start it with `systemctl --user start proton-pass-cli-autologin.service`.
It uses the stored token to restore the session and start the SSH agent. Wait for
`ssh-add -l` to list the keys before retrying the signed commit; keep Git signing
enabled.

The systemd login uses a Proton Pass agent token stored in the local keyring. Create one from an authenticated interactive `pass-cli` session with access to the vault containing SSH keys, store it, then restart the service.

The desktop notification includes an action to update the relevant keyring secret. Manual fallback:

```bash
~/Applications/proton-pass-web-login
```

The helper prompts for the vault, agent token name, and expiration, then stores the resulting token in the local keyring without printing it.

The above is a bit of a departure from the instructional video for GNU stow. It's basically using the same idea but instead of using `stow .` you can switch between `personal`, `steamos`, and `agent` "profiles" to cleanly and quickly get up and running on any new computer install.

`stow-profile` is home-directory only: it stows `common` plus one home profile and deliberately excludes `root` and any future `*-root` packages. Apply root-target packages explicitly with `sudo stow -t / ...`.

The switch checks the complete Stow plan before changing links and applies it in one invocation. It restows (`stow -R`) `common` and the chosen profile, so links left dangling by files removed from the repo are cleaned up, like `update-dotfiles`' restow. If local files conflict, it aborts without removing the active profile. Back up and reconcile those files before retrying; it never adopts or overwrites them automatically. Desktop switches also report Hyprland configuration errors after reloading.

After switching desktop profiles, refresh generated secret-backed configs:

```bash
init-env-secrets --all
```

For the scoped `agent` profile, skip bulk rendering. Verify the existing scoped
Proton session with `pass-cli info`, set a short `PROTON_PASS_AGENT_REASON`, and
render only an explicitly authorized selector with `init-env-secrets <selector>`.
In non-interactive shells, run `~/.local/bin/init-env-secrets` or load `common/.bashrc.d/secrets.bash` explicitly first.
The manual renderer is unchanged; do not use `--all` on scoped agent hosts.

## Repository layout

The repo is organised as Stow packages plus a few things Stow cannot manage cleanly:

- `common/` - everything shared across machines (shell, editors, terminals, Hyprland, AI tooling, systemd user units). Always stowed.
- `personal/`, `steamos/`, and `agent/` - mutually exclusive home-directory machine/persona profiles. Stow exactly one alongside `common`; `agent` is for scoped, headless hosts. The former `work` profile's Teams, Oneleet, and Betterbird autostart settings are included in `personal`.
- `common/.agents/AGENTS.md` - Luke's canonical cross-agent working agreement. Portable [Agent Skills](https://agentskills.io) live in external repositories: Luke-authored skills in [`luckycold/agent-skills`](https://github.com/luckycold/agent-skills), and Theo's [`t3dotgg/tstack`](https://github.com/t3dotgg/tstack) skills from upstream. Both are installed into `~/.agents/skills`; no skills tree is tracked here. Each harness keeps its required global-instruction entry point.
- `mac/` - macOS-only files (e.g. the iTerm2 plist, which must be hard-linked rather than symlinked).
- `root/` - system files that are safe to manage with `sudo stow -t / root` (target `/`, not `$HOME`).
- `bootstrap/` - host-specific setup that must be *copied* into place (not stowed): SDDM keyring PAM, host audio.
- `.github/` - GitHub Actions (see Automation).

## Secret templates (`init-env-secrets`)

Configs that embed secrets are committed as `*.template.*` files with `{{pass://...}}` placeholders and are rendered into their real counterparts locally. The renderer is `init-env-secrets` (`common/.local/bin/init-env-secrets`). Interactive shells also get a thin `init-env-secrets` function from `common/.bashrc.d/secrets.bash`.

- A template named `foo.template.json` renders to `foo.json`; `bar.template` renders to `bar`.
- `{{pass://...}}` placeholders are resolved with Proton Pass's `pass-cli` (not the unrelated `pass` command).
- Rendered outputs are gitignored and never committed.
- An interactive shell checks stale secrets in a locked background startup job. Skills refresh in that job by default without delaying terminal startup; set `AGENT_SKILLS_AUTO_UPDATE=0` to disable it (see AI coding tooling). No-op runs stay silent; actual content updates and refresh failures raise desktop notifications. `update-dotfiles` and `stow-profile` also support secret refreshes.
- Scoped agents skip automatic bulk secret rendering at startup, during `update-dotfiles`, and when switching profiles. Use only authorized manual selectors; the manual `init-env-secrets` interface is unchanged.

Common commands:

```bash
init-env-secrets --all      # desktop profiles only: render everything non-interactively
init-env-secrets -l         # list templated secrets and their status
init-env-secrets -r         # interactively retry/select and re-render
```

Currently templated secrets include the Zed AI config, the mem0 `environment.d` key, the OpenCode mem0 token, the Linear MCP token, the Kagi session token, and the Music Assistant widget config.

## Shell tooling

`common/.bashrc.d/` holds thin interactive wrappers. The command implementations live in `common/.local/bin/` and `common/.local/share/dotfiles/`. The main user-facing commands:

- `update-dotfiles` - pull the repo, restow the profile, refresh allowed secrets, and reload units; a background check also notifies when the repo is behind. `update-dotfiles --yes` also runs `update-agent-skills`. Scoped agents skip bulk secret rendering. An interactive update offers secret refresh once, during the profile switch.
- `stow-profile` - select `personal`, `steamos`, `agent`, or the manual `mac` package; restow and reload Hyprland/systemd. Secret refresh is offered only when bulk rendering is allowed, never for the scoped `agent` profile.
- If git refuses the checkout for dubious ownership, `update-dotfiles`, `stow-profile`, and `init-env-secrets` explain it and can add that canonical path to `safe.directory` (the prompt defaults to yes; `--yes` adds it; a non-TTY run without `--yes` prints the exact command). They never add `safe.directory '*'`. A git failure is printed on its own and is not reported as "No active secret templates".
- `proton-pass-login` - convenience auth helper.

These commands default to a clone at `~/dotfiles`. Set `DOTFILES_DIR` to use a
different clone location consistently across update, notification, profile,
and secret tooling.

### Mise on immutable systems

On immutable or appliance-style systems such as SteamOS and TrueNAS, keep
developer runtimes out of the base operating system. Install mise and Node in
the current user's home directory instead:

```bash
curl -fsSL https://mise.run | sh
export PATH="$HOME/.local/bin:$PATH"
mise install node@latest
mise reshim
export PATH="$HOME/.local/share/mise/shims:$PATH"
node --version
npm --version
```

After `common` is stowed, `.bashrc` adds the mise shim directory to `PATH` for
both interactive and non-interactive shells. `update-agent-skills` runs the
skills.sh CLI with the first Node.js 22.20+ it finds: on `PATH`, then the node
mise resolves (it also looks for mise in `~/.local/share/agent-tools/bin`), then
a `node@latest` it installs with mise. With neither Node.js nor mise it prints a
hint and leaves the installed skills as they are:

```bash
"${DOTFILES_DIR:-$HOME/dotfiles}/common/.local/bin/update-agent-skills"
# or, after loading the interactive wrapper:
# source "${DOTFILES_DIR:-$HOME/dotfiles}/common/.bashrc.d/dotfiles_management.bash"
# update-agent-skills
```

This setup writes only beneath `~/.local` and does not require Homebrew, a
system package manager, or changes to the immutable root filesystem.

## AI coding tooling

This repo carries a fair amount of agent/LLM configuration:

- `common/.agents/AGENTS.md` - canonical cross-agent instructions and personal-skill routing. Codex, Claude, OpenCode, Antigravity / Gemini CLI (`common/.gemini/GEMINI.md` and `common/.gemini/config/AGENTS.md`), and Grok CLI (`common/.grok/AGENTS.md`) global instruction files resolve directly to it; Antigravity deduplicates symlinks to the same rule file and loads `~/.agents/skills` via `common/.gemini/config/skills.json`, and Grok CLI also loads skills from `~/.claude/skills`. Cursor uses an always-on rule that loads it, `common/.cursor/rules/personal-skill-learning.mdc` (stowed to `~/.cursor/rules`). Cursor reads `.cursor/rules` per project, so that file applies only when `~` is the open workspace; for global coverage, paste a User Rule in Cursor's settings that points at `~/.agents/AGENTS.md`.
- Luke-authored portable skills live only in [`luckycold/agent-skills`](https://github.com/luckycold/agent-skills), not a tracked dotfiles skills tree. `update-agent-skills` also installs Theo's [`t3dotgg/tstack`](https://github.com/t3dotgg/tstack) skills from upstream (`catch-up`, `leaving-pr-comments`, `babysit-pr`, `council`, `file-pr`, `full-send`, `full-stop`, `modernize`, `sol-loop`, `takeover`) with the same official [skills.sh](https://skills.sh/docs/cli) CLI: `skills add <source> --skill '*' --global --yes --agent codex --agent claude-code --agent cursor --agent opencode --agent gemini-cli`. That writes real copies to `~/.agents/skills/<skill>` (read by Codex, Cursor, OpenCode, and Gemini CLI), links `~/.claude/skills/<skill>` to them for Claude Code, mirrors the same per-skill links into any existing extra Claude profile directory (`~/.claude_*/skills/<skill>`), and records them in `~/.agents/.skill-lock.json`. The CLI version is pinned in `common/.local/share/dotfiles/agent-skills.bash` (Renovate proposes bumps; `AGENT_SKILLS_CLI_VERSION` overrides it on one host), and it runs with telemetry off and no prompts. A skill slug shared by two configured sources, or already installed from a different lock source, is refused.
- A run first compares each source's upstream commit (`git ls-remote`) with the last sync in `~/.local/state/agent-skills/last-sync`. When nothing changed and every installed skill is still in place it prints one line and skips the network install; when GitHub cannot be reached it keeps the installed skills and exits 0. Extra Claude profile directories that already exist (`~/.claude_*`, for example `~/.claude_hydra`) still get per-skill links on that run, including a profile created after the last sync. `~/.claude_*/skills` stays a real directory: `synced/`, `.trash/`, and any non-symlink or foreign-target entry are left untouched, and retired shared-store links are removed. Missing `~/.claude_*` directories are never created. Otherwise it installs that exact commit (`<source>#<sha>`); skills deleted upstream are copied aside and removed with `skills remove`. The stamp is written only after a clean run, so anything left undone is retried. Entries from other sources (`cua-driver`, Claude's `synced/` and `.trash/`) stay untouched. Without Node.js it prints a hint and exits 69; `update-dotfiles --yes` and the startup job treat that as a warning, not a failure.
- Hosts still on the old git-clone layout (`~/.local/share/agent-skills` with per-skill links) are migrated on the next run: the links and the clone move to `~/.local/state/agent-skills/replaced-<timestamp>/`, and nothing is deleted. If the install fails or is interrupted (the startup job's timeout), the links are put back and any partial copies move to `replaced-<timestamp>/partial/`. A clone whose origin is not `luckycold/agent-skills` is reported and left alone. A git checkout at `~/.agents`, or a `~/.agents` or `~/.claude` that Stow folded into a link to this checkout, is refused with the commands to fix it.
- Automatic skills refresh runs in the locked background interactive-shell startup job by default, without delaying terminal startup. Set `AGENT_SKILLS_AUTO_UPDATE=0` to disable it. Automatic refresh has a 180-second timeout plus a 5-second kill grace and is skipped if neither `timeout` nor `gtimeout` is available. The manual `update-agent-skills` command does not use that timeout. `update-dotfiles --yes` runs the restow, secret refresh, and `update-agent-skills` from the file it just pulled (in a fresh `bash`), so a changed updater takes effect on the same run. A restow conflict or skills failure is reported with a nonzero exit but neither skips the other steps nor undoes the dotfiles update. There is no timer: refresh happens on interactive shell startup, on `update-dotfiles --yes`, or when an agent runs it at session start. Concurrent runs wait on a lock (`flock`, or a `mkdir` lock where `flock` is missing, as on macOS).
- `common/.agents/private-context.template.md` - Proton Pass reference for private hostnames, domains, topology, and privileged connection values. `init-env-secrets` renders the ignored, mode-`0600` `~/.agents/private-context.md`. Never commit the rendered private-context file. Portable skills use placeholders and load exact values only when needed.

- `common/.config/opencode/opencode.json` - the main [OpenCode](https://opencode.ai) config: automatic compaction/pruning settings and the single local MCPorter aggregate bridge. It defines no default model or custom provider.
- `common/.config/opencode/config.json` - a separate OpenCode config listing only `@mem0/opencode-plugin` and `opencode-scheduler`.
- `common/.config/zed/settings.template.json` - Zed AI config (templated; see Secret templates), connected only to MCPorter.
- `common/.codex/AGENTS.md` - the only tracked Codex file. There is no Codex config template: `~/.codex/config.toml` is host-local and stow, `init-env-secrets`, and `update-dotfiles` never create or modify it (see Universal MCP aggregation).
- `common/.config/music-assistant/config.template.json` - Omarchy Music Assistant widget and local-player config. `init-env-secrets` renders `~/.config/music-assistant/config.json`.
- `common/.mcporter/mcporter.template.json` - the canonical [MCPorter](https://github.com/openclaw/mcporter) MCP registry. It owns all upstream server definitions.
- `common/.local/bin/mcporter-mcp` - the aggregate stdio adapter used by OpenCode, Zed, and any client registered by hand.

### Universal MCP aggregation

MCPorter is the primary MCP config path. Upstream servers are defined once, in `~/.mcporter/mcporter.json` (rendered from `common/.mcporter/mcporter.template.json`), and agents either call them with the `mcporter` CLI (`mcporter list`, `mcporter call <server.tool> key=value`) or connect to the one stdio bridge, `mcporter-mcp`, named `mcporter`. Add, change, or remove servers with `mcporter config add|remove|get|list|doctor` (OAuth with `mcporter config login`), keeping credentials as Proton Pass placeholders in the template. The tracked OpenCode and Zed configs do that. Individual agent configs must not carry direct upstream MCP definitions.

Codex has no tracked config. An existing `~/.codex/config.toml` stays as it is (earlier renders already point at the bridge). On a host without one, register the bridge with `codex mcp add mcporter -- "$HOME/.local/bin/mcporter-mcp"` and keep any further settings local.

Rollout from the old Codex template: pulling this change leaves a dangling `~/.codex/config.template.toml` link where `common` was stowed. `update-dotfiles` and `stow-profile` both restow (`stow -R`), which removes it. A shell still running the older `stow-profile` (`stow -S`) leaves it; remove it with `[ -L ~/.codex/config.template.toml ] && [ ! -e ~/.codex/config.template.toml ] && rm ~/.codex/config.template.toml`. A real `~/.codex/config.template.toml` file (a local override) is no longer rendered and can be deleted by hand. None of this touches `~/.codex/config.toml`; where `~/.codex` was folded into the repo, the file stays ignored at `common/.codex/config.toml`.

`update-dotfiles` keeps mcporter runtime state out of the stow package. A rendered `common/.mcporter/mcporter.json` is moved to `~/dotfiles-local-backups/` (the template stays tracked). When that file is the live registry, it is also kept at `~/.mcporter/mcporter.json` as a regular mode-0600 file, so a host that skips secret rendering still has it. A `~/.mcporter/daemon` symlink, or daemon files that are symlinks into the checkout, is replaced with an empty mode-0700 directory. Key files are left in place; mcporter creates a new `user.key`. Symlinks are outside what `mcporter daemon migrate` repairs. A real directory that is still mode 0755 is a separate step: `mcporter daemon migrate`, then after its transports are finished, `mcporter daemon migrate --stop-legacy --confirmed-drained`. If mcporter reports `Previous daemon exited unexpectedly` after the symlink replacement, the stale metadata was already discarded with the symlink. If that message remains for a real directory, verify the old daemon's transports have exited, then remove `~/.mcporter/daemon/user.json` and `~/.mcporter/daemon/user.sock`.

After stowing `common` on a desktop profile, render the registry and verify it.
Scoped agents must instead render only an authorized registry selector and use
only the upstream services approved for their session:

```bash
init-env-secrets --all
mcporter --config ~/.mcporter/mcporter.json config doctor
mcporter --config ~/.mcporter/mcporter.json list
```

The shared adapter exposes `kagi-ken,context7,gh_grep,gitlab,mem0` by default. Set `MCPORTER_SERVERS` locally to a comma-separated subset or to include work servers (Brokkr, Bridge, NetBox, Gravwell, and the others in the registry). OAuth state stays local under MCPorter's data directory and must not be committed.

On a desktop with Cua Driver installed, include `cua-driver` in the host's `MCPORTER_SERVERS` to expose desktop tools through the same bridge. The driver daemon needs the desktop session environment and explicit approval before attaching to an existing browser profile.

OpenCode Browse is stdio-only (`browse mcp`, no `--tools`, so the CLI default applies) and is omitted from the shared template. `init-env-secrets` (including the run inside `update-dotfiles --yes`) adds a `browse` server to the rendered registry only when this machine has the CLI: `$HOME/.local/bin/browse` if that file is executable, otherwise `browse` on `PATH`. The xdg-utils command of the same name is ignored. The rendered `command` is that absolute path. The same refresh removes the server when the CLI is not installed, so other machines do not list it and do not try to start it. `mcporter-mcp` includes `browse` when the rendered registry has that server, including when `MCPORTER_SERVERS` replaces the default set. Do not register Browse on OpenCode, Claude, Codex, or Zed directly.

The relay stays on `127.0.0.1`. Do not publish it with `browse set hostname 0.0.0.0` or `browse install --remote`. Agent tabs open in the background and do not take focus. `browse show` only brings forward a tab that is already waiting on a handoff. `--readOnly` is not a security boundary: `eval` and `webmcp` still run page JavaScript that can read, change, and navigate the page. A bot challenge goes to Luke through `handoff`; do not solve it or retry it in a loop.

```bash
update-dotfiles --yes
mcporter --config ~/.mcporter/mcporter.json list browse
```

Authenticate OAuth-backed servers with `mcporter --config ~/.mcporter/mcporter.json config login <server>`. This avoids the keep-alive authentication error in MCPorter 0.14.2's direct `auth` command. NetBox uses the upstream Python server through `uvx`, installed with mise, so it does not require Docker access.

### Personal skill self-learning

This repo supports a foreground learning loop through always-on agent instructions. The writable skills are installed externally at `~/.agents/skills` from `luckycold/agent-skills`, not tracked in dotfiles. `t3dotgg/tstack` skills in the same store are third-party and stay read-only. After a verified reusable workflow or correction, an agent updates only skills marked `author: Luke`.

The shared setup deliberately has no background usage counters, automatic stale/archive transitions, or LLM consolidation. Those require runtime-specific hooks and provenance state that standard `SKILL.md` consumers do not expose consistently. Review and version skill changes in the external `luckycold/agent-skills` repository, not in dotfiles; changes remain uncommitted until explicitly requested.

Private operational context is kept out of the portable skill packages. Agents resolve approved exact values from the local Proton Pass-backed private context and must not quote or copy that rendered file into tracked documentation.

## Other systemd user services

`common/.config/autostart/clevis-luks-udisks2.desktop` intentionally disables the distro `clevis-luks-udisks2` desktop autostart. Root disk auto-unlock is handled by the initramfs Clevis hook; the desktop helper is not needed here and fails on this setup because there is no `clevis` user.

## Automation

- **Renovate** (`.github/workflows/renovate.yml`, `.github/renovate-image`, `renovate.json`) keeps the self-hosted Renovate image pin up to date via a custom regex manager, surfacing updates through the dependency dashboard. The workflow authenticates with `GITHUB_TOKEN` (or optional `RENOVATE_TOKEN`) so it can run on GitHub Actions without a Forgejo leftover secret.

## Omarchy Setup Notes

This repo leaves hibernation setup to stock Omarchy. Use Omarchy's own setup and removal commands for hibernation rather than host-specific wrappers or custom `noresume` boot policy.

The one exception is the Thunderbolt eGPU (RX 6600 in the TREBLEET enclosure, behind the OWC Go Dock), which does not survive hibernation. Resuming with it attached reset the machine (`Previous system reset reason [0x08000800]: an uncorrected error caused a data fabric sync flood event`), and a resume that did get through hit an amdgpu/TTM NULL dereference (`ttm_lru_bulk_move_del`) seconds later. Hibernation works without the eGPU. Sandman's idle and lid Sleep request `suspend-then-hibernate` (Sandman writes its timer to `/etc/systemd/sleep.conf.d/90-sandman.conf`), so three drop-ins keep the eGPU out of hibernation:

- `root/etc/systemd/sleep.conf.d/95-egpu-ac.conf` - `HibernateOnACPower=no`, overriding Sandman's `yes`: on dock power, suspend-then-hibernate stays suspended. Also covers docking while suspended.
- `root/etc/systemd/system/systemd-suspend-then-hibernate.service.d/10-egpu-plain-suspend.conf` - if any DRM card's PCI device reports `removable` (only the eGPU does), runs plain `systemd-sleep suspend` instead, so undocking while suspended is safe. The journal logs `Removable GPU … attached; suspending without hibernation`.
- `root/etc/systemd/system/systemd-hibernate.service.d/10-egpu-plain-suspend.conf` - the same check for an explicit `systemctl hibernate` (the Omarchy menu's Hibernate and Sandman's lid Hibernate): with the eGPU attached it suspends instead. Omarchy files are untouched; this overrides systemd's own unit from `/etc`.

Docked suspend still resumes with AMD USB4 display-tunnel failures (`DPIA AUX failed`) even when all monitors use the iGPU. Until that driver path is reliable, `20-thunderbolt-sleep-guard.conf` on all four systemd sleep services skips sleep whenever `/sys/bus/thunderbolt/devices/*/device_name` exists. External Thunderbolt peripherals expose that file; the host controllers and retimers on this machine do not. This deliberately covers manual sleep and hibernation as well as idle/lid requests, and applies to any Thunderbolt peripheral, not just one dock. Undocked sleep remains available. Sandman's lock and display-off timers are unchanged. No polling daemon or resume hook is required.

The older eGPU hibernation drop-ins remain useful if the docked-sleep guard is removed after a driver fix. A matching upstream Sandman change is proposed in [lgse/sandman#14](https://github.com/lgse/sandman/pull/14).

The eGPU is offload-only. [`luckycold/omarchy.egpu`](https://github.com/luckycold/omarchy.egpu) owns `72-egpu-offload-only.rules` and installs it with `extras/install.sh` (staged at `/usr/local/share/egpu/72-egpu-offload-only.rules`, activated at the next boot by `egpu-offload-only-activate.service`). Hyprland never opens the eGPU, so unplugging it cannot abort the compositor. Apps use it through `egpu run`. Monitors cabled to the eGPU's own ports stay dark; cable them to the dock or a laptop expansion card.

- `root/etc/udev/rules.d/73-thunderbolt-runtime-pm.rules` - keeps runtime PM off on the Goshen Ridge dock bridge (`8086:0b26`) and Titan Ridge USB controller (`8086:15f0`).
- `personal/.config/uwsm/env.d/30-aq-gpus` - leaves `AQ_DRM_DEVICES` unset so Aquamarine uses native GPU discovery. Takes effect at the next login.

`60-drm-igpu.rules` is gone: nothing pins `AQ_DRM_DEVICES` to `/dev/dri/igpu` anymore. If that rule is still installed, remove `/etc/udev/rules.d/60-drm-igpu.rules`.

Install or refresh them as real root-owned copies:

```bash
sudo install -Dm 0644 root/etc/systemd/sleep.conf.d/95-egpu-ac.conf /etc/systemd/sleep.conf.d/95-egpu-ac.conf
sudo install -Dm 0644 root/etc/systemd/system/systemd-suspend-then-hibernate.service.d/10-egpu-plain-suspend.conf /etc/systemd/system/systemd-suspend-then-hibernate.service.d/10-egpu-plain-suspend.conf
sudo install -Dm 0644 root/etc/systemd/system/systemd-hibernate.service.d/10-egpu-plain-suspend.conf /etc/systemd/system/systemd-hibernate.service.d/10-egpu-plain-suspend.conf
for kind in suspend suspend-then-hibernate hibernate hybrid-sleep; do
  sudo install -Dm 0644 "root/etc/systemd/system/systemd-$kind.service.d/20-thunderbolt-sleep-guard.conf" "/etc/systemd/system/systemd-$kind.service.d/20-thunderbolt-sleep-guard.conf"
done
sudo systemctl daemon-reload
sudo install -Dm 0644 root/etc/udev/rules.d/73-thunderbolt-runtime-pm.rules /etc/udev/rules.d/73-thunderbolt-runtime-pm.rules
sudo udevadm control --reload
```

The remaining Omarchy-specific pieces are:

- `common/.config/hypr/*.lua` - Omarchy 4 Hyprland overrides (bindings, input, looknfeel, monitors)
- `common/Applications/notion-latest-note` - Super+Shift+O queries the Notion journal on each press and opens the newest entry dated today or earlier. Install the mise-managed `ntn` CLI, run `ntn login`, and put the journal's data source UUID in the local file `~/.config/notion/daily-journal-id`. Authentication stays in the OS keyring; keep the private journal ID out of Git. The journal must have a `Date` property. Use `~/Applications/notion-latest-note --print` to check the selected URL without opening it.
- `bootstrap/windows-notion/` - the Windows counterpart installs Notion CLI through WinGet, guides browser login, saves the selected journal, and creates a desktop shortcut that opens the newest note in the default browser.
- `personal/.config/hyprmoncfg/profiles/` contains starting layouts for Docked and Stand alone. Stow skips this directory because hyprmoncfg rewrites profiles when you adjust scaling. On a new machine, run `mkdir -p ~/.config/hyprmoncfg/profiles && cp -n personal/.config/hyprmoncfg/profiles/* ~/.config/hyprmoncfg/profiles/` from the checkout. Run `hyprmoncfg manage` and `systemctl --user enable --now hyprmoncfgd`. The daemon selects the matching layout when displays connect or disconnect. Super+/ and Super+Alt+/ adjust the focused monitor and save the scale in the active local profile. Super+Shift+/ opens Proton Pass.
- `personal/.config/wluma/config.toml` - wluma auto-brightness for the Framework ALS when undocked. Install extra `iio-sensor-proxy`, install wluma through mise (`github:max-baz/wluma`), install `root/etc/udev/rules.d/90-wluma-backlight.rules`, and enable `wluma.service`. Gamma remains disabled for the laptop so Omarchy nightlight keeps hyprsunset; `capturer = "none"` avoids this compositor's capture bugs. AC idle dimming is disabled.
- The Docked hyprmoncfg profile stops wluma, sets the laptop backlight to 100%, and sets both external monitors to 100% using native `brightnessctl` and `ddcutil` commands. DDC matches manufacturer/model rather than connector or bus number, with a sleep multiplier of 2 for reliable responses. Stand alone starts wluma again. Both profiles call `personal/.local/bin/dock-brightness docked|standalone`: hyprmoncfg runs `exec` directly without a shell, so `;` chains in a profile are passed to the first program as arguments and the rest never runs. Keep multi-step hooks in that script. Profile `exec` fields replace the former laptop-curve helper; standalone learned data remains local.
- `personal/.config/hypr/hypridle.conf` - install extra `hypridle` and enable its packaged service with `systemctl --user enable --now hypridle.service`. Disable Omarchy's duplicate idle service with `omarchy plugin disable omarchy.idle`, and turn off Sandman's Displays off timer (`omarchy-shell lgse.sandman setDisplay 0`). Sandman retains lid and sleep management. Hypridle starts the screensaver at 5 minutes, turns displays off at 10 minutes, and locks at 15 minutes. Its supported command fields ignore windowed Brave wake locks while preserving fullscreen Brave and other application inhibitors; the Stay Awake indicator is also respected. Input restores display power.
- `personal/.config/hypr/autostart.lua` - desktop autostart, including Teams, Betterbird, Brave, Beeper, and T3 Code. In Oneleet, enable Launch Oneleet at login and Start minimized so its own login entry starts it in the tray.
- `root/etc/mkinitcpio.conf.d/zz-clevis.conf` and `root/etc/mkinitcpio.conf.d/clevis_tpm2.conf` - Clevis TPM auto-unlock for the Omarchy initramfs (see [Clevis TPM auto-unlock (Secure Boot)](#clevis-tpm-auto-unlock-secure-boot))
- `personal/.local/bin/tpm-reseal-here` - reseals a Clevis TPM2 slot for the boot setup the laptop is in right now
- `root/etc/cmdline.d/amdgpu-panel-refresh.conf` - `amdgpu.dcdebugmask=0x410` for the Framework internal panel, in the systemd-boot command-line drop-in format
- `root/etc/sddm.conf.d/zz-where-is-my-sddm.conf` and `root/usr/share/sddm/themes/where_is_my_sddm_theme/theme.conf.user` - SDDM theme selection, no autologin, and the matching black-and-white login colors (see [Login screen (SDDM)](#login-screen-sddm))
- `bootstrap/sddm-gnome-keyring/` - root-owned SDDM PAM config that unlocks the GNOME keyring on login (see [Login screen (SDDM)](#login-screen-sddm))
- `bootstrap/philosophia-audio/` - host-specific user-session bootstrap for disabling WirePlumber's headphone-removal media pause behavior on `philosophia`

Apply the personal Omarchy profile like this:

```bash
mkdir -p ~/.agents ~/.claude ~/.gemini/config ~/.grok
stow -t ~ common
stow -t ~ personal
sudo stow -t / root
sudo ./bootstrap/sddm-gnome-keyring/apply.sh
./bootstrap/philosophia-audio/apply.sh
```

`agent-tts` and Kokoro units are intentionally not part of this repo anymore.

### OpenLogi Actions Ring on Hyprland

Tested with OpenLogi 0.9.0 and an MX Master 4 on mixed-scale displays. The native Wayland overlay hit a `wp_viewport` error and used a full CPU core. The `common` package carries two fixes that work together.

- [The systemd user override](common/.config/systemd/user/openlogi-agent.service.d/overlay-xwayland.conf) runs the agent and overlay through XWayland.
- [The Hyprland rule](common/.config/hypr/looknfeel.lua) floats the transparent ring at the pointer. Keep both `pin = true` and `allows_input = true` so hover and clicks reach the popup.

After installing `openlogi-bin` and stowing `common`, apply the settings with the following commands.

```sh
systemctl --user daemon-reload
systemctl --user restart openlogi-agent.service
hyprctl reload
hyprctl configerrors
```

In OpenLogi, bind the haptic panel click to **Actions Ring**. Device bindings stay local in `~/.config/openlogi/config.toml` because it contains device identifiers. Click the panel without moving the mouse, verify that icons highlight on hover, then click the center to dismiss the ring.

### Login screen (SDDM)

As of 2026-12-10 5:57 PM CT, `philosophia` uses SDDM with the `where_is_my_sddm_theme` theme. `sddm.service` is enabled and `greetd.service` is disabled. Omarchy migration `1795834060` switched the machine to greetd and its splash greeter on Dec 8, so a future Omarchy update can do that again.

The GNOME keyring unlocks at login through `pam_gnome_keyring` in `/etc/pam.d/sddm`. Autologin stays off via `zz-where-is-my-sddm.conf`.

Tracked files:

- `root/etc/sddm.conf.d/zz-where-is-my-sddm.conf` - selects `where_is_my_sddm_theme` and leaves the `[Autologin]` user and session empty. Applied with `sudo stow -t / root`.
- `root/usr/share/sddm/themes/where_is_my_sddm_theme/theme.conf.user` - black-and-white theme overlay for `where_is_my_sddm_theme`. Applied with the same root stow.
- `bootstrap/sddm-gnome-keyring/etc/pam.d/sddm` - PAM stack that includes `pam_gnome_keyring`. `sudo ./bootstrap/sddm-gnome-keyring/apply.sh` installs it as a real root-owned `/etc/pam.d/sddm`.

To restore SDDM after an Omarchy change:

```bash
sudo systemctl enable --force sddm.service && sudo systemctl disable greetd.service
```

### Clevis TPM auto-unlock (Secure Boot)

`philosophia` boots systemd-boot with Omarchy's own Secure Boot setup (Setup > Security > Secure Boot, `omarchy-boot-secure`). Omarchy's Root CA is added to the firmware `db` next to the old sbctl keys and the Microsoft certificates. Limine is gone, so the old Limine post hooks (`bootstrap/limine/`) and the Limine kernel command-line drop-in were removed. The panel parameter now lives in `root/etc/cmdline.d/amdgpu-panel-refresh.conf`; `omarchy-boot-sync` skips `#` comment lines there.

The root disk is `/dev/nvme0n1p2` (LUKS2). It is unlocked in the initramfs by the busybox `encrypt` hook from Omarchy's `00-omarchy-hooks.conf`, plus the Clevis hook. Clevis TPM2 is bound to PCR `7` (Secure Boot state). PCR `1,7` is stricter and breaks across firmware-variable changes and hibernation resume. Thunderbolt option ROMs (the eGPU, the OWC Thunderbolt Go Dock) change what PCR 7 measures, so there is one Clevis PCR 7 slot for each boot setup:

| LUKS slot | Use |
|---|---|
| 0 | Passphrase. Always the fallback. |
| 1 | TPM2 PCR 7, booting with the eGPU attached |
| 2 | TPM2 PCR 7, Thunderbolt Go Dock attached (undocked boots measure the same) |
| 3 | Spare TPM2 slot |

Packages: `clevis`, `tpm2-tools`, `mkinitcpio-clevis-hook`.

Tracked files:

- `root/etc/mkinitcpio.conf.d/zz-clevis.conf` - puts `clevis` right before `encrypt` when HOOKS don't already have it. It only adds to the baseline that `00-omarchy-hooks.conf` sets. The old custom `omarchy_hooks.conf` that replaced the whole HOOKS line is gone: it listed `btrfs-overlayfs` from the removed Limine package, and it left out `omarchy-restore`.
- `root/etc/mkinitcpio.conf.d/clevis_tpm2.conf` - adds `tpm2_startauthsession`, `tpm2_policypcr`, `tpm2_getcap` and `tpm2_pcrread` to BINARIES. Clevis 24+ needs them to unseal PCR-bound objects, and `mkinitcpio-clevis-hook` 1.0-6 doesn't bundle them.
- `personal/.local/bin/tpm-reseal-here` - tries every Clevis TPM2 slot. If none unseals for the current boot setup, it regenerates the first TPM slot that isn't listed in `/var/lib/tpm-reseal/used-slots` (currently `1` and `2`), then records it there. `--slot N` picks the slot yourself.

**Root access.** Root commands use Luke's fingerprint through the Omarchy floating terminal. See the skill `omarchy-sudo-fingerprint-prompt`. `tpm-reseal-here` re-runs itself with `sudo`.

#### Fresh install

```bash
sudo pacman -S --needed clevis tpm2-tools mkinitcpio-clevis-hook
sudo install -Dm 0644 root/etc/mkinitcpio.conf.d/zz-clevis.conf /etc/mkinitcpio.conf.d/zz-clevis.conf
sudo install -Dm 0644 root/etc/mkinitcpio.conf.d/clevis_tpm2.conf /etc/mkinitcpio.conf.d/clevis_tpm2.conf

# Once per boot setup, booted in that setup (plain/dock, then eGPU):
sudo clevis luks bind -d /dev/nvme0n1p2 tpm2 '{"pcr_bank":"sha256","pcr_ids":"7"}'

sudo omarchy-boot-rebuild
```

Before binding, check that the passphrase works: `sudo cryptsetup open --test-passphrase --verbose /dev/nvme0n1p2`. Never remove the passphrase slot. A Clevis slot is an extra unlock path, never the only way in.

#### After a firmware update, a Secure Boot key change, or a new boot setup

Any firmware `db` write changes PCR 7, and so does a new attached Thunderbolt device that loads an option ROM. If a boot asks for the passphrase:

1. Unlock with the passphrase and log in.
2. Run `tpm-reseal-here`. If a slot already unseals for this setup, it says so and does nothing. Otherwise it asks for the disk passphrase and reseals a spare slot for this setup. Use `tpm-reseal-here --slot N` to choose the slot.
3. Cold boot in the same setup and check that it unlocks without the passphrase.

Only rebind after booting through the final intended boot path.

#### Verify

```bash
sudo clevis luks list -d /dev/nvme0n1p2
sudo omarchy-boot-secure status
lsinitcpio /boot/omarchy-*/*/initramfs.img | grep -E 'hooks/(clevis|encrypt)$'
```

The initramfs listing should show both `clevis` and `encrypt`.

#### Notes

- Omarchy owns `/etc/initcpio/post/sbctl` (its sbctl guard). Never put an override there.
- With Secure Boot on, the kernel runs with `lockdown=integrity`, which blocks unsigned or third-party-signed DKMS modules. `evdi-dkms` (DisplayLink) was removed for that reason.
- The passphrase in slot 0 is always the fallback.
- Don't change firmware keys, `BootOrder` or `BootNext` to work around an unlock problem.

If you are moving an already-tuned machine under Stow management instead of setting up a fresh install, use `--adopt` once for the profiles that already exist on disk:

```bash
stow --adopt -t ~ personal
sudo stow --adopt -t / root
```

What this covers:

- stow the SDDM theme overlay and disable autologin after TPM disk unlock
- install the SDDM PAM configuration that hooks GNOME keyring into login
- disable WirePlumber's MPRIS pause-on-output-removal behavior on `philosophia`

What is still a manual post-install step:

- if TPM/Clevis auto-unlock stops working after reinstall or after boot-chain changes, run `tpm-reseal-here` after the first successful boot with the passphrase (see [Clevis TPM auto-unlock (Secure Boot)](#clevis-tpm-auto-unlock-secure-boot))

Useful verification commands after reboot:

```bash
cat /proc/cmdline
swapon --show
cat /sys/power/state /sys/power/disk
busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanHibernate
systemctl hibernate
```

Important note for `root/` files:

- `root/` is now reserved for files that are safe to manage directly with Stow
- the SDDM theme overlay and autologin override live under `root/` and are applied with `sudo stow -t / root`
- the SDDM PAM login file lives under `bootstrap/sddm-gnome-keyring/` so it is installed as a real root-owned file under `/etc/pam.d`
- SDDM PAM files are copied into `/etc` as real root-owned files because symlinks into `/home` are not reliable for login-time PAM configuration

### Memory pressure and recovery

The `common/` and `root/` settings are shared across Linux hosts, including praxis and philosophia. The system settings take effect when the `root` package is applied or the files are installed as root-owned copies.

- `root/etc/sysctl.d/90-sysrq.conf` enables Magic SysRq, including Alt+SysRq+F/M/T via Proxmox `qm sendkey`.
- `root/etc/systemd/zram-generator.conf.d/95-zram-size.conf` caps zram at half of RAM or 8 GiB, whichever is smaller. It overrides Omarchy's `90-omarchy.conf` and keeps disk swap as lower-priority overflow.
- `root/etc/systemd/coredump.conf.d/50-cap.conf` caps individual coredump processing and storage at 2 GiB, with 3 GiB for stored dumps and 10 GiB of free disk space as cleanup targets.
- `common/.config/systemd/user/app.slice.d/50-memory.conf` throttles user apps at 70% of physical RAM and caps them at 75%. Brave, Electron apps, `t3code.service`, `t3tots-listen*`, and `protonmail-bridge` share that budget and are candidates for `systemd-oomd` eviction. Hyprland runs in `session.slice`.
- `memlog.timer` runs `memlog.service` every minute in `background.slice`. The sampler records pressure, RAM and swap usage, and the top 15 processes by RSS in `${XDG_STATE_HOME:-$HOME/.local/state}/memlog/memlog.log`. It rotates at 5 MiB and keeps one previous log.

From the repo, run `stow -t ~ common`. If you manage the system files as copies, as on praxis, install or refresh them with:

```bash
sudo install -Dm 0644 root/etc/sysctl.d/90-sysrq.conf /etc/sysctl.d/90-sysrq.conf
sudo install -Dm 0644 root/etc/systemd/zram-generator.conf.d/95-zram-size.conf /etc/systemd/zram-generator.conf.d/95-zram-size.conf
sudo install -Dm 0644 root/etc/systemd/coredump.conf.d/50-cap.conf /etc/systemd/coredump.conf.d/50-cap.conf
```

Omarchy ships the `systemd-oomd` configuration and leaves the service disabled. Enable it, load the SysRq setting, and start the user timer after installing the files:

```bash
sudo systemctl enable --now systemd-oomd.socket systemd-oomd.service
sudo sysctl --system
systemctl --user daemon-reload
systemctl --user enable --now memlog.timer
```

The zram change takes effect on reboot. To resize without rebooting when swap use is low, run:

```bash
sudo systemctl daemon-reload && sudo swapoff /dev/zram0 && sudo systemctl restart systemd-zram-setup@zram0.service && sudo systemctl start dev-zram0.swap
```

## Instructional Video
This is a useful video if you get lost:

https://www.youtube.com/watch?v=y6XCebnB9gs
