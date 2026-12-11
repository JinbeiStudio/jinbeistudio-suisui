# Licensing

Suisui is free software under the **GNU General Public License, version 2 or (at your option) any later version**
(GPL-2.0-or-later, text in `LICENSE`), copyright Jinbei Studio. Every source file carries the tag.

| Part | Licence | Notes |
| --- | --- | --- |
| Everything in this repository | GPL-2.0-or-later | One licence for the whole project |
| `engines/cb1/` | GPL-2.0-or-later (`engines/cb1/COPYING`) | Compiles CB1's sources, which are GPL-2.0-or-later too |
| `players/mpv/patches/` | GPL-2.0-or-later (`players/mpv/COPYING`) | Changes to mpv, under mpv's own terms |

What this means: anyone may use, change, share or sell Suisui, provided that whatever they distribute with it (an app,
a player, a modified version) is distributed under the GPL with its complete source code. It can't be built into a
closed-source product. For other terms (a closed-source product), ask the author: as the copyright holder, Jinbei
Studio can grant a separate licence.

The engine and overlays stay separate plug-ins, loaded at run time (`dlopen`), so a player can pick another engine;
that is a design choice, not a licensing boundary.

CB1 (github.com/CroqueMr/CB1), FFmpeg and libplacebo are fetched and built by `engines/cb1/build-deps.sh`, not stored
here; their own licences and notices come with their sources. Each release kit lists the exact sources it was built
from (`SOURCES.md`), as the GPL requires.
