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


#include <time.h>
static double now(void){struct timespec t;clock_gettime(CLOCK_MONOTONIC,&t);return t.tv_sec+t.tv_nsec/1e9;}
// Times CB1's exact rebuild per 4K frame: upload + rebuild + download of the RGBA32F codes (or RGBA16 with FMT=16).
int main(int argc,char**argv){
  AVFrame *f=decode_at(argv[1],atof(argv[2]));
  AVFrameSideData *sd=f?av_frame_get_side_data(f,AV_FRAME_DATA_DOVI_METADATA):NULL;
  if(!sd){fprintf(stderr,"no DV frame\n");return 1;}
  int w=f->width,h=f->height,n=argc>3?atoi(argv[3]):10; bool f16=getenv("FMT")&&!strcmp(getenv("FMT"),"16");
  pl_log log=pl_log_create(PL_API_VER,pl_log_params(.log_cb=pl_log_color,.log_level=PL_LOG_WARN));
  pl_vulkan vk=pl_vulkan_create(log,pl_vulkan_params(.allow_software=true)); pl_gpu gpu=vk->gpu;
  pl_renderer rr=pl_renderer_create(log,gpu);
  pl_fmt fmt=pl_find_named_fmt(gpu,f16?"rgba16":"rgba32f");
  pl_tex t=pl_tex_create(gpu,pl_tex_params(.w=w,.h=h,.format=fmt,.renderable=true,.host_readable=true));
  size_t bytes=(size_t)w*h*(f16?8:16); void *buf=malloc(bytes); pl_tex planes[4]={0};
  double up=0,rb=0,dl=0;
  for(int i=0;i<n;i++){
    double a=now(); struct pl_frame src;
    if(!pl_map_avframe_ex(gpu,&src,pl_avframe_params(.frame=f,.tex=planes,.map_dovi=true)))return 1;
    double b=now();
    if(cb1_master_reconstruct(rr,&src,sd->data,sd->size,0,0,t,NULL,NULL,NULL)!=CB1_MASTER_READY){puts("refused");return 1;}
    pl_gpu_finish(gpu); double c=now();
    if(!pl_tex_download(gpu,pl_tex_transfer_params(.tex=t,.ptr=buf)))return 1;
    double d=now(); if(i){up+=b-a;rb+=c-b;dl+=d-c;}
  }
  n--; printf("%dx%d %s: upload %.1f ms, rebuild %.1f ms, download %.1f ms, total %.1f ms/frame\n",w,h,f16?"rgba16":"rgba32f",
    up/n*1e3,rb/n*1e3,dl/n*1e3,(up+rb+dl)/n*1e3);
  return 0;}
