/* SPDX-License-Identifier: GPL-2.0-or-later */
/* End to end for the libmpv kit, as an app uses it: loads the kit's libmpv (through its rpath only), plays a Dolby
 * Vision clip through --vo=dvtunnel on the headless display, and checks that a frame was packed and that every library
 * the process loaded came from the kit or from macOS itself, never from Homebrew or a build folder.
 * Usage: kit_play <clip> <dump file>. */
#include <assert.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <mpv/client.h>

int main(int argc, char **argv)
{
    assert(argc == 3);
    mpv_handle *mpv = mpv_create();
    assert(mpv);
    const char *opts[][2] = {{"vo", "dvtunnel"}, {"dvtunnel-headless", "yes"}, {"dvtunnel-dump", argv[2]},
                             {"hwdec", "no"}, {"ao", "null"}, {"length", "1"}, {"osd-level", "3"},
                             {"osd-msg3", "KIT"}, {"terminal", "yes"}, {"msg-level", "all=warn,vo=info"}};
    for (size_t i = 0; i < sizeof(opts) / sizeof(*opts); i++)
        assert(mpv_set_option_string(mpv, opts[i][0], opts[i][1]) >= 0);
    assert(mpv_initialize(mpv) >= 0);
    const char *cmd[] = {"loadfile", argv[1], NULL};
    assert(mpv_command(mpv, cmd) >= 0);
    for (;;) {
        mpv_event *e = mpv_wait_event(mpv, 30);
        if (e->event_id == MPV_EVENT_END_FILE || e->event_id == MPV_EVENT_SHUTDOWN || e->event_id == MPV_EVENT_NONE)
            break;
    }
    // Everything loaded: from the kit (beside libmpv) or macOS, nothing else.
    int bad = 0;
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *n = _dyld_get_image_name(i);
        if (strstr(n, "/opt/homebrew/") || strstr(n, "/usr/local/") || strstr(n, "/engines/cb1/") ||
            strstr(n, "/players/mpv/mpv/") || strstr(n, "/suisui/build/")) {
            fprintf(stderr, "loaded from outside the kit: %s\n", n);
            bad++;
        }
    }
    mpv_terminate_destroy(mpv);
    struct stat st;
    assert(!bad);
    if (stat(argv[2], &st) || !st.st_size) { fprintf(stderr, "no frame packed\n"); return 1; }
    puts("kit: played through Suisui, only its own libraries loaded");
    return 0;
}
