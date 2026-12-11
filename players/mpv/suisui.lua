-- SPDX-License-Identifier: MIT
-- Suisui for mpv: plays Dolby Vision films TV-led (the TV's own Dolby Vision processing) through --vo=dvtunnel, and
-- everything else as usual. Copy into mpv's scripts folder (~/.config/mpv/scripts/).
--
-- Before the first frame, playback waits while the TV switches to standard Dolby Vision at the film's frame rate; when
-- the film ends, the TV goes back to the mode it had. Options (script-opts/suisui.conf):
--   screen=LG     part of the TV's screen name as macOS shows it (default: the first external screen)
--   overlay=      an overlay plug-in, e.g. "webkit" for apps whose controls are a web page (default: none)
--   enabled=yes
--   hwdec=videotoolbox-copy   the Mac's video decoder (same pictures, about five times less CPU); "no" for software
--   gui_nits=            white of subtitles and controls in nits (default 203; CoreELEC uses 300)
--   subtitle_hold=yes    keep the TV's full-frame area while subtitles are on, instead of switching at every line
--   mode=suisui-mode     the program that switches the TV's mode (tests use a stand-in)

local opts = { screen = "", overlay = "", enabled = "yes", hwdec = "videotoolbox-copy", gui_nits = "",
               subtitle_hold = "yes", mode = "suisui-mode" }
require("mp.options").read_options(opts, "suisui")

local saved                 -- vo, hwdec and video-sync to restore after a TV-led film

-- Profiles the engine rebuilds: 5, 7 (both layers), 8 and 10 (AV1), up to 3840 wide.
local function tv_led(t)
    local p = tonumber(t["dolby-vision-profile"])
    local w = tonumber(t["demux-w"]) or 0
    return opts.enabled == "yes" and (p == 5 or p == 7 or p == 8 or p == 10) and w >= 1280 and w <= 3840
end

local function stop()
    if not saved then return end
    mp.set_property("vo", saved.vo)
    mp.set_property("hwdec", saved.hwdec)
    mp.set_property("video-sync", saved.sync)
    saved = nil
end

local function start(fps)
    saved = { vo = mp.get_property("vo"), hwdec = mp.get_property("hwdec"), sync = mp.get_property("video-sync") }
    -- The engine reads the decoded frames from memory: the Mac's decoder with a copy back, or software (AV1 and
    -- anything it can't decode fall back to software on their own).
    mp.set_property("hwdec", opts.hwdec)
    mp.set_property("dvtunnel-cover-screen", opts.screen)
    mp.set_property("dvtunnel-switch", opts.mode)
    mp.set_property("dvtunnel-switch-args", string.format("dolbytv,%.3f", fps or 0))
    mp.set_property("dvtunnel-switch-back", "back")
    -- The TV runs at the film's rate: playback follows its refresh, as Kodi's "sync playback to display".
    mp.set_property("dvtunnel-refresh", string.format("%.3f", fps or 0))
    mp.set_property("video-sync", "display-resample")
    mp.set_property("dvtunnel-overlay", opts.overlay)
    mp.set_property("dvtunnel-subtitle-hold", opts.subtitle_hold)
    if opts.gui_nits ~= "" then mp.set_property("dvtunnel-gui-nits", opts.gui_nits) end
    -- If Suisui can't start (no TV, no Dolby Vision mode), mpv falls back to its usual output.
    local fallback = saved.vo ~= "" and saved.vo or "gpu-next"
    mp.set_property("vo", "dvtunnel," .. fallback)
end

-- Tracks aren't selected yet here: the first video track decides, as mpv's own default pick.
mp.add_hook("on_preloaded", 50, function()
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "video" and not t.image then
            if tv_led(t) then start(t["demux-fps"]) end
            return
        end
    end
end)

-- With sound passed through to the receiver (TrueHD/Atmos, E-AC-3), mpv can't resample it, so display-resample
-- silently does nothing: video frames are dropped or repeated instead to follow the TV's refresh.
mp.observe_property("audio-out-params/format", "string", function(_, format)
    if not saved then return end
    local passthrough = format and format:find("^spdif") ~= nil
    mp.set_property("video-sync", passthrough and "display-vdrop" or "display-resample")
end)

mp.register_event("end-file", stop)
