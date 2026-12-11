/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Which display controller drives the TV: MacBooks (external port), Mac minis (HDMI on the main controller), and the
 * cases where nothing may be chosen. */
#include <assert.h>
#include <stdio.h>
#include "display_pick.h"

int main(void)
{
    // MacBook with the TV on a USB-C adapter: its own panel (main) and the external controller.
    struct suisui_controller laptop[] = {{.external = false, .attached = true}, {.external = true, .attached = true}};
    assert(suisui_pick_controller(laptop, 2, true) == 1);
    // MacBook with nothing plugged in: never its own panel.
    struct suisui_controller alone[] = {{.external = false, .attached = true}, {.external = true, .attached = false}};
    assert(suisui_pick_controller(alone, 2, true) == -1);
    // Mac mini, TV on its HDMI port (main controller), USB-C controllers idle.
    struct suisui_controller mini[] = {{.external = true, .attached = false}, {.external = false, .attached = true}};
    assert(suisui_pick_controller(mini, 2, false) == 1);
    // Mac mini, TV on a USB-C adapter as today: the external one, even with a screen on HDMI too.
    struct suisui_controller mini_usbc[] = {{.external = false, .attached = true}, {.external = true, .attached = true}};
    assert(suisui_pick_controller(mini_usbc, 2, false) == 1);
    // No built-in screen online and no screen listed on any controller: nothing.
    struct suisui_controller closed[] = {{.external = false, .attached = false}, {.external = true, .attached = false}};
    assert(suisui_pick_controller(closed, 2, false) == -1);
    // No controllers at all.
    assert(suisui_pick_controller(NULL, 0, false) == -1);
    puts("display controller choice: MacBook, Mac mini HDMI and USB-C, nothing plugged in");
    return 0;
}
