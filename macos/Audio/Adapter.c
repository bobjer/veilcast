// Only the HAL ABI lives here. Rust owns the PCM samples and timestamp
// matching.
#include "veilcast.h"
#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreAudio/HostTime.h>
#include <CoreFoundation/CFPlugInCOM.h>
#include <stdatomic.h>
#include <string.h>

typedef AudioServerPlugInDriverRef Driver;
typedef const AudioObjectPropertyAddress *Address;
typedef const AudioServerPlugInIOCycleInfo *Cycle;
enum {
  Plugin = kAudioObjectPlugInObject,
  Device = 2,
  Input = 3,
  Output = 4,
  Hz = 48000,
  Period = 512,
  Delay = 1024
};
static AudioServerPlugInDriverInterface methods;
static AudioServerPlugInDriverInterface *singleton = &methods;
static _Atomic UInt32 clients;
static _Atomic UInt32 refs = 1;
static UInt64 anchor;
static double ticks;
static ULONG retain(void *p) { return ++refs; }
static ULONG release(void *p) { return --refs; }
static HRESULT query(void *self, REFIID requested, LPVOID *out) {
  if (!out)
    return E_POINTER;
  *out = NULL;
  CFUUIDRef id = CFUUIDCreateFromUUIDBytes(NULL, requested);
  Boolean allowed = CFEqual(id, IUnknownUUID) ||
                    CFEqual(id, kAudioServerPlugInDriverInterfaceUUID);
  CFRelease(id);
  if (!allowed)
    return E_NOINTERFACE;
  *out = &singleton;
  retain(self);
  return S_OK;
}
void *VeilCastFactory(CFAllocatorRef allocator, CFUUIDRef type) {
  return CFEqual(type, kAudioServerPlugInTypeUUID) ? &singleton : NULL;
}
static OSStatus initialize(Driver d, AudioServerPlugInHostRef host) {
  ticks = AudioGetHostClockFrequency() / Hz;
  anchor = AudioGetCurrentHostTime();
  return noErr;
}
static OSStatus create(Driver d, CFDictionaryRef props,
                       const AudioServerPlugInClientInfo *c,
                       AudioObjectID *id) {
  return kAudioHardwareUnsupportedOperationError;
}
static OSStatus destroy(Driver d, AudioObjectID id) {
  return kAudioHardwareUnsupportedOperationError;
}
static OSStatus client(Driver d, AudioObjectID id,
                       const AudioServerPlugInClientInfo *c) {
  return id == Device ? noErr : kAudioHardwareBadDeviceError;
}
static OSStatus configure(Driver d, AudioObjectID id, UInt64 action,
                          void *ctx) {
  return kAudioHardwareUnsupportedOperationError;
}

static const AudioStreamBasicDescription pcm = {
    .mSampleRate = Hz,
    .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagsNativeFloatPacked,
    .mBytesPerPacket = 8,
    .mFramesPerPacket = 1,
    .mBytesPerFrame = 8,
    .mChannelsPerFrame = 2,
    .mBitsPerChannel = 32};
// Shared dispatch for presence, size and read queries keeps the three in sync.
static OSStatus property(UInt32 obj, Address address, UInt32 qs, const void *q,
                         UInt32 capacity, UInt32 *size, void *out) {
  if (obj < Plugin || obj > Output)
    return kAudioHardwareBadObjectError;
  if (!address || !size)
    return kAudioHardwareIllegalOperationError;
  const UInt32 sel = address->mSelector, scope = address->mScope;
  const UInt32 input = scope == kAudioObjectPropertyScopeInput,
               output = scope == kAudioObjectPropertyScopeOutput;
  UInt32 ids[2] = {Input, Output};
  UInt32 u = 0;
  Float64 rate = Hz;
  CFStringRef str = NULL;
  AudioValueRange range = {Hz, Hz};
  AudioStreamRangedDescription desc = {pcm, {Hz, Hz}};
  const void *value = &u;
  UInt32 len = sizeof u;
  switch (sel) {
  case kAudioObjectPropertyClass:
    u = obj == Plugin   ? kAudioPlugInClassID
        : obj == Device ? kAudioDeviceClassID
                        : kAudioStreamClassID;
    break;
  case kAudioObjectPropertyBaseClass:
    u = kAudioObjectClassID;
    break;
  case kAudioObjectPropertyOwner:
    u = obj == Plugin ? kAudioObjectUnknown : obj == Device ? Plugin : Device;
    break;
  case kAudioObjectPropertyManufacturer:
    str = CFSTR("VeilCast");
    break;
  case kAudioObjectPropertyName:
    str = obj == Output ? CFSTR("VeilCast Send") : CFSTR("VeilCast Microphone");
    break;
  case kAudioObjectPropertyOwnedObjects:
    if (obj == Plugin) {
      u = Device;
    } else if (obj == Device) {
      value = ids;
      len = sizeof ids;
    } else
      len = 0;
    break;
  default:
    if (obj == Plugin) {
      switch (sel) {
      case kAudioPlugInPropertyDeviceList:
        u = Device;
        break;
      case kAudioPlugInPropertyResourceBundle:
        str = CFSTR("");
        break;
      case kAudioPlugInPropertyTranslateUIDToDevice:
        if (out && (!q || qs != sizeof(CFStringRef)))
          return kAudioHardwareBadPropertySizeError;
        u = q && qs == sizeof(CFStringRef) && *(CFStringRef *)q &&
                    CFEqual(*(CFStringRef *)q,
                            CFSTR("org.veilcast.VeilCast.Audio.device"))
                ? Device
                : kAudioObjectUnknown;
        break;
      default:
        return kAudioHardwareUnknownPropertyError;
      }
    } else if (obj == Device) {
      switch (sel) {
      case kAudioDevicePropertyDeviceUID:
        str = CFSTR("org.veilcast.VeilCast.Audio.device");
        break;
      case kAudioDevicePropertyModelUID:
        str = CFSTR("org.veilcast.VeilCast.Audio.model");
        break;
      case kAudioDevicePropertyTransportType:
        u = kAudioDeviceTransportTypeVirtual;
        break;
      case kAudioDevicePropertyDeviceIsAlive:
      case kAudioDevicePropertyClockIsStable:
        u = 1;
        break;
      case kAudioDevicePropertyDeviceIsRunning:
        u = clients > 0;
        break;
      case kAudioDevicePropertyClockAlgorithm:
        u = kAudioDeviceClockAlgorithmRaw;
        break;
      case kAudioDevicePropertyClockDomain:
      case kAudioDevicePropertyIsHidden:
      case kAudioDevicePropertySafetyOffset:
      case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
        break;
      case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        u = input;
        break;
      case kAudioDevicePropertyLatency:
        u = input ? Delay : 0;
        break;
      case kAudioObjectPropertyControlList:
        len = 0;
        break;
      case kAudioDevicePropertyStreams:
        if (input || output)
          u = input ? Input : Output;
        else {
          len = sizeof ids;
          value = ids;
        }
        break;
      case kAudioDevicePropertyPreferredChannelsForStereo:
        ids[0] = 1;
        ids[1] = 2;
        value = ids;
        len = sizeof ids;
        break;
      case kAudioDevicePropertyNominalSampleRate:
        value = &rate;
        len = sizeof rate;
        break;
      case kAudioDevicePropertyAvailableNominalSampleRates:
        value = &range;
        len = sizeof range;
        break;
      case kAudioDevicePropertyZeroTimeStampPeriod:
        u = Period;
        break;
      default:
        return kAudioHardwareUnknownPropertyError;
      }
    } else {
      switch (sel) {
      case kAudioStreamPropertyIsActive:
      case kAudioStreamPropertyStartingChannel:
        u = 1;
        break;
      case kAudioStreamPropertyDirection:
        u = obj == Input;
        break;
      case kAudioStreamPropertyTerminalType:
        u = obj == Input ? kAudioStreamTerminalTypeMicrophone
                         : kAudioStreamTerminalTypeSpeaker;
        break;
      case kAudioStreamPropertyLatency:
        break;
      case kAudioStreamPropertyVirtualFormat:
      case kAudioStreamPropertyPhysicalFormat:
        value = &pcm;
        len = sizeof pcm;
        break;
      case kAudioStreamPropertyAvailableVirtualFormats:
      case kAudioStreamPropertyAvailablePhysicalFormats:
        value = &desc;
        len = sizeof desc;
        break;
      default:
        return kAudioHardwareUnknownPropertyError;
      }
    }
  }
  if (str) {
    value = &str;
    len = sizeof str;
  }
  if (out) {
    if (capacity < len)
      return kAudioHardwareBadPropertySizeError;
    if (str)
      CFRetain(str);
    memcpy(out, value, len);
  }
  *size = len;
  return noErr;
}
static Boolean has(Driver d, UInt32 obj, pid_t pid, Address a) {
  UInt32 n = 0;
  return property(obj, a, 0, NULL, 0, &n, NULL) == noErr;
}
static OSStatus writable(Driver d, UInt32 obj, pid_t pid, Address a,
                         Boolean *result) {
  if (!has(d, obj, pid, a))
    return kAudioHardwareUnknownPropertyError;
  *result = false;
  return noErr;
}
static OSStatus sizeOf(Driver d, UInt32 obj, pid_t pid, Address a, UInt32 qs,
                       const void *q, UInt32 *size) {
  return property(obj, a, qs, q, 0, size, NULL);
}
static OSStatus get(Driver d, UInt32 obj, pid_t pid, Address a, UInt32 qs,
                    const void *q, UInt32 capacity, UInt32 *size, void *out) {
  return property(obj, a, qs, q, capacity, size, out);
}
static OSStatus set(Driver d, UInt32 obj, pid_t pid, Address a, UInt32 qs,
                    const void *q, UInt32 len, const void *val) {
  return kAudioHardwareUnsupportedOperationError;
}
static OSStatus start(Driver d, UInt32 obj, UInt32 clientID) {
  if (obj != Device)
    return kAudioHardwareBadDeviceError;
  if (++clients == 1)
    vc_bus_clear();
  return noErr;
}
static OSStatus stop(Driver d, UInt32 obj, UInt32 clientID) {
  if (obj != Device || clients == 0)
    return kAudioHardwareIllegalOperationError;
  --clients;
  return noErr;
}
static OSStatus stamp(Driver d, UInt32 obj, UInt32 clientID, Float64 *sample,
                      UInt64 *host, UInt64 *seed) {
  const UInt64 blocks =
      (UInt64)((AudioGetCurrentHostTime() - anchor) / (ticks * Period));
  *sample = (Float64)(blocks * Period);
  *host = anchor + (UInt64)(*sample * ticks);
  *seed = 1;
  return noErr;
}
static OSStatus will(Driver d, UInt32 obj, UInt32 clientID, UInt32 op,
                     Boolean *yes, Boolean *inPlace) {
  *yes = op == kAudioServerPlugInIOOperationReadInput ||
         op == kAudioServerPlugInIOOperationWriteMix;
  *inPlace = true;
  return noErr;
}
static OSStatus boundary(Driver d, UInt32 obj, UInt32 clientID, UInt32 op,
                         UInt32 frames, Cycle cycle) {
  return noErr;
}
static OSStatus io(Driver d, UInt32 obj, UInt32 stream, UInt32 clientID,
                   UInt32 op, UInt32 frames, Cycle cycle, void *buf,
                   void *unused) {
  if (!cycle || !buf || frames > 32768)
    return kAudioHardwareIllegalOperationError;
  if (op == kAudioServerPlugInIOOperationWriteMix && stream == Output) {
    vc_bus_write((uint64_t)(int64_t)cycle->mOutputTime.mSampleTime, frames,
                 buf);
  } else if (op == kAudioServerPlugInIOOperationReadInput && stream == Input) {
    vc_bus_read((uint64_t)(int64_t)cycle->mInputTime.mSampleTime - Delay,
                frames, buf);
  } else
    return kAudioHardwareUnsupportedOperationError;
  return noErr;
}
static AudioServerPlugInDriverInterface methods = {
    NULL,   query,     retain,    release, initialize, create, destroy, client,
    client, configure, configure, has,     writable,   sizeOf, get,     set,
    start,  stop,      stamp,     will,    boundary,   io,     boundary};
