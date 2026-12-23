#include <CoreAudio/AudioServerPlugIn.h>
#include <assert.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>
int main(int argc, char **argv) {
  assert(argc == 2);
  void *bundle = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
  if (!bundle) {
    fprintf(stderr, "%s\n", dlerror());
    return 1;
  }
  void *(*factory)(CFAllocatorRef, CFUUIDRef) =
      dlsym(bundle, "VeilCastFactory");
  assert(factory);
  AudioServerPlugInDriverRef driver = factory(NULL, kAudioServerPlugInTypeUUID);
  AudioServerPlugInHostInterface host = {0};
  assert(driver && (*driver)->Initialize(driver, &host) == 0);
  AudioObjectPropertyAddress addr = {kAudioPlugInPropertyDeviceList,
                                     kAudioObjectPropertyScopeGlobal, 0};
  UInt32 device = 0, size = 0;
  assert(!(*driver)->GetPropertyData(driver, 1, 0, &addr, 0, NULL, 4, &size,
                                     &device) &&
         size == 4 && device == 2);
  addr.mSelector = kAudioDevicePropertyStreams;
  UInt32 streams[2];
  assert(!(*driver)->GetPropertyData(driver, device, 0, &addr, 0, NULL, 8,
                                     &size, streams) &&
         size == 8);
  assert(!(*driver)->StartIO(driver, device, 99));
  assert(!(*driver)->StartIO(driver, device, 100));
  AudioServerPlugInIOCycleInfo cycle = {0};
  cycle.mOutputTime.mSampleTime = 32760;
  cycle.mInputTime.mSampleTime = 32760 + 1024;
  float src[256], dest[256];
  for (int i = 0; i < 256; i++)
    src[i] = 0.001f * (i - 120);
  assert(!(*driver)->DoIOOperation(driver, device, streams[1], 99,
                                   kAudioServerPlugInIOOperationWriteMix, 128,
                                   &cycle, src, NULL));
  assert(!(*driver)->DoIOOperation(driver, device, streams[0], 100,
                                   kAudioServerPlugInIOOperationReadInput, 128,
                                   &cycle, dest, NULL));
  assert(!memcmp(src, dest, sizeof src));
  cycle.mInputTime.mSampleTime += 32768;
  assert(!(*driver)->DoIOOperation(driver, device, streams[0], 100,
                                   kAudioServerPlugInIOOperationReadInput, 128,
                                   &cycle, dest, NULL));
  for (int i = 0; i < 256; i++)
    assert(dest[i] == 0);
  assert(!(*driver)->StopIO(driver, device, 100));
  assert(!(*driver)->StopIO(driver, device, 99));
  puts("VeilCast Microphone: HAL factory, enumeration, stereo round trip and "
       "stale silence OK");
}
