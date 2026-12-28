-- Change the default Omarchy look'n'feel.

-- https://wiki.hypr.land/Configuring/Basics/Variables/#general
hl.config({
  general = {
    -- niri-like side-scrolling layout instead of dwindle.
    layout = "scrolling",
  },
})

-- https://wiki.hypr.land/Configuring/Layouts/Scrolling-Layout/
hl.config({
  scrolling = {
    -- Focus bindings need follow_focus; suppress hover scrolling with the
    -- maximum visibility threshold instead. Explicit navigation bypasses it.
    follow_focus = true,
    follow_min_visible = 1.0,
    -- Presets cycled by SUPER+CTRL+MINUS/EQUAL.
    explicit_column_widths = "0.25, 0.49, 0.75",
  },
})

-- First tiled window on a workspace takes most of the screen; later ones use column_width.
o.window({ workspace = "w[t0]" }, { scrolling_width = 0.75 })

hl.config({
  misc = {
    -- Variable Refresh Rate off.
    vrr = 0,
    -- Open a slow-starting app on the workspace it was launched from, even
    -- after switching away while it loads (Omarchy disables this).
    initial_workspace_tracking = 1,
  },
  render = {
    -- Keep displays in SDR/8-bit when a window goes fullscreen (most panels
    -- flicker and look washed out when auto-switched into 10-bit HDR).
    cm_auto_hdr = 0,
  },
  xwayland = {
    -- Avoid nearest-neighbor filtering that can make scaled XWayland apps jagged.
    use_nearest_neighbor = false,
  },
  binds = {
    -- Vim focus (SUPER+H/J/K/L) should cross onto the next monitor.
    window_direction_monitor_fallback = true,
  },
})

-- Keep active windows fully opaque while preserving inactive dimming.
o.window({ tag = "default-opacity" }, { opacity = "1 override 0.9 override" })
o.window({ tag = "terminal" }, { opacity = "1 override 0.9 override" })

-- >>> omaland managed block >>>
-- Written by Omaland. Safe to hand-edit: Omaland re-reads this block
-- every time it opens, and only ever rewrites what's between the fences.
hl.config({
  decoration = {
    dim_inactive = true,
    dim_strength = 0.3,
    rounding = 14,

    glow = {
      enabled = false,
      range = 0,
    },
  },
})
-- <<< omaland managed block <<<

-- Opt another application in to Omarchy's standard transparency.
-- Find its class with: hyprctl clients
-- o.transparent_window("my-app")
-- o.transparent_window("my-app", "0.9 0.85") -- Custom active/inactive opacity.

-- Don't dim a window while it is fullscreen. Unfocused windows that are not
-- fullscreen still dim, including when the pointer moves to another screen.
o.window({ tag = "fullscreen-no-dim" }, { no_dim = true })

local function sync_fullscreen_no_dim(window)
  if not window then
    return
  end
  -- 2 is fullscreen. 1 is maximized, which should still dim when unfocused.
  if (window.fullscreen or 0) == 2 then
    hl.dispatch(hl.dsp.window.tag({ tag = "+fullscreen-no-dim", window = window }))
  else
    hl.dispatch(hl.dsp.window.tag({ tag = "-fullscreen-no-dim", window = window }))
  end
end

local function sync_all_fullscreen_no_dim()
  for _, window in ipairs(hl.get_windows()) do
    sync_fullscreen_no_dim(window)
  end
end

hl.on("window.fullscreen", function(window)
  hl.timer(function()
    sync_fullscreen_no_dim(window)
  end, { type = "oneshot", timeout = 1 })
end)

hl.on("config.reloaded", sync_all_fullscreen_no_dim)
hl.on("hyprland.start", sync_all_fullscreen_no_dim)

-- Position the OpenLogi XWayland popup in Hyprland's logical coordinates.
hl.window_rule({
  name = "openlogi-ring",
  match = { class = "^openlogi-action-ring$" },
  float = true,
  move = { "(cursor_x-window_w/2)", "(cursor_y-window_h/2)" },
  no_anim = true,
  border_size = 0,
  no_shadow = true,
  no_blur = true,
  no_dim = true,
  allows_input = true,
  -- Pinned windows receive pointer hits even for X11 notification popups.
  pin = true,
  ["hyprbars:no_bar"] = true,
})
