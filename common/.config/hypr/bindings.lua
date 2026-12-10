-- Auto-load keybindings from installed Omarchy plugins (~/.config/omarchy/plugins/*/hypr/bindings.lua)
local plugins_dir = os.getenv("HOME") .. "/.config/omarchy/plugins"
local p = io.popen("find " .. plugins_dir .. " -maxdepth 3 -name 'bindings.lua' 2>/dev/null")
if p then
  for file in p:lines() do
    dofile(file)
  end
  p:close()
end
-- Personal keybinding overrides. Omarchy defaults load first; unbind a default
-- before replacing it. See: omarchy menu keybindings --print

local home = os.getenv("HOME") or ""

-- Vim window navigation (from Omarchy 3 bindings.conf).
-- SUPER+H was unbound. These three replace:
--   SUPER+J  Toggle window split
--   SUPER+K  Keybindings (use SUPER+SPACE, then Keybindings)
--   SUPER+L  Toggle workspace layout (moved to SUPER+ALT+L below)
hl.unbind("SUPER + H")
hl.unbind("SUPER + J")
hl.unbind("SUPER + K")
hl.unbind("SUPER + L")

o.bind("SUPER + H", "Move window focus left", hl.dsp.focus({ direction = "l" }))
o.bind("SUPER + L", "Move window focus right", hl.dsp.focus({ direction = "r" }))
o.bind("SUPER + K", "Move window focus up", hl.dsp.focus({ direction = "u" }))
o.bind("SUPER + J", "Move window focus down", hl.dsp.focus({ direction = "d" }))

o.bind("SUPER + SHIFT + H", "Swap window to the left", hl.dsp.window.swap({ direction = "l" }))
o.bind("SUPER + SHIFT + L", "Swap window to the right", hl.dsp.window.swap({ direction = "r" }))
o.bind("SUPER + SHIFT + K", "Swap window up", hl.dsp.window.swap({ direction = "u" }))
o.bind("SUPER + SHIFT + J", "Swap window down", hl.dsp.window.swap({ direction = "d" }))

o.bind("SUPER + SHIFT + ALT + H", "Move workspace to left monitor", hl.dsp.workspace.move({ monitor = "l" }))
o.bind("SUPER + SHIFT + ALT + L", "Move workspace to right monitor", hl.dsp.workspace.move({ monitor = "r" }))

-- Column-width resizing for the scrolling layout (replaces the pixel-based
-- horizontal resizes). SUPER+CTRL cycles scrolling.explicit_column_widths.
hl.unbind("SUPER + code:20")
hl.unbind("SUPER + code:21")
hl.unbind("SUPER + ALT + code:20")
hl.unbind("SUPER + ALT + code:21")
hl.unbind("SUPER + CTRL + code:20")
hl.unbind("SUPER + CTRL + code:21")

o.bind("SUPER + code:20", "Shrink column", hl.dsp.layout("colresize -0.1"))
o.bind("SUPER + code:21", "Expand column", hl.dsp.layout("colresize +0.1"))
o.bind("SUPER + ALT + code:20", "Shrink column a little", hl.dsp.layout("colresize -0.05"))
o.bind("SUPER + ALT + code:21", "Expand column a little", hl.dsp.layout("colresize +0.05"))
o.bind("SUPER + CTRL + code:20", "Previous column width preset", hl.dsp.layout("colresize -conf"))
o.bind("SUPER + CTRL + code:21", "Next column width preset", hl.dsp.layout("colresize +conf"))

hl.unbind("SUPER + ALT + F")
o.bind("SUPER + ALT + F", "Full width column", hl.dsp.layout("colresize 1.0"))

-- Layout toggle used to live on SUPER+L; vim focus owns that key now.
-- Omarchy 4.5 stable also binds SUPER+ALT+L to "Cycle workspace layout back".
-- Unbind that default so the two actions do not cancel each other.
hl.unbind("SUPER + ALT + L")
o.bind("SUPER + ALT + L", "Toggle workspace layout", "omarchy-hyprland-workspace-layout-toggle")

-- Super+D was Walker in Omarchy 3. Omarchy 4's app launcher is the apps menu
-- (Super+Space is still the full Omarchy menu).
o.bind("SUPER + D", "Applications", "omarchy-menu toggle apps")

-- Super+Shift+S was Google Maps. Print still takes a screenshot too.
hl.unbind("SUPER + SHIFT + S")
o.bind("SUPER + SHIFT + S", "Screenshot", "omarchy-capture-screenshot")

-- Personal app bindings that differ from Omarchy 4 defaults.

-- Super+Shift+O was Obsidian. Look up the newest Notion daily entry.
hl.unbind("SUPER + SHIFT + O")
o.bind("SUPER + SHIFT + O", "Latest Notion daily note", home .. "/Applications/notion-latest-note")

-- Super+Shift+E was the Hey email web app.
hl.unbind("SUPER + SHIFT + E")
o.bind("SUPER + SHIFT + E", "Proton Mail", { launch = "proton-mail" })

o.bind("SUPER + SHIFT + CTRL + B", "Bank", { webapp = "https://x.com/i/money" })
-- Super+Shift+C was the Hey calendar web app.
hl.unbind("SUPER + SHIFT + C")
o.bind("SUPER + SHIFT + C", "X Chat", { webapp = "https://x.com/i/chat" })

hl.unbind("SUPER + SHIFT + M")
o.bind("SUPER + SHIFT + M", "Monarch Money", { webapp = "https://app.monarch.com" })

hl.unbind("SUPER + SHIFT + G")
o.bind("SUPER + SHIFT + G", "Beeper", { launch = "beeper", focus = "beeper" })

hl.unbind("SUPER + SHIFT + SLASH")
o.bind("SUPER + SHIFT + SLASH", "Passwords", { launch = "proton-pass", focus = "proton-pass" })

-- Omarchy defaults bind SUPER+SHIFT+D to Docker (lazydocker) when installed.
o.rebind("SUPER + SHIFT + D", "Discord", { launch = "discord", focus = "^discord$" })

-- Omarchy 4.5 stable binds SUPER+SHIFT+T to Activity (btop) as well.
hl.unbind("SUPER + SHIFT + T")
o.bind("SUPER + SHIFT + T", "Activity", { tui = "btop" })

-- Omarchy 4.5 stable binds SUPER+SHIFT+I to "Switch input language back".
hl.unbind("SUPER + SHIFT + I")
o.bind("SUPER + SHIFT + I", "Install package", "omarchy-launch-floating-terminal-with-presentation omarchy-pkg-install")
o.bind("SUPER + ALT + I", "Install aur package",
  "omarchy-launch-floating-terminal-with-presentation omarchy-pkg-aur-install")
o.bind("SUPER + SHIFT + CTRL + I", "Install flatpak package",
  "omarchy-launch-floating-terminal-with-presentation " .. home .. "/Applications/fp-browse")
hl.unbind("SUPER + SHIFT + CTRL + R")
o.bind("SUPER + SHIFT + CTRL + R", "Remove flatpak package",
  "omarchy-launch-floating-terminal-with-presentation " .. home .. "/Applications/fp-browse --remove")
o.bind("SUPER + SHIFT + R", "Remove package", "omarchy-launch-floating-terminal-with-presentation omarchy-pkg-remove")
o.bind("SUPER + SHIFT + U", "Update Omarchy",
  "omarchy-launch-floating-terminal-with-presentation " .. home .. "/Applications/omarchy-update-with-flatpak")
o.bind("SUPER + SHIFT + CTRL + S", "Passwordless sudo",
  "omarchy-launch-floating-terminal-with-presentation omarchy-sudo-passwordless")

if o.cmd_present("voxtype") then
  o.bind("F8", "Cancel dictation", "voxtype record cancel")
  o.bind("CTRL + F9", "Cancel dictation", "voxtype record cancel")
end


hl.bind("CTRL + SHIFT + 2", hl.dsp.global("com.t3tools.T3Code:capture-window"))


-- Dictation keys from before Alt + Space and Right Alt became the defaults.
-- Remove these lines to give the keys back to applications.
if o.dictation_installed and o.dictation_installed() then
  o.rebind("SUPER + CTRL + X", "Toggle dictation", "omarchy-dictation toggle")
  o.bind_hold("F9", "Start dictation (push-to-talk)", "omarchy-dictation start", "Stop dictation (push-to-talk)", "omarchy-dictation stop")
end

-- Open a new Work container tab in Brave Origin (active only when brave-origin is focused,
-- since Brave does not yet have a native keyboard shortcut for opening container tabs).
local brave_work_tab_bind = hl.bind(
  "CTRL + ALT + T",
  hl.dsp.exec_cmd("brave-origin --container=Work https://kagi.com"),
  { description = "New Work container tab (Brave Origin)" }
)

local function sync_brave_work_tab_bind(window)
  if brave_work_tab_bind == nil or tostring(brave_work_tab_bind) == "HL.Keybind(expired)" then
    return
  end

  brave_work_tab_bind:set_enabled(window ~= nil and window.class == "brave-origin")
end

sync_brave_work_tab_bind(hl.get_active_window())
hl.on("window.active", sync_brave_work_tab_bind)

-- BEGIN Sandman lid action override
-- Sandman manages laptop lid-close actions. Omarchy's default lid-close
-- binding locks immediately on lid close, before Sandman can apply Do nothing
-- or Display off, so replace it with monitor/clamshell reconciliation only.
hl.unbind("switch:on:Lid Switch")
o.bind("switch:on:Lid Switch", nil, "omarchy-hyprland-monitor-clamshell", { locked = true })
-- END Sandman lid action override
