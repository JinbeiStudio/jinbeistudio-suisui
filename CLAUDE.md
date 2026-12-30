# CLAUDE.md

Guidance for Claude Code (and people) working on Suisui. What it is and how it works: `README.md`,
`docs/how-it-works.md`.

## Commands

- Setup: `brew bundle`.
- Build everything: `./build.sh` (CB1's FFmpeg and libplacebo once, then core, the CB1 engine and the WebKit overlay,
  into `build/`). Parts alone: `core/build.sh`, `engines/cb1/build.sh`, `overlays/webkit/build.sh`.
- mpv: `players/mpv/build.sh` (player) or `--libmpv` (for apps); `MPV_REPO`/`MPV_REF` pick another mpv.
- AIOStreams' Mac libraries with Suisui: `players/mpv/aiostreams/package.sh`; `recipes/suisui.sh` there is written as a
  recipe of their `libs` repo, to be added to it unchanged.
- `tests/run.sh recipe` plays that package on the simulated LG C4; `SUISUI_APP=<app>` adds a whole app built with it (a
  copy with its own home folder; opens a window for about 15 s).
- Tests: `tests/run.sh [unit] [engine] [sim] [webkit] [e2e] [recipe]`; quality: `tests/quality.sh`. Both run in CI
  (`.github/workflows/ci.yml`). Run both before committing.
- `sim` runs the real display code and mode switcher against a simulated Mac (MacBook Air M1, Mac mini M4) and LG C4
  (`tests/sim/`). A bug found on real hardware is first reproduced there, then fixed.
- `tests/tv/check.sh`: half a minute on the real TV with a verdict, for what the simulator can't vouch for (the TV's own
  decoding, the sound driver, a new macOS).
- Frozen engine reference: after a deliberate change to the engine's output, `SUISUI_UPDATE_REFERENCES=1
  tests/run.sh engine`, and say why in the commit.

## Layout and boundaries

- `core/`: display library (`suisui_display.c`: surfaces, presenter, cover), session (`suisui_session.c`: what a
  player calls), `cover.m` (`suisui-cover`), `mode.m` (`suisui-mode`). Public headers in `include/`.
- `engines/<name>/`: engine plug-ins (`include/suisui_engine.h`), loaded with `dlopen`. `engines/cb1/` is GPL-2.0-or-later
  because it compiles CB1's sources (fetched at `CB1.pin`, never stored here).
- `overlays/<name>/`: overlay plug-ins (`include/suisui_overlay.h`), loaded with `dlopen`.
- `players/<name>/`: player adapters. mpv: `patches/` (format-patch series on the pinned `mpv.pin`), `build.sh`,
  `suisui.lua`.
- `research/`: probes and the investigation's journal; not built, not maintained.

## Rules

- Never turn SIP off, inject into or patch system processes, or install kernel extensions. Suisui must work with SIP
  on; private interfaces are used read/write only from our own processes.
- Everything is GPL-2.0-or-later (one licence, like CB1 and mpv). Code built on CB1 still lives in `engines/cb1/`,
  so engines stay swappable plug-ins.
- Interfaces in `include/` are plain C with no player types. Any change to a struct or function bumps its `*_API`
  number; add fields at the end of structs.
- Every source file starts with an SPDX licence tag (`tests/quality.sh` checks).
- Nothing personal in the repo: no home paths, addresses, e-mails or TV logs (they hold the LAN address).
- Tests follow one pattern: a small program per test, inputs built in memory, valid and invalid cases, `assert`, exit 0
  (passed) or 77 (skipped: what it needs isn't there). A new feature comes with its test.
- Comments: English, short (one line, two at most), say why, not what.
- A release's notes are its section of `CHANGELOG.md`: write it before tagging, in plain words, crediting contributors.
- The README's support tables (profiles, pictures, features, engines/players/overlays) list only what a test verifies,
  with that test named. A new engine, player, overlay or feature updates them in the same change.

## Changing the mpv patches

Work in an mpv checkout on the pinned base with the patches applied (`players/mpv/build.sh` leaves one in
`players/mpv/mpv/`), commit there, then regenerate: `git format-patch -o ../patches <base>..HEAD`. Keep the series
small: one patch per concern.
