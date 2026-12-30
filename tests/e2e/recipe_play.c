/* SPDX-License-Identifier: GPL-2.0-or-later */
/* An app-like player on a packaged libmpv and suisui.lua, as Jinbei Studio and AIOStreams use them.
 * Usage: recipe_play <clip> <suisui.lua> <suisui-mode> <end|die>; die: the app is gone mid-film, nothing closed. */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <mpv/client.h>

int main(int argc, char **argv)
{
    assert(argc == 5);
    mpv_handle *mpv = mpv_create();
    char opts[2048];
    // No such screen: the cover has no window, and only watches over the TV's mode.
    snprintf(opts, sizeof(opts), "suisui-mode=%s,suisui-screen=no-such-screen-for-tests", argv[3]);
    const char *o[][2] = {{"scripts", argv[2]}, {"script-opts", opts}, {"vo", "null"}, {"ao", "null"}, {"idle", "yes"},
                          {"terminal", "yes"}, {"msg-level", "all=warn,vo=info,suisui=info"}};
    for (size_t i = 0; i < sizeof(o) / sizeof(*o); i++) assert(mpv_set_option_string(mpv, o[i][0], o[i][1]) >= 0);
    assert(mpv_initialize(mpv) >= 0);
    const char *cmd[] = {"loadfile", argv[1], NULL};
    assert(mpv_command(mpv, cmd) >= 0);
    mpv_observe_property(mpv, 0, "time-pos", MPV_FORMAT_DOUBLE);
    for (;;) {
        mpv_event *e = mpv_wait_event(mpv, 30);
        if (e->event_id == MPV_EVENT_NONE || e->event_id == MPV_EVENT_SHUTDOWN) return 1;
        if (e->event_id == MPV_EVENT_END_FILE) break;
        mpv_event_property *p = e->data;
        if (e->event_id == MPV_EVENT_PROPERTY_CHANGE && p->format == MPV_FORMAT_DOUBLE && *(double *)p->data > 1 &&
            !strcmp(argv[4], "die"))
            _exit(0);
    }
    mpv_terminate_destroy(mpv);
    return 0;
}
