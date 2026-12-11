/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Which display controller drives the TV, kept apart from IOKit so the rule can be tested. */
#pragma once
#include <stdbool.h>

struct suisui_controller {
    bool external;  // marked external by macOS (USB-C/Thunderbolt ports, a MacBook's HDMI)
    bool attached;  // a screen is plugged into it
};

/* An external controller with a screen first; otherwise, on a Mac without a built-in screen (Mac mini, Mac Studio),
 * the main one, which drives its HDMI port. A laptop's own panel is never chosen. -1: none. */
static inline int suisui_pick_controller(const struct suisui_controller *c, int n, bool has_builtin_screen)
{
    for (int i = 0; i < n; i++)
        if (c[i].external && c[i].attached)
            return i;
    if (!has_builtin_screen)
        for (int i = 0; i < n; i++)
            if (c[i].attached)
                return i;
    return -1;
}
