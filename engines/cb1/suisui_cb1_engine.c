/* SPDX-License-Identifier: GPL-2.0-or-later */
// Suisui engine built on CB1 (GPL-2.0-or-later): CB1's exact Dolby Vision rebuild on the GPU (cb1_master_reconstruct),
// CB1's Master source-transport metadata (dvbridge_prepare_master_source_output), and CB1's exact code rules for the
// tunnel (cb1_transport_glsl.h: source codes, packet embedding, carrier) run as a second GPU pass, so only the finished
// 8-bit tunnel frame (33 MB) comes back.
// Built as libsuisui-cb1.dylib with CB1's pinned FFmpeg and libplacebo linked in; players load it with dlopen.
#include <math.h>
#include <stdlib.h>
#include <string.h>
#include <libavutil/buffer.h>
#include <libavutil/frame.h>
#include <libavutil/dovi_meta.h>
#include <libplacebo/renderer.h>
#include <libplacebo/utils/libav.h>
#include <libplacebo/vulkan.h>
#include <libplacebo/cache.h>
#include <sys/stat.h>
#include <libplacebo/dispatch.h>
#include <libplacebo/shaders/custom.h>
#include "cb1_master_reference.h"
#include "cb1_transport_glsl.h"
#include "cb1_composite_glsl.h"
#include "dvbridge_core.h"
#include "dvbridge_metadata.h"
#include "suisui_cb1_rpu.h"
#include "suisui_engine.h"
#include <stdio.h>

enum { TW = SUISUI_TUNNEL_W, TH = SUISUI_TUNNEL_H };

struct suisui_engine {
    pl_log log;
    pl_vulkan vk;
    pl_renderer rr;
    pl_cache cache;
    char cache_path[1024];
    pl_dispatch dp;
    pl_tex planes[4], el_planes[4], target, scaled, packed;
    pl_tex codes;                   // the last frame's placed codes (target or scaled); NULL = none to reuse
    const void *last_y, *last_el;   // which frame they belong to
    double last_pts;
    int last_w, last_h, last_location;
    size_t last_size;
    bool el_used, ov_ok;
    struct dvbridge_context *dv;
    unsigned frames;
    // Interface overlay: BGRA texture, sRGB decode and PQ encode tables, and CB1's inverse of the film's colour
    // decode (column-major for GLSL), so overlay pixels survive the TV's Dolby processing.
    pl_tex gui, degamma, pq, pointer, blank;
    pl_tex blur[2];                 // the film, small and blurred, for the overlay's glass
    bool lut_linear;
    double lut_nits;
    float ov_decode[9], ov_offset[3], ov_linear[9];
    // Raw RPUs, for players without CB1's FFmpeg: the last one parsed, kept for redraws of its frame.
    struct suisui_rpu *rpu;
    const void *rpu_meta, *rpu_of;
    size_t rpu_meta_size;
    double rpu_pts;
};

// The player's planes as an AVFrame buffer: owned by the player, not freed here. With a reference, libplacebo's
// asynchronous upload keeps the frame by reference instead of copying every plane first.
static void not_ours(void *opaque, uint8_t *data) {}
static AVBufferRef *borrow(const void *data, size_t size)
{
    return av_buffer_create((uint8_t *)data, size, not_ours, NULL, AV_BUFFER_FLAG_READONLY);
}

// Inverse of libplacebo's source-YCC to linear BT.2020 decode (CB1 dvbridge_render.c source_overlay_coefficients).
static bool overlay_coefficients(struct suisui_engine *e, const struct pl_frame *src)
{
    if (!src->repr.dovi) return false;
    struct pl_color_repr post = src->repr;
    pl_color_repr_normalize(&post);
    pl_transform3x3 tr = pl_color_repr_decode(&post, NULL);
    pl_matrix3x3 linear = {{{3.06441879f, -2.16597676f, .10155818f},
                            {-.65612108f, 1.78554118f, -.12943749f},
                            {.01736321f, -.04725154f, 1.03004253f}}};
    pl_matrix3x3_mul(&linear, &src->repr.dovi->linear);
    pl_matrix3x3_invert(&tr.mat);
    pl_matrix3x3_invert(&linear);
    for (int i = 0; i < 3; i++) {
        e->ov_offset[i] = tr.c[i];
        for (int j = 0; j < 3; j++) {
            if (!isfinite(tr.mat.m[i][j]) || !isfinite(linear.m[i][j])) return false;
            e->ov_decode[j * 3 + i] = tr.mat.m[i][j];
            e->ov_linear[j * 3 + i] = linear.m[i][j];
        }
    }
    return true;
}

// sRGB decode and PQ encode tables for the interface, its white at nits (BT.2408's graphics white is 203).
static bool make_luts(struct suisui_engine *e, double nits)
{
    pl_gpu gpu = e->vk->gpu;
    enum { N = 4096 };
    pl_fmt fmt = pl_find_fmt(gpu, PL_FMT_FLOAT, 1, 32, 32, PL_FMT_CAP_SAMPLEABLE | PL_FMT_CAP_LINEAR);
    e->lut_linear = fmt != NULL;
    if (!fmt) fmt = pl_find_fmt(gpu, PL_FMT_FLOAT, 1, 32, 32, PL_FMT_CAP_SAMPLEABLE);
    if (!fmt) return false;
    float deg[N], pqv[N];
    for (int i = 0; i < N; i++) {
        double v = i / (double)(N - 1);
        deg[i] = v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4);
        double y = pow(v * nits / 10000.0, 2610.0 / 16384.0);
        pqv[i] = pow((3424.0 / 4096.0 + 2413.0 / 128.0 * y) / (1.0 + 2392.0 / 128.0 * y), 2523.0 / 32.0);
    }
    pl_tex_destroy(gpu, &e->degamma);
    pl_tex_destroy(gpu, &e->pq);
    e->lut_nits = nits;
    e->degamma = pl_tex_create(gpu, pl_tex_params(.w = N, .h = 1, .format = fmt, .sampleable = true, .initial_data = deg));
    e->pq = pl_tex_create(gpu, pl_tex_params(.w = N, .h = 1, .format = fmt, .sampleable = true, .initial_data = pqv));
    return e->degamma && e->pq;
}

struct suisui_engine *suisui_create(const char **error)
{
    struct suisui_engine *e = calloc(1, sizeof(*e));
    e->log = pl_log_create(PL_API_VER, pl_log_params(.log_cb = pl_log_color, .log_level = PL_LOG_WARN));
    e->vk = pl_vulkan_create(e->log, pl_vulkan_params(.allow_software = false));
    if (!e->vk) {
        if (error) *error = "no Vulkan device (MoltenVK)";
        free(e);
        return NULL;
    }
    // Virtual Macs (GitHub's runners) crash in their GPU driver when MoltenVK binds texture memory: decline instead.
    PFN_vkGetPhysicalDeviceProperties props_fn = (PFN_vkGetPhysicalDeviceProperties)
        e->vk->get_proc_addr(e->vk->instance, "vkGetPhysicalDeviceProperties");
    VkPhysicalDeviceProperties props = {0};
    if (props_fn) props_fn(e->vk->phys_device, &props);
    if (strstr(props.deviceName, "Paravirtual")) {
        if (error) *error = "virtual GPU (a virtual Mac's driver can't run the engine)";
        pl_vulkan_destroy(&e->vk);
        pl_log_destroy(&e->log);
        free(e);
        return NULL;
    }
    // Compiled shaders persist across runs: a Dolby Vision reshaping shape seen once never compiles mid-playback again.
    // One file per shader, written as soon as it is compiled (libplacebo's directory cache), so a crash loses none.
    const char *home = getenv("HOME");
    if (home) {
        snprintf(e->cache_path, sizeof(e->cache_path), "%s/Library/Caches/Suisui", home);
        mkdir(e->cache_path, 0755);
        strlcat(e->cache_path, "/cb1-shaders", sizeof(e->cache_path));
        mkdir(e->cache_path, 0755);
        strlcat(e->cache_path, "/", sizeof(e->cache_path));
    }
    e->cache = pl_cache_create(pl_cache_params(.log = e->log, .max_total_size = 64 << 20,
                                               .set = home ? pl_cache_set_dir : NULL,
                                               .get = home ? pl_cache_get_dir : NULL, .priv = e->cache_path));
    pl_gpu_set_cache(e->vk->gpu, e->cache);
    e->rr = pl_renderer_create(e->log, e->vk->gpu);
    e->dp = pl_dispatch_create(e->log, e->vk->gpu);
    e->dv = dvbridge_create();
    return e;
}

void suisui_destroy(struct suisui_engine *e)
{
    if (!e) return;
    suisui_rpu_destroy(e->rpu);
    pl_gpu gpu = e->vk->gpu;
    for (int i = 0; i < 4; i++) { pl_tex_destroy(gpu, &e->planes[i]); pl_tex_destroy(gpu, &e->el_planes[i]); }
    pl_tex_destroy(gpu, &e->target);
    pl_tex_destroy(gpu, &e->packed);
    pl_tex_destroy(gpu, &e->scaled);
    pl_tex_destroy(gpu, &e->gui);
    pl_tex_destroy(gpu, &e->pointer);
    pl_tex_destroy(gpu, &e->blank);
    pl_tex_destroy(gpu, &e->blur[0]);
    pl_tex_destroy(gpu, &e->blur[1]);
    pl_tex_destroy(gpu, &e->degamma);
    pl_tex_destroy(gpu, &e->pq);
    pl_dispatch_destroy(&e->dp);
    pl_renderer_destroy(&e->rr);
    pl_gpu_set_cache(gpu, NULL);
    pl_cache_destroy(&e->cache);
    pl_vulkan_destroy(&e->vk);
    pl_log_destroy(&e->log);
    dvbridge_destroy(e->dv);
    free(e);
}

// CB1's tunnel code rules on the GPU: reads the rebuilt codes (self and its pair partner), quantizes as
// CB1_SOURCE_CODES_GLSL, embeds the packets (CB1_PACKET_GLSL) and writes the carrier bytes (CB1_CARRIER_GLSL),
// swizzled to the BGRA byte order of the display surface.
// The pointer in its own small texture; a transparent 1x1 one stands in for whatever is missing (so the shader always
// has both images bound). False if the GPU refused it.
static bool upload_pointer(struct suisui_engine *e, const struct suisui_frame *f)
{
    pl_gpu gpu = e->vk->gpu;
    if (!e->blank) {
        uint8_t clear[4] = {0};
        e->blank = pl_tex_create(gpu, pl_tex_params(.w = 1, .h = 1, .format = pl_find_named_fmt(gpu, "bgra8"),
                                                    .sampleable = true, .initial_data = clear));
        if (!e->blank) return false;
    }
    if (!f->pointer) return true;
    bool fresh = !e->pointer || e->pointer->params.w != f->pointer_w || e->pointer->params.h != f->pointer_h;
    if (fresh) {
        pl_tex_destroy(gpu, &e->pointer);
        e->pointer = pl_tex_create(gpu, pl_tex_params(.w = f->pointer_w, .h = f->pointer_h, .sampleable = true,
                                                      .format = pl_find_named_fmt(gpu, "bgra8"), .host_writable = true));
        if (!e->pointer) return false;
    }
    if (!fresh && !f->pointer_changed) return true;
    return pl_tex_upload(gpu, pl_tex_transfer_params(.tex = e->pointer, .ptr = (void *)f->pointer,
                                                     .row_pitch = f->pointer_stride));
}

// The film as the TV shows it (bars included), an eighth of its size and blurred: what glass shows through. In the
// film's own codes, as CSS blurs a page in its own. One strength for all panes, the strongest asked for.
enum { SMALL = 8, BW = TW / SMALL, BH = TH / SMALL };
static bool make_blur(struct suisui_engine *e)
{
    pl_gpu gpu = e->vk->gpu;
    pl_fmt fmt = pl_find_fmt(gpu, PL_FMT_FLOAT, 4, 16, 16,
                             PL_FMT_CAP_SAMPLEABLE | PL_FMT_CAP_RENDERABLE | PL_FMT_CAP_LINEAR);
    for (int i = 0; i < 2 && fmt; i++)
        if (!e->blur[i])
            e->blur[i] = pl_tex_create(gpu, pl_tex_params(.w = BW, .h = BH, .format = fmt, .renderable = true,
                                                          .sampleable = true));
    return e->blur[0] && e->blur[1];
}

static bool blur_film(struct suisui_engine *e, pl_tex codes, int dx, int dy, int w, int h, unsigned black_y,
                      const unsigned margins[4], const struct suisui_glass *glass, int panes)
{
    int place[4] = {dx, dy, w, h}, black = (int)black_y;
    int area[4] = {(int)margins[0], TW - (int)margins[1], (int)margins[2], TH - (int)margins[3]};
    double blur = 0, box[4] = {TW, TH, 0, 0};
    for (int i = 0; i < panes; i++) {
        const struct suisui_glass *g = &glass[i];
        blur = fmax(blur, g->blur);
        box[0] = fmin(box[0], g->x); box[1] = fmin(box[1], g->y);
        box[2] = fmax(box[2], g->x + g->w); box[3] = fmax(box[3], g->y + g->h);
    }
    float sigma = (float)fmin(fmax(blur / SMALL, 0.5), 12);
    // Reading the whole film costs more than the blur itself: only what the panes can show.
    double reach = (ceil(3 * sigma) + 2) * SMALL;
    int near[4] = {(int)fmax(box[0] - reach, 0), (int)fmin(box[2] + reach, TW), (int)fmax(box[1] - reach, 0),
                   (int)fmin(box[3] + reach, TH)};
    for (int pass = 0; pass < 3; pass++) {
        // Down to 0, across to 1, then down the columns back to 0.
        int dir[2] = {pass == 1, pass == 2};
        struct pl_shader_var shrink_vars[] = {
            {.var = {.name = "place", .type = PL_VAR_SINT, .dim_v = 4, .dim_m = 1, .dim_a = 1}, .data = place, .dynamic = true},
            {.var = {.name = "area", .type = PL_VAR_SINT, .dim_v = 4, .dim_m = 1, .dim_a = 1}, .data = area, .dynamic = true},
            {.var = pl_var_int("black_y"), .data = &black, .dynamic = true},
            {.var = {.name = "near", .type = PL_VAR_SINT, .dim_v = 4, .dim_m = 1, .dim_a = 1}, .data = near, .dynamic = true},
        }, blur_vars[] = {
            {.var = {.name = "dir", .type = PL_VAR_SINT, .dim_v = 2, .dim_m = 1, .dim_a = 1}, .data = dir, .dynamic = true},
            {.var = pl_var_float("sigma"), .data = &sigma, .dynamic = true},
        };
        struct pl_shader_desc desc = {
            .desc = {.name = "film", .type = PL_DESC_SAMPLED_TEX},
            .binding = {.object = pass ? e->blur[pass - 1] : codes, .sample_mode = PL_TEX_SAMPLE_NEAREST}};
        pl_shader sh = pl_dispatch_begin(e->dp);
        bool ok = pl_shader_custom(sh, &(struct pl_custom_shader) {
            .body = !pass ?
                "ivec2 at = ivec2(gl_FragCoord.xy) * 8;\n"
                "vec3 sum = vec3(0.0);\n"
                "bool wanted = at.x + 8 > near.x && at.x < near.y && at.y + 8 > near.z && at.y < near.w;\n"
                "for (int y = 2; wanted && y < 8; y += 4) for (int x = 2; x < 8; x += 4) {\n"
                "    ivec2 p = at + ivec2(x, y), s = p - place.xy;\n"
                "    bool in_film = all(greaterThanEqual(s, ivec2(0))) && all(lessThan(s, place.zw)) &&\n"
                "                   p.x >= area.x && p.x < area.y && p.y >= area.z && p.y < area.w;\n"
                "    sum += in_film ? clamp(texelFetch(film, s, 0).rgb, 0.0, 1.0)\n"
                "                   : vec3(float(black_y), 2048.0, 2048.0) / 4095.0;\n"
                "}\n"
                "color = vec4(sum / 4.0, 1.0);\n" :
                "ivec2 at = ivec2(gl_FragCoord.xy), last = textureSize(film, 0) - 1;\n"
                "vec3 sum = vec3(0.0);\n"
                "float total = 0.0;\n"
                "int reach = int(ceil(3.0 * sigma));\n"
                "for (int i = -reach; i <= reach; i++) {\n"
                "    float k = exp(-float(i * i) / (2.0 * sigma * sigma));\n"
                "    sum += k * texelFetch(film, clamp(at + i * dir, ivec2(0), last), 0).rgb;\n"
                "    total += k;\n"
                "}\n"
                "color = vec4(sum / total, 1.0);\n",
            .input = PL_SHADER_SIG_NONE, .output = PL_SHADER_SIG_COLOR, .output_w = BW, .output_h = BH,
            .variables = pass ? blur_vars : shrink_vars, .num_variables = pass ? 2 : 4,
            .descriptors = &desc, .num_descriptors = 1,
            .description = pass ? "Suisui: blur under glass" : "Suisui: film for glass",
        });
        if (!ok) { pl_dispatch_abort(e->dp, &sh); return false; }
        if (!pl_dispatch_finish(e->dp, pl_dispatch_params(.shader = &sh, .target = e->blur[pass == 1]))) return false;
    }
    return true;
}

static bool gpu_pack(struct suisui_engine *e, pl_tex codes, int dx, int dy, int w, int h, unsigned black_y,
                     const unsigned margins[4], bool overlay, const int pointer_rect[4],
                     const struct suisui_glass *glass, int panes, const uint32_t *packets, unsigned count)
{
    pl_gpu gpu = e->vk->gpu;
    // The overlay pass draws the pointer too: with no overlay, an empty image stands in for it.
    bool draw = overlay || pointer_rect[2] > 0;
    int gui_on = overlay;
    if (!e->packed)
        e->packed = pl_tex_create(gpu, pl_tex_params(.w = TW, .h = TH, .format = pl_find_named_fmt(gpu, "rgba8"),
                                                     .renderable = true, .host_readable = true));
    int geo[3] = {dy, h, (int)black_y}, place[2] = {dx, w};
    // Active area (left, right, top, bottom margins): CB1 sends the film's L5 letterbox and leaves blanking the
    // pixels outside it to the player; encoded bars are near-black noise the TV shows as grey.
    int area[4] = {(int)margins[0], TW - (int)margins[1], (int)margins[2], TH - (int)margins[3]};
    unsigned n = count ? count : 1;
    float pane_box[4] = {TW, TH, 0, 0};     // around all of them
    float pane_rect[SUISUI_MAX_GLASS][4] = {{0}}, pane_look[SUISUI_MAX_GLASS][4] = {{0}};
    for (int i = 0; i < panes; i++) {
        const struct suisui_glass *g = &glass[i];
        pane_box[0] = fminf(pane_box[0], g->x); pane_box[1] = fminf(pane_box[1], g->y);
        pane_box[2] = fmaxf(pane_box[2], g->x + g->w); pane_box[3] = fmaxf(pane_box[3], g->y + g->h);
        memcpy(pane_rect[i], (float[4]){g->x + g->w / 2, g->y + g->h / 2, g->w / 2, g->h / 2}, sizeof(pane_rect[i]));
        memcpy(pane_look[i], (float[4]){fminf(g->radius, fminf(g->w, g->h) / 2), g->saturation, g->opacity, 0},
               sizeof(pane_look[i]));
    }
    struct pl_shader_var vars[] = {
        {.var = {.name = "metadata_words", .type = PL_VAR_UINT, .dim_v = 4, .dim_m = 1, .dim_a = 32 * n},
         .data = packets, .dynamic = true},
        {.var = pl_var_uint("packet_count"), .data = &count, .dynamic = true},
        {.var = {.name = "geo", .type = PL_VAR_SINT, .dim_v = 3, .dim_m = 1, .dim_a = 1}, .data = geo, .dynamic = true},
        {.var = {.name = "area", .type = PL_VAR_SINT, .dim_v = 4, .dim_m = 1, .dim_a = 1}, .data = area, .dynamic = true},
        {.var = {.name = "place", .type = PL_VAR_SINT, .dim_v = 2, .dim_m = 1, .dim_a = 1}, .data = place, .dynamic = true},
        {.var = pl_var_mat3("overlay_decode"), .data = e->ov_decode, .dynamic = true},
        {.var = pl_var_vec3("overlay_offset"), .data = e->ov_offset, .dynamic = true},
        {.var = pl_var_mat3("overlay_linear"), .data = e->ov_linear, .dynamic = true},
        {.var = pl_var_int("gui_on"), .data = &gui_on, .dynamic = true},
        {.var = {.name = "pointer_rect", .type = PL_VAR_SINT, .dim_v = 4, .dim_m = 1, .dim_a = 1}, .data = pointer_rect,
         .dynamic = true},
        {.var = pl_var_int("panes"), .data = &panes, .dynamic = true},
        {.var = pl_var_vec4("pane_box"), .data = pane_box, .dynamic = true},
        {.var = {.name = "pane_rect", .type = PL_VAR_FLOAT, .dim_v = 4, .dim_m = 1, .dim_a = SUISUI_MAX_GLASS},
         .data = pane_rect, .dynamic = true},
        {.var = {.name = "pane_look", .type = PL_VAR_FLOAT, .dim_v = 4, .dim_m = 1, .dim_a = SUISUI_MAX_GLASS},
         .data = pane_look, .dynamic = true},
    };
    enum pl_tex_sample_mode lut_mode = e->lut_linear ? PL_TEX_SAMPLE_LINEAR : PL_TEX_SAMPLE_NEAREST;
    struct pl_shader_desc desc[6] = {
        {.desc = {.name = "codes", .type = PL_DESC_SAMPLED_TEX},
         .binding = {.object = codes, .sample_mode = PL_TEX_SAMPLE_NEAREST}},
        {.desc = {.name = "subtitle_gui", .type = PL_DESC_SAMPLED_TEX},
         .binding = {.object = overlay ? e->gui : e->blank, .sample_mode = PL_TEX_SAMPLE_NEAREST}},
        {.desc = {.name = "subtitle_degamma", .type = PL_DESC_SAMPLED_TEX},
         .binding = {.object = e->degamma, .sample_mode = lut_mode, .address_mode = PL_TEX_ADDRESS_CLAMP}},
        {.desc = {.name = "subtitle_pq", .type = PL_DESC_SAMPLED_TEX},
         .binding = {.object = e->pq, .sample_mode = lut_mode, .address_mode = PL_TEX_ADDRESS_CLAMP}},
        {.desc = {.name = "pointer_image", .type = PL_DESC_SAMPLED_TEX},
         .binding = {.object = pointer_rect[2] > 0 ? e->pointer : e->blank, .sample_mode = PL_TEX_SAMPLE_NEAREST}},
        {.desc = {.name = "film_blur", .type = PL_DESC_SAMPLED_TEX},
         .binding = {.object = e->blur[0], .sample_mode = PL_TEX_SAMPLE_LINEAR,
                     .address_mode = PL_TEX_ADDRESS_CLAMP}},
    };
    pl_shader sh = pl_dispatch_begin(e->dp);
    bool ok = pl_shader_custom(sh, &(struct pl_custom_shader) {
        .header = draw ? "#define CB1_NATIVE_OVERLAY 1\n" CB1_CARRIER_GLSL CB1_PACKET_GLSL CB1_SOURCE_CODES_GLSL
                            CB1_COMPOSITE_HEADER_GLSL
                            // The film behind each pane of glass, blurred, inside its rounded corners.
                            "vec3 under_glass(vec3 film, ivec2 pix) {\n"
                            "    vec2 at = vec2(pix) + 0.5;\n"
                            "    vec2 n = vec2(2048.0 / 4095.0);\n"
                            "    for (int i = 0; i < panes; i++) {\n"
                            "        vec2 d = abs(at - pane_rect[i].xy) - pane_rect[i].zw + pane_look[i].x;\n"
                            "        float edge = length(max(d, 0.0)) + min(max(d.x, d.y), 0.0) - pane_look[i].x;\n"
                            "        float cover = clamp(0.5 - edge, 0.0, 1.0) * pane_look[i].z;\n"
                            "        if (cover <= 0.0) continue;\n"
                            "        vec3 b = textureLod(film_blur, at / vec2(3840.0, 2160.0), 0.0).rgb;\n"
                            "        b.yz = n + (b.yz - n) * pane_look[i].y;\n"
                            "        film = mix(film, b, cover);\n"
                            "    }\n"
                            "    return film;\n"
                            "}\n"
                          : CB1_CARRIER_GLSL CB1_PACKET_GLSL CB1_SOURCE_CODES_GLSL,
        .body =
            "ivec2 pix = ivec2(gl_FragCoord.xy);\n"
            "int sy = pix.y - geo.x;\n"
            // Outside the picture and its active area: the film's black and neutral chroma, as codes / 4095.
            "vec3 neutral = vec3(float(geo.z), 2048.0, 2048.0) / 4095.0;\n"
            "bool rows = sy >= 0 && sy < geo.y && pix.y >= area.z && pix.y < area.w;\n"
            // The picture sits at place.x, place.y wide (even), so a pixel and its chroma partner share a pair.
            "int sx = pix.x - place.x, px = pix.x ^ 1, spx = px - place.x;\n"
            "vec3 self = rows && sx >= 0 && sx < place.y && pix.x >= area.x && pix.x < area.y ? texelFetch(codes, ivec2(sx, sy), 0).rgb : neutral;\n"
            "vec3 peer = rows && spx >= 0 && spx < place.y && px >= area.x && px < area.y ? texelFetch(codes, ivec2(spx, sy), 0).rgb : neutral;\n"
            // CB1's source-space composition: the overlay pixel, converted through the inverse of the film's decode,
            // blended over each lane of the pixel pair (both feed the shared chroma).
            "#ifdef CB1_NATIVE_OVERLAY\n"
            "if (panes > 0 && all(greaterThan(vec2(pix) + 2.0, pane_box.xy)) && all(lessThan(vec2(pix) - 1.0, pane_box.zw)))\n"
            "    { self = under_glass(self, pix); peer = under_glass(peer, ivec2(px, pix.y)); }\n"
            "vec4 g = gui_on != 0 ? texelFetch(subtitle_gui, pix, 0) : vec4(0.0);\n"
            "vec4 gp = gui_on != 0 ? texelFetch(subtitle_gui, ivec2(px, pix.y), 0) : vec4(0.0);\n"
            // The pointer over the overlay, premultiplied "over", where its small image lies.
            "ivec2 q = pix - pointer_rect.xy, qp = ivec2(px, pix.y) - pointer_rect.xy;\n"
            "if (all(greaterThanEqual(q, ivec2(0))) && all(lessThan(q, pointer_rect.zw)))\n"
            "    { vec4 m = texelFetch(pointer_image, q, 0); g = m + g * (1.0 - m.a); }\n"
            "if (all(greaterThanEqual(qp, ivec2(0))) && all(lessThan(qp, pointer_rect.zw)))\n"
            "    { vec4 m = texelFetch(pointer_image, qp, 0); gp = m + gp * (1.0 - m.a); }\n"
            "if (g.a > 0.0) self = cb1_gui_source(g, clamp(self, 0.0, 1.0));\n"
            "if (gp.a > 0.0) peer = cb1_gui_source(gp, clamp(peer, 0.0, 1.0));\n"
            "#endif\n"
            // As CB1: both lanes clamped before quantizing (the scaler's ringing can leave the 0..1 range).
            "uvec2 code = cb1_source_codes(clamp(self, 0.0, 1.0), clamp(peer, 0.0, 1.0), (pix.x & 1) != 0);\n"
            "code = cb1_packet(code, uint(pix.y) * 3840u + uint(pix.x));\n"
            "vec4 c = cb1_carrier(code);\n"
            "color = vec4(c.b, c.g, c.r, 1.0);\n",
        .input = PL_SHADER_SIG_NONE, .output = PL_SHADER_SIG_COLOR,
        .output_w = TW, .output_h = TH,
        .variables = vars, .num_variables = draw ? 14 : 5,
        .descriptors = desc, .num_descriptors = draw ? 6 : 1,
        .description = "Suisui: CB1 tunnel packing",
    });
    if (!ok) { pl_dispatch_abort(e->dp, &sh); return false; }
    return pl_dispatch_finish(e->dp, pl_dispatch_params(.shader = &sh, .target = e->packed));
}

// The film's picture as source codes, rebuilt by CB1 and placed for the tunnel: e->codes (the rebuild itself, or its
// scaled copy), plus what the overlay blend needs from the frame's colour decode. 0 or an error code.
static int rebuild(struct suisui_engine *e, const struct suisui_frame *f, int pw, int ph, const char **error)
{
    pl_gpu gpu = e->vk->gpu;
    // Wrap the decoded planes as an AVFrame so libplacebo maps it (and its Dolby Vision metadata) as CB1 expects.
    AVFrame *av = av_frame_alloc();
    av->format = f->p010 ? AV_PIX_FMT_P010LE : AV_PIX_FMT_YUV420P10LE;
    av->width = f->w; av->height = f->h;
    // The base layer's own signal: PQ for profiles 5 and 8.1, SDR for 8.2, HLG for 8.4.
    av->color_range = f->full_range ? AVCOL_RANGE_JPEG : AVCOL_RANGE_MPEG;
    av->color_primaries = f->primaries == SUISUI_PRIMARIES_BT709 ? AVCOL_PRI_BT709 : AVCOL_PRI_BT2020;
    av->color_trc = f->transfer == SUISUI_TRANSFER_HLG ? AVCOL_TRC_ARIB_STD_B67 :
                    f->transfer == SUISUI_TRANSFER_SDR ? AVCOL_TRC_BT709 : AVCOL_TRC_SMPTE2084;
    av->colorspace = f->primaries == SUISUI_PRIMARIES_BT709 ? AVCOL_SPC_BT709 : AVCOL_SPC_BT2020_NCL;
    // Where chroma samples sit (UHD Blu-ray is often top-left): CB1 picks its chroma filter from it.
    av->chroma_location = (enum AVChromaLocation)f->chroma_location;
    av->data[0] = (uint8_t *)f->y; av->linesize[0] = (int)f->y_stride;
    if (f->p010) { av->data[1] = (uint8_t *)f->uv; av->linesize[1] = (int)f->c_stride; }
    else { av->data[1] = (uint8_t *)f->u; av->data[2] = (uint8_t *)f->v; av->linesize[1] = av->linesize[2] = (int)f->c_stride; }
    for (int i = 0; i < (f->p010 ? 2 : 3); i++)
        av->buf[i] = borrow(av->data[i], (size_t)av->linesize[i] * (i ? (f->h + 1) / 2 : f->h));
    AVFrameSideData *sd = av_frame_new_side_data(av, AV_FRAME_DATA_DOVI_METADATA, f->dovi_size);
    memcpy(sd->data, f->dovi, f->dovi_size);

    struct pl_frame src;
    bool mapped = pl_map_avframe_ex(gpu, &src, pl_avframe_params(.frame = av, .tex = e->planes, .map_dovi = true));
    // Profile 7: the decoded enhancement layer, paired with this frame (same time), for CB1's full rebuild; planar
    // (software decoding) or P010 (hardware decoding).
    AVFrame *el = NULL;
    struct pl_frame el_src;
    e->el_used = false;
    if (mapped && f->el_y) {
        el = av_frame_alloc();
        el->format = f->el_p010 ? AV_PIX_FMT_P010LE : AV_PIX_FMT_YUV420P10LE;
        el->width = f->el_w; el->height = f->el_h;
        el->color_range = AVCOL_RANGE_MPEG;
        el->chroma_location = av->chroma_location;   // both layers sited alike, or CB1 refuses the pair
        el->data[0] = (uint8_t *)f->el_y; el->linesize[0] = (int)f->el_y_stride;
        if (f->el_p010) { el->data[1] = (uint8_t *)f->el_uv; el->linesize[1] = (int)f->el_c_stride; }
        else {
            el->data[1] = (uint8_t *)f->el_u; el->data[2] = (uint8_t *)f->el_v;
            el->linesize[1] = el->linesize[2] = (int)f->el_c_stride;
        }
        for (int i = 0; i < (f->el_p010 ? 2 : 3); i++)
            el->buf[i] = borrow(el->data[i], (size_t)el->linesize[i] * (i ? (f->el_h + 1) / 2 : f->el_h));
        e->el_used = pl_map_avframe_ex(gpu, &el_src, pl_avframe_params(.frame = el, .tex = e->el_planes));
        if (e->el_used) src.enhancement_layer = &el_src;
    }
    if (!mapped) { av_frame_free(&av); av_frame_free(&el); if (error) *error = "upload failed"; return -2; }
    if (!e->target || e->target->params.w != f->w || e->target->params.h != f->h) {
        pl_tex_destroy(gpu, &e->target);
        e->target = pl_tex_create(gpu, pl_tex_params(.w = f->w, .h = f->h, .format = pl_find_named_fmt(gpu, "rgba32f"),
                                                     .renderable = true, .sampleable = true));
    }
    enum cb1_master_status s = cb1_master_reconstruct(e->rr, &src, sd->data, sd->size, f->pts,
                                                      e->el_used ? f->pts : 0, e->target, NULL, NULL, NULL);
    // Kept for redraws of this frame: the overlay's conversion into the film's own coding.
    e->ov_ok = overlay_coefficients(e, &src);
    pl_unmap_avframe(gpu, &src);
    if (e->el_used) pl_unmap_avframe(gpu, &el_src);
    av_frame_free(&el);
    av_frame_free(&av);
    if (s != CB1_MASTER_READY) {
        if (error) *error = s == CB1_MASTER_UNSUPPORTED ? "CB1: unsupported stream" : "CB1 refused this frame";
        return -3;
    }
    e->codes = e->target;
    if (pw == f->w && ph == f->h) return 0;
    // Smaller pictures (1080p web releases): the codes scaled up as they are (same colour description on both sides, so
    // no conversion, no dithering), with the libplacebo Lanczos CB1 uses (its centred-taps patch).
    if (!e->scaled || e->scaled->params.w != pw || e->scaled->params.h != ph) {
        pl_tex_destroy(gpu, &e->scaled);
        e->scaled = pl_tex_create(gpu, pl_tex_params(.w = pw, .h = ph, .format = pl_find_named_fmt(gpu, "rgba32f"),
                                                     .renderable = true, .sampleable = true));
    }
    struct pl_color_space cs = {.primaries = PL_COLOR_PRIM_BT_2020, .transfer = PL_COLOR_TRC_LINEAR};
    struct pl_color_repr rr = pl_color_repr_rgb;
    struct pl_frame in = {.num_planes = 1, .planes = {{.texture = e->target, .components = 3,
                          .component_mapping = {0, 1, 2}}}, .repr = rr, .color = cs};
    struct pl_frame out = {.num_planes = 1, .planes = {{.texture = e->scaled, .components = 3,
                           .component_mapping = {0, 1, 2}}}, .repr = rr, .color = cs};
    struct pl_render_params rp = pl_render_default_params;
    rp.upscaler = rp.downscaler = &pl_filter_lanczos;
    rp.plane_upscaler = rp.plane_downscaler = NULL;
    rp.sigmoid_params = NULL;
    rp.dither_params = NULL;
    rp.deband_params = NULL;
    rp.peak_detect_params = NULL;
    rp.color_adjustment = NULL;
    rp.min_fbo_precision = 32;     // as CB1: the codes keep float precision through the scaler
    if (!e->scaled || !pl_render_image(e->rr, &in, &out, &rp)) {
        if (error) *error = "scaling failed";
        return -8;
    }
    e->codes = e->scaled;
    return 0;
}

// The overlay in its texture, only the part that changed, with sRGB/PQ tables for its white level. False if not.
static bool upload_overlay(struct suisui_engine *e, const struct suisui_frame *f)
{
    pl_gpu gpu = e->vk->gpu;
    double nits = f->gui_nits > 0 ? f->gui_nits : PL_COLOR_SDR_WHITE;
    if ((!e->degamma || e->lut_nits != nits) && !make_luts(e, nits)) return false;
    bool fresh = false;
    if (!e->gui) {
        e->gui = pl_tex_create(gpu, pl_tex_params(.w = TW, .h = TH, .format = pl_find_named_fmt(gpu, "bgra8"),
                                                  .sampleable = true, .host_writable = true));
        if (!e->gui) return false;
        fresh = true;
    }
    if (!f->overlay_changed && !fresh) return true;
    // Only the part that changed (a progress bar, a focused button), unless the texture is new.
    const int *d = f->overlay_dirty;
    bool part = !fresh && d[2] > d[0] && d[3] > d[1] && d[0] >= 0 && d[1] >= 0 && d[2] <= TW && d[3] <= TH;
    struct pl_rect3d rc = part ? (struct pl_rect3d){d[0], d[1], 0, d[2], d[3], 1} : (struct pl_rect3d){0, 0, 0, TW, TH, 1};
    const uint8_t *from = f->overlay + (size_t)rc.y0 * f->overlay_stride + (size_t)rc.x0 * 4;
    return pl_tex_upload(gpu, pl_tex_transfer_params(.tex = e->gui, .rc = rc, .ptr = (void *)from,
                                                     .row_pitch = f->overlay_stride));
}

// The metadata blob is copied as is: its extension blocks must have this FFmpeg's layout, which carries each block's
// original bytes (CB1's FFmpeg patch 9900-00/02; CM v4.0 levels can't be rebuilt without them).
static bool our_layout(const struct suisui_frame *f)
{
    const AVDOVIMetadata *meta = f->dovi;
    if (!meta || f->dovi_size < sizeof(*meta)) return false;
    return meta->ext_block_size == sizeof(AVDOVIDmData) || (!meta->num_ext_blocks && !f->rpu);
}

int suisui_pack(struct suisui_engine *e, const struct suisui_frame *frame, uint8_t *out, size_t out_stride,
                const char **error)
{
    struct suisui_frame own = *frame;
    const struct suisui_frame *f = &own;
    if (f->w < 2 || f->h < 2 || f->w > TW || f->h > TH || (f->w & 1) || (f->h & 1) || (!f->dovi && !f->rpu)) {
        if (error) *error = "needs a Dolby Vision frame of even size up to 3840x2160";
        return -1;
    }
    if (!our_layout(f)) {
        if (f->rpu && (e->rpu_of != f->rpu || e->rpu_pts != f->pts || !e->rpu_meta)) {
            if (!e->rpu) e->rpu = suisui_rpu_create();
            e->rpu_meta = e->rpu ? suisui_rpu_parse(e->rpu, f->rpu, f->rpu_size, &e->rpu_meta_size) : NULL;
            e->rpu_of = f->rpu; e->rpu_pts = f->pts;
        }
        if (!f->rpu || !e->rpu_meta) {
            if (error) *error = f->rpu ? "unreadable Dolby Vision metadata (RPU)"
                                       : "Dolby Vision metadata from another FFmpeg than CB1's, without its raw RPU";
            return -1;
        }
        own.dovi = e->rpu_meta; own.dovi_size = e->rpu_meta_size;
    }
    const AVDOVIMetadata *meta = f->dovi;
    pl_gpu gpu = e->vk->gpu;
    // Placement in the 4K tunnel: 3840-wide pictures as they are (letterboxed by rows), smaller ones scaled up, aspect
    // kept, centred, to the nearest even size (CB1 refuses a placement more than a line off the picture's shape).
    int pw = f->w, ph = f->h;
    if (f->w != TW) {
        double k = fmin((double)TW / f->w, (double)TH / f->h);
        pw = 2 * (int)lround(f->w * k / 2);
        ph = 2 * (int)lround(f->h * k / 2);
    }
    int dx = ((TW - pw) / 2) & ~1, dy = ((TH - ph) / 2) & ~1;
    // The same frame again (a redraw, controls changing on a paused picture): its rebuild is reused, as CB1 does in
    // Kodi; only the overlay and the packing are done again.
    bool same = e->codes && e->last_y == f->y && e->last_el == f->el_y && e->last_pts == f->pts &&
                e->last_w == f->w && e->last_h == f->h && e->last_size == f->dovi_size &&
                e->last_location == f->chroma_location;
    if (!same) {
        e->codes = NULL;
        int r = rebuild(e, f, pw, ph, error);
        if (r) return r;
        e->last_y = f->y; e->last_el = f->el_y; e->last_pts = f->pts;
        e->last_w = f->w; e->last_h = f->h; e->last_size = f->dovi_size; e->last_location = f->chroma_location;
    }
    bool overlay = f->overlay && e->ov_ok && upload_overlay(e, f);
    // The pointer needs the overlay's colour tables and conversion as well.
    double nits = f->gui_nits > 0 ? f->gui_nits : PL_COLOR_SDR_WHITE;
    bool pointer = f->pointer && f->pointer_w > 0 && f->pointer_h > 0 && e->ov_ok &&
                   ((e->degamma && e->lut_nits == nits) || make_luts(e, nits));
    pointer = upload_pointer(e, f) && pointer;
    // The shader drawing over the film binds the blur too, used or not.
    if ((overlay || pointer) && !make_blur(e)) overlay = pointer = false;
    int pointer_rect[4] = {pointer ? f->pointer_x : 0, pointer ? f->pointer_y : 0, pointer ? f->pointer_w : 0,
                           pointer ? f->pointer_h : 0};
    struct dvbridge_geometry g = {.source_width = f->w, .source_height = f->h, .x = dx, .y = dy, .width = pw,
                                  .height = ph, .target_width = TW, .target_height = TH};
    // While an overlay is shown (or held: a subtitle track is on), L5 reports the full frame, so the TV doesn't black
    // out what is drawn in the bars, nor re-adjust at every subtitle line.
    dvbridge_set_overlay_visible(e->dv, overlay || pointer || f->overlay_hold);
    struct dvbridge_candidate *c = dvbridge_prepare_master_source_output(e->dv, f->dovi, f->dovi_size, f->pts, g,
                                                                         e->el_used, e->frames == 0);
    if (!c) { if (error) *error = "CB1 refused the metadata for Master transport"; return -5; }
    // Black outside the picture, as CB1 codes it: 0 in profile 5's IPT, 256 (1/16) in every other profile.
    unsigned black_y = dvbridge_dv_profile5_transport(meta) ? 0 : 256;
    unsigned count = 0;
    const uint32_t *packets = dvbridge_packets(c, &count);
    unsigned margins[4] = {0, 0, 0, 0};
    dvbridge_active_area(c, margins);
    // Without its blur, a pane keeps the overlay's own tint.
    int panes = overlay && f->glass ? (int)fmin(fmax(f->glass_count, 0), SUISUI_MAX_GLASS) : 0;
    if (panes && !blur_film(e, e->codes, dx, dy, pw, ph, black_y, margins, f->glass, panes)) panes = 0;
    bool ok = gpu_pack(e, e->codes, dx, dy, pw, ph, black_y, margins, overlay, pointer_rect, f->glass, panes, packets,
                       count) &&
              pl_tex_download(gpu, pl_tex_transfer_params(.tex = e->packed, .ptr = out, .row_pitch = out_stride));
    if (!ok) {
        dvbridge_candidate_destroy(c);
        if (error) *error = "GPU packing failed";
        return -6;
    }
    dvbridge_commit(e->dv, c);
    dvbridge_candidate_destroy(c);
    e->frames++;
    return 0;
}
