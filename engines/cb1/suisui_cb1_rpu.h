/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef SUISUI_CB1_RPU_H
#define SUISUI_CB1_RPU_H
#include <stddef.h>
struct suisui_rpu;
struct suisui_rpu *suisui_rpu_create(void);
void suisui_rpu_destroy(struct suisui_rpu *r);
/* The RPU (as FFmpeg's AV_FRAME_DATA_DOVI_RPU_BUFFER gives it) as CB1's AVDOVIMetadata, valid until the next call.
 * NULL when it can't be read. */
const void *suisui_rpu_parse(struct suisui_rpu *r, const void *rpu, size_t size, size_t *out_size);
#endif
