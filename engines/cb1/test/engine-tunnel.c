/* SPDX-License-Identifier: GPL-2.0-or-later */
// Runs the Suisui CB1 engine (libsuisui-cb1.dylib) over a clip and writes its 3840x2160 BGRA tunnel frames, one after
// another, for research/probes/dvswap and research/probes/checktunnel.py. Usage: engine-tunnel <file> <start s> <frames> <out.bgra>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/pixdesc.h>
#include <stdio.h>
#include <string.h>
#include <stdbool.h>
#include <stdlib.h>
#include <time.h>
#include "suisui_engine.h"
#include "dvbridge_fel.h"
struct suisui_engine *suisui_create(const char **error);
int suisui_pack(struct suisui_engine *, const struct suisui_frame *, uint8_t *, size_t, const char **);
void suisui_destroy(struct suisui_engine *);
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
int main(int argc, char **argv)
{
    if (argc < 5) { fprintf(stderr, "usage: engine-tunnel <file> <start s> <frames> <out.bgra>\n"); return 1; }
    double t0 = atof(argv[2]); int frames = atoi(argv[3]);
    AVFormatContext *fmt = NULL;
    if (avformat_open_input(&fmt, argv[1], NULL, NULL) < 0 || avformat_find_stream_info(fmt, NULL) < 0) return 1;
    int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    AVStream *st = fmt->streams[vs];
    AVCodecContext *ctx = avcodec_alloc_context3(avcodec_find_decoder(st->codecpar->codec_id));
    avcodec_parameters_to_context(ctx, st->codecpar); ctx->thread_count = 0;
    if (avcodec_open2(ctx, ctx->codec, NULL) < 0) return 1;
    // Profile 7: CB1's enhancement-layer decoder (software build) splits the layer out of the same packets.
    struct dvbridge_fel *fel = NULL;
    const AVPacketSideData *cfg = av_packet_side_data_get(st->codecpar->coded_side_data, st->codecpar->nb_coded_side_data,
                                                          AV_PKT_DATA_DOVI_CONF);
    if (cfg && ((const AVDOVIDecoderConfigurationRecord *)cfg->data)->el_present_flag && !getenv("SUISUI_NO_EL")) {
        fel = dvbridge_fel_create(st->codecpar, st->time_base);
        fprintf(stderr, "enhancement layer decoder: %s\n", fel ? "on" : "failed");
    }
    int with_el = 0, el_missing = 0;
    av_seek_frame(fmt, vs, (int64_t)(t0 / av_q2d(st->time_base)), AVSEEK_FLAG_BACKWARD);
    const char *err = NULL;
    struct suisui_engine *e = suisui_create(&err);
    if (!e) { fprintf(stderr, "engine: %s\n", err); return 1; }
    FILE *out = fopen(argv[4], "wb");
    uint8_t *buf = malloc((size_t)3840 * 2160 * 4);
    // SUISUI_TEST_OVERLAY=1: a test interface (premultiplied BGRA): white, 50 % grey, red, green and blue patches at the
    // top left, and a 60 % black panel with a white bar along the bottom, where player controls sit.
    uint8_t *ov = NULL;
    if (getenv("SUISUI_TEST_OVERLAY")) {
        ov = calloc((size_t)3840 * 2160, 4);
        const uint8_t patch[5][3] = {{255, 255, 255}, {188, 188, 188}, {255, 0, 0}, {0, 255, 0}, {0, 0, 255}};
        for (int k = 0; k < 5; k++)
            for (int y = 300; y < 600; y++)
                for (int x = 200 + k * 400; x < 500 + k * 400; x++) {
                    uint8_t *q = ov + ((size_t)y * 3840 + x) * 4;
                    q[0] = patch[k][2]; q[1] = patch[k][1]; q[2] = patch[k][0]; q[3] = 255;
                }
        for (int y = 1700; y < 2060; y++)
            for (int x = 120; x < 3720; x++) {
                uint8_t *q = ov + ((size_t)y * 3840 + x) * 4;
                bool bar = y >= 1860 && y < 1890 && x >= 240 && x < 2400;
                uint8_t a = bar ? 255 : 153, c = bar ? 255 : 0;
                q[0] = q[1] = q[2] = c; q[3] = a;
            }
    }
    AVPacket *pkt = av_packet_alloc(); AVFrame *f = av_frame_alloc();
    int done = 0; double spent = 0;
    while (done < frames && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs && fel && !dvbridge_fel_submit(fel, pkt))
            fprintf(stderr, "enhancement layer: submit failed\n");
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) >= 0)
            while (done < frames && avcodec_receive_frame(ctx, f) == 0) {
                double at = f->best_effort_timestamp * av_q2d(st->time_base);
                if (at < t0 - 1e-3) continue;
                AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_METADATA);
                if (!sd || f->format != AV_PIX_FMT_YUV420P10LE) { fprintf(stderr, "needs 4:2:0 10-bit Dolby Vision\n"); return 1; }
                AVFrame *elf = NULL;
                int got = 0;
                if (fel) {
                    // The layer's frame for this time; decode more of it until it comes out.
                    for (int k = 0; k < 64 && (got = dvbridge_fel_take(fel, f->pts, &elf)) == 0; k++) {
                        AVPacket *q = av_packet_alloc();
                        int rd;
                        while ((rd = av_read_frame(fmt, q)) >= 0 && q->stream_index != vs) av_packet_unref(q);
                        if (rd < 0) { av_packet_free(&q); break; }
                        dvbridge_fel_submit(fel, q);
                        avcodec_send_packet(ctx, q);   // the base decoder keeps its order: queued for later frames
                        av_packet_free(&q);
                    }
                    if (got == 1 && elf) with_el++; else el_missing++;
                    if (done < 3) fprintf(stderr, "frame %d: layer take %d (%s %dx%d)\n", done, got,
                                          elf ? av_get_pix_fmt_name(elf->format) : "-", elf ? elf->width : 0, elf ? elf->height : 0);
                }
                struct suisui_frame sf = {.w = f->width, .h = f->height, .y = f->data[0], .u = f->data[1], .v = f->data[2],
                    .y_stride = f->linesize[0], .c_stride = f->linesize[1], .dovi = sd->data, .dovi_size = sd->size, .pts = at,
                    .overlay = ov, .overlay_stride = 3840 * 4, .overlay_changed = done == 0};
                if (elf) {
                    sf.el_y = elf->data[0]; sf.el_u = elf->data[1]; sf.el_v = elf->data[2];
                    sf.el_y_stride = elf->linesize[0]; sf.el_c_stride = elf->linesize[1];
                    sf.el_w = elf->width; sf.el_h = elf->height;
                }
                double a = now();
                if (suisui_pack(e, &sf, buf, 3840 * 4, &err)) { fprintf(stderr, "frame at %.3f: %s\n", at, err); return 1; }
                if (done) spent += now() - a;
                av_frame_free(&elf);
                fwrite(buf, 1, (size_t)3840 * 2160 * 4, out);
                done++;
            }
        av_packet_unref(pkt);
    }
    fclose(out);
    suisui_destroy(e);
    if (fel) printf("frames with their enhancement layer: %d, without: %d\n", with_el, el_missing);
    dvbridge_fel_destroy(fel);
    printf("%d frames written, engine %.1f ms per frame\n", done, done > 1 ? spent / (done - 1) * 1e3 : 0);
    return 0;
}
