-- BEGIN hyprmoncfg wake settings
-- Shared with Omarchy while hyprmoncfg manages displays.
hl.monitor({ output = "eDP-1", mode = "preferred", position = "1280x192", scale = 2 })
-- END hyprmoncfg wake settings
-- Scale, resolution and arrangement are set from the monitor panel in the top
-- bar, as are refresh rate and rotation, and saved for each monitor in
-- ~/.local/state/omarchy/monitors/settings. This file is for what the panel
-- doesn't cover, and it loads after Omarchy's defaults. A choice made in the
-- panel still wins for that monitor, unless the panel's choices are switched
-- off below.
--
-- See https://wiki.hypr.land/Configuring/Basics/Monitors/
-- List current monitors and supported resolutions with: hyprctl monitors all

-- Ignore the monitor panel's saved choices, so this file alone sets every
-- monitor, such as to keep the same setup in your dotfiles across machines.
-- The panel's changes then last only until Hyprland reloads. With the panel
-- off, match a monitor by its description rather than the port it's in:
-- hl.monitor({ output = "desc:Dell Inc. DELL U2723QE", mode = "preferred", position = "auto", scale = 1.5 })
-- omarchy_monitor_panel_settings = false

-- Scale every monitor without a choice of its own (Omarchy picks "auto").
-- hl.monitor({ output = "", mode = "preferred", position = "auto", scale = 1.6 })

-- GTK and XWayland scale, a whole number (Omarchy sets 2 until a scale is
-- chosen in the panel, then follows the lowest monitor scale).
-- hl.env("GDK_SCALE", "1")

-- Keep a monitor off, such as the phantom output an Apple 6K XDR can show.
-- hl.monitor({ output = "DP-3", disabled = true })

-- Run a mode the panel doesn't offer: a resolution below 1080p or of another
-- shape, a fast rate at a resolution other than the current one, or a scale
-- outside its presets.
-- hl.monitor({ output = "DP-2", mode = "2560x1440@144", position = "auto", scale = 1.5 })

-- 10-bit color.
-- hl.monitor({ output = "DP-2", mode = "preferred", position = "auto", scale = 1, bitdepth = 10 })

-- Variable refresh rate (0 = off, 1 = always, 2 = fullscreen only, 3 = fullscreen games/video).
-- hl.config({ misc = { vrr = 2 } })

-- Kept from your earlier monitors.lua, which is saved as monitors.lua.bak.1796749721.

-- Preferred 170Hz on the AOC over the Thunderbolt dock exceeds link bandwidth
-- and Hyprland drops the panel, so pin 2560x1440@120.
--
-- GDK_SCALE is for XWayland GTK. Wayland-native GTK follows the compositor.
-- Keep this off the one-line form that `omarchy-hyprland-monitor-scaling`
-- rewrites; a single integer cannot match mixed 1 / 1.5 / 2 displays.
hl.env("GDK_SCALE", tostring(2))

-- Fallback first so it cannot override named outputs.
hl.monitor({
  output = "",
  mode = "preferred",
  position = "auto",
  scale = 2,
})

hl.monitor({
  output = "desc:AOC Q27G3XMN 1APRBUA000024",
  mode = "2560x1440@120",
  position = "0x0",
  scale = 1,
})
hl.monitor({
  output = "desc:Dell Inc. DELL S2725QS F889T84",
  mode = "preferred",
  position = "auto-left",
  scale = 1.5,
})
hl.monitor({
  output = "desc:Dell Inc. DELL S2725QS J84BT84",
  mode = "preferred",
  position = "auto-left",
  scale = 1.5,
})
hl.monitor({
  output = "eDP-1",
  mode = "preferred",
  position = "auto-right",
  scale = 2,
})

hl.workspace_rule({
  workspace = "1",
  monitor = "desc:Dell Inc. DELL S2725QS J84BT84",
  default = true,
})
hl.workspace_rule({
  workspace = "2",
  monitor = "desc:Dell Inc. DELL S2725QS F889T84",
  default = true,
})
hl.workspace_rule({
  workspace = "3",
  monitor = "desc:BOE NE135A1M-NY1",
  default = true,
})

-- UScreen tablet input. Both files are stowed to ~/.config/hypr. A missing
-- uscreen.lua leaves this config alone instead of failing the Hyprland load.
local config_home = os.getenv("XDG_CONFIG_HOME")
if not config_home or config_home == "" then
  local home = os.getenv("HOME")
  if home and home ~= "" then
    config_home = home .. "/.config"
  end
end
if config_home then
  local uscreen = config_home .. "/hypr/uscreen.lua"
  local file = io.open(uscreen, "r")
  if file then
    file:close()
    dofile(uscreen)
  end
end
