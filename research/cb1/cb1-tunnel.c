/* SPDX-License-Identifier: GPL-2.0-or-later */
// Renders a Dolby Vision clip into standard (TV-led) DV tunnel frames, 3840x2160 BGRA, one after another in one file,
// for tools/dvswap. Metadata packets come from CB1 (dvbridge_prepare_output + dvbridge_packets); pixels are packed
// and the packets embedded exactly as CB1's pack_gles300.frag does (R = C[11:4], G = Y[11:4], B = C[3:0]<<4 | Y[3:0]).
// Pixels: the 10-bit PQ BT.2020 base layer moved to 12 bits (CB1's canonical 12-bit BT.2020 YCbCr), so only clips
// whose RPU mapping is an identity (Profile 8.1 like LOTR) come out exact; the tool checks that on every frame.
// Usage: cb1-tunnel <file> <start seconds> <frames> <out.bgra>
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/dovi_meta.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "dvbridge_core.h"

enum { W = 3840, H = 2160 };

// Identity = every component a single linear piece y = x (no reshaping).
static int identity(const AVDOVIMetadata *m)
{
    const AVDOVIRpuDataHeader *h = av_dovi_get_header(m);
    const AVDOVIDataMapping *map = av_dovi_get_mapping(m);
    if (map->nlq_method_idc != AV_DOVI_NLQ_NONE && !h->disable_residual_flag) return 0;
    for (int c = 0; c < 3; c++) {
        const AVDOVIReshapingCurve *cv = &map->curves[c];
        if (cv->num_pivots != 2 || cv->mapping_idc[0] != AV_DOVI_MAPPING_POLYNOMIAL || cv->poly_order[0] != 1) return 0;
        if (cv->poly_coef[0][0] != 0 || cv->poly_coef[0][1] != (1LL << h->coef_log2_denom)) return 0;
    }
    return 1;
}

static void pack(uint8_t *out, const AVFrame *f, const uint32_t *packets, unsigned count)
{
    for (int y = 0; y < H; y++) {
        const uint16_t *Y = (const uint16_t *)(f->data[0] + y * f->linesize[0]);
        const uint16_t *U = (const uint16_t *)(f->data[1] + (y / 2) * f->linesize[1]);
        const uint16_t *V = (const uint16_t *)(f->data[2] + (y / 2) * f->linesize[2]);
        uint8_t *o = out + (size_t)y * W * 4;
        for (int x = 0; x < W; x++) {
            unsigned luma = Y[x] << 2, chroma = ((x & 1) ? V[x / 2] : U[x / 2]) << 2;
            unsigned raster = (unsigned)y * W + x, packet = raster / 3072;
            if (packet < count) {
                // CB1 embed(): metadata bit XOR parity(chroma[11:1] ^ luma), in the chroma LSB.
                unsigned bit = raster % 1024, address = packet * 128 + bit / 8;
                unsigned data = (packets[address] >> (7 - bit % 8)) & 1;
                unsigned p = (chroma >> 1) ^ luma;
                p ^= p >> 8; p ^= p >> 4; p = (0x6996 >> (p & 15)) & 1;
                chroma = (chroma & 0xffe) | (data ^ p);
            }
            o[4 * x + 0] = ((chroma & 15) << 4) | (luma & 15); // B
            o[4 * x + 1] = luma >> 4;                          // G
            o[4 * x + 2] = chroma >> 4;                        // R
            o[4 * x + 3] = 255;
        }
    }
}

int main(int argc, char **argv)
{
    if (argc < 5) { fprintf(stderr, "usage: cb1-tunnel <file> <start s> <frames> <out.bgra>\n"); return 1; }
    double t0 = atof(argv[2]); int frames = atoi(argv[3]);
    AVFormatContext *fmt = NULL;
    if (avformat_open_input(&fmt, argv[1], NULL, NULL) < 0 || avformat_find_stream_info(fmt, NULL) < 0) return 1;
    int vs = av_find_best_stream(fmt, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    AVStream *st = fmt->streams[vs];
    AVCodecContext *ctx = avcodec_alloc_context3(avcodec_find_decoder(st->codecpar->codec_id));
    avcodec_parameters_to_context(ctx, st->codecpar);
    ctx->thread_count = 0;
    if (avcodec_open2(ctx, ctx->codec, NULL) < 0) return 1;
    if (st->codecpar->width != W || st->codecpar->height != H || st->codecpar->format != AV_PIX_FMT_YUV420P10LE) {
        fprintf(stderr, "needs 3840x2160 yuv420p10le\n"); return 1;
    }
    av_seek_frame(fmt, vs, (int64_t)(t0 / av_q2d(st->time_base)), AVSEEK_FLAG_BACKWARD);
    FILE *out = fopen(argv[4], "wb");
    uint8_t *buf = malloc((size_t)W * H * 4);
    struct dvbridge_context *dv = dvbridge_create();
    struct dvbridge_geometry g = {.source_width = W, .source_height = H, .width = W, .height = H,
                                  .target_width = W, .target_height = H};
    AVPacket *pkt = av_packet_alloc(); AVFrame *f = av_frame_alloc();
    int done = 0, nonidentity = 0;
    while (done < frames && av_read_frame(fmt, pkt) >= 0) {
        if (pkt->stream_index == vs && avcodec_send_packet(ctx, pkt) >= 0)
            while (done < frames && avcodec_receive_frame(ctx, f) == 0) {
                double at = f->best_effort_timestamp * av_q2d(st->time_base);
                if (at < t0 - 1e-3) continue;
                AVFrameSideData *sd = av_frame_get_side_data(f, AV_FRAME_DATA_DOVI_METADATA);
                if (!sd) { fprintf(stderr, "frame at %.3f has no Dolby Vision metadata\n", at); return 1; }
                if (!identity((const AVDOVIMetadata *)sd->data)) nonidentity++;
                struct dvbridge_candidate *c = dvbridge_prepare_output(dv, sd->data, sd->size, at, g, false, done == 0);
                if (!c) { fprintf(stderr, "CB1 refused the metadata at %.3f\n", at); return 1; }
                unsigned count = 0; const uint32_t *packets = dvbridge_packets(c, &count);
                pack(buf, f, packets, count);
                dvbridge_commit(dv, c); dvbridge_candidate_destroy(c);
                fwrite(buf, 1, (size_t)W * H * 4, out);
                if (done < 3 || done % 24 == 0) printf("frame %d at %.3f: %u packet(s)\n", done, at, count);
                done++;
            }
        av_packet_unref(pkt);
    }
    fclose(out);
    printf("%d frames written, %d with a non-identity RPU mapping%s\n", done, nonidentity,
           nonidentity ? " (pixels NOT exact for those)" : "");
    return nonidentity ? 2 : 0;
}
