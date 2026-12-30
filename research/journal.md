# TV-led Dolby Vision from macOS without SIP off: second look (Dec 9 2026)

Paths: moved Dec 9 into `~/Documents/Développement.nosync/suisui/` (`tools/` = old `dv-switch/tvled-check/`, `mpv/` = old
`mac-mini/atmos/mpv-atmos`, `cb1-mac/` = old `jinbeistudio-tv/local/cb1-mac`). `compare/set` and the other display-mode
scripts stay in `jinbeistudio-tv-server/mac-mini/dv-switch/`.

## ✅ RESULT (Dec 9, 14:11): it works

Standard TV-led Dolby Vision from the MacBook Air (macOS 27.0, SIP on, no injection, no entitlement) to the LG C4:
Mac in `DolbyVision` 3840x2160@24, `blackcover 45 LG`, `dvswap ~/Movies/dv-test/tunnel/lotr-45s.bgra 30`
(CB1-built tunnel frames, `===1` passthrough surfaces, cache mode 0x700, layers 1–3 cleared). 720 frames at 24.03 fps,
0 late. **Owner saw the LOTR lava scene, normal colours.** TV log (`tools/tvlog-run1-full.txt`): at the first
frame the Dolby backend logged "Resolution Updated 3840x2160", "Get Configuration for [1] PQ Mode", "mute-off win[0]";
no metadata error for the whole run (before: "No Dolby HDMI MetaData Received 0!!" 4×/s); at the end "mute-on" and
"HDMI Dolby vision - meta_data error by source" when macOS's own frame returned; counter "Received 258".
The rest of this file is how we got there.

### CB1 engine in the live player (Dec 9, evening)
- Engine = `cb1-mac/lib/libsuisui-cb1.dylib` (`cb1-mac/tools/suisui_cb1_engine.c`, interface `tools/suisui_engine.h`):
  CB1's exact rebuild on the GPU (`cb1_master_reconstruct`, MoltenVK), CB1 Master source-transport metadata
  (`dvbridge_prepare_master_source_output`), CB1's exact code rules (`cb1_transport_glsl.h`) packed on the CPU. Built
  by `build-tools.sh` against CB1's pinned FFmpeg/libplacebo; mpv loads it with `dlopen(RTLD_LOCAL)`, so mpv keeps
  Homebrew's newer libplacebo. Option `--dvtunnel-engine=<dylib>`; default baked from `-Dcb1-dir`.
- Speed (M1, 4K): rebuild + download 16.3 ms; whole engine about 25 ms per frame.
- Offline (`cb1-mac/bin/engine-tunnel` + `tools/checktunnel.py`): LOTR P8.1 and Sol P5 frames have 2 valid packets
  (all 3 copies), metadata id changing per frame; LOTR luma identical to the film.
- Live dry run on the built-in screen: LOTR 24 fps, 0 dropped; Sol P5 one dropped frame at start, then 24 fps.
- Still to do: LG test (P8.1 + P5), Profile 7 FEL (mpv decodes only the base layer), subtitles/OSD in the tunnel.

### Stutter on the LG: root cause (Dec 9, evening)
- Presentation work: mpv `--video-sync=display-resample` + blocking `SwapWait` (timeout is in seconds), then a real-time
  presenter thread (swaps once per refresh, newest frame). Refresh measured from the chip: 24.00 Hz (CoreGraphics and
  CVDisplayLink still say 120 Hz after the private mode switch, useless for pacing).
- Root cause, measured with `tools/dvswap WAIT=1` on the LG: swapping the same surface keeps 24 fps; alternating 2
  surfaces gives 12.5 fps, 8 surfaces 8 fps. **Each swap of a different surface makes the kernel prepare + DMA-map its
  33 MB again** (`IOMobileFramebufferAP::surface_map`: `IOSurface::prepare()`, IODMACommand, memory callback;
  `deviceLockSurface` always returns 0, so no cache there). Packing is not the cause (stutter got worse without it).
- Kernel lead: an asynchronous mapping path (`async_swap_surface_map_schedule/impl`) is driven from fence handling
  (`swap_apply_fences`, `io_fence_callback`): Apple's compositor submits swaps behind GPU fences, so mapping happens
  in the background. Experiments ready in `tools/mapping-tests.sh` (dvswap options PREALLOC, USECOUNT, FENCE).
- Fallback if none works: one surface rewritten right after each refresh (tearing risk).

### How Apple's compositor times swaps (tvOS 27.2.1 QuartzCore, read Dec 9)
- tvOS OTA (AppleTV14,1, 24K157) cache in `~/Movies/dv-test/tvos/dyld/` (one 3.8 GB `.aea` kept in `keep/`; note
  `ipsw download ota` without filters fetches every variant, 38 GB). Disassembly with names: `tvos/tvqc.s`.
- `CA::WindowServer::IOMFBDisplay::finish_update` (the swap path): SwapBegin, then `SwapSetTimestamps` one kind at a time
  via `CA::IOMobileFramebuffer::swap_set_time(IOMFBTimestampType, double)`, values from `CAHostTimeWithTime` (mach):
  kind 1 = target presentation time (update time − 1/8 period, clamped), kind 2 = display time + media-time delta,
  kind 3 = frame time + delta (if set), kinds 4/5 = two frame times. Also `initialize_timings`, `timing_reference`
  (a swap to get a timing reference), `AnnounceNextSwapTimestamp` in `idle()`.
- Our earlier tries were wrong (kind 1 = now, or all kinds = target). Now: kind 1 alone = previous shown + period −
  period/8, in `dvswap TS=ca` and in the player presenter (on by default, `SUISUI_TS=off` to compare).
  Test: `tools/ts-test.sh` (needs the LG plugged in, extended display).

### Pause and sound (Dec 9, evening)
- Pause: fine. 32 s paused, no TV metadata error; the shown surface's checksum never changes (`SUISUI_TRACE=1`).
  The earlier error came ~1.5 s after a TV screen capture (luna capture service), not from pausing.
- Covers: now leave when their player exits (dispatch source on the parent pid) and never inherit the player's
  stderr. Killed players had left full-screen covers on the LG, which blocked the next cover and kept log pipes open.
- **Sound: the Mac's HDMI audio is stuck system-wide** (afplay too, every display mode, also after re-plugging):
  coreaudiod "could not establish a timeline … device is not running"; kernel `DCPAVAudioDriver::stopIOEngineGated:
  dmaFrameOffset > _outputBufferFrame size 5667472 > 12288`, `_hostTime=0`. The DCP's audio engine gives no
  timestamps. Built-in speakers work. Suspect: today's direct IOMFB work (adaptive-sync parameter 15, passthrough
  swaps, many mode switches). mpv with a failed audio start freezes (waits on audio): the "audio hang".
- Next, after a Mac restart: (1) afplay to the LG at once (baseline); (2) after a DolbyVision 24 switch; (3) after a
  dvtunnel run; (4) after `setdmrr`; find which step breaks the DCP audio engine, then test mpv sound (PCM, then E-AC-3
  passthrough) during a dvtunnel run. Never call `setdmrr` again until this is known.

### The 3-second hitch: FIXED (Dec 9, ~17:00)
- Cause (frame info + our submit times, `tools/frameinfo` RAW/LISTEN + `dvswap` LOGT): **WindowServer swaps on the LG
  every 3.000 s** (72 refreshes) even under a black shielding window, a capture (`CGDisplayCapture`) or in SDR. The chip
  shows one swap per refresh, in order, so each of those takes a refresh and ours is shown one refresh late. Source: the
  LG's **menu bar** (some item redraws every 3 s; not the cursor, not Claude Switcher).
- Fix 1: the cover is a window in its own **full-screen Space** (`tools/fscover`): no menu bar, WindowServer sends
  nothing for the whole run. The cover prints `ready` once the full-screen animation is over; the player waits for it.
- Fix 2: frame-locked hand-off in `vo_dvtunnel.c` (`flip_page` queues one frame, blocks while the queue is full; the
  presenter takes one per refresh; `SUISUI_QUEUE`, default 1; ahead packing limited to ring − 2 − queue).
- Result (`SUISUI_COVER=fscover tools/live-score.sh 40`): **held 0 of 486 swaps, max gap 41.8 ms, 0 skipped** (was
  12–25 held per ~340). `--video-sync=display-resample` also works.
- Other frame-info facts: `IOMobileFramebufferFrameInfo` delivery is reliable once subscribed (a second subscribe
  returns 0xe00002bc = already on); Presentation_delta = 1,000,014 ticks = 24.000 Hz; presentation ~29–41 ms after
  issue. SwapWait-based "held" counts match the chip's own skipped intervals.

### Before/after picture check (Dec 9, ~17:03)
- Mac (Suisui, paused at 50 s) vs LG's own player (same file, ~50 s), both captured on the TV (luna DISPLAY):
  `~/Movies/dv-test/comparisons/tvled-before-after.png`. Mean difference 3.9/255 (frames a fraction of a second apart),
  Mac 10 % brighter on that frame; same red-orange lava (LLDV gave orange before). TV log: Mac run = metadata errors
  stop at picture start, none during play; TV player = `MD Parser Init`, `picmode = 1` (Cinema Bright).
- The TV's player blacks out ~27 extra rows top and bottom (likely Dolby L5 letterbox); the Mac shows the encoded frame.
- Bug: **while paused**, after ~13 s the TV logs "HDMI Dolby vision - meta_data error by source" and stays in error.
  Not seen during playback. To investigate (redraw while paused touching the shown surface?).
- TruMotion on HDMI 1 = same as the TV's apps for every range: Real Cinema on, judder 0, OLED Motion Pro off
  (no stored truMotionMode: factory default).

### Frame info: the chip's real presentation times and CRCs (Dec 9, night)
- QuartzCore learns real timing from `IOMobileFramebufferFrameInfo(fb, callback, ctx, count, key...)` (variadic: count
  then key names; zero count is rejected) with `IOMobileFramebufferGetRunLoopSource(fb, 3)`; keys from
  `IOMobileFramebufferSupportedFrameInfo(fb)` (NULL-terminated char*[]): Layer_0/1/2_CRC, Blend_CRC, ColorManager_CRC,
  Dither_CRC, Presentation_time, Presentation_delta, Requested_presentation, Issued_time, Performance_headroom.
  Callback: `(fb, uint32 seq, CFDictionaryRef info, ctx)`.
- One run (`tools/frameinfo`) received 63 callbacks for 96 swaps in 4 s: `Presentation_delta` = 1,000,006 ticks
  (24 MHz) = 41.667 ms = **exactly 24.000 Hz** (SwapWait's 41.07 ms is not the refresh); presentation ~36 ms after
  `Issued_time`; **96 swaps → 63 presentations: swaps merge**, which is the hitch. `Requested_presentation` is what the
  kind-1 timestamp fills. **Layer/Blend/Dither CRCs are readable**: a bit-exact check of what the chip outputs.
- Later runs received no callbacks at all (subscription accepted, swaps OK). Likely one shared subscription per display
  that WindowServer re-takes after each mode switch. Next: find how to receive it reliably (or read CRC/presentation
  another way), then pace swaps on real presentation times with `Requested_presentation` set to the exact refresh.

### Where the hitch stands (end of Dec 9)
- Vsync notifications (`tools/vsyncwatch`, IOMobileFramebufferEnableVSyncNotifications on the external display): none
  delivered to our process (WindowServer owns them).
- So far the ~70-frame hold is unexplained on our side and absent through WindowServer. Options: (1) test on the Mac
  mini (native HDMI, newer DCP): the hold may not exist there; (2) keep reverse-engineering QuartzCore's timing
  (`IOMFBDisplay::timing_reference`, `initialize_timings`, the timestamp-queue manager `UPTSQManager` in the DCP log);
  (3) test with another USB-C to HDMI adapter.

### Media target rate (tvOS `IOMFBDisplay::set_dmrr_enabled`) — Dec 9
- tvOS calls `IOMobileFramebufferSetParameter(fb, 15, 3, {minRR, mediaTargetRate, fractional})`, rates in 16.16 fixed
  point, fractional = (rate & 0xffff) != 0. `tools/setdmrr <rate> [minRR]` does the same on the external display; the
  chip logs it (`IOMFBParameter_adaptive_sync Req minRR = 0x180000, mediaTargetRate = 0x180000`). macOS sets zeros at
  every mode switch.
- Result: no effect on the ~70-swap holds (rate 24; rate 24 + minRR 24), nor did kind-1 target timestamps
  (`tools/ts-test.sh`: dvswap 6 vs 6 held; player 12 vs 25, within run-to-run noise).

### The 3-second hitch (Dec 9, late evening)
- Scored runs (`tools/live-score.sh`, moving debug bar `SUISUI_DEBUG_BAR=1`, held = SwapWait > 55 ms): ~13 of ~340
  swaps held in 15 s; holds land exactly every 71–72 frames (~2.95 s).
- Not the film, decoder, CPU, packing, surface switching or Dolby Vision: `tools/dvswap WAIT=1` with ONE surface, no
  mpv, also holds every ~70 swaps, in DolbyVision AND in plain HDR10 at 24 Hz (also at "23.976"; none at 25 Hz).
- Chip timing: SwapWait normally returns 41.07 ms after the previous shown swap (~24.35 Hz), with one 82 ms gap every
  ~70 (average = 24.00 Hz). The TV measures the link at 24.0 Hz (`Vfreq: 240`).
- macOS's own compositor (mpv `--vo=gpu-next` full screen, `~/Movies/dv-test/bar24.mp4`) at 24 Hz: owner sees NO hitch
  (only normal 24 fps stepping). So WindowServer submits differently and the chip then stays in step.
- Tried, no effect or worse: swap timestamps (kinds 1–7 = now / target), `AnnounceNextSwapTimestamp` (refused on the
  external display, 0xe00002c7), fenced swaps, prealloc/use count, decoder threads, hardware decoding, fixed clock.
- `tools/layerpass` (an '===1' IOSurface as CALayer contents in a full-screen window): WindowServer does not pass it
  through (TV: "No Dolby HDMI MetaData Received").
- Next: read how QuartzCore (macOS's compositor, imports SwapSetTimestamps/AnnounceNextSwapTimestamp/SwapSetEventWait)
  builds its swaps — needs stub resolution in the dyld cache (ipsw prints no call names for QuartzCore); or test the
  Mac mini (native HDMI, newer chip).

### Stutter: state at the end of Dec 9
- **Biggest cause found: the LG was mirroring the MacBook screen.** In mirroring, every change on the Mac screen (the
  Claude window, the cursor) makes WindowServer swap on the LG: our frame is knocked back a refresh (stutter) and its
  own frame reaches the TV without Dolby metadata (green flash, cursor visible). **The LG must be an extended display**
  with nothing on it but the cover. After switching: owner "better, small stutters from time to time"; presenter metric
  23 late swaps in 20 s (from 32–46).
- Kept: presenter thread, real-time priority, wait for each swap to be shown before the next, prealloc/prefetch + use
  count + fenced swaps, ring of 8 surfaces, 5 frames packed ahead, software decoding.
- Tried and worse: fixed 24 Hz clock pacing (owner: worse), 3 surfaces / 1 ahead (tearing, "distorted mirror": the
  engine wrote into a surface still on screen; so no single-surface fallback), submit +20 ms after refresh.
- Swap timestamps: `IOMobileFramebufferSwapSetTimestamps(fb, uint32 kinds[], uint64 values[], count)`, kinds 1–7 fill
  seven 64-bit fields of the swap request (values in mach ticks). Accepted; all = now: no change; target times: worse.
- The background "shown" metric (async SwapWait) proved inconsistent for single-surface runs; trust the TV and the
  owner's eyes. Next: a test clip with a frame counter burned in, so held/skipped frames are visible on the TV.

### '===3' (12-bit 4:2:2 passthrough, the chip tunnels itself) — Dec 9
- `tools/swap3` unpacks our tunnel frames into the two planes (12-bit luma, interleaved Cb/Cr 4:2:2, 12 bits at the top
  of 16) and swaps them. **M1 (H13 pipe) refuses it: "verify_surfaces: No support for format".** Only '===1' works on
  the M1. Retry on the Mac mini (newer DCP), where it may be accepted (tvOS-like route).
- Same log: "IOMFBSupportsHeadOfLineSwaps not found" (a swap-queue feature this Mac does not advertise; may matter for
  pacing on newer chips).

### Stutter on the LG: later results (Dec 9, night)
- The black cover was not covering the LG when another app had a full-screen Space (owner saw the Terminal flash):
  fixed (`blackcover`: shielding window level, all Spaces). Earlier swap measurements were contaminated by it.
- With the cover fixed, `tools/mapping-tests.sh` (8 alternating surfaces, `dvswap WAIT=1`): baseline 22.8 fps,
  prealloc/prefetch 21.9, use count 18.1, fenced swaps 22.6, all three 23.7 (worst 70 ms). CPU load from software
  decoding does not hurt.
- Player (presenter thread, real-time, all three options): still ~1.6 late swaps per second (a frame held for two
  refreshes); submitting 10 ms after the refresh: same; 20 ms: worse. Without packing: worse, so not the engine.
- Open: why the player's swaps miss refreshes when dvswap's mostly do not. Next ideas: copy dvswap's exact loop
  (fixed clock, no wait) into the presenter; measure dvswap with the presenter's metric; '===3' (12-bit 4:2:2)
  passthrough so the chip packs the tunnel itself.

### Smoothness (Dec 9, late): owner saw Sol Levante (P5) lag in the dry run
- Measured with `--msg-level=vo=v` (vo_dvtunnel logs engine time and every gap over 50 ms between swaps).
- Fixes kept: libplacebo shader cache on disk (`~/Library/Caches/Suisui/cb1-shaders.cache`; mid-film compile spikes of
  130–170 ms gone); packing moved to the GPU as a second pass using CB1's GLSL rules verbatim (byte-identical to the
  CPU reference on LOTR and Sol; engine 19–20 ms per frame, only the 33 MB 8-bit frame is downloaded); frames packed 5
  ahead in the background (`vo_set_queue_params`, ring of 8 surfaces).
- Real cause of the regular stutter: **`--hwdec=videotoolbox-copy` stalls at every keyframe** (Sol: pairs of 125/165 ms
  gaps every 2 s = its GOP). With **`--hwdec=no`** (software HEVC, ~2 of 8 M1 cores): one gap at start-up only (frame
  35, the cover window appearing), otherwise smooth on LOTR and Sol.
- The built-in screen runs at 60 Hz, so 24p still judders there (3:2); on the LG in 24 Hz mode it does not.

### Live player: mpv `--vo=dvtunnel` (Dec 9)
- Source: `suisui/mpv`, branch `jinbei-dvtunnel` (on top of the Atmos PR branch; not committed yet):
  `video/out/vo_dvtunnel.c`, `meson.options` `cb1-dir`, `video/mp_image.{c,h}` keep FFmpeg's own AVDOVIMetadata as
  `mpi->av_dovi` (mpv otherwise converts it to libplacebo's form and drops it).
- CB1 part: `cb1-mac/lib/libcb1dv.a` (only CB1's metadata serializer, built by `build-tools.sh`); mpv uses CB1's
  FFmpeg through `cb1-mac/pkgconfig-ffmpeg` + `ffmpeg-include` and Homebrew's libplacebo 7.387.
- Build: `PKG_CONFIG_PATH=<cb1-mac>/pkgconfig-ffmpeg:/opt/homebrew/lib/pkgconfig meson setup build-dv
  -Dcb1-dir=<cb1-mac> -Dmanpage-build=disabled -Dbuildtype=release && ninja -C build-dv`.
- Run: `build-dv/mpv --vo=dvtunnel --hwdec=no --dvtunnel-cover=<suisui>/tools/blackcover
  --dvtunnel-cover-screen=LG <file>` (Mac in a DolbyVision mode). `--dvtunnel-internal=yes` = dry run on the built-in
  screen (pink). Dry run on LOTR: 24 fps, 0 dropped, 0 delayed, with sound.
- Limits: identity RPU only (P8.1), 3840 wide (letterbox ok), no subtitles/OSD; P5/P7 need CB1's GPU rebuild next.
- A Homebrew cleanup on Dec 9 at 12:53 removed many formulae; reinstalled: vulkan-headers, molten-vk, vulkan-loader,
  libplacebo, libass, fribidi. Still missing (optional): luajit, libarchive, libbluray, uchardet, rubberband, zimg,
  mujs, vapoursynth. The old Atmos-only `build/` may not run until they are back.
Owner: the first loop of the clip stuttered, later loops were smooth. Likely cause: each of the 96 surfaces is mapped
into the DCP's memory on its first swap (`IOMobileFramebufferAP::surface_map`); our timer only measures submission.
Live player design: a ring of 3–4 surfaces mapped once, filled by the GPU each frame (also avoids the slow CPU copy).

MacBook Air M1, macOS 27.0 (26A428), SIP on, **no TV plugged in**. Nothing installed, nothing injected, no visible swap made.
Probes and extracted strings: session scratchpad (rebuild from the commands below if needed); probe sources copied to
`tools/iomfb-probe.m`.

## Results first

- **One new, untested route: our own process puts the tunnel frame straight on the HDMI link through the display
  chip (IOMobileFramebuffer swap), bypassing WindowServer's compositing.** A normal unsigned process can open the
  framebuffer and start a swap. Whether the chip then passes the bytes untouched, and whether WindowServer lets our
  swap stay on screen, needs a test (first on the Mac's own screen, then with the TV).
- **The display chip (DCP) firmware has a real Dolby path:** a "passthrough" layer mode (full-screen, single layer,
  no scaling) and a "DoVi mode" HDR input with metadata copies, only for external displays. That is what tvOS drives.
  How a swap asks for it from macOS is not found (needs deeper reverse engineering or trial).
- **Infoframes are not the problem.** The `DolbyVision` link mode already sends the Dolby VSIF (the TV shows the DV
  badge and logs `isDolbyHDR = 2`); what's missing is the in-pixel metadata. A normal app can reach the infoframe call
  anyway (`IOAVServiceStartInfoFrame`).
- **No macOS process uses the backward display-management code.** Only HDRProcessing contains it; QuartzCore keeps
  only the YUV422-12-bit constant, not the class name tvOS's compositor loads. Confirms the Nov 27 finding.

## What the TV needs, bit for bit (from CB1 and libreelec-CB1)

- Link: **RGB 4:4:4, 8-bit, full range**, 3840x2160 (CB1 refuses TV-led otherwise: "HDMI mode rejected (RGB 8-bit
  required)"). The Mac's `DolbyVision` mode already gives this (TV log `HDMI 8BIT VIC:97 R444`).
- Signalling: the legacy Dolby VSIF = HDMI 1.4b VSIF (OUI 00-0C-03) with a **24-byte payload, all zero** except the
  HDMI_VIC byte for 4K 24–30 Hz timings (NVIDIA patch `nvkms-dv-vsif.h`). The Mac sends an equivalent: the TV logs
  `isDolbyHDR = 2` and starts its Dolby driver. **Signalling is not the gap.**
- Pixels (CB1 `pack_gles300.frag`, same as our `embedmd.py`): 12-bit 4:2:2 packed as R = C[11:4], G = Y[11:4],
  B = C[3:0]<<4 | Y[3:0]; Cb on even pixels, Cr on odd; metadata bit in the chroma LSB, XOR parity(C[11:1] ^ Y), 128-byte
  packets repeated 3x over pixels 0–3071. **Every one of the 24 bits per pixel must arrive unchanged**: any colour
  conversion, EDR scaling, dithering or gamma on the link breaks it.
- The Mac in DV mode is DisplayPort inside: the MacBook Air goes through the USB-C adapter's DP→HDMI chip, and the
  Mac mini's HDMI port is an internal DP→HDMI converter (MCDP29xx firmware present). Fine for 8-bit RGB.

## AetherEngine (Apple TV's TV-led DV)

It uses Apple's own path: `AVSampleBufferDisplayLayer` with the `DolbyVisionRPUData` attachment on each frame and
`AVDisplayCriteria` to switch the TV (tvOS only; its source says "No-op stub on iOS/macOS"). The Dolby conversion and
metadata embedding are then done by tvOS's compositor (`backward_dm`), which macOS lacks. On macOS the same calls end
in WindowServer's HDR10 path (what we measured: `ContentType: DolbyVision`, no metadata). **Nothing reusable on macOS.**

## Avenue 1: a bit-exact path to the link

Checked: IOMobileFramebuffer.framework exports, AppleCLCD2 registry properties, kernel strings for entitlements, DCP
firmware strings, a read-only probe (`openprobe.m`, `probe2.m`).

Evidence:
- `IOMobileFramebufferGetMainDisplay` → **success** from an unsigned binary; `IOMobileFramebufferSwapBegin` →
  success (swap id 45624, then `SwapCancel` → success; nothing shown). Only `GetLayerDefaultSurface` is refused
  (`kIOReturnNotPrivileged`). The only IOMFB entitlements in the kernel are `com.apple.private.iomfb.set-block`
  (+`-client-profile`), which gate the generic "set block" parameter calls, not swaps.
- Swap API (strings in the framework): `SwapSetLayer(fb, layer, IOSurface, CGRect src, CGRect dst, uint32 flags)`,
  `SwapEnd`, `SwapWait`; per-swap colour controls exist (`SwapSetColorMatrix`, `SetGammaTable`, `SwapSetDisplayEdr`,
  `SwapSetLayerEDRCompensation`, `SwapSetToneMapConfig`), plus `EnableDisableDithering`, `EnableCRCNotifications`.
  tvOS's QuartzCore drives DV with exactly these calls; the library is the same on macOS (identical exports).
- DCP firmware strings: `verify_passthrough`: "passthrough layer has to be the only layer enabled", "must be
  fullscreen", "cannot have dest offsets", "cannot scale passthrough formats", and "passthrough formats not supported"
  (on which chips is unknown). HDR input: "DoVi mode can only be enabled for external display", "Metadata copy value
  outside the limits", "Metadata valid value…" = the chip can carry the 3 metadata copies itself.
  Runtime properties: `enableDither`, `edrScaleinGP`, `GCPBypassesEDRPixels`, `wideGamutPassthrough`,
  `exportCRCAtVBI`. Asahi Linux's driver shows each swap surface has a colour space, and `NATIVE` (12) = no
  conversion (they use it for external displays).
- External framebuffer `dispext0` exists with no TV (`IOMFBNumLayers` max 2); `OpenByName("dispext0")` returned
  bad-argument (the framework names it `external-0`; not retried).

Verdict: **needs a test.** Open questions only a run answers: (a) does our `SwapEnd` reach the glass while
WindowServer also swaps (it may overwrite us on its next frame, or the kernel may refuse a second swapping client);
(b) how to ask for native colour space / passthrough from userland (likely the `flags` of `SwapSetLayer` or the
IOSurface's colour attachments); (c) does the 8-bit DV tunnel survive (dithering off via `dither off`).
Risk: a malformed swap can, at worst, panic the Mac (DCP firmware). Not tried on the screen for that reason.

## Avenue 2: sending Dolby signalling ourselves

Evidence: IOKit exports `IOAVServiceStartInfoFrame(service, 32-byte frame)` (user-client selector 17),
`IOAVServiceSetHDRStaticMetadata`, `IOAVVideoInterfaceSetColorDitherRemoval` (selector 8),
`IOAVControllerGetCRCData(controller, index, 16-byte out)` (selector 12). `IOAVServiceCreateWithService` opens the
DCPAV service from a normal process (as MonitorControl does for DDC); CRC read returns `kIOReturnNoPower` with no TV
(i.e. reachable, not refused). Infoframe types: 0x81 vendor-specific, 0x82 AVI, 0x87 DRM. The kernel's only IOAV
entitlements gate the HDMI CEC port and display memory, not these.

Verdict: **works but doesn't help** for TV-led DV: the VSIF is already right. Useful side tool: `GetCRCData` may give
a frame CRC of what leaves the Mac = a bit-exact check without reading the TV (to confirm with the TV plugged in).

## Avenue 3: anything missed

- `HDRBackwardDisplayManagement` class/strings: only in HDRProcessing (+ libobjc's tables). QuartzCore references
  `kHDRProcessingDisplayColorFormat_YUV422_12BITS_DP` only. No SkyLight/CoreDisplay/AVFoundation caller.
- `ContentType: DolbyVision` (P5) vs `HDR10` (P8.1) per video: already measured Nov 27; changes nothing (no metadata
  embedding either way).

Verdict: **blocked** (Apple's compositor glue absent; same as Nov 27).

## Checking it without the TV: what software can and can't see

- Read back the scanned-out frame: `IOMobileFramebufferCopyLayerDisplayedSurface` is refused for every layer
  (`kIOReturnNotPrivileged`), like `GetLayerDefaultSurface`. ScreenCaptureKit only sees WindowServer's composition, so
  it can't judge a route that bypasses WindowServer (and it saw nothing wrong on the window route either: the damage
  happens after it). With our own swap, the surface we send *is* the input; `embedmd.py --check` on it passes by
  construction. The question is what the display chip does after it, and no readable software tap shows that.
- Link CRC (`IOAVControllerGetCRCData`): reachable but returns `kIOReturnNoPower` on every controller, even the lit
  internal panel. It probably needs CRC switched on (DCP strings: `dp-crc-support`, "DPTX crc enable",
  `iomfb_force_crcs`), and its sink is the DP→HDMI chip, so it only means something with a display plugged in.
- So **no TV-free check can settle it**: the TV log is the test (`Set to HDR Mode = 2` / "MD Parser Init" = valid
  metadata received; "No Dolby HDMI MetaData Received" = bytes altered). Tool ready: `tools/dvswap`
  (compiled, never run).

## Built-in screen tests (Dec 9, owner OK'd; tools in `tools/`)

- `crclisten`: CRC and vsync notifications enable fine (0x0) but **never arrive** to a second client (0 callbacks in
  2–3 s, also with a dispatch queue). The chip's checksum can't be read this way: step 2 blocked.
- `emptyswap`: a swap with no layer (and one with a red background colour) is **accepted** (SwapEnd 0x0). The display
  chip takes swaps from a normal app.
- `panelswap`: a swap with our own full-screen BGRA surface is **refused at SwapEnd with `kIOReturnBadMedia`
  (0xe00002d1)**, for every layer flag tried (0 and single bits up to 0x10000) and every surface kind (plain, global,
  write-combined, CVPixelBuffer-backed). No kernel log reason. So the kernel checks the surface itself (where its memory
  comes from, or a property WindowServer's surfaces carry). Finding what it wants means disassembling the kernel's
  IOMFB swap path: stopped there, as agreed.
- ~~Verdict: blocked by the kernel's surface check~~ → **solved the same day by reverse engineering** (below).

## Reverse engineering, Dec 9 afternoon: the passthrough route works on the built-in screen

From the kernelcache (`IOMobileGraphicsFamily-DCP`, `AppleMobileDispH13G-DCP`) and the DCP firmware log:
1. "Bad media" = `IOMobileFramebufferAP::surface_map`: the surface's cache mode must be **0x700** (real-time cache,
   "display RT fetch"); else 0xe00002be+0x13. Fix: `kIOSurfaceCacheMode = 0x700`.
2. Then the firmware said "verify_surfaces: No support for format" for `BGRA`; `ARGB`, `RGBA`, `l10r`, `w30r` are
   accepted. **Our own frames reached the glass** (owner saw colour flashing, alternating with WindowServer).
3. The DCP format table (`IOMFB::getPixelDefEj` → `Table`, 79 entries) marks three formats as **passthrough** (kind 2,
   `IOMFB::isPassthrough`): **`===1`** (32-bit packed, same layout as BGRA = the 8-bit RGB DV tunnel), `===2` (12-bit
   4:4:4), `===3` (12-bit 4:2:2). `===1` was first refused with "passthrough layer has to be the only layer enabled";
   after clearing layers 1–3 in our swap it is **accepted**, and the firmware logs **"dither, enabled: No"** for each of
   our frames (back to Yes for WindowServer's). That is the hardware bypass tvOS uses.
4. WindowServer fighting: with an opaque black full-screen window and the cursor hidden (`blackcover`), it redrew ~2
   times in 2 s while we sent 53 frames; without it, every frame. A player would keep that black window up.

Not provable without the TV: that the bytes leave bit-exact on the external port in DV mode (the internal panel has no
DV), and that `===1`'s byte order matches our BGRA tunnel frames (same table fields as BGRA; if colours come out
swapped, reorder bytes). No software tap exists (scanout read-back privileged, CRC notifications not delivered).

**Verdict: promising, needs the TV test.** All of it userland, SIP on, no entitlement.

## LOTR test clip (Dec 9)

- `suisui/cb1-mac/bin/cb1-tunnel <file> <start s> <frames> <out.bgra>` (source `tools/cb1-tunnel.c`,
  built by `build-tools.sh`): decodes with CB1's FFmpeg, turns each frame's RPU into CB1's exact metadata packets
  (`dvbridge_prepare_output` → `dvbridge_packets`) and packs/embeds them as CB1's `pack_gles300.frag`. Pixels = the
  10-bit base moved to CB1's canonical 12-bit BT.2020 YCbCr, exact only for identity RPU mappings (checked per frame).
- Clip: `~/Movies/dv-test/tunnel/lotr-45s.bgra`, LOTR 45–49 s (lava), 96 frames, 3.2 GB; rendered in 3 s.
- `tools/checktunnel.py` (decodes like a TV): every checked frame has 2 packets, 222 bytes of metadata, all 3
  copies CRC-valid, metadata id changing with the scene; luma identical to the film (0 of 8.3 M pixels differ).
- `dvswap` plays a frame file in a loop at 24 fps (preloads every frame into its own surface: copying during playback
  only reached 14.8 fps). Dry run on the built-in screen (`INTERNAL=1 PF=ARGB`): 96 frames in 3.97 s, 0 late. The
  picture shows pink there (raw tunnel bytes as colours), as expected.
- In the real player this is done live per frame (on the GPU, like CB1 in Kodi); pre-rendering is only for this test.

## Test to run when the Mac is on the TV (about 15 min, owner present)

Short version: `compare/set DolbyVision 24 12`, then `./blackcover 60 LG &`, then
`./dvswap ~/Movies/dv-test/tunnel/lotr-45s.bgra 40`. Success = the pink turns into the lava scene and the TV log shows
`Set to HDR Mode = 2`. Restore with `compare/set HDR10_RGBFullRange 60 12` then `120 12`. Details below.

Tool: `tools/dvswap <frame.bgra> [seconds] [flags]`. It opens the external framebuffer, turns dithering off,
swaps the frame as one full-screen layer every ~16 ms, logs each return code and the link CRC before and during the
swap, then turns dithering back on. Frame: `embedmd.py` output of the IPT tunnel frame (`~/Movies/dv-test/`).

0. (Optional, no TV) On the Mac's own screen: swap one solid-colour IOSurface through `IOMobileFramebufferSwapSetLayer`
   + `SwapEnd`, then let WindowServer redraw. Tells whether a second client can show anything at all. Save work
   first (panic risk, small).
1. TV on HDMI 1, Mac in `DolbyVision` 3840x2160 @ 24 (`compare/set DolbyVision 24 12`); `tools/dither off`.
2. `./blackcover 40 &` on the TV screen (edit it to pick the LG screen: `NSScreen.screens` by name), then
   `dvswap <frame> 30` (defaults: `===1` passthrough, cache 0x700, layers 1–3 cleared). Check the DCP log
   (`log show --last 1m --predicate 'eventMessage CONTAINS "[DCP"'`) for refusals. Control run: `PF=ARGB dvswap …`.
3. Read the TV log (`isDolbyHDR|Set to HDR Mode|MetaData`): **`Set to HDR Mode = 2` = success** (bytes intact,
   the TV decodes the tunnel: picture turns from pink to correct). Also read `IOAVControllerGetCRCData` twice with
   frames differing only in one LSB: CRC change = LSBs reach the link.
4. If the swap shows but `HDR Mode` stays 0/1: try `SwapSetColorMatrix` identity and `SwapSetLayerEDRCompensation(1.0)`;
   if WindowServer overwrites us: stop here (would need WindowServer out of the way = not safe).
Restore: `dither on`, `set HDR10_RGBFullRange 60 12` then `120 12`.

If step 3 succeeds, the app route is: mpv renders → Apple's `HDRProcessor`/`HDRBackwardDisplayManagement` (works
offline, Nov 26) → our metadata embedding → our own IOMFB swap. All userland, SIP on.

### Owning the TV's screen instead of covering it — Dec 12
- Measured with the chip's frame info (WindowServer swaps on the TV in 5 s, another app animating a window there at
  30 fps): nothing 150; Suisui's black shielding cover 0–1; `CGDisplayCapture` 150; `CGDisplayCaptureWithOptions`
  (`kCGCaptureNoFill`) 150. Capture no longer shields anything on macOS 27: the cover is the only working method.
- Public display modes (`CGDisplayCopyAllDisplayModes`, 281 on the LG) carry resolution and refresh only, no colour
  mode; the 84 Dolby Vision modes exist only in `CADisplay`. So `kCGConfigureForAppOnly` (auto-revert on exit) can't
  select Dolby Vision.
- `CGSConfigureDisplayEnabled(false)`: WindowServer stops (0 swaps), but the link goes down: our 48 swaps are accepted
  and never shown. And `kCGConfigureForAppOnly` did NOT revert it at exit: the TV stayed disabled until re-enabled
  with `CGSConfigureDisplayEnabled(true)` permanently. Dead end, and dangerous.
- Not tried: `IOMobileFramebufferSwapSecureLayer` (protected-video layer; signature and entitlements unknown).
- Direct-to-display (Apple's documented path: opaque full-screen Metal layer in a native full-screen Space): it does
  bypass WindowServer's composition (48 Metal frames, 0 swaps reported by frame info; a small window over it brings
  them back). But the frame info stops for that route and `IOMobileFramebufferCopyLayerDisplayedSurface` is refused
  (0xe00002c1, Apple's processes only), so its bytes can't be checked; a Metal drawable is an ordinary BGRA layer, which
  the chip colour-manages and dithers. Our own `===1` surface as the full-screen layer's contents is composited by
  WindowServer (264 swaps, layer-0 CRC differs from our direct swap's): WindowServer won't carry the exact tunnel.
  Verdict: the cover plus our own passthrough swaps remains the only working route.

## Dolby sound and the TV's Dolby Vision (Dec 30, LG C4, TrueHD)

- With the picture already in Dolby Vision, changing the sound output's physical format makes the TV leave it for about
  0.4 s (`isDolbyHDR` 2, 0, 2); starting and stopping the sound afterwards doesn't. In two starts out of two with that
  drop on one film, the TV then took TrueHD for PCM at 192 kHz (a hiss); never in three starts with the format set before.
- The format doesn't outlive the program that set it, and while it is set macOS's default output is the Mac's speakers.
- A black first tunnel image sent right after the mode change made no difference.
- Set before the mode change and held: one lock, one mute, MAT recognised.
- E-AC-3 has look-alikes in the TV's list (`cec3`, `cc+3`, `cd+3`, all 192 kHz). Holding `cec3` while mpv asks for `cc+3`
  is still a change during the film: `isDolbyHDR` 2, 0, 2 again. With `cc+3` held: one lock and both badges together, in
  the two starts the TV logged.
- The mouse on the real TV (228 images with it moving): 42 ms between readings, 9 in 10 under 48 ms.
