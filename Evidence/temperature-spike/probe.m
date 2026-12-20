// Throwaway feasibility probe: which CPU and GPU temperature readings can
// a process read, with and without the App Sandbox? Prints one fact per
// line. `run.sh` in this directory builds it, wraps it in a control and a
// sandboxed bundle, and records one transcript for each.
//
//   probe                    one reading of everything
//   probe --delta 30         read, wait 30 s, read again, print what moved
//   probe --delta 30 --burn  the same, with every core busy during the wait
//   probe --delta 30 --burn-gpu  the same, with a Metal compute load instead
//
// Two sources are probed. Both are undocumented.
//   1. The SMC, through the AppleSMC user client. Keys are four
//      characters, and the temperature keys start with "T".
//   2. HID temperature services, through private IOHIDEventSystemClient
//      calls. The November 13 spike read 70 of these inside the sandbox
//      but printed only 40 names; this probe prints every one.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <Metal/Metal.h>
#import <dlfcn.h>
#import <sys/sysctl.h>
#import <time.h>

static void out(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void out(NSString *format, ...) {
  va_list args;
  va_start(args, format);
  NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  printf("%s\n", text.UTF8String);
  fflush(stdout);
}

static double nowMs(void) {
  return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e6;
}

static NSString *sysctlString(const char *name) {
  size_t size = 0;
  if (sysctlbyname(name, NULL, &size, NULL, 0) != 0 || size == 0) return @"(unavailable)";
  NSMutableData *data = [NSMutableData dataWithLength:size + 1];
  if (sysctlbyname(name, data.mutableBytes, &size, NULL, 0) != 0) return @"(unavailable)";
  return @((const char *)data.bytes) ?: @"(unavailable)";
}

// MARK: SMC

// The AppleSMC user client's one struct, as every open-source SMC reader
// declares it. The layout is the ABI, so the size is pinned.
typedef struct {
  uint8_t major, minor, build, reserved;
  uint16_t release;
} SMCVersion;

typedef struct {
  uint16_t version, length;
  uint32_t cpuPLimit, gpuPLimit, memPLimit;
} SMCPLimitData;

typedef struct {
  uint32_t dataSize;
  uint32_t dataType;
  uint8_t dataAttributes;
} SMCKeyInfo;

typedef struct {
  uint32_t key;
  SMCVersion vers;
  SMCPLimitData pLimitData;
  SMCKeyInfo keyInfo;
  uint8_t result;
  uint8_t status;
  uint8_t data8;
  uint32_t data32;
  uint8_t bytes[32];
} SMCParam;

_Static_assert(sizeof(SMCParam) == 80, "SMCParam must match the AppleSMC user client layout");

enum {
  kSMCSelector = 2,
  kSMCReadBytes = 5,
  kSMCReadKeyAtIndex = 8,
  kSMCReadKeyInfo = 9,
};

typedef struct {
  uint32_t key;
  uint32_t type;
  uint32_t size;
} SMCKeyDesc;

static io_connect_t gSMC = 0;
static SMCKeyDesc gKeys[4096];
static int gKeyCount = 0;

static uint32_t keyCode(const char *text) {
  return ((uint32_t)(uint8_t)text[0] << 24) | ((uint32_t)(uint8_t)text[1] << 16)
    | ((uint32_t)(uint8_t)text[2] << 8) | (uint32_t)(uint8_t)text[3];
}

static NSString *fourCC(uint32_t code) {
  char text[5] = {(char)(code >> 24), (char)(code >> 16), (char)(code >> 8), (char)code, 0};
  return [NSString stringWithCString:text encoding:NSISOLatin1StringEncoding] ?: @"????";
}

static kern_return_t smcCall(SMCParam *input, SMCParam *output) {
  size_t outputSize = sizeof(SMCParam);
  return IOConnectCallStructMethod(
    gSMC, kSMCSelector, input, sizeof(SMCParam), output, &outputSize);
}

static BOOL smcKeyInfo(uint32_t key, SMCKeyInfo *info) {
  SMCParam input = {0}, output = {0};
  input.key = key;
  input.data8 = kSMCReadKeyInfo;
  if (smcCall(&input, &output) != KERN_SUCCESS || output.result != 0) return NO;
  *info = output.keyInfo;
  return YES;
}

static BOOL smcReadBytes(uint32_t key, uint32_t size, uint8_t bytes[32]) {
  SMCParam input = {0}, output = {0};
  input.key = key;
  input.keyInfo.dataSize = size;
  input.data8 = kSMCReadBytes;
  if (smcCall(&input, &output) != KERN_SUCCESS || output.result != 0) return NO;
  memcpy(bytes, output.bytes, 32);
  return YES;
}

static BOOL smcKeyAtIndex(uint32_t index, uint32_t *key) {
  SMCParam input = {0}, output = {0};
  input.data8 = kSMCReadKeyAtIndex;
  input.data32 = index;
  if (smcCall(&input, &output) != KERN_SUCCESS || output.result != 0) return NO;
  *key = output.key;
  return YES;
}

// Apple silicon reports temperatures as "flt " (a little-endian float).
// Intel reports "sp78" (signed 7.8 fixed point, big-endian). NAN means
// this probe does not know the type.
static double smcDecode(uint32_t type, uint32_t size, const uint8_t *bytes) {
  if (type == keyCode("flt ") && size == 4) {
    float value = 0;
    memcpy(&value, bytes, 4);
    return value;
  }
  if (type == keyCode("sp78") && size == 2) {
    return (double)(int16_t)(((uint16_t)bytes[0] << 8) | bytes[1]) / 256.0;
  }
  if (type == keyCode("ioft") && size == 8) {
    uint64_t value = 0;
    memcpy(&value, bytes, 8);
    return (double)value / 65536.0;
  }
  return NAN;
}

static double smcReadValue(SMCKeyDesc key) {
  uint8_t bytes[32] = {0};
  if (!smcReadBytes(key.key, key.size, bytes)) return NAN;
  return smcDecode(key.type, key.size, bytes);
}

static BOOL smcOpen(void) {
  out(@"## SMC (AppleSMC user client)");
  io_iterator_t iterator = 0;
  kern_return_t kr = IOServiceGetMatchingServices(
    kIOMainPortDefault, IOServiceMatching("AppleSMC"), &iterator);
  out(@"smc.match kr=0x%x", kr);
  if (kr != KERN_SUCCESS) return NO;

  io_object_t service = IOIteratorNext(iterator);
  IOObjectRelease(iterator);
  if (!service) {
    out(@"smc.service NOT FOUND");
    return NO;
  }
  io_name_t className = {0};
  IOObjectGetClass(service, className);
  double start = nowMs();
  kr = IOServiceOpen(service, mach_task_self(), 0, &gSMC);
  out(@"smc.open class=%s kr=0x%x %@ ms=%.2f", className, kr,
    kr == KERN_SUCCESS ? @"OPEN" : @"DENIED", nowMs() - start);
  IOObjectRelease(service);
  return kr == KERN_SUCCESS;
}

/// Every key that starts with "T", with its type and current value.
static NSDictionary<NSString *, NSNumber *> *smcDumpTemperatureKeys(void) {
  NSMutableDictionary<NSString *, NSNumber *> *values = [NSMutableDictionary dictionary];
  SMCKeyInfo countInfo = {0};
  uint8_t countBytes[32] = {0};
  if (!smcKeyInfo(keyCode("#KEY"), &countInfo)
    || !smcReadBytes(keyCode("#KEY"), countInfo.dataSize, countBytes)) {
    out(@"smc.keyCount UNREADABLE");
    return values;
  }
  uint32_t total = ((uint32_t)countBytes[0] << 24) | ((uint32_t)countBytes[1] << 16)
    | ((uint32_t)countBytes[2] << 8) | (uint32_t)countBytes[3];
  out(@"smc.keyCount %u", total);

  double start = nowMs();
  int unreadableIndexes = 0;
  for (uint32_t index = 0; index < total; index++) {
    uint32_t key = 0;
    if (!smcKeyAtIndex(index, &key)) {
      unreadableIndexes++;
      continue;
    }
    if ((key >> 24) != 'T') continue;
    SMCKeyInfo info = {0};
    if (!smcKeyInfo(key, &info)) continue;
    if (gKeyCount < (int)(sizeof(gKeys) / sizeof(gKeys[0]))) {
      gKeys[gKeyCount++] = (SMCKeyDesc){key, info.dataType, info.dataSize};
    }
  }
  out(@"smc.enumerate ms=%.1f temperatureKeys=%d unreadableIndexes=%d", nowMs() - start,
    gKeyCount, unreadableIndexes);

  for (int i = 0; i < gKeyCount; i++) {
    double value = smcReadValue(gKeys[i]);
    NSString *name = fourCC(gKeys[i].key);
    values[name] = @(value);
    out(@"smc.key %@ type=[%@] size=%u value=%.2f", name, fourCC(gKeys[i].type), gKeys[i].size,
      value);
  }
  return values;
}

// The CPU and GPU keys the open-source Stats app lists per chip
// generation (exelban/stats, Modules/Sensors/values.swift, read December
// 20, 2026). Check them against that file before any of them ships. The
// M4 GPU row holds the base chip's two keys, then the Pro and Max pair,
// then the six the generation shares.
typedef struct {
  const char *generation;
  const char *group;
  const char *keys;
} StatsRow;

static const StatsRow kStatsTable[] = {
  {"Intel", "CPU", "TC0D TC0E TC0F TC0H TC0P TCAD"},
  {"Intel", "GPU", "TCGC TG0D TGDD TG0H TG0P"},
  {"M1", "CPU", "Tp09 Tp0T Tp01 Tp05 Tp0D Tp0H Tp0L Tp0P Tp0X Tp0b"},
  {"M1", "GPU", "Tg05 Tg0D Tg0L Tg0T"},
  {"M2", "CPU", "Tp1h Tp1t Tp1p Tp1l Tp01 Tp05 Tp09 Tp0D Tp0X Tp0b Tp0f Tp0j"},
  {"M2", "GPU", "Tg0f Tg0j"},
  {"M3", "CPU", "Te05 Te0L Te0P Te0S Tf04 Tf09 Tf0A Tf0B Tf0D Tf0E Tf44 Tf49 Tf4A Tf4B Tf4D Tf4E"},
  {"M3", "GPU", "Tf14 Tf18 Tf19 Tf1A Tf24 Tf28 Tf29 Tf2A"},
  {"M4", "CPU", "Te05 Te0S Te09 Te0H Tp01 Tp05 Tp09 Tp0D Tp0V Tp0Y Tp0b Tp0e"},
  {"M4", "GPU", "Tg0G Tg0H Tg1U Tg1k Tg0K Tg0L Tg0d Tg0e Tg0j Tg0k"},
  {"M5", "CPU",
    "Tp00 Tp04 Tp08 Tp0C Tp0G Tp0K Tp0O Tp0R Tp0U Tp0X Tp0a Tp0d Tp0g Tp0j Tp0m Tp0p Tp0u Tp0y"},
  {"M5", "GPU", "Tg0U Tg0X Tg0d Tg0g Tg0j Tg1Y Tg1c Tg1g"},
};

/// For each generation's list: how many keys this Mac has, how many read
/// as a plausible temperature, and the hottest and mean of those.
static void smcCheckStatsTable(NSDictionary<NSString *, NSNumber *> *values) {
  out(@"## SMC keys against the Stats table");
  for (size_t row = 0; row < sizeof(kStatsTable) / sizeof(kStatsTable[0]); row++) {
    NSArray<NSString *> *keys = [@(kStatsTable[row].keys) componentsSeparatedByString:@" "];
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    NSMutableArray<NSString *> *implausible = [NSMutableArray array];
    double hottest = -INFINITY, sum = 0;
    int plausible = 0;
    for (NSString *key in keys) {
      NSNumber *value = values[key];
      if (!value) {
        [missing addObject:key];
        continue;
      }
      double celsius = value.doubleValue;
      if (!isfinite(celsius) || celsius < 10 || celsius > 120) {
        [implausible addObject:[NSString stringWithFormat:@"%@=%.1f", key, celsius]];
        continue;
      }
      plausible++;
      sum += celsius;
      hottest = MAX(hottest, celsius);
    }
    out(@"smc.stats %s %s listed=%lu present=%lu plausible=%d hottest=%.1f mean=%.1f missing=[%@] implausible=[%@]",
      kStatsTable[row].generation, kStatsTable[row].group, (unsigned long)keys.count,
      (unsigned long)(keys.count - missing.count), plausible, plausible ? hottest : NAN,
      plausible ? sum / plausible : NAN, [missing componentsJoinedByString:@" "],
      [implausible componentsJoinedByString:@" "]);
  }
}

/// What a per-tick read would cost: only the CPU and GPU candidates, with
/// the key info already known.
static void smcTimeSweeps(void) {
  SMCKeyDesc candidates[512];
  int count = 0;
  for (int i = 0; i < gKeyCount && count < 512; i++) {
    char second = (char)(gKeys[i].key >> 16);
    BOOL cpuOrGPU = second == 'p' || second == 'e' || second == 'g' || second == 'f'
      || second == 'C' || second == 'G';
    if (cpuOrGPU) candidates[count++] = gKeys[i];
  }
  if (count == 0) {
    out(@"smc.sweep no CPU or GPU candidate keys");
    return;
  }
  const int sweeps = 200;
  double start = nowMs();
  for (int sweep = 0; sweep < sweeps; sweep++) {
    for (int i = 0; i < count; i++) (void)smcReadValue(candidates[i]);
  }
  double elapsed = nowMs() - start;
  out(@"smc.sweep keys=%d sweeps=%d msPerSweep=%.3f usPerKey=%.1f", count, sweeps,
    elapsed / sweeps, elapsed * 1000 / sweeps / count);
}

static NSArray<NSNumber *> *smcSnapshot(void) {
  NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:gKeyCount];
  for (int i = 0; i < gKeyCount; i++) [values addObject:@(smcReadValue(gKeys[i]))];
  return values;
}

static NSArray<NSString *> *smcNames(void) {
  NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:gKeyCount];
  for (int i = 0; i < gKeyCount; i++) [names addObject:fourCC(gKeys[i].key)];
  return names;
}

/// One line per sensor family, so a transcript shows when a family reads
/// junk. The first runs found the 102 "Tp" keys reading below 10, or a
/// flat 40.0, whenever the performance cores were idle.
static void smcFamilySummary(NSString *moment) {
  const char *families[] = {"Tp", "Te", "Tg"};
  for (int family = 0; family < 3; family++) {
    int total = 0, below10 = 0, exactly40 = 0;
    double hottest = -INFINITY;
    for (int i = 0; i < gKeyCount; i++) {
      if ((char)(gKeys[i].key >> 24) != families[family][0]
        || (char)(gKeys[i].key >> 16) != families[family][1]) continue;
      double value = smcReadValue(gKeys[i]);
      if (!isfinite(value)) continue;
      total++;
      if (value < 10) below10++;
      if (value == 40.0) exactly40++;
      hottest = MAX(hottest, value);
    }
    out(@"smc.family %@ %s keys=%d below10=%d exactly40=%d hottest=%.1f", moment,
      families[family], total, below10, exactly40, total ? hottest : NAN);
  }
  for (int i = 0; i < gKeyCount; i++) {
    if (gKeys[i].key == keyCode("TCMz") || gKeys[i].key == keyCode("TCMb")) {
      out(@"smc.family %@ %@=%.1f", moment, fourCC(gKeys[i].key), smcReadValue(gKeys[i]));
    }
  }
}

// MARK: HID

typedef void *(*HIDCreateFn)(CFAllocatorRef);
typedef int (*HIDSetMatchingFn)(void *, CFDictionaryRef);
typedef CFArrayRef (*HIDCopyServicesFn)(void *);
typedef CFTypeRef (*HIDCopyPropertyFn)(void *, CFStringRef);
typedef void *(*HIDCopyEventFn)(void *, int64_t, int32_t, int64_t);
typedef double (*HIDFloatFn)(void *, int32_t);

static HIDCopyEventFn gHIDCopyEvent = NULL;
static HIDFloatFn gHIDFloatValue = NULL;
static NSArray *gHIDServices = nil;
static NSArray<NSString *> *gHIDNames = nil;

// kIOHIDEventTypeTemperature, and its level field.
enum { kHIDTemperatureEvent = 15, kHIDTemperatureLevelField = 15 << 16 };

static NSArray<NSNumber *> *hidSnapshot(void) {
  NSMutableArray<NSNumber *> *values = [NSMutableArray arrayWithCapacity:gHIDServices.count];
  for (id service in gHIDServices) {
    void *event = gHIDCopyEvent((__bridge void *)service, kHIDTemperatureEvent, 0, 0);
    if (!event) {
      [values addObject:@(NAN)];
      continue;
    }
    [values addObject:@(gHIDFloatValue(event, kHIDTemperatureLevelField))];
    CFRelease(event);
  }
  return values;
}

static BOOL hidOpen(void) {
  out(@"## PRIVATE: IOHIDEventSystem temperature sensors");
  HIDCreateFn create = dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCreate");
  HIDSetMatchingFn setMatching = dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientSetMatching");
  HIDCopyServicesFn copyServices = dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCopyServices");
  HIDCopyPropertyFn copyProperty = dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyProperty");
  gHIDCopyEvent = dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyEvent");
  gHIDFloatValue = dlsym(RTLD_DEFAULT, "IOHIDEventGetFloatValue");
  if (!create || !setMatching || !copyServices || !copyProperty || !gHIDCopyEvent
    || !gHIDFloatValue) {
    out(@"hid symbols MISSING");
    return NO;
  }

  double start = nowMs();
  void *client = create(kCFAllocatorDefault);
  if (!client) {
    out(@"hid client=NULL (DENIED)");
    return NO;
  }
  // Apple vendor page, temperature sensor usage.
  NSDictionary *match = @{@"PrimaryUsagePage" : @(0xff00), @"PrimaryUsage" : @(5)};
  setMatching(client, (__bridge CFDictionaryRef)match);
  gHIDServices = CFBridgingRelease(copyServices(client));
  out(@"hid temperatureServices=%lu setupMs=%.2f", (unsigned long)gHIDServices.count,
    nowMs() - start);
  if (gHIDServices.count == 0) return NO;

  NSMutableArray<NSString *> *names = [NSMutableArray array];
  for (id service in gHIDServices) {
    NSString *name = CFBridgingRelease(copyProperty((__bridge void *)service, CFSTR("Product")));
    [names addObject:name ?: @"(unnamed)"];
  }
  gHIDNames = names;

  NSArray<NSNumber *> *values = hidSnapshot();
  int withValue = 0;
  for (NSUInteger i = 0; i < names.count; i++) {
    if (isfinite(values[i].doubleValue)) withValue++;
    out(@"hid sensor [%@] = %.1f C", names[i], values[i].doubleValue);
  }
  out(@"hid sensorsWithValue=%d", withValue);

  const int sweeps = 20;
  start = nowMs();
  for (int sweep = 0; sweep < sweeps; sweep++) (void)hidSnapshot();
  out(@"hid.sweep sensors=%lu sweeps=%d msPerSweep=%.3f", (unsigned long)names.count, sweeps,
    (nowMs() - start) / sweeps);
  return YES;
}

// MARK: Delta

static void burnCPU(int seconds) {
  double deadline = nowMs() + seconds * 1000.0;
  NSUInteger cores = NSProcessInfo.processInfo.activeProcessorCount;
  dispatch_apply(cores, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t core) {
    volatile double x = 1.0001;
    while (nowMs() < deadline) {
      for (int n = 0; n < 100000; n++) x = x * 1.0000001 + 0.0000001;
    }
  });
}

/// The accelerator's own utilization figure, the one the GPU tab shows.
static int gpuUtilizationPercent(void) {
  io_iterator_t iterator = 0;
  if (IOServiceGetMatchingServices(
        kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) != KERN_SUCCESS) {
    return -1;
  }
  int percent = -1;
  io_object_t service;
  while ((service = IOIteratorNext(iterator))) {
    NSDictionary *stats = CFBridgingRelease(IORegistryEntryCreateCFProperty(
      service, CFSTR("PerformanceStatistics"), kCFAllocatorDefault, 0));
    NSNumber *value = stats[@"Device Utilization %"];
    if (value) percent = MAX(percent, value.intValue);
    IOObjectRelease(service);
  }
  IOObjectRelease(iterator);
  return percent;
}

/// Keeps the GPU busy with a compute kernel. The CPU only waits on each
/// pass, so what rises here follows GPU load and not CPU load.
static void burnGPU(int seconds) {
  id<MTLDevice> device = MTLCreateSystemDefaultDevice();
  NSString *source = @"#include <metal_stdlib>\n"
    "using namespace metal;\n"
    "kernel void burn(device float *data [[buffer(0)]],\n"
    "                 uint2 gid [[thread_position_in_grid]]) {\n"
    "  uint index = gid.y * 4096 + gid.x;\n"
    "  float x = data[index] + float(index) * 1e-7f;\n"
    "  for (int i = 0; i < 200; i++) { x = sin(x) * 1.0001f + cos(x * 0.5f); }\n"
    "  data[index] = x;\n"
    "}\n";
  NSError *error = nil;
  id<MTLLibrary> library = [device newLibraryWithSource:source options:nil error:&error];
  id<MTLFunction> function = [library newFunctionWithName:@"burn"];
  id<MTLComputePipelineState> pipeline =
    function ? [device newComputePipelineStateWithFunction:function error:&error] : nil;
  id<MTLCommandQueue> queue = [device newCommandQueue];
  id<MTLBuffer> buffer = [device newBufferWithLength:4096 * 4096 * sizeof(float)
                                             options:MTLResourceStorageModePrivate];
  if (!pipeline || !queue || !buffer) {
    out(@"gpu.burn UNAVAILABLE device=%@ error=%@", device.name, error.localizedDescription);
    sleep((unsigned)seconds);
    return;
  }

  NSUInteger width = pipeline.threadExecutionWidth;
  MTLSize group = MTLSizeMake(width, MAX(pipeline.maxTotalThreadsPerThreadgroup / width, 1), 1);
  double deadline = nowMs() + seconds * 1000.0;
  int passes = 0, failed = 0, peakUtilization = -1;
  while (nowMs() < deadline) {
    @autoreleasepool {
      id<MTLCommandBuffer> commands = [queue commandBuffer];
      id<MTLComputeCommandEncoder> encoder = [commands computeCommandEncoder];
      [encoder setComputePipelineState:pipeline];
      [encoder setBuffer:buffer offset:0 atIndex:0];
      [encoder dispatchThreads:MTLSizeMake(4096, 4096, 1) threadsPerThreadgroup:group];
      [encoder endEncoding];
      [commands commit];
      [commands waitUntilCompleted];
      passes++;
      if (commands.status != MTLCommandBufferStatusCompleted) failed++;
      if (passes % 5 == 0) peakUtilization = MAX(peakUtilization, gpuUtilizationPercent());
    }
  }
  out(@"gpu.burn device=%@ passes=%d failed=%d msPerPass=%.1f peakDeviceUtilization=%d%%",
    device.name, passes, failed, passes ? seconds * 1000.0 / passes : NAN, peakUtilization);
}

/// Every sensor with both readings, the one that rose most first.
static void printDeltas(
  NSString *prefix, NSArray<NSString *> *names, NSArray<NSNumber *> *before,
  NSArray<NSNumber *> *after
) {
  NSMutableArray<NSNumber *> *order = [NSMutableArray array];
  for (NSUInteger i = 0; i < names.count; i++) {
    if (isfinite(before[i].doubleValue) && isfinite(after[i].doubleValue)) [order addObject:@(i)];
  }
  [order sortUsingComparator:^NSComparisonResult(NSNumber *left, NSNumber *right) {
    double leftDelta = after[left.unsignedIntegerValue].doubleValue
      - before[left.unsignedIntegerValue].doubleValue;
    double rightDelta = after[right.unsignedIntegerValue].doubleValue
      - before[right.unsignedIntegerValue].doubleValue;
    if (leftDelta == rightDelta) return NSOrderedSame;
    return leftDelta > rightDelta ? NSOrderedAscending : NSOrderedDescending;
  }];
  for (NSNumber *index in order) {
    NSUInteger i = index.unsignedIntegerValue;
    out(@"%@ [%@] before=%.1f after=%.1f delta=%+.1f", prefix, names[i], before[i].doubleValue,
      after[i].doubleValue, after[i].doubleValue - before[i].doubleValue);
  }
  out(@"%@ compared=%lu of %lu", prefix, (unsigned long)order.count, (unsigned long)names.count);
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    int deltaSeconds = 0;
    BOOL burn = NO, burnGraphics = NO;
    for (int i = 1; i < argc; i++) {
      if (strcmp(argv[i], "--delta") == 0 && i + 1 < argc) deltaSeconds = atoi(argv[++i]);
      else if (strcmp(argv[i], "--burn") == 0) burn = YES;
      else if (strcmp(argv[i], "--burn-gpu") == 0) burnGraphics = YES;
    }

    out(@"# probe pid=%d sandboxContainerEnv=%s", getpid(),
      getenv("APP_SANDBOX_CONTAINER_ID") ?: "(unset)");
    out(@"# home=%@", NSHomeDirectory());
    out(@"# model=%@ chip=%@ os=%@", sysctlString("hw.model"),
      sysctlString("machdep.cpu.brand_string"),
      NSProcessInfo.processInfo.operatingSystemVersionString);
    out(@"# thermalState=%ld (0 nominal, 1 fair, 2 serious, 3 critical)",
      (long)NSProcessInfo.processInfo.thermalState);

    BOOL smc = smcOpen();
    if (smc) {
      NSDictionary<NSString *, NSNumber *> *values = smcDumpTemperatureKeys();
      smcCheckStatsTable(values);
      smcFamilySummary(@"afterDump");
      smcTimeSweeps();
      smcFamilySummary(@"afterSweeps");
    }
    BOOL hid = hidOpen();

    if (deltaSeconds > 0 && (smc || hid)) {
      out(@"## Delta over %d s, %@", deltaSeconds,
        burn ? @"every core busy"
             : burnGraphics ? @"Metal compute load" : @"no load from the probe");
      if (smc) smcFamilySummary(@"beforeLoad");
      out(@"gpu.utilization beforeLoad=%d%%", gpuUtilizationPercent());
      NSArray<NSNumber *> *smcBefore = smc ? smcSnapshot() : nil;
      NSArray<NSNumber *> *hidBefore = hid ? hidSnapshot() : nil;
      if (burn) {
        burnCPU(deltaSeconds);
      } else if (burnGraphics) {
        burnGPU(deltaSeconds);
      } else {
        // stderr reaches the terminal even when stdout is a transcript.
        fprintf(stderr, ">>> start the load now; reading again in %d s\n", deltaSeconds);
        sleep((unsigned)deltaSeconds);
      }
      NSArray<NSNumber *> *smcAfter = smc ? smcSnapshot() : nil;
      NSArray<NSNumber *> *hidAfter = hid ? hidSnapshot() : nil;
      if (smc) smcFamilySummary(@"afterLoad");
      if (smc) printDeltas(@"delta.smc", smcNames(), smcBefore, smcAfter);
      if (hid) printDeltas(@"delta.hid", gHIDNames, hidBefore, hidAfter);
      // How long a family takes to fall back to its idle reading.
      if (smc) {
        sleep(10);
        smcFamilySummary(@"10sAfterLoad");
      }
    }

    if (gSMC) IOServiceClose(gSMC);
    out(@"# done");
  }
  return 0;
}
