-- UScreen tablet (Galaxy Tab, 2800x1840) as a Hyprland headless output.
-- The patched UScreen helper (hypr_helper) creates the output USCREEN-1 while
-- the tablet is streaming and removes it afterwards; it captures it with
-- wlr-screencopy, so no evdi kernel module is needed (Secure Boot lockdown
-- blocks DKMS modules).
--
-- Size and placement belong to hyprmoncfg: the "... + Tablet" profiles in
-- ~/.config/hyprmoncfg/profiles hold USCREEN-1 at 2800x1840@90, scale 2. A rule
-- here would lose to hyprmoncfg's generated one anyway.

-- Pen and touch from the tablet land on the tablet's own screen.
hl.device({ name = "uscreen-pen", output = "USCREEN-1" })
hl.device({ name = "uscreen-touch", output = "USCREEN-1" })
