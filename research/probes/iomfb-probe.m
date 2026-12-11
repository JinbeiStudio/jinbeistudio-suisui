/* SPDX-License-Identifier: GPL-2.0-or-later */
// Read-only: can a normal process open the display user clients? No swaps, no writes.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
typedef void *IOAVRef;
extern IOAVRef IOAVServiceCreate(CFAllocatorRef);
extern IOAVRef IOAVControllerCreate(CFAllocatorRef);
extern IOAVRef IOAVVideoInterfaceCreate(CFAllocatorRef);
extern CFTypeRef IOAVServiceCopyProperty(IOAVRef, CFStringRef);
extern CFDictionaryRef IOAVControllerCopyProperties(IOAVRef);
extern IOReturn IOAVControllerGetCRCData(IOAVRef, uint32_t, void *);
extern const char *IOAVInfoFrameTypeString(uint32_t);
typedef void *IOMFBRef;
extern IOReturn IOMobileFramebufferGetMainDisplay(IOMFBRef *);
extern IOReturn IOMobileFramebufferOpenByName(CFStringRef, IOMFBRef *);
extern IOReturn IOMobileFramebufferGetDisplaySize(IOMFBRef, CGSize *);
extern IOReturn IOMobileFramebufferGetSupportedDigitalOutModes(IOMFBRef, CFArrayRef *, CFArrayRef *);
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout,NULL,_IONBF,0);
  for (uint32_t t = 0; t < 16; t++) { const char *s = IOAVInfoFrameTypeString(t); if (s) printf("infoframe type %u = %s\n", t, s); }
  IOAVRef svc = IOAVServiceCreate(kCFAllocatorDefault); printf("IOAVServiceCreate: %p\n", svc);
  IOAVRef ctl = IOAVControllerCreate(kCFAllocatorDefault); printf("IOAVControllerCreate: %p\n", ctl);
  if (ctl) { uint8_t crc[16] = {0}; for (uint32_t i = 0; i < 2; i++) { IOReturn r = IOAVControllerGetCRCData(ctl, i, crc);
      printf("GetCRCData(%u) = 0x%x :", i, r); for (int k = 0; k < 16; k++) printf(" %02x", crc[k]); puts(""); } }
  IOMFBRef fb = NULL; IOReturn r = IOMobileFramebufferGetMainDisplay(&fb); printf("IOMFB GetMainDisplay = 0x%x fb=%p\n", r, fb);
  if (fb) { CGSize sz = {0}; r = IOMobileFramebufferGetDisplaySize(fb, &sz); printf("  size 0x%x %.0fx%.0f\n", r, sz.width, sz.height); }
  IOMFBRef fe = NULL; r = IOMobileFramebufferOpenByName(CFSTR("dispext0"), &fe); printf("IOMFB OpenByName(dispext0) = 0x%x fb=%p\n", r, fe);
}}
// Read-only checks plus one swap begin/cancel (nothing is shown) on the internal framebuffer.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
typedef void *IOAVRef; typedef void *IOMFBRef;
extern const char *IOAVInfoFrameTypeString(uint32_t);
extern IOAVRef IOAVServiceCreateWithService(CFAllocatorRef, io_service_t);
extern CFTypeRef IOAVServiceCopyProperty(IOAVRef, CFStringRef);
extern CFDictionaryRef IOAVServiceCopyProperties(IOAVRef);
extern IOReturn IOMobileFramebufferGetMainDisplay(IOMFBRef *);
extern IOReturn IOMobileFramebufferSwapBegin(IOMFBRef, int *);
extern IOReturn IOMobileFramebufferSwapCancel(IOMFBRef, int);
extern IOReturn IOMobileFramebufferGetLayerDefaultSurface(IOMFBRef, int, IOSurfaceRef *);
int main(int argc, char **argv) { @autoreleasepool { setvbuf(stdout,NULL,_IONBF,0);
  for (uint32_t t = 0; t < 256; t++) { const char *s = IOAVInfoFrameTypeString(t); if (s && strcmp(s, "Unknown")) printf("infoframe type %u = %s\n", t, s); }
  io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("DCPAVServiceProxy"));
  IOAVRef svc = s ? IOAVServiceCreateWithService(kCFAllocatorDefault, s) : NULL; printf("IOAVServiceCreateWithService(embedded) = %p\n", svc);
  if (svc) { CFDictionaryRef p = IOAVServiceCopyProperties(svc); printf("  properties: %s\n", p ? [[(__bridge NSDictionary *)p allKeys] componentsJoinedByString:@","].UTF8String : "(null)"); }
  if (argc > 1 && !strcmp(argv[1], "swap")) {
    IOMFBRef fb = NULL; IOReturn r = IOMobileFramebufferGetMainDisplay(&fb); printf("GetMainDisplay 0x%x\n", r);
    IOSurfaceRef def = NULL; r = IOMobileFramebufferGetLayerDefaultSurface(fb, 0, &def); printf("GetLayerDefaultSurface 0x%x %p\n", r, def);
    int id = -1; r = IOMobileFramebufferSwapBegin(fb, &id); printf("SwapBegin 0x%x id %d\n", r, id);
    if (!r) { r = IOMobileFramebufferSwapCancel(fb, id); printf("SwapCancel 0x%x\n", r); }
  }
}}
