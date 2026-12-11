/* SPDX-License-Identifier: GPL-2.0-or-later */
// The two IPT output tables dvbridge_core.c needs, copied from CB1/src/cb1_master_ipt.c so libcb1dv.a carries only
// CB1's metadata serializer (no libplacebo inside; mpv brings its own).
#include <stdint.h>
const int16_t cb1_ipt_output_ycc[9]={8194,799,1681,8194,-933,1091,8194,267,-5545};
const int16_t cb1_ipt_output_lms[9]={17080,-348,-348,-348,17080,-348,-348,-348,17080};
