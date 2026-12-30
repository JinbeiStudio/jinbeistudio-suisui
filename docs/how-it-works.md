# How Suisui works

## The problem

A TV shows Dolby Vision in one of two ways:

- **TV-led (standard) Dolby Vision**: the player sends the film's own picture and Dolby Vision metadata, and the TV's
  Dolby Vision engine maps it to that TV's panel. This is what Apple TV, Android TV boxes and Blu-ray players do, and
  what the film was graded for.
- **Player-led (low-latency) Dolby Vision**: the player maps the picture itself and sends the result. Macs can do this
  one, but the picture is the player's interpretation, not the TV's.

macOS can switch an HDMI output to the standard Dolby Vision mode, but nothing in macOS can feed it: the system's
compositor (WindowServer) builds every frame itself, and the code Apple uses on Apple TV to pack Dolby Vision into the
signal isn't in macOS.

## What Suisui does

1. **Rebuild the film's picture exactly** (the engine). The CB1 engine runs CB1's rebuild on the GPU (through MoltenVK):
   base layer, Dolby Vision mapping and, for profile 7, the enhancement layer, giving the picture the TV expects.
2. **Pack it into the Dolby Vision tunnel**: the picture is carried in an ordinary 8-bit RGB signal, with the Dolby
   Vision metadata embedded in the pixels, as the HDMI tunnelling format specifies (CB1's transport).
3. **Show it without WindowServer** (core's display library): the packed frame is handed straight to the Mac's display
   controller as a passthrough layer, one frame per refresh of the link, so no colour management, scaling or
   compositing touches it on the way. The TV recognises the tunnel and processes the film itself.
4. **Keep macOS quiet on that screen** (the cover): a black, non-activating panel covers the TV's screen, so
   WindowServer has nothing to redraw there. Each redraw it made would take a refresh from the film (a stutter) or send
   a frame without Dolby Vision (the TV drops out of Dolby Vision for a moment).

All of this runs with SIP on: no system file is changed, no process is injected, no kernel extension is installed. It
does use private macOS interfaces (the display controller's), which a macOS update may change.

## Dolby sound

Changing the TV's sound format while it shows Dolby Vision makes it (LG C4) drop out for about half a second, and sometimes
take TrueHD for ordinary sound, which is heard as a hiss. `suisui-mode dolbytv <fps> truehd` therefore sets the format
first, then the picture mode, and the TV wakes up once with both. macOS undoes a format when the program that set it
ends: a small copy of `suisui-mode` holds it until `back`, or until the player is gone.

## Subtitles and player controls

The tunnel must be the only thing on screen, so anything drawn over the film is blended into it before packing, the way
Kodi hands its interface to CB1: the overlay is converted into the film's own colour coding, so it keeps its colours
after the TV's Dolby Vision processing, and the metadata stops the TV from blacking out bars while it shows.

- Subtitles and the player's on-screen display come from the player (mpv draws them).
- An HDR disc's picture subtitles hold PQ levels: they are converted to the layer's, or their shadow would turn grey.
- Apps whose controls are a web page (the WebKit overlay plug-in) get their own page captured from inside the app, only
  when it changed, with only the changed part uploaded. Under the cover it is the window as macOS draws it, with its
  animations and glass effects; WebKit's snapshots, without either, are the fallback. The page
  can't blur the film, which isn't in it: the plug-in tells the engine where its glass is (`backdrop-filter`), and the
  engine blurs the film there before drawing the page on top.

## Parts

| Part | Does |
| --- | --- |
| `core/` | display library, session (what a player calls), the cover and the mode switch tool |
| `engines/cb1/` | the CB1 engine plug-in, and the build of CB1 with its patched FFmpeg and libplacebo |
| `overlays/webkit/` | the WebKit overlay plug-in |
| `players/mpv/` | mpv's video output (patches), its build script and a script that sends Dolby Vision films to it |

A player calls the session: `open`, then for each frame `submit` (frames ahead too), `wait` and `show`, then `close`
(`include/suisui_session.h`). Engines and overlay plug-ins are loaded at run time, so core stays independent of them.

## Supported

- Dolby Vision profiles 5, 7 (both layers), 8.1, 8.2, 8.4 and 10 (AV1), from 1280 to 3840 pixels wide (smaller
  pictures are scaled into the 4K signal).
- Apple silicon Macs with an HDMI output that offers a Dolby Vision mode for the TV.
- Tested on a MacBook Air (M1) with an LG C4. Other Macs and TVs: not yet.
