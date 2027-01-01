# Repository Guidelines (Trimmed)

## Deployment model
- This repo is managed with GNU Stow profiles.
- Typical setup is `common` plus exactly one machine/persona profile (`personal`, `steamos`, or `agent`).
- `agent` is for headless agent hosts; follow `agent/README.md` for scoped-secret and desktop-service exceptions.
- Use dry runs before changes: `stow -n -t ~ common`.
- `root/` is for system-level files (target `/`), not `$HOME`.
- Luke-authored portable agent skills live only in `luckycold/agent-skills`. Third-party skills such as `t3dotgg/tstack` are installed from upstream by the same `update-agent-skills` flow. Do not track a skills tree in this repo. `update-agent-skills` installs configured sources into `~/.agents/skills` (and `~/.claude/skills` links) with the pinned skills.sh CLI; existing extra Claude profile directories (`~/.claude_*`) also get per-skill links under `skills/`. `update-dotfiles --yes` runs it. GNU Stow ignores `~/.agents/skills`.
- `~/.mcporter/mcporter.json` is the canonical MCP registry. Agent harnesses connect only through `~/.local/bin/mcporter-mcp`. Stow does not manage that rendered file or `~/.mcporter/daemon`; `update-dotfiles` replaces a daemon symlink into this checkout with an empty mode-0700 directory.

## Secret templates
- Secret-backed configs use `*.template.*` filenames (for example `foo.template.json` -> `foo.json`).
- Secrets that show the template {{pass://...}} refer to proton pass's cli `pass-cli` not the `pass` command.
- After editing template files or switching profiles, refresh generated outputs with:
  - `init-env-secrets --all` (non-interactive), or
  - `init-env-secrets -r` (interactive retry/selection).

## Validation
- GitHub Actions run these checks on pull requests and pushes to `main`. Run the matching script locally from the repo root:
  - `check-shell`: `bash .github/scripts/check-shell.sh` (requires ShellCheck; also enforces the `.bashrc.d` line-count budget and runs `test-mcporter-browse.sh` and `test-mcporter-runtime.sh`)
  - `check-stow`: `bash .github/scripts/check-stow.sh` (requires GNU Stow; also runs `test-mcporter-runtime.sh`)
  - `check-common-paths`: `python3 .github/scripts/check-common-paths.py`
  - `check-hyprmoncfg`: `python3 .github/scripts/check-hyprmoncfg.py`
  - `check-secret-templates`: `python3 .github/scripts/check-secret-templates.py`
  - `test-dotfiles-update`: `bash .github/scripts/test-dotfiles-update.sh`
  - `test-git-safe-directory`: `bash .github/scripts/test-git-safe-directory.sh`
  - `test-proton-autologin`: `bash .github/scripts/test-proton-autologin.sh`
- Agent memory: `disable-agent-memory` merges Codex and Claude Code memory settings into host-local configs. Test it with `python3 .github/scripts/test-disable-agent-memory.py`.
- Also validate with Stow dry runs (`stow -n ...`) and reload the affected shell/config session as needed.

## Bash execution
- Some repo workflows rely on commands installed by Luke's dotfiles, such as `init-env-secrets` (`~/.local/bin/init-env-secrets`, also available as a thin interactive function).
- Non-interactive tool shells will not have those functions loaded by default.
- When an agent needs to run one of these functions, explicitly load Luke's shell environment first in that command invocation, then run the function.
- Do not assume the function exists in the tool shell without loading the shell config.
- If loading the shell config still does not make the function available, report that clearly and do not present the step as completed.

## Personal skills
- `common/.agents/AGENTS.md` is Luke's canonical cross-agent working agreement and personal-skill index; Stow exposes it as `~/.agents/AGENTS.md` and tool-specific global instruction files resolve to it.
- Luke-authored personal Agent Skills are canonical in `luckycold/agent-skills` (`author: Luke`) and installed at `~/.agents/skills/` by `update-agent-skills`. The same command also installs `t3dotgg/tstack` from upstream into that store. Codex, Cursor, OpenCode, and Gemini CLI discover that directory natively. Claude receives required compatibility links under `~/.claude/skills/`, and any already-present extra Claude profile directory (`~/.claude_*`) receives the same per-skill links under `skills/`.
- Do not invent a parallel skills tree in this repo. Add or edit Luke-authored skills in `luckycold/agent-skills`, not under `common/.agents/skills/`. Do not vendor or edit `t3dotgg/tstack` skill files here.
- `common/.stow-local-ignore` excludes `.agents/skills` so Stow never owns the runtime copies.
- After a personal skill produces a verified reusable correction or workflow, update its canonical package before the final response by following `personal-skill-maintenance`.
- Do not self-modify third-party or bundled skills. Do not record secrets, transient state, or inferred preferences.
- Luke gives standing permission to update and commit safe, verified personal-skill changes without waiting for confirmation. Report every changed skill and its commit. Pushing follows `common/.agents/AGENTS.md`, which grants direct pushes to `luckycold/agent-skills` once its safety check passes.
- These skills can describe homelab and personal workflows. Review for hostnames, IPs, emails, and similar identifiers before committing.
- Approved private operational values belong in the Proton Pass-backed `common/.agents/private-context.template.md`; `init-env-secrets` renders the ignored local file `~/.agents/private-context.md`. Keep tracked skills placeholder-only.

## Security
- Do not commit real secrets or host-specific credentials.
- Keep secrets in template placeholders and local-only overlays.

## Git commits and pushes
- When work on this repo is done, commit it and push to `origin` without asking.
- This is an explicit authorization for this repository only. Do not treat it as push permission for any other codebase.
- Prefer finishing the change over offering to do it later.
- This repository authorizes automatic commits and pushes only when the change is not sensitive.
- Still do not commit secrets, credentials, or host-specific private data.
- Do not force-push, rewrite published history, or change remotes unless Luke asked for that.

## Working agreement
- This file is a shared agreement between Luke and coding agents.
- It can be updated as we discover better operating rules over time.
- If an agent updates this file after deeper/long-form discovery, it must explicitly notify Luke in the response.
