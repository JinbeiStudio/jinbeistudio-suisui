/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Functional tests for an engine plug-in (the CB1 engine by default), on the GPU, with frames and Dolby Vision metadata
 * built in memory, as CB1's own tests build theirs: single layer, profile 7 with its enhancement layer, smaller
 * pictures, overlays and the inputs it must refuse. A frozen reference catches any unintended change in its output.
 * Usage: engine_test <engine.dylib> <reference file>   (SUISUI_UPDATE_REFERENCES=1 rewrites the reference)
 * Exit 77 when there is no GPU. */
#include <assert.h>
#include <CommonCrypto/CommonDigest.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <dirent.h>
#include <unistd.h>
#include <sys/stat.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/mem.h>
#include "suisui_engine.h"

enum { TW = SUISUI_TUNNEL_W, TH = SUISUI_TUNNEL_H };

static suisui_create_fn create;
static suisui_pack_fn pack;
static suisui_destroy_fn destroy;
static struct suisui_engine *engine;
static uint8_t *out;

// Dolby Vision metadata: a plain single-layer mapping, or (fel) a profile 7 full enhancement layer with CB1's linear
// dead-zone settings, after CB1's tests/frozen_reference.c. Signal fields as real streams carry them (12-bit, full
// range, offsets 1/16 and 1/2): CB1's transport checks them (dvbridge_metadata.h).
static AVDOVIMetadata *metadata(int fel, size_t *bytes)
{
    AVDOVIMetadata *m = av_dovi_metadata_alloc(bytes);
    assert(m);
    AVDOVIRpuDataHeader *h = av_dovi_get_header(m);
    h->rpu_type = 2;
    h->rpu_format = 18;
    h->bl_bit_depth = h->el_bit_depth = 10;
    h->vdr_bit_depth = 12;
    h->coef_log2_denom = 23;                       // as real streams: CB1 refuses a residual that could overflow
    h->disable_residual_flag = !fel;
    h->el_spatial_resampling_filter_flag = fel;   // the enhancement picture is half size, as in real streams
    AVDOVIColorMetadata *c = av_dovi_get_color(m);
    c->signal_eotf = 65535;
    c->signal_bit_depth = 12;
    c->signal_full_range_flag = 1;
    c->source_min_pq = 62;
    c->source_max_pq = 3696;
    for (int i = 0; i < 9; i++) {
        c->ycc_to_rgb_matrix[i] = (AVRational){i % 4 == 0, 1};
        c->rgb_to_lms_matrix[i] = (AVRational){i % 4 == 0, 1};
    }
    AVDOVIDataMapping *map = av_dovi_get_mapping(m);
    map->nlq_method_idc = AV_DOVI_NLQ_LINEAR_DZ;
    for (int k = 0; k < 3; k++) {
        c->ycc_to_rgb_offset[k] = (AVRational){1, k ? 2 : 16};
        AVDOVIReshapingCurve *curve = &map->curves[k];
        curve->num_pivots = 2;
        curve->pivots[1] = 1023;
        curve->mapping_idc[0] = AV_DOVI_MAPPING_POLYNOMIAL;
        curve->poly_order[0] = 1;
        curve->poly_coef[0][1] = 1 << 23;          // identity at that scale
        if (fel) {
            // Enhancement value 512 = no correction; others correct the picture enough to show in the output.
            map->nlq[k].vdr_in_max = 1 << 20;
            map->nlq[k].nlq_offset = 512;
            map->nlq[k].linear_deadzone_slope = 1 << 12;
        }
    }
    m->num_ext_blocks = 2;
    AVDOVIDmData *l1 = av_dovi_get_ext(m, 0);
    l1->level = 1;
    l1->l1.min_pq = 12;
    l1->l1.avg_pq = 1229;
    l1->l1.max_pq = 3079;
    AVDOVIDmData *l6 = av_dovi_get_ext(m, 1);
    l6->level = 6;
    l6->l6.max_luminance = 1000;
    l6->l6.min_luminance = 1;
    return m;
}

// A 10-bit 4:2:0 picture: a diagonal ramp in luma, neutral chroma; or one value everywhere (fill >= 0).
struct picture { uint16_t *y, *u, *v; int w, h; };
static struct picture picture(int w, int h, int fill)
{
    struct picture p = {calloc((size_t)w * h, 2), calloc((size_t)w * h / 4, 2), calloc((size_t)w * h / 4, 2), w, h};
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) p.y[y * w + x] = fill >= 0 ? fill : 64 + (x + y) * 876 / (w + h);
    for (int i = 0; i < w * h / 4; i++) p.u[i] = p.v[i] = fill >= 0 ? fill : 512;
    return p;
}
static void free_picture(struct picture p) { free(p.y); free(p.u); free(p.v); }

static struct suisui_frame frame(struct picture bl, const AVDOVIMetadata *m, size_t bytes, double pts)
{
    return (struct suisui_frame){.w = bl.w, .h = bl.h, .y = (void *)bl.y, .u = (void *)bl.u, .v = (void *)bl.v,
                                 .y_stride = (size_t)bl.w * 2, .c_stride = (size_t)bl.w, .dovi = m,
                                 .dovi_size = bytes, .pts = pts};
}

static void hash(const uint8_t *data, size_t size, char hex[65])
{
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data, (CC_LONG)size, d);
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) sprintf(hex + 2 * i, "%02x", d[i]);
}

// Comparisons are made at the same position in a fresh engine's sequence: the first frame's metadata carries a scene
// refresh the next ones don't.
static void fresh_engine(void)
{
    if (engine) destroy(engine);
    engine = create(NULL);
    assert(engine);
}

static int packs(const struct suisui_frame *f, char hex[65])
{
    const char *error = NULL;
    int r = pack(engine, f, out, (size_t)TW * 4, &error);
    if (r) fprintf(stderr, "  refused: %s\n", error ? error : "?");
    else if (hex) hash(out, (size_t)TW * TH * 4, hex);
    return r;
}

static void test_single_layer_is_deterministic(const char *reference)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(TW, TH, -1);
    struct suisui_frame f = frame(bl, m, bytes, 0);
    char a[65], b[65];
    fresh_engine();
    assert(packs(&f, a) == 0);
    fresh_engine();
    assert(packs(&f, b) == 0);
    assert(!strcmp(a, b));
    // Frozen reference: any change to what the engine sends the TV for this input is deliberate or a bug.
    if (getenv("SUISUI_UPDATE_REFERENCES")) {
        FILE *fp = fopen(reference, "w");
        assert(fp);
        fprintf(fp, "%s\n", a);
        fclose(fp);
    } else {
        char want[80] = "";
        FILE *fp = fopen(reference, "r");
        if (fp) { if (!fgets(want, sizeof(want), fp)) want[0] = 0; fclose(fp); }
        want[strcspn(want, "\n")] = 0;
        if (strcmp(want, a)) fprintf(stderr, "  output %s, reference %s\n", a, want[0] ? want : "(none)");
        assert(!strcmp(want, a));
    }
    free_picture(bl);
    av_free(m);
}

static void test_profile7_uses_its_enhancement_layer(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(1, &bytes);
    struct picture bl = picture(TW, TH, -1), el1 = picture(TW / 2, TH / 2, 576), el2 = picture(TW / 2, TH / 2, 700);
    char a[65], b[65], a2[65];
    struct suisui_frame f = frame(bl, m, bytes, 0);
    f.el_y = (void *)el1.y; f.el_u = (void *)el1.u; f.el_v = (void *)el1.v;
    f.el_y_stride = (size_t)el1.w * 2; f.el_c_stride = (size_t)el1.w; f.el_w = el1.w; f.el_h = el1.h;
    f.chroma_location = 3;                // top-left, as UHD Blu-ray: both layers must be sited alike
    fresh_engine();
    assert(packs(&f, a) == 0);
    f.el_y = (void *)el2.y; f.el_u = (void *)el2.u; f.el_v = (void *)el2.v;
    fresh_engine();
    assert(packs(&f, b) == 0);
    assert(strcmp(a, b));                 // another enhancement picture, another result: the layer is used
    f.el_y = (void *)el1.y; f.el_u = (void *)el1.u; f.el_v = (void *)el1.v;
    fresh_engine();
    assert(packs(&f, a2) == 0);
    assert(!strcmp(a, a2));
    free_picture(bl); free_picture(el1); free_picture(el2);
    av_free(m);
}

static void test_smaller_pictures_fill_the_raster(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(1920, 1080, -1);
    struct suisui_frame f = frame(bl, m, bytes, 0);
    assert(packs(&f, NULL) == 0);
    free_picture(bl);
    av_free(m);
}

static void test_cropped_sizes_are_placed(void)
{
    // Sizes whose scaled height falls between two even numbers: CB1 accepts only the nearest one.
    const int sizes[][2] = {{1904, 800}, {1916, 796}, {3832, 1608}, {1920, 804}, {1280, 536}};
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    for (unsigned i = 0; i < sizeof(sizes) / sizeof(*sizes); i++) {
        struct picture bl = picture(sizes[i][0], sizes[i][1], -1);
        struct suisui_frame f = frame(bl, m, bytes, 0);
        fresh_engine();
        if (packs(&f, NULL)) fprintf(stderr, "  %dx%d refused\n", sizes[i][0], sizes[i][1]);
        assert(packs(&f, NULL) == 0);
        free_picture(bl);
    }
    av_free(m);
}

static void test_bars_are_coded_black(void)
{
    // A letterboxed film outside profile 5: the bars carry Y = 256 (1/16) and neutral chroma 2048, as CB1 codes them.
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(TW, 1600, -1);
    struct suisui_frame f = frame(bl, m, bytes, 0);
    fresh_engine();
    assert(packs(&f, NULL) == 0);
    const uint8_t *px = out + ((size_t)(TH - 4) * TW + 1000) * 4;   // bottom bar, far from the metadata rows
    unsigned y = (unsigned)px[1] << 4 | (px[0] & 15), c = (unsigned)px[2] << 4 | px[0] >> 4;
    if (y != 256 || c != 2048) fprintf(stderr, "  bar coded Y %u C %u\n", y, c);
    assert(y == 256 && c == 2048);
    free_picture(bl);
    av_free(m);
}

// A P010 picture (Y plane + interleaved UV, 10 bits in the top) holding the same values as a planar one.
struct p010 { uint16_t *y, *uv; };
static struct p010 as_p010(struct picture p)
{
    struct p010 q = {malloc((size_t)p.w * p.h * 2), malloc((size_t)p.w * p.h / 2 * 2)};
    for (int i = 0; i < p.w * p.h; i++) q.y[i] = p.y[i] << 6;
    for (int i = 0; i < p.w * p.h / 4; i++) { q.uv[2 * i] = p.u[i] << 6; q.uv[2 * i + 1] = p.v[i] << 6; }
    return q;
}

static double now_ms(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static void test_redraw_reuses_the_rebuild(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(TW, TH, -1);
    uint8_t *a = calloc((size_t)TW * TH, 4), *b = calloc((size_t)TW * TH, 4);
    for (int y = 1800; y < 1900; y++)
        for (int x = 200; x < 3600; x++) { uint8_t *q = b + ((size_t)y * TW + x) * 4; q[0] = q[1] = q[2] = q[3] = 200; }
    struct suisui_frame f = frame(bl, m, bytes, 0);
    f.overlay = a; f.overlay_stride = (size_t)TW * 4; f.overlay_changed = 1;
    char again[65], fresh[65];
    fresh_engine();
    assert(packs(&f, NULL) == 0);
    double t0 = now_ms();
    f.overlay = b;                         // the same frame, new controls: only the overlay and the packing again
    assert(packs(&f, again) == 0);
    double reused = now_ms() - t0;
    fresh_engine();
    t0 = now_ms();
    assert(packs(&f, fresh) == 0);
    double full = now_ms() - t0;
    printf("  redraw %.1f ms, full frame %.1f ms\n", reused, full);
    assert(!strcmp(again, fresh));
    free(a); free(b);
    free_picture(bl);
    av_free(m);
}

static void test_p010_enhancement_layer_matches_planar(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(1, &bytes);
    struct picture bl = picture(TW, TH, -1), el = picture(TW / 2, TH / 2, 700);
    struct p010 q = as_p010(el);
    char planar[65], packed[65];
    struct suisui_frame f = frame(bl, m, bytes, 0);
    f.el_y = (void *)el.y; f.el_u = (void *)el.u; f.el_v = (void *)el.v;
    f.el_y_stride = (size_t)el.w * 2; f.el_c_stride = (size_t)el.w; f.el_w = el.w; f.el_h = el.h;
    fresh_engine();
    assert(packs(&f, planar) == 0);
    f.el_p010 = 1; f.el_y = (void *)q.y; f.el_uv = (void *)q.uv; f.el_u = f.el_v = NULL;
    f.el_y_stride = (size_t)el.w * 2; f.el_c_stride = (size_t)el.w * 2;
    fresh_engine();
    assert(packs(&f, packed) == 0);
    assert(!strcmp(planar, packed));
    free(q.y); free(q.uv);
    free_picture(bl); free_picture(el);
    av_free(m);
}

static void test_chroma_position_is_used(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(TW, TH, -1);
    for (int i = 0; i < TW * TH / 4; i++) { bl.u[i] = 64 + i % 900; bl.v[i] = 900 - i % 800; }   // chroma that varies
    char left[65], top_left[65];
    struct suisui_frame f = frame(bl, m, bytes, 0);
    f.chroma_location = 1;                 // AVCHROMA_LOC_LEFT
    fresh_engine();
    assert(packs(&f, left) == 0);
    f.chroma_location = 3;                 // AVCHROMA_LOC_TOPLEFT
    fresh_engine();
    assert(packs(&f, top_left) == 0);
    assert(strcmp(left, top_left));
    free_picture(bl);
    av_free(m);
}

static void test_overlay_hold_and_white_level(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    AVDOVIDmData *l5 = av_dovi_get_ext(m, 1);   // a letterboxed film: L5 says where the picture is
    l5->level = 5;
    l5->l5.top_offset = l5->l5.bottom_offset = 280;
    struct picture bl = picture(TW, TH, -1);
    char free_area[65], held[65];
    struct suisui_frame f = frame(bl, m, bytes, 0);
    fresh_engine();
    assert(packs(&f, free_area) == 0);
    f.overlay_hold = 1;                    // a subtitle track is on, no line shows: the full frame is kept
    fresh_engine();
    assert(packs(&f, held) == 0);
    assert(strcmp(free_area, held));
    uint8_t *ov = calloc((size_t)TW * TH, 4);
    for (int y = 1800; y < 1900; y++)
        for (int x = 200; x < 3600; x++) { uint8_t *q = ov + ((size_t)y * TW + x) * 4; q[0] = q[1] = q[2] = q[3] = 255; }
    char white203[65], white300[65];
    f.overlay_hold = 0; f.overlay = ov; f.overlay_stride = (size_t)TW * 4; f.overlay_changed = 1;
    fresh_engine();
    assert(packs(&f, white203) == 0);
    f.gui_nits = 300;
    fresh_engine();
    assert(packs(&f, white300) == 0);
    assert(strcmp(white203, white300));
    free(ov);
    free_picture(bl);
    av_free(m);
}

static void test_refuses_bad_input(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(TW, TH, -1);
    struct suisui_frame f = frame(bl, m, bytes, 0);
    f.w = TW + 2;
    assert(packs(&f, NULL) < 0);           // too wide
    f.w = TW - 1;
    assert(packs(&f, NULL) < 0);           // odd
    f = frame(bl, NULL, 0, 0);
    assert(packs(&f, NULL) < 0);           // no metadata
    f = frame(bl, m, sizeof(AVDOVIMetadata) - 1, 0);
    assert(packs(&f, NULL) < 0);           // truncated metadata
    size_t real = m->ext_block_size;
    m->ext_block_size = real - 1;          // another FFmpeg's layout
    f = frame(bl, m, bytes, 0);
    assert(packs(&f, NULL) < 0);
    m->ext_block_size = real;
    free_picture(bl);
    av_free(m);
}

static void test_overlay_upload_in_part_or_whole(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(TW, TH, -1);
    uint8_t *ov = calloc((size_t)TW * TH, 4);
    for (int y = 1800; y < 1900; y++)
        for (int x = 200; x < 3600; x++) { uint8_t *q = ov + ((size_t)y * TW + x) * 4; q[0] = q[1] = q[2] = q[3] = 200; }
    char none[65], first[65], part[65], whole[65];
    struct suisui_frame f = frame(bl, m, bytes, 0);
    fresh_engine();
    assert(packs(&f, none) == 0);
    f.overlay = ov; f.overlay_stride = (size_t)TW * 4; f.overlay_changed = 1;
    fresh_engine();
    assert(packs(&f, first) == 0);
    assert(strcmp(none, first));          // the overlay shows
    // Part of it changes on the second frame: uploading only that part must give the bytes uploading it all gives.
    uint8_t *ov2 = malloc((size_t)TW * TH * 4);
    memcpy(ov2, ov, (size_t)TW * TH * 4);
    for (int y = 1840; y < 1860; y++)
        for (int x = 2000; x < 3600; x++) { uint8_t *q = ov2 + ((size_t)y * TW + x) * 4; q[0] = q[1] = q[2] = 0; q[3] = 153; }
    for (int whole_upload = 0; whole_upload < 2; whole_upload++) {
        fresh_engine();
        f.overlay = ov;
        memset(f.overlay_dirty, 0, sizeof(f.overlay_dirty));
        assert(packs(&f, NULL) == 0);
        f.overlay = ov2;
        if (!whole_upload) {
            f.overlay_dirty[0] = 2000; f.overlay_dirty[1] = 1840; f.overlay_dirty[2] = 3600; f.overlay_dirty[3] = 1860;
        }
        assert(packs(&f, whole_upload ? whole : part) == 0);
    }
    assert(!strcmp(part, whole));
    free(ov2);
    free(ov);
    free_picture(bl);
    av_free(m);
}

// The pointer, drawn by the engine from its own small image: it changes the picture where it lies and nowhere else
// below the metadata rows, and one partly off the edges is drawn safely.
static void test_pointer_is_drawn_in_place(void)
{
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(TW, TH, -1);
    enum { PW = 44, PH = 64, X = 1200, Y = 1000 };
    uint8_t *arrow = malloc(PW * PH * 4);
    for (int i = 0; i < PW * PH * 4; i++) arrow[i] = 255;     // an opaque white square
    uint8_t *plain = malloc((size_t)TW * TH * 4);
    struct suisui_frame f = frame(bl, m, bytes, 0);
    fresh_engine();
    assert(packs(&f, NULL) == 0);
    memcpy(plain, out, (size_t)TW * TH * 4);
    f.pointer = arrow; f.pointer_stride = PW * 4; f.pointer_w = PW; f.pointer_h = PH;
    f.pointer_x = X; f.pointer_y = Y; f.pointer_changed = 1;
    fresh_engine();
    assert(packs(&f, NULL) == 0);
    bool inside_changed = false;
    for (int y = 64; y < TH; y++) {
        const uint8_t *a = plain + (size_t)y * TW * 4, *b = out + (size_t)y * TW * 4;
        if (y >= Y && y < Y + PH) {
            // Outside the pointer's columns (and its chroma partner), this row is untouched.
            assert(!memcmp(a, b, (size_t)(X - 2) * 4));
            assert(!memcmp(a + (size_t)(X + PW + 2) * 4, b + (size_t)(X + PW + 2) * 4, (size_t)(TW - X - PW - 2) * 4));
            inside_changed |= memcmp(a + (size_t)X * 4, b + (size_t)X * 4, PW * 4) != 0;
        } else {
            assert(!memcmp(a, b, (size_t)TW * 4));
        }
    }
    assert(inside_changed);
    // Partly off the left top, then the right bottom: drawn where it overlaps, nothing read or written outside.
    f.pointer_x = -20; f.pointer_y = -30;
    assert(packs(&f, NULL) == 0);
    f.pointer_x = TW - 10; f.pointer_y = TH - 10; f.pointer_changed = 0;
    assert(packs(&f, NULL) == 0);
    free(plain);
    free(arrow);
    free_picture(bl);
    av_free(m);
}

// Luma steps between neighbours over a box: how much detail the picture keeps there.
static double detail(const uint8_t *px, int x0, int y0, int x1, int y1)
{
    double sum = 0;
    for (int y = y0; y < y1; y++)
        for (int x = x0; x < x1; x++) {
            const uint8_t *p = px + ((size_t)y * TW + x) * 4;
            sum += abs((int)(p[1] << 4 | (p[0] & 15)) - (int)(p[5] << 4 | (p[4] & 15)));
        }
    return sum / ((double)(x1 - x0) * (y1 - y0));
}

// Glass blurs the film inside its rounded corners and nowhere else; faded out, or without an overlay, it does nothing.
static void test_glass_blurs_the_film_under_it(void)
{
    enum { X = 800, Y = 600, W = 1200, H = 700, R = 100 };
    size_t bytes;
    AVDOVIMetadata *m = metadata(0, &bytes);
    struct picture bl = picture(TW, TH, -1);
    for (int y = 0; y < TH; y++)
        for (int x = 0; x < TW; x++) bl.y[(size_t)y * TW + x] = x & 8 ? 640 : 300;   // stripes, 16 pixels apart
    uint8_t *clear = calloc((size_t)TW * TH, 4), *plain = malloc((size_t)TW * TH * 4);
    struct suisui_frame f = frame(bl, m, bytes, 0);
    f.overlay = clear; f.overlay_stride = (size_t)TW * 4; f.overlay_changed = 1;
    fresh_engine();
    assert(packs(&f, NULL) == 0);
    memcpy(plain, out, (size_t)TW * TH * 4);
    struct suisui_glass g[2] = {{.x = X, .y = Y, .w = W, .h = H, .radius = R, .blur = 48, .saturation = 1.8f, .opacity = 1},
                                {.x = -50, .y = TH - 20, .w = 90, .h = 400, .blur = 48, .saturation = 1, .opacity = 1}};
    f.glass = g; f.glass_count = 2;
    double t = now_ms();
    assert(packs(&f, NULL) == 0);
    t = now_ms() - t;
    double before = detail(plain, X + 200, Y + 200, X + W - 200, Y + H - 200);
    double after = detail(out, X + 200, Y + 200, X + W - 200, Y + H - 200);
    printf("  detail under glass %.1f, was %.1f (%.1f ms)\n", after, before, t);
    assert(before > 20 && after < before / 20);
    for (int y = 64; y < TH - 20; y++) {
        const uint8_t *a = plain + (size_t)y * TW * 4, *b = out + (size_t)y * TW * 4;
        bool in = y >= Y - 1 && y <= Y + H;
        assert(!memcmp(a, b, (size_t)(in ? X - 2 : TW) * 4));
        if (in) assert(!memcmp(a + (size_t)(X + W + 2) * 4, b + (size_t)(X + W + 2) * 4, (size_t)(TW - X - W - 2) * 4));
    }
    // The corner itself is outside the rounding.
    assert(!memcmp(plain + ((size_t)(Y + 4) * TW + X + 4) * 4, out + ((size_t)(Y + 4) * TW + X + 4) * 4, 16));
    g[0].opacity = 0; f.glass_count = 1;
    assert(packs(&f, NULL) == 0);
    assert(!memcmp(plain + (size_t)64 * TW * 4, out + (size_t)64 * TW * 4, (size_t)(TH - 64) * TW * 4));
    g[0].opacity = 1; f.glass_count = -3;
    assert(packs(&f, NULL) == 0);
    assert(!memcmp(plain + (size_t)64 * TW * 4, out + (size_t)64 * TW * 4, (size_t)(TH - 64) * TW * 4));
    free(plain);
    free(clear);
    free_picture(bl);
    av_free(m);
}

int main(int argc, char **argv)
{
    assert(argc == 3 || argc == 4);
    void *lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    assert(lib);
    create = (suisui_create_fn)dlsym(lib, "suisui_create");
    pack = (suisui_pack_fn)dlsym(lib, "suisui_pack");
    destroy = (suisui_destroy_fn)dlsym(lib, "suisui_destroy");
    assert(create && pack && destroy);
    // The shader cache goes to $HOME/Library/Caches/Suisui/cb1-shaders/: a fresh one, to check it fills as it compiles.
    char home[] = "/tmp/suisui-home-XXXXXX";
    assert(mkdtemp(home));
    char caches[256];
    snprintf(caches, sizeof(caches), "%s/Library", home); mkdir(caches, 0755);
    snprintf(caches, sizeof(caches), "%s/Library/Caches", home); mkdir(caches, 0755);
    setenv("HOME", home, 1);
    const char *error = NULL;
    engine = create(&error);
    if (!engine) { printf("no GPU for the engine: %s\n", error ? error : "?"); return 77; }
    if (argc > 3 && !strcmp(argv[3], "--probe")) return 0;   // other groups ask whether the engine runs here
    out = malloc((size_t)TW * TH * 4);
    test_single_layer_is_deterministic(argv[2]);
    test_profile7_uses_its_enhancement_layer();
    test_smaller_pictures_fill_the_raster();
    test_cropped_sizes_are_placed();
    test_redraw_reuses_the_rebuild();
    test_p010_enhancement_layer_matches_planar();
    test_chroma_position_is_used();
    test_overlay_hold_and_white_level();
    test_bars_are_coded_black();
    test_refuses_bad_input();
    test_overlay_upload_in_part_or_whole();
    test_pointer_is_drawn_in_place();
    test_glass_blurs_the_film_under_it();
    // Every shader compiled so far was written at once, each to its own file.
    char dir[300];
    snprintf(dir, sizeof(dir), "%s/Library/Caches/Suisui/cb1-shaders", home);
    int files = 0;
    DIR *d = opendir(dir);
    for (struct dirent *de; d && (de = readdir(d));) files += de->d_name[0] != '.';
    if (d) closedir(d);
    printf("  %d shaders cached\n", files);
    assert(files > 0);
    destroy(engine);
    // The temporary home and its cache go.
    d = opendir(dir);
    for (struct dirent *de; d && (de = readdir(d));) {
        if (de->d_name[0] == '.') continue;
        char f[600];
        snprintf(f, sizeof(f), "%s/%s", dir, de->d_name);
        unlink(f);
    }
    if (d) closedir(d);
    const char *up[] = {"/Library/Caches/Suisui/cb1-shaders", "/Library/Caches/Suisui", "/Library/Caches", "/Library", ""};
    for (int i = 0; i < 5; i++) { snprintf(dir, sizeof(dir), "%s%s", home, up[i]); rmdir(dir); }
    puts("engine: all tests passed");
    return 0;
}
