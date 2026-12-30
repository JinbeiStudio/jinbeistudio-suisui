# Suisui

Suisui, by Jinbei Studio, brings **TV-led Dolby Vision** to Apple silicon Macs: the TV's own Dolby Vision processing,
as from an Apple TV or a Blu-ray player, over HDMI, with System Integrity Protection on.

Out of the box, a Mac sends HDR10 to a TV: its display driver has Dolby Vision modes, but nothing in macOS feeds them.
Suisui rebuilds each frame exactly, packs it with its Dolby Vision metadata into the HDMI Dolby Vision tunnel, and
hands it to the Mac's display controller without going through macOS's compositor, so the TV decodes the film itself.
[How it works](docs/how-it-works.md).

> **Status: early.** Tested on TV with a MacBook Air (M1) and an LG C4, and checked by automated tests (below) that run
> without a TV. Suisui uses private macOS interfaces, so a macOS update may break it. Reports from other Macs and TVs
> are welcome.

## Dolby Vision profiles

| Profile | Support | Verified by |
| --- | --- | --- |
| 5 | Yes | end-to-end playback (generated clip), engine tests |
| 7 FEL | Yes, with the enhancement layer rebuilt | engine tests (in-memory frames); end-to-end with a real film, local only |
| 7 MEL | Expected (same path as FEL) | not tested: no sample |
| 8.1 | Yes | end-to-end playback, frame rates, hardware decoding |
| 8.2 | Yes | end-to-end playback (8.1 metadata over an SDR base, as dovi_tool can't make 8.2) |
| 8.4 | Yes | end-to-end playback (HLG base) |
| 10 (AV1) | Expected (AV1 decoded by dav1d) | not tested: no sample |
| 9, 20, legacy | No | |

## Pictures, frame rates and sound

| | Support | Verified by |
| --- | --- | --- |
| 3840×2160 | Yes | end-to-end playback |
| Smaller pictures (1080p, cropped sizes such as 1904×800) | Scaled into the 4K signal, as CB1 does | end-to-end (1080p), engine tests (cropped sizes) |
| Letterboxed films | Bars coded black, as CB1 codes them | engine tests |
| Chroma sited top-left (UHD Blu-ray) | Yes | end-to-end |
| 23.976, 24, 25, 29.97, 50, 59.94 fps | Each frame shown once, at the film's own rate | end-to-end (simulated screen at each rate) |
| 24 fps on a 60 Hz screen | Regular 3:2 rhythm | end-to-end |
| Hardware decoding (VideoToolbox) | Same frames as software decoding, about 5× less CPU | end-to-end, byte for byte |
| Sound passed through (TrueHD/Atmos, E-AC-3) | Video stays in sync | end-to-end (sync only: no receiver in the tests) |
| Dolby Vision and Dolby sound together | The TV's sound format is set before its picture mode, so it switches once | simulated Mac and TV |

## Player features

| | Support | Verified by |
| --- | --- | --- |
| Subtitles and on-screen messages | Drawn into the film, in its own colour coding, as CB1 does for Kodi | end-to-end |
| Blu-ray picture subtitles | HDR discs' at their own brightness, SDR ones as white as the controls | end-to-end |
| Pause | A paused picture follows new subtitles, messages and controls | end-to-end, unit tests |
| Any FFmpeg | A player can keep its own: the engine carries CB1's and reads each frame's raw Dolby Vision data (HEVC; AV1 still needs CB1's) | end-to-end, byte for byte against Homebrew's FFmpeg, profile 7 FEL included (local film) |
| Seek, dropped frames | The picture on screen is never overwritten | unit tests |
| TV mode | Switched to Dolby Vision at the film's rate before the first frame, and back at the end, even when the app quits or crashes mid-film (the cover outlives it and restores the mode) | end-to-end (stand-in switcher), cover-restore |
| Match content (other videos) | HDR10/HLG videos switch the TV to HDR10, SDR videos to SDR, at their frame rate or a multiple (25 fps at 50 Hz), as Kodi and Apple TV do; only modes the TV offers; back after the video | unit tests (mode choice on four kinds of TV), end-to-end (stand-in switcher) |
| Low-latency Dolby Vision | For TVs and projectors without TV-led (or `output=lldv`): mpv maps the film to the TV's own target, read from its EDID, with `bt.2390` | end-to-end (stand-in switcher), unit tests (EDID) |
| Lip sync | The player knows when each frame reaches the screen | unit and end-to-end tests |
| MacBook and Mac mini | The TV is found on either, gets one intact frame per refresh, and stays on during the film | simulated MacBook Air M1 and Mac mini M4 with an LG C4 (`tests/run.sh sim`) |
| Apps on AIOStreams' Mac libraries | A film plays TV-led on their own libraries plus Suisui's package, and the TV gets its mode back, also when the app is killed | the package (`players/mpv/aiostreams/`) on the simulated LG C4 (`tests/run.sh recipe`) |
| Mouse pointer | Drawn by the engine at the last moment before each frame, as Kodi draws its own: about one frame behind the mouse, moving at the film's rate | unit and engine tests |
| An app's own controls (web page) | Drawn over the film, only when they change, with their animations; frosted glass (CSS `backdrop-filter`) blurs the film behind it | overlay, session and engine tests |

## Engines, players and overlays

Suisui is built from parts: an **engine** rebuilds and packs each frame, a **player** adapter hands frames to Suisui,
and an optional **overlay** plug-in draws an app's own interface over the film. These lists grow as parts are added.

| Engine | Status | Licence |
| --- | --- | --- |
| [CB1](https://github.com/CroqueMr/CB1) (`engines/cb1/`) | Supported: CB1's Master Reference rebuild and transport, on the GPU through MoltenVK | GPL-2.0-or-later |

| Player | Status | Notes |
| --- | --- | --- |
| [mpv](https://mpv.io) (`players/mpv/`) | Supported: the player, and libmpv for apps that embed mpv | Patches and a build script; `suisui.lua` sends Dolby Vision films to Suisui |
| IINA and other mpv-based apps | Not tested | Should work with Suisui's libmpv |

| Overlay | Status | Notes |
| --- | --- | --- |
| WebKit (`overlays/webkit/`) | Supported | For apps whose controls are a web page (`WKWebView`) in the same process as the player; not Electron, native controls or a separate app |

## What you need

- An Apple silicon Mac whose HDMI output offers a Dolby Vision mode for your TV (`suisui-mode info` lists them).
- A Dolby Vision TV.
- To build: [Homebrew](https://brew.sh) and the Xcode command-line tools (`xcode-select --install`).

## Install

With [Homebrew](https://brew.sh), mpv with Suisui, prebuilt by the release (replaces Homebrew's `mpv`):

```sh
brew tap jinbeistudio/suisui https://github.com/JinbeiStudio/jinbeistudio-suisui
brew install jinbeistudio/suisui/mpv-suisui   # the full name also tells Homebrew to trust this tap
```

For apps that embed mpv, each [release](https://github.com/JinbeiStudio/jinbeistudio-suisui/releases) has a libmpv kit: libmpv with
Suisui and every library it needs, in one folder, played through by the release tests before publishing.
Apps on [AIOStreams' Mac libraries](https://github.com/AIOStreams/libs) can keep those and lay the smaller add-on over them: Suisui's
files and one libmpv, for the exact release of theirs named in its `AIOSTREAMS_LIBS`.

## Build

To build it yourself instead of installing it (GitHub's release pipeline runs these same steps):

```sh
brew bundle                  # build tools and libraries (Brewfile)
./build.sh                   # Suisui, the CB1 engine and its FFmpeg (first time: about 20 minutes)
players/mpv/build.sh         # mpv 0.42.0 with Suisui's video output (--libmpv for apps)
players/mpv/package.sh       # optional: the libmpv kit for apps, in dist/ (after build.sh --libmpv)
```

`MPV_PIN=aiostreams` builds on AIOStreams' mpv instead (`players/mpv/aiostreams.pin`); `MPV_REPO` and `MPV_REF` pick
any other mpv the patches apply to.

## Play

The Homebrew `mpv` loads Suisui's script itself. With your own build, copy `players/mpv/suisui.lua` into mpv's scripts
folder (`~/.config/mpv/scripts/`), then play as usual:

```sh
players/mpv/mpv/build/mpv film.mkv
```

Dolby Vision films play TV-led (or low-latency on a TV without TV-led); other videos switch the TV to their dynamic range and frame rate (match content). Options in `~/.config/mpv/script-opts/suisui.conf`:

| Option | Default | |
| --- | --- | --- |
| `screen=` | the first external screen | part of the TV's screen name, if several screens are plugged in |
| `hwdec=` | `videotoolbox-copy` | the Mac's video decoder; `no` for software |
| `subtitle_hold=` | `yes` | keep the TV's full-frame area while subtitles are on, instead of switching at every line |
| `pointer=` | `yes` | draw the mouse's pointer on the TV while it moves (macOS's own is hidden there during the film) |
| `gui_nits=` | 203 | white of subtitles and controls, in nits |
| `enabled=` | `yes` | `no` plays Dolby Vision films as mpv usually does |
| `match_range=` | `yes` | match content: other videos switch the TV to HDR10 or SDR |
| `match_rate=` | `yes` | match content: the TV at the video's frame rate (or a multiple) |
| `output=` | `auto` | `auto`: TV-led if the TV offers it, else low-latency; `tvled` or `lldv` to choose |
| `lldv_peak=` | the TV's | low-latency target in nits (read from the TV's EDID; 1000 if it can't be read) |
| `lldv_curve=` | `bt.2390` | mpv's tone mapping in low-latency (closest to the LG C4's own Dolby Vision playback in frame comparisons) |

## Integration

The player owns decoding, timing, audio, subtitles and its interface. Suisui owns the frame rebuild (through its
engine), the Dolby Vision metadata, the TV's mode and presentation. A player adapter calls a small C session
(`include/suisui_session.h`): open it, then for each frame `submit`, `wait` and `show`, then `close`.
`players/mpv/patches/0003-*.patch` is a complete example. New players are welcome in `players/<name>/`.

## Repository layout

| Path | Content |
| --- | --- |
| `core/` | Display library, session, the cover (`suisui-cover`) and the mode switcher (`suisui-mode`) |
| `include/` | Public C interfaces: session, engine, overlay, display |
| `engines/cb1/` | Engine on CB1, and the build of CB1 with its patched FFmpeg and libplacebo |
| `overlays/webkit/` | An app's own web-page controls drawn over the film |
| `players/mpv/` | mpv patches, build script and Lua script |
| `tests/` | Unit, engine, overlay and end-to-end tests (`tests/run.sh`), code checks (`tests/quality.sh`) |
| `docs/` | How it works, licensing, the TV checklist |
| `research/` | Probes and notes from the investigation (not built) |

## Tests

```sh
tests/run.sh                 # or: tests/run.sh unit engine webkit e2e
tests/quality.sh
```

They need no TV: the display runs headless, on a simulated screen at the film's rate, and the clips are generated
(`tests/clips/make-clips.sh`). A real dual-layer profile 7 film can be given with `SUISUI_P7_CLIP=<file>`. What only a
TV can show is in [the TV checklist](docs/tv-checklist.md).

## Limits

- Tested on one Mac (MacBook Air M1) and one TV (LG C4). Other Macs are untested. On a Mac without a built-in screen
  (Mac mini, Mac Studio), the HDMI port sits on the main display controller rather than the external one: Suisui uses
  it when no external one has a screen (the log names the one used, `dcp` or `dcpext`), but this hasn't run on one
  yet. A USB-C to HDMI adapter takes the path tested here.
- Low-latency Dolby Vision: the TV's target is read from its EDID through macOS's description of the display; this
  hasn't been checked with a TV plugged in yet (if it can't be read, 1000 nits, or set `lldv_peak=`).
- macOS keeps drawing its own desktop; a black cover window keeps it off the TV during a film. Other apps showing
  windows on the TV's screen can disturb playback.
- Conversions (HDR10 or HDR10+ to Dolby Vision) are not available: CB1's are tied to Linux graphics.

## Licence

GPL-2.0-or-later, like CB1 and mpv: free to use, change, share and sell, provided whatever is distributed with it
stays open under the GPL. See [licensing](docs/licensing.md).

No affiliation with or certification by Dolby or Apple.

## Thanks

[CB1](https://github.com/CroqueMr/CB1) for the Dolby Vision rebuild and transport, [mpv](https://mpv.io),
[FFmpeg](https://ffmpeg.org), [libplacebo](https://code.videolan.org/videolan/libplacebo),
[MoltenVK](https://github.com/KhronosGroup/MoltenVK), [dovi_tool](https://github.com/quietvoid/dovi_tool), and the
[Asahi Linux](https://asahilinux.org) and [CoreELEC](https://coreelec.org) projects, whose open work on Apple's display
controller and on TV-led Dolby Vision guided this one. [piroh-a](https://github.com/piroh-a) for the frame timing fix
and [kenken7429](https://github.com/kenken7429) for finding the Mac mini's display controller.
