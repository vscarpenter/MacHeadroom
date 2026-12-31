// Phase 0 sandbox probe for System Headroom 2.0.0:
// Tests Battery/Power (IOPowerSources + AppleSmartBattery IORegistry properties),
// Network throughput (getifaddrs AF_LINK if_data byte counters), and
// ProcessInfo thermalState / isLowPowerModeEnabled under the shipping App Sandbox.
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/ps/IOPowerSources.h>
#import <IOKit/ps/IOPSKeys.h>
#include <ifaddrs.h>
#include <mach/mach_time.h>
#include <net/if.h>
#include <net/if_dl.h>
#include <net/if_types.h>
#include <net/route.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <unistd.h>

static double elapsed_us(uint64_t start, uint64_t end) {
  static mach_timebase_info_data_t tb = {0, 0};
  if (tb.denom == 0) {
    mach_timebase_info(&tb);
  }
  return (double)(end - start) * (double)tb.numer / (double)tb.denom / 1000.0;
}

static void probe_sandbox_status(void) {
  NSString *home = NSHomeDirectory();
  printf("sandbox.home\t%s\n", home.UTF8String);
  NSString *realHome = [NSString stringWithFormat:@"/Users/%s", getenv("USER") ?: ""];
  NSError *err = nil;
  NSArray *items = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:realHome error:&err];
  if (items) {
    printf("sandbox.real_home_list\tallowed\tcount=%lu\n", (unsigned long)items.count);
  } else {
    printf("sandbox.real_home_list\tdenied\tcode=%ld\t%s\n",
           (long)err.code, err.localizedDescription.UTF8String);
  }
}

static void probe_process_info(void) {
  NSProcessInfo *pi = [NSProcessInfo processInfo];
  const char *thermal = "unknown";
  switch (pi.thermalState) {
    case NSProcessInfoThermalStateNominal: thermal = "nominal"; break;
    case NSProcessInfoThermalStateFair: thermal = "fair"; break;
    case NSProcessInfoThermalStateSerious: thermal = "serious"; break;
    case NSProcessInfoThermalStateCritical: thermal = "critical"; break;
  }
  printf("thermal.state\t%s\n", thermal);
  printf("power.low_power_mode\t%s\n", pi.lowPowerModeEnabled ? "true" : "false");
}

static const char *ns_str(id obj) {
  return obj ? [[obj description] UTF8String] : "-";
}

static void probe_iops(void) {
  uint64_t t0 = mach_absolute_time();
  CFTypeRef info = IOPSCopyPowerSourcesInfo();
  uint64_t t1 = mach_absolute_time();
  if (!info) {
    printf("iops.info\tnull\tus=%.1f\n", elapsed_us(t0, t1));
    return;
  }
  CFArrayRef list = IOPSCopyPowerSourcesList(info);
  CFIndex count = list ? CFArrayGetCount(list) : 0;
  printf("iops.info\tok\tcount=%ld\tus=%.1f\n", (long)count, elapsed_us(t0, t1));
  for (CFIndex i = 0; i < count; i++) {
    CFDictionaryRef desc = IOPSGetPowerSourceDescription(info, CFArrayGetValueAtIndex(list, i));
    if (!desc) continue;
    NSDictionary *d = (__bridge NSDictionary *)desc;
    printf("iops.source[%ld]\ttype=%s\tstate=%s\tcur=%s\tmax=%s\tcharging=%s\tcharged=%s\ttte=%s\tttf=%s\n",
           (long)i,
           ns_str(d[@kIOPSTypeKey]),
           ns_str(d[@kIOPSPowerSourceStateKey]),
           ns_str(d[@kIOPSCurrentCapacityKey]),
           ns_str(d[@kIOPSMaxCapacityKey]),
           ns_str(d[@kIOPSIsChargingKey]),
           ns_str(d[@kIOPSIsChargedKey]),
           ns_str(d[@kIOPSTimeToEmptyKey]),
           ns_str(d[@kIOPSTimeToFullChargeKey]));
  }
  if (list) CFRelease(list);
  CFRelease(info);
}

static void probe_smart_battery_registry(void) {
  uint64_t t0 = mach_absolute_time();
  io_service_t service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
  if (service == IO_OBJECT_NULL) {
    uint64_t t1 = mach_absolute_time();
    printf("smartbattery.service\tnot_found\tus=%.1f\n", elapsed_us(t0, t1));
    return;
  }
  CFMutableDictionaryRef propsRef = NULL;
  kern_return_t kr = IORegistryEntryCreateCFProperties(
      service, &propsRef, kCFAllocatorDefault, 0);
  uint64_t t1 = mach_absolute_time();
  IOObjectRelease(service);
  if (kr != KERN_SUCCESS || !propsRef) {
    printf("smartbattery.props\tfailed\tkr=0x%x\tus=%.1f\n", kr, elapsed_us(t0, t1));
    return;
  }
  NSDictionary *p = CFBridgingRelease(propsRef);
  printf("smartbattery.props\tok\tkeys=%lu\tus=%.1f\n",
         (unsigned long)p.count, elapsed_us(t0, t1));
  NSArray<NSString *> *wanted = @[
    @"BatteryInstalled", @"ExternalConnected", @"IsCharging", @"FullyCharged",
    @"CurrentCapacity", @"MaxCapacity", @"AppleRawCurrentCapacity",
    @"AppleRawMaxCapacity", @"DesignCapacity", @"CycleCount",
    @"Voltage", @"Amperage", @"InstantAmperage", @"Temperature",
    @"TimeRemaining", @"AvgTimeToEmpty", @"AvgTimeToFull"
  ];
  for (NSString *k in wanted) {
    id v = p[k];
    if (v) {
      printf("smartbattery.key\t%s\t%s\n", k.UTF8String, [v description].UTF8String);
    }
  }
  NSDictionary *adapter = p[@"AdapterDetails"];
  if ([adapter isKindOfClass:[NSDictionary class]]) {
    printf("smartbattery.adapter\twatts=%s\tname=%s\n",
           ns_str(adapter[@"Watts"]),
           ns_str(adapter[@"Name"]));
  }
  NSNumber *volt = p[@"Voltage"];
  NSNumber *amp = p[@"InstantAmperage"] ?: p[@"Amperage"];
  if (volt && amp) {
    double watts = (volt.doubleValue * amp.doubleValue) / 1e6;
    printf("smartbattery.computed_watts\t%.2f\n", watts);
  }
  NSNumber *rawMax = p[@"AppleRawMaxCapacity"];
  NSNumber *design = p[@"DesignCapacity"];
  if (rawMax && design && design.doubleValue > 0) {
    printf("smartbattery.computed_health_pct\t%.1f\n",
           (rawMax.doubleValue / design.doubleValue) * 100.0);
  }
}

typedef struct {
  char name[IFNAMSIZ];
  unsigned int flags;
  unsigned char type;
  uint64_t ibytes;
  uint64_t obytes;
} IfCounter;

static int read_net_counters(IfCounter *out, int cap) {
  struct ifaddrs *ifap = NULL;
  if (getifaddrs(&ifap) != 0) return -1;
  int n = 0;
  for (struct ifaddrs *ifa = ifap; ifa != NULL; ifa = ifa->ifa_next) {
    if (!ifa->ifa_addr || ifa->ifa_addr->sa_family != AF_LINK || !ifa->ifa_data) continue;
    if (n >= cap) break;
    const struct if_data *data = (const struct if_data *)ifa->ifa_data;
    strlcpy(out[n].name, ifa->ifa_name, sizeof(out[n].name));
    out[n].flags = ifa->ifa_flags;
    out[n].type = data->ifi_type;
    out[n].ibytes = data->ifi_ibytes;
    out[n].obytes = data->ifi_obytes;
    n++;
  }
  freeifaddrs(ifap);
  return n;
}

static void probe_network(void) {
  IfCounter a[64], b[64];
  uint64_t t0 = mach_absolute_time();
  int na = read_net_counters(a, 64);
  uint64_t t1 = mach_absolute_time();
  if (na < 0) {
    printf("network.getifaddrs\tfailed\tus=%.1f\n", elapsed_us(t0, t1));
    return;
  }
  printf("network.getifaddrs\tok\tcount=%d\tus=%.1f\n", na, elapsed_us(t0, t1));
  usleep(500000);
  int nb = read_net_counters(b, 64);
  for (int i = 0; i < nb; i++) {
    int up = (b[i].flags & IFF_UP) && (b[i].flags & IFF_RUNNING);
    int loopback = (b[i].flags & IFF_LOOPBACK) != 0;
    if (!up || loopback) continue;
    uint64_t din = 0, dout = 0;
    for (int j = 0; j < na; j++) {
      if (strcmp(a[j].name, b[i].name) == 0) {
        din = (b[i].ibytes >= a[j].ibytes) ? (b[i].ibytes - a[j].ibytes) : 0;
        dout = (b[i].obytes >= a[j].obytes) ? (b[i].obytes - a[j].obytes) : 0;
        break;
      }
    }
    if (b[i].ibytes > 0 || b[i].obytes > 0) {
      printf("network.if\t%s\ttype=%u\tibytes=%llu\tobytes=%llu\tdin_500ms=%llu\tdout_500ms=%llu\n",
             b[i].name, b[i].type,
             (unsigned long long)b[i].ibytes, (unsigned long long)b[i].obytes,
             (unsigned long long)din, (unsigned long long)dout);
    }
  }
}

static void bench_costs(void) {
  const int iters = 50;
  uint64_t t0 = mach_absolute_time();
  for (int i = 0; i < iters; i++) {
    CFTypeRef info = IOPSCopyPowerSourcesInfo();
    if (info) CFRelease(info);
  }
  uint64_t t1 = mach_absolute_time();
  printf("cost.iops_avg_us\t%.1f\n", elapsed_us(t0, t1) / iters);

  t0 = mach_absolute_time();
  for (int i = 0; i < iters; i++) {
    io_service_t s = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"));
    if (s != IO_OBJECT_NULL) {
      CFMutableDictionaryRef d = NULL;
      if (IORegistryEntryCreateCFProperties(s, &d, kCFAllocatorDefault, 0) == KERN_SUCCESS && d) {
        CFRelease(d);
      }
      IOObjectRelease(s);
    }
  }
  t1 = mach_absolute_time();
  printf("cost.smartbattery_avg_us\t%.1f\n", elapsed_us(t0, t1) / iters);

  IfCounter tmp[64];
  t0 = mach_absolute_time();
  for (int i = 0; i < iters; i++) {
    (void)read_net_counters(tmp, 64);
  }
  t1 = mach_absolute_time();
  printf("cost.getifaddrs_avg_us\t%.1f\n", elapsed_us(t0, t1) / iters);
}

static void probe_iflist2_64bit(void) {
  int mib[6] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
  size_t len = 0;
  uint64_t t0 = mach_absolute_time();
  if (sysctl(mib, 6, NULL, &len, NULL, 0) != 0 || len == 0) {
    printf("network.iflist2\tfailed_size\terrno=%d\n", errno);
    return;
  }
  char *buf = malloc(len);
  if (!buf) return;
  if (sysctl(mib, 6, buf, &len, NULL, 0) != 0) {
    printf("network.iflist2\tfailed_read\terrno=%d\n", errno);
    free(buf);
    return;
  }
  uint64_t t1 = mach_absolute_time();
  int count = 0;
  for (char *next = buf; next < buf + len; ) {
    struct if_msghdr *ifm = (struct if_msghdr *)next;
    if (ifm->ifm_msglen == 0) break;
    next += ifm->ifm_msglen;
    if (ifm->ifm_type == RTM_IFINFO2) {
      struct if_msghdr2 *if2 = (struct if_msghdr2 *)ifm;
      struct sockaddr_dl *sdl = (struct sockaddr_dl *)(if2 + 1);
      char name[IFNAMSIZ] = {0};
      size_t nlen = sdl->sdl_nlen < IFNAMSIZ - 1 ? sdl->sdl_nlen : IFNAMSIZ - 1;
      memcpy(name, sdl->sdl_data, nlen);
      count++;
      if (strncmp(name, "en", 2) == 0 && (if2->ifm_flags & IFF_UP) && (if2->ifm_flags & IFF_RUNNING)) {
        printf("network.iflist2.en\t%s\tibytes64=%llu\tobytes64=%llu\n",
               name,
               (unsigned long long)if2->ifm_data.ifi_ibytes,
               (unsigned long long)if2->ifm_data.ifi_obytes);
      }
    }
  }
  printf("network.iflist2\tok\tcount=%d\tus=%.1f\n", count, elapsed_us(t0, t1));
  free(buf);
}

int main(void) {
  @autoreleasepool {
    probe_sandbox_status();
    probe_process_info();
    probe_iops();
    probe_smart_battery_registry();
    probe_network();
    probe_iflist2_64bit();
    bench_costs();
  }
  return 0;
}
