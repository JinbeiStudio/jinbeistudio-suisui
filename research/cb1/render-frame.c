/* SPDX-License-Identifier: GPL-2.0-or-later */
// Renders one frame of a Dolby Vision file with libplacebo, headless, as mpv's gpu-next does for the Mac's
// low-latency Dolby Vision output (BT.2020 PQ to a display peak), with today's curve or CB1's player-led plan.
// Writes 16-bit RGB (PQ) as raw: 3840x2160x3 little-endian.
// Usage: render-frame <file> <seconds> <bt2390|st2094-10|cb1> <peak nits> <out.rgb48>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libplacebo/renderer.h>
#include <libplacebo/utils/libav.h>
#include <libplacebo/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "cb1_hdr10_expert.h"
#include "cb1_master_reference.h"
#include <math.h>
enum cb1_master_status cb1_mac_render_player_led(pl_renderer, const struct dvbridge_policy *, const struct pl_frame *,
    const void *, size_t, double, pl_tex, pl_shader_obj *, struct cb1_hdr10_expert_plan *);

#define W 3840
#define H 2160

static AVFrame *decode_at(const char *path, double t)
{
    AVFormatContext *fmt = NULL;
    if (avformat_open_input(&fmt, path, NULL, NULL) < 0 || avformat_find_stream_info(fmt, NULL) < 0) return NULL;
    int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    AVStream *st = fmt->streams[vs];
    const AVCodec *dec = avcodec_find_decoder(st->codecpar->codec_id);
    AVCodecContext *ctx = avcodec_alloc_context3(dec);
    avcodec_parameters_to_context(ctx, st->codecpar);
    ctx->thread_count = 0;
    if (avcodec_open2(ctx, dec, NULL) < 0) return NULL;
    av_seek_frame(fmt, vs, (int64_t)(t / av_q2d(st->time_base)), AVSEEK_FLAG_BACKWARD);
    AVPacket *pkt = av_packet_alloc();
    AVFrame *f = av_frame_alloc();
    while (av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) >= 0) {
            while (avcodec_receive_frame(ctx, f) == 0) {
                if (f->best_effort_timestamp * av_q2d(st->time_base) >= t - 1e-3) { av_packet_free(&pkt); return f; }
                av_frame_unref(f);
            }
        }
        av_packet_unref(pkt);
    }
    return NULL;
}

int main(int argc, char **argv)
{
    if (argc < 6) { fprintf(stderr, "usage: render-frame <file> <seconds> <bt2390|st2094-10|cb1> <peak> <out>\n"); return 1; }
    const char *mode = argv[3];
    double peak = atof(argv[4]);
    AVFrame *f = decode_at(argv[1], atof(argv[2]));
    if (!f) { fprintf(stderr, "no frame\n"); return 1; }

    pl_log log = pl_log_create(PL_API_VER, pl_log_params(.log_cb = pl_log_color, .log_level = PL_LOG_WARN));
    pl_vulkan vk = pl_vulkan_create(log, pl_vulkan_params(.allow_software = true));
    if (!vk) { fprintf(stderr, "no Vulkan device\n"); return 1; }
    pl_gpu gpu = vk->gpu;
    pl_renderer rr = pl_renderer_create(log, gpu);

    pl_tex planes[4] = {0};
    struct pl_frame src;
    if (!pl_map_avframe_ex(gpu, &src, pl_avframe_params(.frame = f, .tex = planes, .map_dovi = true))) {
        fprintf(stderr, "map failed\n"); return 1;
    }
    pl_fmt fmt = pl_find_named_fmt(gpu, "rgba16");
    pl_tex out = pl_tex_create(gpu, pl_tex_params(.w = W, .h = H, .format = fmt, .renderable = true, .host_readable = true));
    struct pl_frame dst = {
        .num_planes = 1,
        .planes = {{.texture = out, .components = 4, .component_mapping = {0, 1, 2, 3}}},
        .repr = pl_color_repr_rgb,
        .color = {.primaries = PL_COLOR_PRIM_BT_2020, .transfer = PL_COLOR_TRC_PQ,
                  .hdr = {.min_luma = PL_COLOR_HDR_BLACK, .max_luma = peak}},
    };
    dst.repr.bits.color_depth = 16;
    // Keep the film's proportions with bars, as mpv does (libplacebo stretches to the target by default).
    dst.crop = (pl_rect2df){(W - f->width) / 2.0f, (H - f->height) / 2.0f,
                            (W + f->width) / 2.0f, (H + f->height) / 2.0f};

    // mpv's gpu-next defaults for this case: its tone curve choice, perceptual gamut mapping, metadata-driven peak.
    struct pl_color_map_params cmap = pl_color_map_default_params;
    cmap.tone_mapping_function = !strcmp(mode, "st2094-10") ? &pl_tone_map_st2094_10 : &pl_tone_map_bt2390;
    struct pl_render_params params = pl_render_default_params;
    params.color_map_params = &cmap;

    struct cb1_hdr10_expert_plan plan;
    struct dvbridge_cm4_coefficients cm4;
    if (!strcmp(mode, "cb1")) {
        AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_METADATA);
        struct dvbridge_policy policy = {.revision = 1, .mode = DVBRIDGE_MODE_PLAYER_LED,
            .tv = {.peak_nits = peak, .panel = DVBRIDGE_PANEL_OLED, .gamut = DVBRIDGE_GAMUT_BT2020}};
        if (!sd || !cb1_player_led_prepare(&plan, &cm4, &policy, sd->data, sd->size, false)) {
            fprintf(stderr, "CB1 refused this frame\n"); return 1;
        }
        params.cb1_tone_map = &plan.tone;
        memcpy(params.cb1_tone_shape, plan.tone_shape, sizeof plan.tone_shape);
        fprintf(stderr, "cb1: %s in %.3f..%.3f avg %.3f -> %.3f, shape %+.3f %+.3f %+.3f, chroma codes %.0f %.0f\n",
                plan.tone.function->name, plan.tone.input_min, plan.tone.input_max, plan.tone.input_avg,
                plan.tone.output_max, plan.tone_shape[0], plan.tone_shape[1], plan.tone_shape[2],
                plan.creative.codes[3], plan.creative.codes[4]);
    }

    if (!strcmp(mode, "cb1exact")) {
        // CB1's exact rebuild + its own player-led hook: linear RGB relative to the peak, in RGBA32F.
        AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_METADATA);
        struct dvbridge_policy policy = {.revision = 1, .mode = DVBRIDGE_MODE_PLAYER_LED,
            .tv = {.peak_nits = peak, .panel = DVBRIDGE_PANEL_OLED, .gamut = DVBRIDGE_GAMUT_BT2020}};
        // CB1 rebuilds at the film's own size (a scope film has no bars); bars are added when writing below.
        const int w0 = f->width, h0 = f->height, x0 = (W - w0) / 2, y0 = (H - h0) / 2;
        pl_tex lin = pl_tex_create(gpu, pl_tex_params(.w = w0, .h = h0, .format = pl_find_named_fmt(gpu, "rgba32f"),
                                                      .renderable = true, .host_readable = true));
        pl_shader_obj state = NULL;
        struct cb1_hdr10_expert_plan plan;
        enum cb1_master_status s = sd ? cb1_mac_render_player_led(rr, &policy, &src, sd->data, sd->size,
                                                                  0, lin, &state, &plan) : CB1_MASTER_INVALID;
        if (s != CB1_MASTER_READY) { fprintf(stderr, "CB1 exact render failed (status %d)\n", s); return 1; }
        fprintf(stderr, "cb1exact: %s in %.3f..%.3f -> %.3f, shape %+.3f %+.3f %+.3f\n", plan.tone.function->name,
                plan.tone.input_min, plan.tone.input_max, plan.tone.output_max,
                plan.tone_shape[0], plan.tone_shape[1], plan.tone_shape[2]);
        float *lf = malloc((size_t)w0 * h0 * 16);
        if (!pl_tex_download(gpu, pl_tex_transfer_params(.tex = lin, .ptr = lf))) { fprintf(stderr, "download failed\n"); return 1; }
        // Relative linear light (1.0 = the peak) to absolute PQ, as CB1's LLDV packer encodes it.
        FILE *o = fopen(argv[5], "wb");
        for (size_t i = 0; i < (size_t)W * H; i++) {
            uint16_t px3[3] = {0, 0, 0};
            const int x = i % W - x0, yy = i / W - y0;
            if (x < 0 || yy < 0 || x >= w0 || yy >= h0) { fwrite(px3, 2, 3, o); continue; }
            const size_t k = (size_t)yy * w0 + x;
            for (int c = 0; c < 3; c++) {
                double y = fmax(lf[k * 4 + c], 0) * peak / 10000.0;
                double v = pow(y, 0.1593017578125);
                double e = pow((0.8359375 + 18.8515625 * v) / (1 + 18.6875 * v), 78.84375);
                px3[c] = (uint16_t)lround(fmin(e, 1) * 65535);
            }
            fwrite(px3, 2, 3, o);
        }
        fclose(o);
        return 0;
    }

    if (!pl_render_image(rr, &src, &dst, &params)) { fprintf(stderr, "render failed\n"); return 1; }
    size_t n = (size_t)W * H * 4;
    uint16_t *px = malloc(n * 2);
    if (!pl_tex_download(gpu, pl_tex_transfer_params(.tex = out, .ptr = px))) { fprintf(stderr, "download failed\n"); return 1; }
    FILE *o = fopen(argv[5], "wb");
    for (size_t i = 0; i < (size_t)W * H; i++) fwrite(px + i * 4, 2, 3, o);
    fclose(o);
    pl_unmap_avframe(gpu, &src);
    return 0;
}
