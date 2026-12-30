/* SPDX-License-Identifier: GPL-2.0-or-later */
/* A Dolby Vision clip through Suisui's session and engine, onto the simulated Mac and TV: every frame reaching the glass
 * must carry metadata the TV accepts, on both Macs. A frame altered on the way (dithering, colour management) must be
 * noticed, or this test proves nothing. Usage: sim_signal_test <engine dylib> <clip>. Exit 77: no GPU. */
#include <assert.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <stdio.h>
#include <string.h>
#include "sim.h"
#include "suisui_session.h"

struct seen { int frames, rejected; size_t metadata; uint8_t *last; };
static void glass(void *ctx, const uint8_t *px, size_t stride)
{
    struct seen *s = ctx;
    struct sim_tv_frame f;
    if (!sim_tv_decode(px, stride, &f)) s->rejected++;
    else s->metadata = f.metadata;
    s->frames++;
    if (!s->last) { s->last = malloc(stride * 2160); memcpy(s->last, px, stride * 2160); }
}
static void release(void *p) { AVFrame *f = p; av_frame_free(&f); }

static int play(const struct sim_mac *mac, const char *engine, const char *clip, struct seen *seen)
{
    sim_start(mac, (struct sim_link){.hz = 24, .jitter_us = 400, .dolby_vision = true});
    sim_on_glass(glass, seen);
    struct suisui_session_opts o = {.engine = engine, .cover = "none", .refresh_hz = 24};
    const char *error = NULL;
    struct suisui_session *s = suisui_session_open(&o, &error);
    if (!s) { printf("%s\n", error); return strstr(error, "ulkan") || strstr(error, "GPU") ? 77 : 1; }
    AVFormatContext *fmt = NULL;
    assert(avformat_open_input(&fmt, clip, NULL, NULL) >= 0 && avformat_find_stream_info(fmt, NULL) >= 0);
    int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    AVCodecContext *c = avcodec_alloc_context3(avcodec_find_decoder(fmt->streams[vs]->codecpar->codec_id));
    avcodec_parameters_to_context(c, fmt->streams[vs]->codecpar);
    assert(avcodec_open2(c, NULL, NULL) >= 0);
    AVPacket *pkt = av_packet_alloc();
    uint64_t id = 0;
    int bad = 0;
    while (id < 48 && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs) avcodec_send_packet(c, pkt);
        av_packet_unref(pkt);
        for (AVFrame *f = av_frame_alloc();; f = av_frame_alloc()) {
            if (avcodec_receive_frame(c, f) < 0) { av_frame_free(&f); break; }
            AVFrameSideData *m = av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_METADATA);
            assert(m);
            struct suisui_frame sf = {.w = f->width, .h = f->height, .y = f->data[0], .u = f->data[1], .v = f->data[2],
                .y_stride = (size_t)f->linesize[0], .c_stride = (size_t)f->linesize[1], .dovi = m->data,
                .dovi_size = m->size, .pts = (double)id / 24};
            suisui_session_submit(s, ++id, &sf, NULL, release, f);
            if (suisui_session_wait(s, id, &error)) { printf("frame %d: %s\n", (int)id, error); bad = 1; }
            suisui_session_show(s);
        }
    }
    suisui_session_close(s);
    av_packet_free(&pkt); avcodec_free_context(&c); avformat_close_input(&fmt);
    struct sim_figures g = sim_read();
    printf("%s: %d frames on the glass, %d rejected by the TV, %zu bytes of metadata, %d merged\n", mac->name,
           seen->frames, seen->rejected, seen->metadata, g.merged);
    return bad || seen->frames < 40 || seen->rejected || !seen->metadata || g.merged;
}

int main(int argc, char **argv)
{
    assert(argc == 3);
    struct seen air = {0}, mini = {0};
    int r = play(&sim_macbook_air_m1, argv[1], argv[2], &air);
    if (!r) r = play(&sim_mac_mini_m4, argv[1], argv[2], &mini);
    if (r) return r;
    // One step of dithering on the blue channel, as macOS does to ordinary pictures: the TV must lose the metadata.
    struct sim_tv_frame f;
    for (size_t i = 0; i < 3840 * 5; i += 3) air.last[i * 4] ^= 1;
    if (sim_tv_decode(air.last, 3840 * 4, &f)) { puts("a dithered frame was accepted"); return 1; }
    puts("a dithered frame is refused, as on a real TV");
    return 0;
}
