/* SPDX-License-Identifier: GPL-2.0-or-later */
/* What the fake engine records for each pack call; shared by the fake engine and the session's tests. */
#ifndef SUISUI_TEST_FAKE_H
#define SUISUI_TEST_FAKE_H
struct fake_call {
    double pts;
    int overlay, changed, dirty[4];
    unsigned char probe[4];     /* overlay pixel at the probe point */
    const void *out;            /* the display surface it packed into */
    int hold;                   /* overlay_hold */
    double gui_nits;
    int pointer, pointer_x, pointer_y, pointer_changed;   /* the pointer it was given (pointer = 0: none) */
    int panes;                  /* glass it was given, and where the first one starts */
    float pane_x;
};
#endif
