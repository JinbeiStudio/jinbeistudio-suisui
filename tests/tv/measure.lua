-- SPDX-License-Identifier: GPL-2.0-or-later
-- Plays half a minute, measures all of it but the first three seconds, prints one line for check.sh, and quits.
local start, a0, v0, drop0, gap, n = nil, nil, nil, 0, 0, 0
local num = mp.get_property_number
local function lost() return num("frame-drop-count", 0) + num("vo-delayed-frame-count", 0) end
mp.add_periodic_timer(0.1, function()
    local t, a, v = mp.get_time(), num("audio-pts"), num("time-pos")
    if not v or mp.get_property_bool("core-idle") then return end
    if not start then start = t + 3 return end
    if t < start then return end
    if not v0 then a0, v0, start, drop0 = a, v, t, lost() return end
    gap, n = gap + num("avsync", 0), n + 1          -- averaged: one reading moves by a frame
    local s = t - start
    if s < 27 then return end
    print(string.format("MEASURE picture=%.3f sound=%s gap=%.3f lost=%d fps=%.3f", (v - v0) / s,
        a and a0 and string.format("%.3f", (a - a0) / s) or "none", gap / n, lost() - drop0,
        num("estimated-display-fps", 0)))
    mp.command("quit")
end)
