# Licensing

| Part | Licence | Why |
| --- | --- | --- |
| `core/`, `include/`, `overlays/`, `tests/`, `research/`, scripts, docs | MIT (`LICENSE`) | Suisui's own code; players of any licence can use it |
| `engines/cb1/` | GPL-2.0-or-later (`engines/cb1/COPYING`) | The engine compiles CB1's sources, which are GPL-2.0-or-later |
| `players/mpv/patches/` | GPL-2.0-or-later (`players/mpv/COPYING`) | Changes to mpv, under mpv's own terms |

The session loads engines and overlay plug-ins at run time (`dlopen`), so core never contains GPL code, and a player
can pick another engine. A player built with the CB1 engine, such as the patched mpv, is distributed under the GPL as
a whole.

CB1 (github.com/CroqueMr/CB1), FFmpeg and libplacebo are fetched and built by `engines/cb1/build-deps.sh`, not stored
here; their own licences and notices come with their sources.
