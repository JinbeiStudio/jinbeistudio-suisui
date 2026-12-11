/* SPDX-License-Identifier: GPL-2.0-or-later */
// Offline report of CB1's player-led (LLDV) mapping for a Dolby Vision file: for each scene, the tone curve CB1
// chooses, the effective L1 levels and the L2/L8 trims it found and applied, for a given display target.
// Usage: cb1-plan <file> [peak nits, default 1037] [max seconds, default all]
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/hwcontext.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "cb1_hdr10_expert.h"

static double pq_nits(double pq)
{
    double v = pow(fmax(pq, 0), 32.0 / 2523);
    return 10000 * pow(fmax(v - 3424.0 / 4096, 0) / (2413.0 / 128 - 2392.0 / 128 * v), 16384.0 / 2610);
}

static void report(double t, const struct cb1_hdr10_expert_plan *p, const struct dvbridge_cm4_coefficients *c)
{
    const struct dvbridge_creative_plan *cr = &p->creative;
    printf("%7.2fs  L1 min/max/avg %4u/%4u/%4u (%6.0f/%6.0f nits)  curve %-9s in %.3f..%.3f avg %.3f -> out %.3f"
           "  shape %+.3f %+.3f %+.3f  backend %d reason %d  L2 %#x/%#x  L8 %#x/%#x  cm4 %s\n",
           t, cr->analysis[0], cr->analysis[1], cr->analysis[2], pq_nits(cr->analysis[1] / 4095.0),
           pq_nits(cr->analysis[2] / 4095.0), p->tone.function ? p->tone.function->name : "none",
           p->tone.input_min, p->tone.input_max, p->tone.input_avg, p->tone.output_max,
           p->tone_shape[0], p->tone_shape[1], p->tone_shape[2], cr->backend, cr->reason,
           cr->l2_coverage.present, cr->l2_coverage.applied, cr->l8_coverage.present, cr->l8_coverage.applied,
           c->present ? "yes" : "no");
}

int main(int argc, char **argv)
{
    if (argc < 2) { fprintf(stderr, "usage: cb1-plan <file> [peak nits] [max seconds]\n"); return 1; }
    double peak = argc > 2 ? atof(argv[2]) : 1037, limit = argc > 3 ? atof(argv[3]) : 1e9;
    AVFormatContext *fmt = NULL;
    if (avformat_open_input(&fmt, argv[1], NULL, NULL) < 0 || avformat_find_stream_info(fmt, NULL) < 0) return 1;
    int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    AVStream *st = fmt->streams[vs];
    const AVCodec *dec = avcodec_find_decoder(st->codecpar->codec_id);
    AVCodecContext *ctx = avcodec_alloc_context3(dec);
    avcodec_parameters_to_context(ctx, st->codecpar);
    // VideoToolbox decodes 4K HEVC in real time; the Dolby metadata still arrives as frame side data.
    AVBufferRef *hw = NULL;
    if (av_hwdevice_ctx_create(&hw, AV_HWDEVICE_TYPE_VIDEOTOOLBOX, NULL, NULL, 0) == 0) ctx->hw_device_ctx = hw;
    ctx->thread_count = 0;
    if (avcodec_open2(ctx, dec, NULL) < 0) return 1;

    struct dvbridge_policy policy = {
        .revision = 1, .mode = DVBRIDGE_MODE_PLAYER_LED,
        .tv = {.peak_nits = peak, .panel = DVBRIDGE_PANEL_OLED, .gamut = DVBRIDGE_GAMUT_BT2020},
    };
    printf("CB1 player-led plan for %s, target %.0f nits, policy %s\n", argv[1], peak,
           dvbridge_policy_validate(&policy) == DVBRIDGE_POLICY_VALID ? "valid" : "INVALID");

    AVPacket *pkt = av_packet_alloc();
    AVFrame *frame = av_frame_alloc();
    struct cb1_hdr10_expert_plan last = {0};
    long frames = 0, with_dovi = 0, prepared = 0, changes = 0;
    while (av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index != vs) { av_packet_unref(pkt); continue; }
        avcodec_send_packet(ctx, pkt);
        av_packet_unref(pkt);
        while (avcodec_receive_frame(ctx, frame) == 0) {
            double t = frame->best_effort_timestamp * av_q2d(st->time_base);
            frames++;
            AVFrameSideData *sd = av_frame_get_side_data(frame, AV_FRAME_DATA_DOVI_METADATA);
            if (sd) {
                with_dovi++;
                struct cb1_hdr10_expert_plan plan;
                struct dvbridge_cm4_coefficients cm4;
                if (cb1_player_led_prepare(&plan, &cm4, &policy, sd->data, sd->size, false)) {
                    prepared++;
                    // A new line only when the decision changes (a new scene or new trims).
                    if (changes == 0 || memcmp(plan.creative.analysis, last.creative.analysis, sizeof last.creative.analysis) ||
                        memcmp(plan.tone_shape, last.tone_shape, sizeof last.tone_shape) ||
                        plan.tone.function != last.tone.function) {
                        report(t, &plan, &cm4);
                        changes++;
                    }
                    last = plan;
                }
            }
            av_frame_unref(frame);
            if (t > limit) goto done;
        }
    }
done:
    printf("frames %ld, with Dolby metadata %ld, plans prepared %ld, scene decisions %ld\n",
           frames, with_dovi, prepared, changes);
    return 0;
}
