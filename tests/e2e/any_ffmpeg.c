/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Decodes a Dolby Vision clip with whichever FFmpeg it is built with and packs it through the engine, printing a hash of
 * the tunnel frames. "rpu" hands over only the raw RPU, "dovi" only FFmpeg's metadata, "both" both, as a player does.
 * Usage: any_ffmpeg <engine dylib> <clip> <start s> <frames> rpu|dovi|both. Exit 3: the engine refused a frame. */
#include <CommonCrypto/CommonDigest.h>
#include <assert.h>
#include <dlfcn.h>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "suisui_engine.h"

int main(int argc, char **argv)
{
    assert(argc == 6);
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    if (!lib) { fprintf(stderr, "%s\n", dlerror()); return 1; }
    suisui_create_fn create = (suisui_create_fn)dlsym(lib, "suisui_create");
    suisui_pack_fn pack = (suisui_pack_fn)dlsym(lib, "suisui_pack");
    suisui_destroy_fn destroy = (suisui_destroy_fn)dlsym(lib, "suisui_destroy");
    double start = atof(argv[3]);
    int want = atoi(argv[4]), done = 0;
    int rpu = strcmp(argv[5], "dovi") != 0, dovi = strcmp(argv[5], "rpu") != 0;
    AVFormatContext *fmt = NULL;
    assert(avformat_open_input(&fmt, argv[2], NULL, NULL) >= 0 && avformat_find_stream_info(fmt, NULL) >= 0);
    int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    AVStream *st = fmt->streams[vs];
    AVCodecContext *ctx = avcodec_alloc_context3(avcodec_find_decoder(st->codecpar->codec_id));
    avcodec_parameters_to_context(ctx, st->codecpar);
    ctx->thread_count = 0;
    assert(avcodec_open2(ctx, NULL, NULL) >= 0);
    if (start > 0) av_seek_frame(fmt, vs, (int64_t)(start / av_q2d(st->time_base)), AVSEEK_FLAG_BACKWARD);
    const char *error = NULL;
    struct suisui_engine *e = create(&error);
    if (!e) { fprintf(stderr, "engine: %s\n", error); return 77; }
    uint8_t *out = malloc((size_t)3840 * 2160 * 4);
    CC_SHA256_CTX sha;
    CC_SHA256_Init(&sha);
    AVPacket *pkt = av_packet_alloc();
    AVFrame *f = av_frame_alloc();
    while (done < want && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) >= 0)
            while (done < want && avcodec_receive_frame(ctx, f) == 0) {
                AVFrameSideData *m = av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_METADATA);
                AVFrameSideData *r = av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_RPU_BUFFER);
                if (!m || !r || f->format != AV_PIX_FMT_YUV420P10LE) { fprintf(stderr, "no RPU or not 10-bit\n"); return 1; }
                struct suisui_frame sf = {.w = f->width, .h = f->height, .y = f->data[0], .u = f->data[1], .v = f->data[2],
                    .y_stride = (size_t)f->linesize[0], .c_stride = (size_t)f->linesize[1], .pts = done,
                    .transfer = f->color_trc == AVCOL_TRC_ARIB_STD_B67 ? SUISUI_TRANSFER_HLG : SUISUI_TRANSFER_PQ,
                    .dovi = dovi ? m->data : NULL, .dovi_size = dovi ? m->size : 0,
                    .rpu = rpu ? r->data : NULL, .rpu_size = rpu ? r->size : 0};
                if (pack(e, &sf, out, 3840 * 4, &error)) { fprintf(stderr, "frame %d: %s\n", done, error); return 3; }
                CC_SHA256_Update(&sha, out, 3840 * 2160 * 4);
                done++;
            }
        av_packet_unref(pkt);
    }
    unsigned char h[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(h, &sha);
    printf("%d frames ", done);
    for (int i = 0; i < 16; i++) printf("%02x", h[i]);
    puts("");
    destroy(e);
    return done == want ? 0 : 1;
}
