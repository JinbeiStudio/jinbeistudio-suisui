-- SPDX-License-Identifier: GPL-2.0-or-later
-- Suisui for mpv: plays Dolby Vision films TV-led (the TV's own Dolby Vision processing) through --vo=dvtunnel, or in
-- low-latency Dolby Vision when the TV doesn't offer TV-led, and everything else as usual. Copy into mpv's scripts
-- folder (~/.config/mpv/scripts/).
--
-- Before the first frame, playback waits while the TV switches to standard Dolby Vision at the film's frame rate; when
-- the film ends, the TV goes back to the mode it had. Options (script-opts/suisui.conf):
--   screen=LG     part of the TV's screen name as macOS shows it (default: the first external screen)
--   overlay=      an overlay plug-in, e.g. "webkit" for apps whose controls are a web page (default: none)
--   enabled=yes
--   hwdec=videotoolbox-copy   the Mac's video decoder (same pictures, about five times less CPU); "no" for software
--   gui_nits=            white of subtitles and controls in nits (default 203; CoreELEC uses 300)
--   subtitle_hold=yes    keep the TV's full-frame area while subtitles are on, instead of switching at every line
--   pointer=yes          draw the mouse's pointer on the TV while it moves (macOS's own is hidden there)
--   output=auto          auto: TV-led if the TV offers it, else low-latency; tvled or lldv to choose
--   lldv_peak=           low-latency target in nits (default: the TV's, from its EDID; 1000 if it can't be read)
--   lldv_curve=bt.2390   mpv's tone mapping in low-latency (closest to the LG C4's own Dolby Vision playback)
--   match_range=yes      match content: other videos switch the TV to HDR10 (HDR10, HLG) or SDR, as Kodi and Apple TV do
--   match_rate=yes       match content: the TV at the video's frame rate (or a multiple: 25 fps at 50 Hz)
--   mode=suisui-mode     the program that switches the TV's mode (tests use a stand-in)

local opts = { screen = "", overlay = "", enabled = "yes", hwdec = "videotoolbox-copy", gui_nits = "",
               subtitle_hold = "yes", pointer = "yes", output = "auto", lldv_peak = "", lldv_curve = "bt.2390",
               match_range = "yes", match_rate = "yes", mode = "suisui-mode" }
require("mp.options").read_options(opts, "suisui")

local saved                 -- vo, hwdec and video-sync to restore after a TV-led film
local lldv                  -- low-latency: the peak pinned and the settings to restore
local dv_file               -- this file is Suisui's (TV-led or low-latency): match content leaves it alone
local sound_device           -- the TV's sound is held in a Dolby format: the audio-device to restore
local matched, going_back   -- match content switched the TV; the timer taking it back between files

-- Profiles the engine rebuilds: 5, 7 (both layers), 8 and 10 (AV1), up to 3840 wide.
local function tv_led(t)
    local p = tonumber(t["dolby-vision-profile"])
    local w = tonumber(t["demux-w"]) or 0
    return (p == 5 or p == 7 or p == 8 or p == 10) and w >= 1280 and w <= 3840
end

-- What the TV offers (suisui-mode info): its Dolby Vision modes and low-latency target. Unknown: TV-led, as before.
local function tv_info()
    local r = mp.command_native({ name = "subprocess", args = { opts.mode, "info" }, capture_stdout = true,
                                  playback_only = false })
    local info = {}
    for k, v in ((r and r.status == 0 and r.stdout) or ""):gmatch("(%S+) (%S+)") do info[k] = v end
    return info
end

local function lldv_start(fps, info)
    -- mpv takes whole nits only.
    local peak = tostring(math.floor((tonumber(opts.lldv_peak) or tonumber(info.peak) or 1000) + 0.5))
    lldv = { peak = peak, saved_peak = mp.get_property("target-peak"), curve = mp.get_property("tone-mapping") }
    mp.command_native({ name = "subprocess", args = { opts.mode, "dolby", string.format("%.3f", fps or 0) },
                        playback_only = false })
    mp.set_property("target-peak", peak)
    mp.set_property("tone-mapping", opts.lldv_curve)
    mp.msg.info(string.format("low-latency Dolby Vision: mapped by mpv to %s nits with %s", peak, opts.lldv_curve))
end

-- Apps may rewrite target-peak from macOS's own HDR headroom: the TV's target stays.
mp.observe_property("target-peak", "string", function(_, v)
    if lldv and math.abs((tonumber(v) or -1) - tonumber(lldv.peak)) > 0.5 then
        mp.set_property("target-peak", lldv.peak)
    end
end)

local function lldv_stop()
    if not lldv then return end
    local l = lldv
    lldv = nil
    mp.set_property("target-peak", l.saved_peak)
    mp.set_property("tone-mapping", l.curve)
    mp.command_native({ name = "subprocess", args = { opts.mode, "back" }, playback_only = false })
end

local function sound_back()
    if sound_device then mp.set_property("audio-device", sound_device) end
    sound_device = nil
end

local function stop()
    lldv_stop()
    sound_back()
    if not saved then return end
    mp.set_property("vo", saved.vo)
    mp.set_property("hwdec", saved.hwdec)
    mp.set_property("video-sync", saved.sync)
    saved = nil
end

-- Match content, as Kodi's "adjust refresh rate" and HDR switching: the TV in the video's range at its rate, back to
-- its mode a moment after the video ends, so the next episode doesn't blink. suisui-mode only picks modes the TV offers.
local function mode_now(...)
    mp.command_native({ name = "subprocess", args = { opts.mode, ... }, playback_only = false })
end

local function cancel_back()
    if going_back then going_back:kill(); going_back = nil end
end

local function match_back(now)
    cancel_back()
    if not matched then return end
    if now then matched = false; mode_now("back"); return end
    going_back = mp.add_timeout(3, function() going_back = nil; matched = false; mode_now("back") end)
end

-- On a window on the Mac's own screen, the TV isn't playing it (names unknown, as in apps: assumed the TV).
local function on_tv()
    local names = mp.get_property_native("display-names") or {}
    if #names == 0 then return true end
    for _, n in ipairs(names) do if not n:find("^Built%-in") then return true end end
    return false
end

local function match(gamma)
    if dv_file or not on_tv() then return end
    local range = opts.match_range == "yes" and ((gamma == "pq" or gamma == "hlg") and "hdr10" or "sdr") or "rate"
    local fps = 0
    if opts.match_rate == "yes" then
        for _, t in ipairs(mp.get_property_native("track-list") or {}) do
            if t.type == "video" and t.selected then fps = t["demux-fps"] or 0 end
        end
    end
    if range == "rate" and fps == 0 then return end
    cancel_back()
    matched = true
    mode_now(range, string.format("%.3f", fps))
end

mp.observe_property("video-params/gamma", "string", function(_, gamma)
    if gamma and gamma ~= "auto" and (opts.match_range == "yes" or opts.match_rate == "yes") then match(gamma) end
end)

-- The Dolby format the film's sound will be sent in untouched, or nil. Tracks aren't selected yet when the TV switches:
-- the chosen or preferred one is guessed; a wrong guess is put right as soon as the sound opens.
local function passed_codec(output)
    local wanted, aid = "," .. mp.get_property("audio-spdif", "") .. ",", mp.get_property("aid", "auto")
    local device = mp.get_property("audio-device", "auto")
    if not output or aid == "no" or (device ~= "auto" and device ~= "coreaudio/" .. output) then return end
    local best, best_rank
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "audio" then
            local rank = 1000 + (t.default and 0 or 1)
            for i, l in ipairs(mp.get_property_native("alang") or {}) do
                if t.lang and t.lang:sub(1, 2) == l:sub(1, 2) then rank = math.min(rank, i * 2 + (t.default and 0 or 1)) end
            end
            if tostring(t.id) == aid then rank = 0 end
            if not best_rank or rank < best_rank then best, best_rank = t.codec, rank end
        end
    end
    return best and wanted:find("," .. best .. ",", 1, true) and best or nil
end

local function start(fps, output)
    saved = { vo = mp.get_property("vo"), hwdec = mp.get_property("hwdec"), sync = mp.get_property("video-sync") }
    -- The engine reads the decoded frames from memory: the Mac's decoder with a copy back, or software (AV1 and
    -- anything it can't decode fall back to software on their own).
    mp.set_property("hwdec", opts.hwdec)
    mp.set_property("dvtunnel-cover-screen", opts.screen)
    mp.set_property("dvtunnel-switch", opts.mode)
    -- The TV's sound changes format before its picture mode, so it shows Dolby Vision and Atmos at once. macOS then moves
    -- its own sound elsewhere: the film's is sent to the TV by name.
    local sound = passed_codec(output)
    if sound then
        sound_device = mp.get_property("audio-device")
        mp.set_property("audio-device", "coreaudio/" .. output)
    end
    mp.set_property("dvtunnel-switch-args", string.format("dolbytv,%.3f", fps or 0) .. (sound and "," .. sound or ""))
    mp.set_property("dvtunnel-switch-back", "back")
    -- The TV runs at the film's rate: playback follows its refresh, as Kodi's "sync playback to display".
    mp.set_property("dvtunnel-refresh", string.format("%.3f", fps or 0))
    mp.set_property("video-sync", "display-resample")
    mp.set_property("dvtunnel-overlay", opts.overlay)
    mp.set_property("dvtunnel-subtitle-hold", opts.subtitle_hold)
    mp.set_property("dvtunnel-pointer", opts.pointer)
    if opts.gui_nits ~= "" then mp.set_property("dvtunnel-gui-nits", opts.gui_nits) end
    -- If Suisui can't start (no TV, no Dolby Vision mode), mpv falls back to its usual output.
    local fallback = saved.vo ~= "" and saved.vo or "gpu-next"
    mp.set_property("vo", "dvtunnel," .. fallback)
end

-- Tracks aren't selected yet here: the first video track decides, as mpv's own default pick.
mp.add_hook("on_preloaded", 50, function()
    dv_file = false
    for _, t in ipairs(mp.get_property_native("track-list") or {}) do
        if t.type == "video" and not t.image then
            if opts.enabled ~= "yes" or not t["dolby-vision-profile"] then return end
            local info = tv_info()
            local tvled_offered = opts.output == "tvled" or info.dolbytv ~= "no"
            -- Suisui's own switch keeps the mode saved by match content and goes back to it at the end.
            if opts.output ~= "lldv" and tvled_offered and tv_led(t) then
                dv_file = true; cancel_back(); matched = false
                start(t["demux-fps"], info.sound)
            elseif opts.output == "lldv" or (opts.output == "auto" and info.dolby == "yes") then
                dv_file = true; cancel_back(); matched = false
                lldv_start(t["demux-fps"], info)
            end
            return
        end
    end
end)

-- With sound passed through to the receiver (TrueHD/Atmos, E-AC-3), mpv can't resample it, so display-resample
-- silently does nothing: video frames are dropped or repeated instead to follow the TV's refresh.
mp.observe_property("audio-out-params/format", "string", function(_, format)
    if not saved then return end
    local passthrough = format and format:find("^spdif") ~= nil
    -- Ordinary sound after all (another track, no exclusive access): it can't play in the Dolby format.
    if sound_device and format and not passthrough then
        mode_now("sound", "back")
        sound_back()
        mp.command("ao-reload")
    end
    mp.set_property("video-sync", passthrough and "display-vdrop" or "display-resample")
end)

mp.register_event("end-file", function() stop(); match_back(false) end)
mp.register_event("shutdown", function() match_back(true) end)
