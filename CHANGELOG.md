# Changelog

Each release on GitHub takes its notes from its section here.

## v0.2.2

- Mac mini: the TV on the HDMI port is found when macOS also lists an empty USB-C port. Suisui took that port for the
  TV and reported no Dolby Vision. `suisui-mode info` now also shows the displays macOS lists.
- Dolby Vision and Atmos switch on together. The TV's Dolby sound format is set before its picture mode; changed during
  the film, it made the LG C4 leave Dolby Vision for half a second (a purple flash) and could turn TrueHD into a hiss.
- Subtitles of HDR Blu-rays keep a dark, clean edge: their brightness was misread, which made the shadow grey and the
  letters dim.
- An app's player drawn over the film (WebKit overlay) moves more smoothly, and its frosted glass now blurs the film.
- The black window that hides the desktop goes away when the TV's picture is lost during a film.

## v0.2.1

- An add-on for AIOStreams' Mac libraries: Suisui's files and one replacement libmpv, about 9 MB, with the rest of their
  package untouched. Not published as a release of its own: it is part of v0.2.2.
- The library loads on macOS 11 and later, so a player still opens on Macs where Suisui itself can't play.

## v0.2.0

- Frame timing: players dropped and repeated frames 2-3 times a second (found and fixed by @piroh-a, #1).
- Mac mini: the display is found under either of its driver names, and Dolby Vision goes back to HDR10 without a green
  picture (found and reported by @kenken7429). Checked on a simulated Mac mini M4, not on a real one.
- The Mac's screens stay on during a film: an idle Mac used to turn the TV off.
- CB1 R3.0.0: profile 7 layer pairing and decoder fixes.
- Works with any player's FFmpeg: the engine carries its own and reads the Dolby Vision metadata itself.

## v0.1.3

- CB1 R2.2.0: picture profiles, better profile 7 playback and stability, with its FFmpeg and libplacebo.
