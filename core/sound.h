/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The TV's Dolby sound format, set before its picture mode: changed during the film, it makes the TV (LG C4) leave Dolby
 * Vision for half a second, and sometimes take the sound for noise. */
#ifndef SUISUI_SOUND_H
#define SUISUI_SOUND_H
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <mach-o/dyld.h>
#include <signal.h>
#include <spawn.h>
#include <unistd.h>

static bool sound_get(AudioObjectID o, AudioObjectPropertySelector what, AudioObjectPropertyScope scope, void *out, UInt32 *size) {
  AudioObjectPropertyAddress a = {what, scope, kAudioObjectPropertyElementMain};
  return AudioObjectGetPropertyData(o, &a, 0, NULL, size, out) == noErr;
}

// The stream of the sound output, when it goes to a TV or receiver; 0 otherwise.
static AudioObjectID sound_stream(void) {
  AudioObjectID dev = 0, streams[8] = {0};
  UInt32 n = sizeof(dev), transport = 0;
  if (!sound_get(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, &dev, &n)) return 0;
  n = sizeof(transport);
  if (!sound_get(dev, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, &transport, &n) ||
      (transport != kAudioDeviceTransportTypeHDMI && transport != kAudioDeviceTransportTypeDisplayPort)) return 0;
  n = sizeof(streams);
  return sound_get(dev, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, streams, &n) && n ? streams[0] : 0;
}

static bool sound_now(AudioObjectID stream, AudioStreamBasicDescription *f) {
  UInt32 n = sizeof(*f);
  return sound_get(stream, kAudioStreamPropertyPhysicalFormat, kAudioObjectPropertyScopeGlobal, f, &n);
}

static bool sound_set(AudioObjectID stream, AudioStreamBasicDescription want) {
  AudioObjectPropertyAddress a = {kAudioStreamPropertyPhysicalFormat, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
  if (AudioObjectSetPropertyData(stream, &a, 0, NULL, sizeof(want), &want) != noErr) return false;
  // Applied a moment later.
  AudioStreamBasicDescription now;
  for (int i = 0; i < 20; i++, [NSThread sleepForTimeInterval:0.05])
    if (sound_now(stream, &now) && now.mFormatID == want.mFormatID && now.mSampleRate == want.mSampleRate) return true;
  return false;
}

// Exactly the format mpv asks for (ao_coreaudio_exclusive): the TV lists look-alikes (cec3, cd+3), and going from one to
// another disturbs it as much as any change.
static AudioFormatID sound_format_of(const char *codec, double *rate) {
  *rate = !strcmp(codec, "ac3") ? 48000 : !strcmp(codec, "eac3") ? 192000 : 768000;
  return !strcmp(codec, "ac3") ? kAudioFormat60958AC3 : !strcmp(codec, "eac3") ? 'cc+3' : !strcmp(codec, "truehd") ? 'mtc+' : 0;
}

// The Dolby format of the TV's sound output for this codec.
static bool sound_dolby(AudioObjectID stream, const char *codec, AudioStreamBasicDescription *out) {
  double hz;
  AudioFormatID id = sound_format_of(codec, &hz);
  static AudioStreamRangedDescription f[512];
  UInt32 n = sizeof(f);
  if (!id || !stream || !sound_get(stream, kAudioStreamPropertyAvailablePhysicalFormats, kAudioObjectPropertyScopeGlobal, f, &n)) return false;
  for (UInt32 i = 0; i < n / sizeof(f[0]); i++)
    if (f[i].mFormat.mFormatID == id && f[i].mFormat.mSampleRate == hz) { *out = f[i].mFormat; return true; }
  return false;
}

// Holds the format while the file marker exists and the player lives: macOS undoes it when the program that set it ends,
// so a crash leaves nothing behind.
static int sound_hold(const char *codec, pid_t player, NSString *marker) {
  AudioObjectID stream = sound_stream();
  AudioStreamBasicDescription dolby, was;
  if (!sound_dolby(stream, codec, &dolby) || !sound_now(stream, &was) || !sound_set(stream, dolby)) { puts("no"); return 1; }
  puts("ready");
  fclose(stdout);   // suisui-mode, and the player waiting for it, stop reading here
  while (!kill(player, 0) && !access(marker.fileSystemRepresentation, F_OK)) usleep(50000);
  AudioStreamBasicDescription now;
  if (was.mFormatID == kAudioFormatLinearPCM && sound_now(stream, &now) && now.mFormatID != was.mFormatID) sound_set(stream, was);
  unlink([marker stringByAppendingString:@"-held"].fileSystemRepresentation);
  return 0;
}

// Starts the holder, and returns once the format is set.
static void sound_start(const char *codec, NSString *marker) {
  char self[PATH_MAX], player[16];
  uint32_t size = sizeof(self);
  int out[2];
  if (!sound_stream() || _NSGetExecutablePath(self, &size) || pipe(out)) return;
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *held = [marker stringByAppendingString:@"-held"];
  [fm createFileAtPath:marker contents:nil attributes:nil];
  [fm createFileAtPath:held contents:nil attributes:nil];
  snprintf(player, sizeof(player), "%d", getppid());
  posix_spawn_file_actions_t fa;
  posix_spawn_file_actions_init(&fa);
  posix_spawn_file_actions_adddup2(&fa, out[1], 1);
  posix_spawn_file_actions_addclose(&fa, out[0]);
  posix_spawn_file_actions_addclose(&fa, out[1]);
  posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
  posix_spawn_file_actions_addopen(&fa, 2, "/dev/null", O_WRONLY, 0);
  char *args[] = {self, "hold-sound", (char *)codec, player, NULL};
  extern char **environ;
  pid_t pid;
  char said[8] = "";
  bool ok = !posix_spawn(&pid, self, &fa, NULL, args, environ);
  close(out[1]);
  ok = ok && read(out[0], said, 5) == 5 && !strncmp(said, "ready", 5);
  close(out[0]);
  posix_spawn_file_actions_destroy(&fa);
  if (!ok) { [fm removeItemAtPath:marker error:nil]; [fm removeItemAtPath:held error:nil]; }
  printf("sound: %s %s\n", codec, ok ? "ready" : "not taken by the TV");
}

// Lets the holder go, and waits until the ordinary format is back.
static void sound_back(NSString *marker) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *held = [marker stringByAppendingString:@"-held"];
  if (![fm fileExistsAtPath:marker]) return;
  [fm removeItemAtPath:marker error:nil];
  for (int i = 0; i < 30 && [fm fileExistsAtPath:held]; i++) usleep(50000);
  [fm removeItemAtPath:held error:nil];
}

// What players call the TV's sound output, or nil when the sound doesn't go to a TV.
static NSString *sound_output(void) {
  AudioObjectID dev = 0;
  CFStringRef uid = NULL;
  UInt32 n = sizeof(dev);
  if (!sound_stream() || !sound_get(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, &dev, &n)) return nil;
  n = sizeof(uid);
  return sound_get(dev, kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, &uid, &n) ? CFBridgingRelease(uid) : nil;
}
#endif
