/* SPDX-License-Identifier: GPL-2.0-or-later */
// A frame's raw Dolby Vision RPU parsed by CB1's own FFmpeg, linked into the engine: the player's FFmpeg can then be
// any version. Uses the parser FFmpeg keeps internal, hence the static link.
#include <stdlib.h>
#include <string.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/mem.h>
#include "libavcodec/dovi_rpu.h"
#include "suisui_cb1_rpu.h"

struct suisui_rpu {
    DOVIContext ctx;
    AVDOVIMetadata *meta;
    int size;
    uint8_t *plain;
    size_t plain_size;
};

struct suisui_rpu *suisui_rpu_create(void) { return calloc(1, sizeof(struct suisui_rpu)); }

void suisui_rpu_destroy(struct suisui_rpu *r)
{
    if (!r) return;
    ff_dovi_ctx_unref(&r->ctx);
    av_free(r->meta);
    free(r->plain);
    free(r);
}

// HEVC NAL payload to plain bytes: 00 00 03 stands for 00 00.
static size_t unescape(const uint8_t *in, size_t size, uint8_t *out)
{
    size_t n = 0;
    int zeros = 0;
    for (size_t i = 0; i < size; i++) {
        if (zeros >= 2 && in[i] == 3) { zeros = 0; continue; }
        zeros = in[i] ? 0 : zeros + 1;
        out[n++] = in[i];
    }
    return n;
}

const void *suisui_rpu_parse(struct suisui_rpu *r, const void *rpu, size_t size, size_t *out_size)
{
    if (!rpu || size < 5 || size > 1 << 20) return NULL;
    if (r->plain_size < size) {
        uint8_t *p = realloc(r->plain, size + AV_INPUT_BUFFER_PADDING_SIZE);
        if (!p) return NULL;
        r->plain = p;
        r->plain_size = size;
    }
    size_t n = unescape(rpu, size, r->plain);
    memset(r->plain + n, 0, size - n + AV_INPUT_BUFFER_PADDING_SIZE);
    av_freep(&r->meta);
    // As FFmpeg's decoder does, a wrong checksum refuses the frame.
    if (ff_dovi_rpu_parse(&r->ctx, r->plain, n, AV_EF_CRCCHECK | AV_EF_EXPLODE) < 0) return NULL;
    r->size = ff_dovi_get_metadata(&r->ctx, &r->meta);
    if (r->size <= 0) return NULL;
    *out_size = (size_t)r->size;
    return r->meta;
}
