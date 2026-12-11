/* SPDX-License-Identifier: GPL-2.0-or-later */
// Dumps one Dolby Vision frame's rebuild inputs and both Mac rebuilds, for checking against CB1's ETSI reference:
// <out>.json (RPU mapping), <out>.y/.u/.v (base layer, uint16), <out>.cb1 and <out>.lp (RGBA32F rebuilt codes from
// CB1's exact path and from libplacebo's own Dolby Vision path, both before any colour conversion).
// Usage: dump-rebuild <file> <seconds> <out prefix> [enhancement-layer .hevc, from dovi_tool demux]
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dovi_meta.h>
#include <libplacebo/renderer.h>
#include <libplacebo/utils/libav.h>
#include <libplacebo/vulkan.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "cb1_master_reference.h"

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
    if (t > 0) av_seek_frame(fmt, vs, (int64_t)(t / av_q2d(st->time_base)), AVSEEK_FLAG_BACKWARD);
    AVPacket *pkt = av_packet_alloc();
    AVFrame *f = av_frame_alloc();
    // Raw .hevc layers from dovi_tool carry no timestamps: count frames at the stream's rate instead.
    AVRational rate = st->avg_frame_rate.num ? st->avg_frame_rate : st->r_frame_rate;
    int64_t n = 0;
    while (av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) >= 0)
            while (avcodec_receive_frame(ctx, f) == 0) {
                double at = f->best_effort_timestamp != AV_NOPTS_VALUE
                                ? f->best_effort_timestamp * av_q2d(st->time_base) : n / av_q2d(rate);
                n++;
                if (getenv("DUMP_DEBUG")) fprintf(stderr, "%s frame %lld at %.3f\n", path, (long long)n, at);
                if (at >= t - 1e-3) return f;
                av_frame_unref(f);
            }
        av_packet_unref(pkt);
    }
    return NULL;
}

static void put(const char *prefix, const char *ext, const void *data, size_t bytes)
{
    char path[1024];
    snprintf(path, sizeof path, "%s.%s", prefix, ext);
    FILE *o = fopen(path, "wb");
    fwrite(data, 1, bytes, o);
    fclose(o);
}

static void plane(const char *prefix, const char *ext, const AVFrame *f, int i, int w, int h)
{
    uint16_t *buf = malloc((size_t)w * h * 2);
    for (int y = 0; y < h; y++) memcpy(buf + (size_t)y * w, f->data[i] + (size_t)y * f->linesize[i], w * 2);
    put(prefix, ext, buf, (size_t)w * h * 2);
    free(buf);
}

static void json(const char *prefix, const AVDOVIMetadata *m)
{
    const AVDOVIRpuDataHeader *h = av_dovi_get_header(m);
    const AVDOVIDataMapping *map = av_dovi_get_mapping(m);
    char path[1024];
    snprintf(path, sizeof path, "%s.json", prefix);
    FILE *o = fopen(path, "w");
    fprintf(o, "{\"bl_depth\":%d,\"el_depth\":%d,\"output_depth\":%d,\"denom\":%d,\"residual\":%s,"
               "\"chroma_format\":%d,\"partitions\":[%d,%d],\"curves\":[",
            h->bl_bit_depth, h->el_bit_depth, h->vdr_bit_depth, h->coef_log2_denom,
            (!h->disable_residual_flag && map->nlq_method_idc == AV_DOVI_NLQ_LINEAR_DZ) ? "true" : "false",
            map->mapping_chroma_format_idc, map->num_x_partitions, map->num_y_partitions);
    for (int c = 0; c < 3; c++) {
        const AVDOVIReshapingCurve *cv = &map->curves[c];
        int pieces = cv->num_pivots - 1;
        fprintf(o, "%s{\"pivots\":[", c ? "," : "");
        for (int i = 0; i < cv->num_pivots; i++) fprintf(o, "%s%d", i ? "," : "", cv->pivots[i]);
        fprintf(o, "],\"method\":[");
        for (int i = 0; i < pieces; i++) fprintf(o, "%s%d", i ? "," : "", cv->mapping_idc[i]);
        fprintf(o, "],\"order\":[");
        for (int i = 0; i < pieces; i++)
            fprintf(o, "%s%d", i ? "," : "", cv->mapping_idc[i] == AV_DOVI_MAPPING_MMR ? cv->mmr_order[i] : cv->poly_order[i]);
        fprintf(o, "],\"poly\":[");
        for (int i = 0; i < pieces; i++)
            fprintf(o, "%s[%lld,%lld,%lld]", i ? "," : "", (long long)cv->poly_coef[i][0],
                    (long long)cv->poly_coef[i][1], (long long)cv->poly_coef[i][2]);
        fprintf(o, "],\"mmr_constant\":[");
        for (int i = 0; i < pieces; i++) fprintf(o, "%s%lld", i ? "," : "", (long long)cv->mmr_constant[i]);
        fprintf(o, "],\"mmr\":[");
        for (int i = 0; i < pieces; i++) {
            fprintf(o, "%s[", i ? "," : "");
            for (int r = 0; r < 3; r++) {
                fprintf(o, "%s[", r ? "," : "");
                for (int k = 0; k < 7; k++) fprintf(o, "%s%lld", k ? "," : "", (long long)cv->mmr_coef[i][r][k]);
                fprintf(o, "]");
            }
            fprintf(o, "]");
        }
        fprintf(o, "]}");
    }
    fprintf(o, "],\"nlq\":[");
    for (int c = 0; c < 3; c++)
        fprintf(o, "%s{\"offset\":%d,\"slope\":%llu,\"threshold\":%llu,\"maximum\":%llu}", c ? "," : "",
                map->nlq[c].nlq_offset, (unsigned long long)map->nlq[c].linear_deadzone_slope,
                (unsigned long long)map->nlq[c].linear_deadzone_threshold, (unsigned long long)map->nlq[c].vdr_in_max);
    fprintf(o, "]}\n");
    fclose(o);
}

static int download(pl_gpu gpu, pl_tex tex, const char *prefix, const char *ext, int w, int h)
{
    float *buf = malloc((size_t)w * h * 16);
    if (!pl_tex_download(gpu, pl_tex_transfer_params(.tex = tex, .ptr = buf))) return 0;
    put(prefix, ext, buf, (size_t)w * h * 16);
    free(buf);
    return 1;
}

int main(int argc, char **argv)
{
    if (argc < 4) { fprintf(stderr, "usage: dump-rebuild <file> <seconds> <out prefix>\n"); return 1; }
    AVFrame *f = decode_at(argv[1], atof(argv[2]));
    // A Profile 7 FEL stream split by dovi_tool: the RPU travels with the enhancement layer.
    AVFrame *el = argc > 4 ? decode_at(argv[4], atof(argv[2])) : NULL;
    if (argc > 4 && !el) { fprintf(stderr, "no enhancement-layer frame\n"); return 1; }
    AVFrameSideData *sd = f ? av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_METADATA) : NULL;
    if (!sd && el) sd = av_frame_get_side_data(el, AV_FRAME_DATA_DOVI_METADATA);
    if (el && f && !av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_METADATA) && sd)
        av_frame_new_side_data_from_buf(f, AV_FRAME_DATA_DOVI_METADATA, av_buffer_ref(sd->buf));
    if (!sd || f->format != AV_PIX_FMT_YUV420P10LE) { fprintf(stderr, "need a 4:2:0 10-bit Dolby Vision frame\n"); return 1; }
    const int w = f->width, h = f->height;
    plane(argv[3], "y", f, 0, w, h);
    plane(argv[3], "u", f, 1, w / 2, h / 2);
    plane(argv[3], "v", f, 2, w / 2, h / 2);
    json(argv[3], (const AVDOVIMetadata *)sd->data);

    pl_log log = pl_log_create(PL_API_VER, pl_log_params(.log_cb = pl_log_color, .log_level = PL_LOG_WARN));
    pl_vulkan vk = pl_vulkan_create(log, pl_vulkan_params(.allow_software = true));
    pl_gpu gpu = vk->gpu;
    pl_renderer rr = pl_renderer_create(log, gpu);
    pl_tex planes[4] = {0};
    struct pl_frame src;
    if (!pl_map_avframe_ex(gpu, &src, pl_avframe_params(.frame = f, .tex = planes, .map_dovi = true))) return 1;
    pl_tex el_planes[4] = {0};
    struct pl_frame elf;
    if (el) {
        if (!pl_map_avframe_ex(gpu, &elf, pl_avframe_params(.frame = el, .tex = el_planes))) return 1;
        src.enhancement_layer = &elf;
        printf("enhancement layer: %dx%d paired\n", el->width, el->height);
    }
    pl_fmt f32 = pl_find_named_fmt(gpu, "rgba32f");

    // CB1's exact rebuild: codes / (2^depth - 1), no hook.
    pl_tex t1 = pl_tex_create(gpu, pl_tex_params(.w = w, .h = h, .format = f32, .renderable = true, .host_readable = true));
    enum cb1_master_status s = cb1_master_reconstruct(rr, &src, sd->data, sd->size, 0, 0, t1, NULL, NULL, NULL);
    printf("CB1 exact rebuild: %s\n", s == CB1_MASTER_READY ? "ok" : "refused");
    if (s == CB1_MASTER_READY) download(gpu, t1, argv[3], "cb1", w, h);

    // libplacebo's own Dolby Vision rebuild (what mpv uses), stopped before colour conversion by CB1's transport flag.
    pl_tex t2 = pl_tex_create(gpu, pl_tex_params(.w = w, .h = h, .format = f32, .renderable = true, .host_readable = true));
    struct pl_frame dst = {.num_planes = 1, .planes = {{.texture = t2, .components = 4, .component_mapping = {0, 1, 2, 3}}},
                           .repr = pl_color_repr_rgb, .crop = src.crop};
    struct pl_render_params params = pl_render_default_params;
    params.cb1_dovi_transport = true;
    params.min_fbo_precision = 32;
    params.dither_params = NULL;
    params.peak_detect_params = NULL;
    params.sigmoid_params = NULL;
    printf("libplacebo rebuild: %s\n", pl_render_image(rr, &src, &dst, &params) && download(gpu, t2, argv[3], "lp", w, h) ? "ok" : "failed");
    return 0;
}
