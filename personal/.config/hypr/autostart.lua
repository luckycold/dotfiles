-- Omarchy's launcher already restarts the shell after a crash. Prevent a
-- crashed PAM child from relaunching itself as a second shell instance.
hl.env("QS_DISABLE_CRASH_HANDLER", "1")

-- Extra autostart processes.
local home = os.getenv("HOME") or ""

-- Wrap a command in a shell wait loop before executing it.
local function with_wait(command, wait_for)
  return "sh -c '" .. (wait_for .. "\nexec " .. command):gsub("'", "'\\''") .. "'"
end

-- Launch quietly on workspace 9. Exec rules only touch the windows this launch
-- opens, so later windows (e.g. Betterbird compose) still open where you are.
-- `wait_for` is an optional shell condition loop that runs before the launch.
local function launch_on_start_quiet(command, wait_for)
  local cmd = o.launch(command)
  if wait_for then
    cmd = with_wait(cmd, wait_for)
  end
  hl.on("hyprland.start", function()
    hl.exec_cmd(cmd, { workspace = "9 silent", no_initial_focus = true })
  end)
end

-- Proton Mail Bridge opens its IMAP port before the account is loaded and
-- answers "no such user" (and then throttles) until it is. Start Betterbird once
-- the running Bridge's own session log says "Finished loading users"; give up
-- waiting after two minutes.
local wait_for_proton_bridge = [[for _ in $(seq 120); do
  sid=$(for p in $(pgrep -x bridge); do tr "\0" "\n" < /proc/$p/cmdline | grep -A1 -x -- --session-id | tail -n1; done | head -n1)
  [ -n "$sid" ] && grep -qs "Finished loading users" "$HOME"/.local/share/protonmail/bridge-v3/logs/"$sid"_bri_*.log && break
  sleep 1
done]]

-- Teams shares Brave Origin's browser process. If Teams starts first with
-- --app=..., Chromium skips restoring the previous browser session and ignores
-- --restore-last-session on the subsequent brave-origin handoff. Wait for Brave
-- Origin to claim its singleton socket and map a window first, and skip
-- launching Teams if session restore already reopened it.
local wait_for_brave_origin = [[for _ in $(seq 60); do
  [ -S "$HOME/.config/BraveSoftware/Brave-Origin/SingletonSocket" ] &&
    hyprctl clients -j 2>/dev/null | jq -e 'any(.[]; .class == "brave-origin")' >/dev/null &&
    break
  sleep 0.5
done
sleep 0.5
hyprctl clients -j 2>/dev/null | jq -e 'any(.[]; (.class // "") | startswith("brave-teams.cloud.microsoft__"))' >/dev/null && exit 0]]

o.launch_on_start("brave-origin --restore-last-session")
o.exec_on_start(with_wait(o.launch("omarchy-launch-webapp https://teams.cloud.microsoft"), wait_for_brave_origin))
launch_on_start_quiet(home .. "/AppImages/oneleet.appimage --password-store=gnome-libsecret")
launch_on_start_quiet("betterbird", wait_for_proton_bridge)
o.launch_on_start("beeper")
-- T3 Code is an AppImage with no `t3code` on PATH; launch its desktop entry.
o.launch_on_start("t3code.desktop")

-- Workspace and scrolling_width are applied only when a window opens:
-- these rules survive monitor-triggered reloads but still allow manual moves.
-- Match Teams separately because it shares Brave's browser process.
o.window("^brave-origin$", { workspace = "2 silent", no_initial_focus = true })
o.window("^brave-teams\\.cloud\\.microsoft__.*$", {
  workspace = "3 silent",
  no_initial_focus = true,
  scrolling_width = 2 / 3 + 0.1,
})
-- Full-width column beside Teams; scroll over to it.
o.window("^Beeper$", { workspace = "3 silent", no_initial_focus = true, scrolling_width = 1.0 })

-- Teams can finish restoring after Beeper. Move its whole column to the
-- beginning when it opens, preserving both column widths and current focus.
hl.on("window.open", function(window)
  if not window or not window.class:match("^brave%-teams%.cloud%.microsoft__")
    or not window.workspace or window.workspace.id ~= 3 then
    return
  end
  local layout = window.layout
  if not layout or layout.name ~= "scrolling" or not layout.column
    or layout.column.index <= 0 then
    return
  end

  local previous_window = hl.get_active_window()
  local previous_workspace = hl.get_active_workspace()
  local monitor_workspace = window.monitor.active_workspace
  hl.dispatch(hl.dsp.focus({ window = window }))
  for _ = 1, layout.column.index do
    hl.dispatch(hl.dsp.layout("swapcol l"))
  end
  hl.dispatch(hl.dsp.focus({ workspace = monitor_workspace }))
  if previous_window then
    hl.dispatch(hl.dsp.focus({ window = previous_window }))
  elseif previous_workspace then
    hl.dispatch(hl.dsp.focus({ workspace = previous_workspace }))
  end
end)

-- T3 Code opens hidden in the Omarchy scratchpad (SUPER + S shows it).
o.window("^(t3code|com\\.t3tools\\.T3Code)$", { workspace = "special:scratchpad silent", no_initial_focus = true })
