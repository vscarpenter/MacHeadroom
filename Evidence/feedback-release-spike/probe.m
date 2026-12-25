// Throwaway Phase 0 probe for the feedback release. It answers four
// questions with measurements: which calls return another process's
// memory inside the App Sandbox, how processes map to apps, which
// temperature sensors this Mac exposes, and what a sample costs.
//
// One binary, several subcommands, one fact per line. run.sh builds it
// and runs it unsandboxed and sandboxed. It belongs to no app target.
//
// NOT YET COMPILED: written December 10 and 11, 2026 in a Linux session
// with no macOS SDK. It passes a syntax-only check against hand-written
// stub headers, which is not a build. Expect a fix or two on the first one.
#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <IOKit/IOKitLib.h>
#import <dlfcn.h>
#import <errno.h>
#import <libproc.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <notify.h>
#import <pwd.h>
#import <stdarg.h>
#import <stdio.h>
#import <stdlib.h>
#import <string.h>
#import <sys/param.h>
#import <sys/proc_info.h>
#import <sys/resource.h>
#import <sys/sysctl.h>
#import <time.h>
#import <unistd.h>

static void out(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
static void out(NSString *format, ...) {
  va_list args;
  va_start(args, format);
  NSString *text = [[NSString alloc] initWithFormat:format arguments:args];
  va_end(args);
  printf("%s\n", text.UTF8String);
  fflush(stdout);
}

static uint64_t nowNanos(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// MARK: Process table

static struct kinfo_proc *copyProcessTable(size_t *countOut) {
  int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0};
  *countOut = 0;
  for (int attempt = 0; attempt < 3; attempt++) {
    size_t bytes = 0;
    if (sysctl(mib, 4, NULL, &bytes, NULL, 0) != 0) return NULL;
    bytes += 64 * sizeof(struct kinfo_proc);
    struct kinfo_proc *table = malloc(bytes);
    if (table == NULL) return NULL;
    if (sysctl(mib, 4, table, &bytes, NULL, 0) == 0) {
      *countOut = bytes / sizeof(struct kinfo_proc);
      return table;
    }
    int failure = errno;
    free(table);
    if (failure != ENOMEM) return NULL;
  }
  return NULL;
}

// One output field. A tab or a line break inside a name would shift
// the columns the analyzer reads, so they print as escapes.
static NSString *clean(NSString *text) {
  if (text == nil) return @"";
  text = [text stringByReplacingOccurrencesOfString:@"\t" withString:@"\\t"];
  text = [text stringByReplacingOccurrencesOfString:@"\r" withString:@"\\r"];
  return [text stringByReplacingOccurrencesOfString:@"\n" withString:@"\\n"];
}

// A C string from the kernel, decoded as UTF-8. NSString's %s would
// decode it in the system encoding and garble any accented name. A name
// cut mid-character at 16 bytes isn't valid UTF-8, so Latin-1 is the
// fallback.
static NSString *field(const char *bytes) {
  NSString *text = [NSString stringWithUTF8String:bytes]
    ?: [NSString stringWithCString:bytes encoding:NSISOLatin1StringEncoding];
  return clean(text);
}

static NSString *commandName(const struct kinfo_proc *process) {
  char name[MAXCOMLEN + 1];
  memcpy(name, process->kp_proc.p_comm, MAXCOMLEN);
  name[MAXCOMLEN] = 0;
  return field(name);
}

// MARK: Tally

static NSMutableDictionary<NSString *, NSCountedSet *> *gTally;
static NSMutableArray<NSString *> *gTallyOrder;

static void tally(NSString *call, NSString *result) {
  if (gTally == nil) {
    gTally = [NSMutableDictionary dictionary];
    gTallyOrder = [NSMutableArray array];
  }
  if (gTally[call] == nil) {
    gTally[call] = [NSCountedSet set];
    [gTallyOrder addObject:call];
  }
  [gTally[call] addObject:result];
}

static NSString *errnoName(int code) {
  switch (code) {
    case 0: return @"OK";
    case EPERM: return @"EPERM";
    case ESRCH: return @"ESRCH";
    case EINVAL: return @"EINVAL";
    case EACCES: return @"EACCES";
    case ENOMEM: return @"ENOMEM";
    case ENOENT: return @"ENOENT";
    case ENOTSUP: return @"ENOTSUP";
    case ENOSYS: return @"ENOSYS";
    default: return [NSString stringWithFormat:@"errno%d", code];
  }
}

static NSString *machName(kern_return_t code) {
  if (code == KERN_SUCCESS) return @"OK";
  return [NSString stringWithFormat:@"kr%d(%s)", code, mach_error_string(code)];
}

static void printTally(void) {
  for (NSString *call in gTallyOrder) {
    NSCountedSet *results = gTally[call];
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    NSArray *sorted = [results.allObjects sortedArrayUsingSelector:@selector(compare:)];
    for (NSString *result in sorted) {
      [parts addObject:[NSString stringWithFormat:@"%@=%lu", result,
                          (unsigned long)[results countForObject:result]]];
    }
    out(@"matrix\t%@\t%@", call, [parts componentsJoinedByString:@" "]);
  }
}

// MARK: Memory reads

// Every rusage flavor starts with the v0 fields, so the footprint sits
// at the same offset whichever flavor the kernel accepted.
static uint64_t footprintViaRusage(pid_t pid, int flavor, int *errorOut) {
  union { struct rusage_info_v0 v0; uint8_t bytes[4096]; } buffer;
  memset(&buffer, 0, sizeof buffer);
  errno = 0;
  int result = proc_pid_rusage(pid, flavor, (rusage_info_t *)&buffer);
  *errorOut = result == 0 ? 0 : errno;
  if (result != 0) return 0;
  return buffer.v0.ri_phys_footprint;
}

typedef kern_return_t (*PortForPidFn)(mach_port_name_t, int, mach_port_name_t *);

// Asks for a task port of some flavor, then asks that port for
// TASK_VM_INFO. Records both steps when a label is given.
// task_name_for_pid and task_for_pid are Mach traps and return a
// kern_return_t. task_inspect_for_pid and task_read_for_pid are BSD
// system calls: they return -1 and leave the reason in errno.
static uint64_t footprintViaPort(NSString *label, PortForPidFn portForPid, pid_t pid, BOOL setsErrno) {
  if (portForPid == NULL) {
    if (label) tally([label stringByAppendingString:@" (get port)"], @"SYMBOL_MISSING");
    return 0;
  }
  mach_port_name_t port = MACH_PORT_NULL;
  errno = 0;
  kern_return_t result = portForPid(mach_task_self(), pid, &port);
  if (label) {
    NSString *outcome = machName(result);
    if (setsErrno && result != 0) {
      outcome = errno != 0 ? errnoName(errno) : [NSString stringWithFormat:@"returned %d, errno unset", result];
    }
    tally([label stringByAppendingString:@" (get port)"], outcome);
  }
  if (result != KERN_SUCCESS || port == MACH_PORT_NULL) return 0;

  task_vm_info_data_t info;
  memset(&info, 0, sizeof info);
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  result = task_info(port, TASK_VM_INFO, (task_info_t)&info, &count);
  if (label) tally([label stringByAppendingString:@" then task_info(TASK_VM_INFO)"], machName(result));
  mach_port_deallocate(mach_task_self(), port);
  return result == KERN_SUCCESS ? info.phys_footprint : 0;
}

static int64_t residentBytes(pid_t pid) {
  struct proc_taskinfo info;
  int bytes = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, sizeof info);
  return bytes == (int)sizeof info ? (int64_t)info.pti_resident_size : -1;
}

// xnu-only: the flavor number and layout are not in the public SDK.
// Probed to learn whether the sandbox would even allow it.
#define PROBE_PROC_PIDCOALITIONINFO 20
struct ProbeCoalitionInfo {
  uint64_t coalitionID[2];  // resource, jetsam
  uint64_t reserved1;
  uint64_t reserved2;
  uint64_t reserved3;
};

// Index 0 is the resource coalition and index 1 is the jetsam coalition.
// xnu's coalitions.md says an app extension gets its own resource
// coalition and shares its host's jetsam coalition.
static int64_t coalitionID(pid_t pid, int index, int *errorOut) {
  struct ProbeCoalitionInfo info;
  memset(&info, 0, sizeof info);
  errno = 0;
  int bytes = proc_pidinfo(pid, PROBE_PROC_PIDCOALITIONINFO, 0, &info, sizeof info);
  if (errorOut) *errorOut = bytes == (int)sizeof info ? 0 : (errno ? errno : EINVAL);
  return bytes == (int)sizeof info ? (int64_t)info.coalitionID[index] : -1;
}

static int64_t resourceCoalition(pid_t pid, int *errorOut) {
  return coalitionID(pid, 0, errorOut);
}

// Undeclared: the kernel's own sum of footprint over a resource
// coalition (an app plus the helpers launched for it). The field sits at
// byte 320 of struct coalition_resource_usage from macOS 15 on; older
// kernels leave the zeroed buffer untouched there.
typedef int (*CoalitionUsageFn)(uint64_t, void *, size_t);
static int64_t coalitionFootprint(uint64_t identifier, int *errorOut) {
  CoalitionUsageFn usage = (CoalitionUsageFn)dlsym(RTLD_DEFAULT, "coalition_info_resource_usage");
  if (usage == NULL) { *errorOut = ENOSYS; return -1; }
  uint8_t buffer[1024];
  memset(buffer, 0, sizeof buffer);
  errno = 0;
  if (usage(identifier, buffer, sizeof buffer) != 0) { *errorOut = errno ? errno : EINVAL; return -1; }
  *errorOut = 0;
  uint64_t footprint = 0;
  memcpy(&footprint, buffer + 320, sizeof footprint);
  return (int64_t)footprint;
}

// Undeclared: the ledger() system call, which has no uid test in the
// open source kernel. Probed to learn whether an unsandboxed build could
// read root-owned processes. Layouts copied from xnu's osfmk/kern/ledger.h.
struct ProbeLedgerInfo { char name[32]; int64_t identifier; int64_t entries; };
struct ProbeLedgerTemplate { char name[32]; char group[32]; char units[32]; };
struct ProbeLedgerEntry {
  int64_t balance, credit, debit;
  uint64_t limit, refillPeriod, lastRefill;
};
typedef int (*LedgerFn)(int, caddr_t, caddr_t, caddr_t);

static int64_t footprintViaLedger(pid_t pid, int *errorOut) {
  static int footprintIndex = -2;  // -2 not looked up yet, -1 unavailable
  LedgerFn ledgerCall = (LedgerFn)dlsym(RTLD_DEFAULT, "ledger");
  if (ledgerCall == NULL) { *errorOut = ENOSYS; return -1; }
  if (footprintIndex == -2) {
    footprintIndex = -1;
    int64_t count = 512;
    struct ProbeLedgerTemplate *templates = calloc((size_t)count, sizeof *templates);
    if (templates && ledgerCall(2, (caddr_t)templates, (caddr_t)&count, NULL) == 0) {
      for (int64_t index = 0; index < count && index < 512; index++) {
        if (strncmp(templates[index].name, "phys_footprint", 32) == 0) footprintIndex = (int)index;
      }
    }
    free(templates);
  }
  if (footprintIndex < 0) { *errorOut = ENOTSUP; return -1; }
  int64_t count = 512;
  struct ProbeLedgerEntry *entries = calloc((size_t)count, sizeof *entries);
  if (entries == NULL) { *errorOut = ENOMEM; return -1; }
  errno = 0;
  int result = ledgerCall(1, (caddr_t)(intptr_t)pid, (caddr_t)entries, (caddr_t)&count);
  int64_t balance = -1;
  if (result == 0 && footprintIndex < count) {
    balance = entries[footprintIndex].balance;
    *errorOut = 0;
  } else {
    *errorOut = errno ? errno : EINVAL;
  }
  free(entries);
  return balance;
}

typedef pid_t (*ResponsibleFn)(pid_t);
static ResponsibleFn responsibleFn(void) {
  return (ResponsibleFn)dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
}

// MARK: matrix

static void probeSandboxProof(void) {
  out(@"# pid=%d sandboxContainerEnv=%s", getpid(), getenv("APP_SANDBOX_CONTAINER_ID") ?: "(unset)");
  out(@"# NSHomeDirectory=%@", NSHomeDirectory());
  struct passwd *account = getpwuid(getuid());
  NSString *realHome = account && account->pw_dir ? @(account->pw_dir) : @"";
  NSError *listError = nil;
  NSArray *items = [NSFileManager.defaultManager contentsOfDirectoryAtPath:realHome error:&listError];
  out(@"# realHomeListing=%@", items ? [NSString stringWithFormat:@"%lu items", (unsigned long)items.count]
                                     : [NSString stringWithFormat:@"denied (%@)", listError.localizedDescription]);
  NSOperatingSystemVersion version = NSProcessInfo.processInfo.operatingSystemVersion;
  char model[64] = {0};
  size_t modelSize = sizeof model - 1;
  sysctlbyname("hw.model", model, &modelSize, NULL, 0);
  char build[32] = {0};
  size_t buildSize = sizeof build - 1;
  sysctlbyname("kern.osversion", build, &buildSize, NULL, 0);
  out(@"# macOS=%ld.%ld.%ld build=%s model=%s", (long)version.majorVersion,
    (long)version.minorVersion, (long)version.patchVersion, build, model);
}

static void probeMatrix(void) {
  out(@"## matrix: calls against every non-self same-user process");
  size_t count = 0;
  struct kinfo_proc *table = copyProcessTable(&count);
  if (table == NULL) { out(@"matrix\tprocess table\tFAILED errno=%d", errno); return; }

  uid_t ownUID = geteuid();
  pid_t ownPID = getpid();
  PortForPidFn inspectForPid = (PortForPidFn)dlsym(RTLD_DEFAULT, "task_inspect_for_pid");
  PortForPidFn readForPid = (PortForPidFn)dlsym(RTLD_DEFAULT, "task_read_for_pid");
  ResponsibleFn responsible = responsibleFn();
  int targets = 0;

  for (size_t index = 0; index < count; index++) {
    pid_t pid = table[index].kp_proc.p_pid;
    if (pid <= 0 || pid == ownPID || table[index].kp_eproc.e_ucred.cr_uid != ownUID) continue;
    targets++;

    struct proc_taskinfo taskInfo;
    errno = 0;
    int bytes = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, sizeof taskInfo);
    tally(@"proc_pidinfo(PROC_PIDTASKINFO)", bytes == (int)sizeof taskInfo ? @"OK" : errnoName(errno));

    struct proc_bsdinfo bsdInfo;
    errno = 0;
    bytes = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsdInfo, sizeof bsdInfo);
    tally(@"proc_pidinfo(PROC_PIDTBSDINFO)", bytes == (int)sizeof bsdInfo ? @"OK" : errnoName(errno));

    struct proc_taskallinfo allInfo;
    errno = 0;
    bytes = proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &allInfo, sizeof allInfo);
    tally(@"proc_pidinfo(PROC_PIDTASKALLINFO)", bytes == (int)sizeof allInfo ? @"OK" : errnoName(errno));

    struct proc_regioninfo regionInfo;
    errno = 0;
    bytes = proc_pidinfo(pid, PROC_PIDREGIONINFO, 0, &regionInfo, sizeof regionInfo);
    tally(@"proc_pidinfo(PROC_PIDREGIONINFO)", bytes == (int)sizeof regionInfo ? @"OK" : errnoName(errno));

    char path[PROC_PIDPATHINFO_MAXSIZE];
    errno = 0;
    tally(@"proc_pidpath", proc_pidpath(pid, path, sizeof path) > 0 ? @"OK" : errnoName(errno));

    char name[2 * MAXCOMLEN + 1];
    errno = 0;
    tally(@"proc_name", proc_name(pid, name, sizeof name) > 0 ? @"OK" : errnoName(errno));

    int argsMIB[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    size_t argsSize = 0;
    errno = 0;
    NSString *argsResult = @"OK";
    if (sysctl(argsMIB, 3, NULL, &argsSize, NULL, 0) != 0) {
      argsResult = errnoName(errno);
    } else {
      // The kernel answers the size question before it checks whether
      // the caller may read the arguments, so only a real read counts.
      char *args = malloc(argsSize ? argsSize : 1);
      errno = 0;
      if (args == NULL) argsResult = @"ENOMEM";
      else if (sysctl(argsMIB, 3, args, &argsSize, NULL, 0) != 0) argsResult = errnoName(errno);
      else if (argsSize <= sizeof(int)) argsResult = @"EMPTY";
      free(args);
    }
    tally(@"sysctl(KERN_PROCARGS2) read", argsResult);

    for (int flavor = 0; flavor <= 6; flavor++) {
      int failure = 0;
      footprintViaRusage(pid, flavor, &failure);
      tally([NSString stringWithFormat:@"proc_pid_rusage(RUSAGE_INFO_V%d)", flavor], errnoName(failure));
    }

    footprintViaPort(@"task_name_for_pid", task_name_for_pid, pid, NO);
    footprintViaPort(@"task_inspect_for_pid", inspectForPid, pid, YES);
    footprintViaPort(@"task_read_for_pid", readForPid, pid, YES);
    footprintViaPort(@"task_for_pid", task_for_pid, pid, NO);

    int coalitionError = 0;
    resourceCoalition(pid, &coalitionError);
    tally(@"proc_pidinfo(flavor 20, coalition; xnu-only)", errnoName(coalitionError));

    if (coalitionError == 0) {
      int usageError = 0;
      int64_t sum = coalitionFootprint((uint64_t)resourceCoalition(pid, NULL), &usageError);
      tally(@"coalition_info_resource_usage (undeclared), footprint field",
        usageError != 0 ? errnoName(usageError) : (sum > 0 ? @"OK" : @"ZERO"));
    }
    int ledgerError = 0;
    footprintViaLedger(pid, &ledgerError);
    tally(@"ledger(LEDGER_ENTRY_INFO) (undeclared)", errnoName(ledgerError));

    if (responsible == NULL) {
      tally(@"responsibility_get_pid_responsible_for_pid (undeclared)", @"SYMBOL_MISSING");
    } else {
      errno = 0;
      pid_t owner = responsible(pid);
      tally(@"responsibility_get_pid_responsible_for_pid (undeclared)",
        owner > 0 ? @"OK" : errnoName(errno ? errno : EINVAL));
    }
  }
  out(@"matrix\ttargets\t%d", targets);
  printTally();

  // Routes the open source kernel does not gate by uid. One line each,
  // counted over root-owned and other-user processes.
  int others = 0, ledgerWorked = 0, coalitionWorked = 0, pathWorked = 0, nameWorked = 0;
  for (size_t index = 0; index < count; index++) {
    pid_t pid = table[index].kp_proc.p_pid;
    if (pid <= 0 || table[index].kp_eproc.e_ucred.cr_uid == ownUID) continue;
    others++;
    int failure = 0;
    if (footprintViaLedger(pid, &failure) > 0) ledgerWorked++;
    int64_t coalition = resourceCoalition(pid, &failure);
    if (coalition > 0 && coalitionFootprint((uint64_t)coalition, &failure) > 0) coalitionWorked++;
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, path, sizeof path) > 0) pathWorked++;
    if (footprintViaPort(nil, task_name_for_pid, pid, NO) > 0) nameWorked++;
  }
  free(table);
  out(@"matrix\tother-uid targets\t%d", others);
  out(@"matrix\tother-uid ledger footprint\t%d", ledgerWorked);
  out(@"matrix\tother-uid coalition footprint\t%d", coalitionWorked);
  out(@"matrix\tother-uid proc_pidpath\t%d", pathWorked);
  out(@"matrix\tother-uid task name port footprint\t%d", nameWorked);

  int selfError = 0;
  uint64_t selfFootprint = footprintViaRusage(ownPID, RUSAGE_INFO_V2, &selfError);
  out(@"matrix\tself proc_pid_rusage(RUSAGE_INFO_V2)\t%@ footprint=%llu", errnoName(selfError), selfFootprint);

  // Where more than one route works, the values should agree.
  out(@"## matrix samples: one line per named app, bytes by route (0 or -1 = route failed)");
  for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
    if (app.activationPolicy != NSApplicationActivationPolicyRegular) continue;
    pid_t pid = app.processIdentifier;
    if (pid <= 0 || pid == ownPID) continue;
    int failure = 0;
    int64_t coalition = resourceCoalition(pid, &failure);
    out(@"sample\t%@\tpid=%d\trss=%lld\trusageV2=%llu\ttaskName=%llu\ttaskInspect=%llu\ttaskRead=%llu"
         "\tledger=%lld\tcoalitionSum=%lld",
      clean(app.localizedName), pid, residentBytes(pid), footprintViaRusage(pid, RUSAGE_INFO_V2, &failure),
      footprintViaPort(nil, task_name_for_pid, pid, NO), footprintViaPort(nil, inspectForPid, pid, YES),
      footprintViaPort(nil, readForPid, pid, YES), footprintViaLedger(pid, &failure),
      coalition > 0 ? coalitionFootprint((uint64_t)coalition, &failure) : -1);
  }
}

// MARK: table and apps

static void probeTable(void) {
  size_t count = 0;
  struct kinfo_proc *table = copyProcessTable(&count);
  if (table == NULL) { out(@"table FAILED errno=%d", errno); return; }
  ResponsibleFn responsible = responsibleFn();
  out(@"#cols\tpid\tppid\tuid\tcomm\tname32\tresponsible\tcoalition\trss\tfootprint\tstart\tpath");
  out(@"#route\tpid\trusageV2\ttaskNamePort\tledger");
  out(@"#coalition\tid\tfootprintSum\tresult");
  out(@"#jetsam\tpid\tjetsamCoalition");
  for (size_t index = 0; index < count; index++) {
    pid_t pid = table[index].kp_proc.p_pid;
    if (pid <= 0) continue;

    char name[2 * MAXCOMLEN + 1] = {0};
    proc_name(pid, name, sizeof name);
    char path[PROC_PIDPATHINFO_MAXSIZE] = {0};
    proc_pidpath(pid, path, sizeof path);

    int failure = 0;
    uint64_t footprint = footprintViaRusage(pid, RUSAGE_INFO_V2, &failure);
    long long footprintValue = failure == 0 ? (long long)footprint : -1;
    if (footprintValue < 0) {
      uint64_t viaName = footprintViaPort(nil, task_name_for_pid, pid, NO);
      if (viaName > 0) footprintValue = (long long)viaName;
    }

    out(@"row\t%d\t%d\t%u\t%@\t%@\t%d\t%lld\t%lld\t%lld\t%ld.%06d\t%@", pid,
      table[index].kp_eproc.e_ppid, table[index].kp_eproc.e_ucred.cr_uid,
      commandName(&table[index]), field(name), responsible ? responsible(pid) : -1,
      resourceCoalition(pid, NULL), residentBytes(pid), footprintValue,
      (long)table[index].kp_proc.p_starttime.tv_sec, (int)table[index].kp_proc.p_starttime.tv_usec,
      field(path));

    int routeError = 0;
    uint64_t viaRusage = footprintViaRusage(pid, RUSAGE_INFO_V2, &routeError);
    long long rusageValue = routeError == 0 ? (long long)viaRusage : -1;
    uint64_t viaName = footprintViaPort(nil, task_name_for_pid, pid, NO);
    out(@"route\t%d\t%lld\t%lld\t%lld", pid, rusageValue, viaName > 0 ? (long long)viaName : -1,
      footprintViaLedger(pid, &routeError));
    out(@"jetsam\t%d\t%lld", pid, coalitionID(pid, 1, NULL));
  }

  NSMutableSet<NSNumber *> *coalitions = [NSMutableSet set];
  for (size_t index = 0; index < count; index++) {
    int64_t coalition = resourceCoalition(table[index].kp_proc.p_pid, NULL);
    if (coalition > 0) [coalitions addObject:@(coalition)];
  }
  for (NSNumber *coalition in coalitions) {
    int failure = 0;
    int64_t sum = coalitionFootprint(coalition.unsignedLongLongValue, &failure);
    out(@"coalition\t%@\t%lld\t%@", coalition, sum, errnoName(failure));
  }
  free(table);
}

static void probeApps(void) {
  out(@"#cols\tpid\tpolicy\tbundleID\tname\tbundlePath\texecutablePath");
  for (NSRunningApplication *app in NSWorkspace.sharedWorkspace.runningApplications) {
    out(@"app\t%d\t%ld\t%@\t%@\t%@\t%@", app.processIdentifier, (long)app.activationPolicy,
      clean(app.bundleIdentifier), clean(app.localizedName), clean(app.bundleURL.path),
      clean(app.executableURL.path));
  }
}

// MARK: sensors

typedef void *(*HIDCreateFn)(CFAllocatorRef);
typedef int (*HIDSetMatchingFn)(void *, CFDictionaryRef);
typedef CFArrayRef (*HIDCopyServicesFn)(void *);
typedef CFTypeRef (*HIDCopyPropertyFn)(void *, CFStringRef);
typedef void *(*HIDCopyEventFn)(void *, int64_t, int32_t, int64_t);
typedef double (*HIDFloatFn)(void *, int32_t);

static const int kProbeHIDTemperatureEvent = 15;

typedef struct {
  HIDCopyPropertyFn copyProperty;
  HIDCopyEventFn copyEvent;
  HIDFloatFn floatValue;
  void *client;
  CFArrayRef services;
} HIDSensors;

// Same private calls the November 13, 2026 spike used, resolved by name
// so this file compiles against the public SDK.
static BOOL openHIDSensors(HIDSensors *sensors, BOOL report) {
  memset(sensors, 0, sizeof *sensors);
  NSArray<NSString *> *names = @[
    @"IOHIDEventSystemClientCreate", @"IOHIDEventSystemClientSetMatching",
    @"IOHIDEventSystemClientCopyServices", @"IOHIDServiceClientCopyProperty",
    @"IOHIDServiceClientCopyEvent", @"IOHIDEventGetFloatValue",
  ];
  BOOL allPresent = YES;
  for (NSString *name in names) {
    BOOL present = dlsym(RTLD_DEFAULT, name.UTF8String) != NULL;
    if (report) out(@"hid.symbol\t%@\t%@", name, present ? @"resolves" : @"MISSING");
    allPresent = allPresent && present;
  }
  if (!allPresent) return NO;

  HIDCreateFn create = (HIDCreateFn)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCreate");
  HIDSetMatchingFn setMatching = (HIDSetMatchingFn)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientSetMatching");
  HIDCopyServicesFn copyServices = (HIDCopyServicesFn)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCopyServices");
  sensors->copyProperty = (HIDCopyPropertyFn)dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyProperty");
  sensors->copyEvent = (HIDCopyEventFn)dlsym(RTLD_DEFAULT, "IOHIDServiceClientCopyEvent");
  sensors->floatValue = (HIDFloatFn)dlsym(RTLD_DEFAULT, "IOHIDEventGetFloatValue");

  sensors->client = create(kCFAllocatorDefault);
  if (sensors->client == NULL) {
    if (report) out(@"hid.client\tNULL (denied or unsupported)");
    return NO;
  }
  NSDictionary *match = @{@"PrimaryUsagePage" : @(0xff00), @"PrimaryUsage" : @(5)};
  setMatching(sensors->client, (__bridge CFDictionaryRef)match);
  sensors->services = copyServices(sensors->client);
  return sensors->services != NULL;
}

static int readHIDSensors(const HIDSensors *sensors, BOOL print) {
  int withValue = 0;
  CFIndex count = CFArrayGetCount(sensors->services);
  for (CFIndex index = 0; index < count; index++) {
    void *service = (void *)CFArrayGetValueAtIndex(sensors->services, index);
    void *event = sensors->copyEvent(service, kProbeHIDTemperatureEvent, 0, 0);
    double celsius = 0;
    if (event != NULL) {
      celsius = sensors->floatValue(event, kProbeHIDTemperatureEvent << 16);
      CFRelease(event);
      withValue++;
    }
    if (!print) continue;
    NSString *name = CFBridgingRelease(sensors->copyProperty(service, CFSTR("Product")));
    id location = CFBridgingRelease(sensors->copyProperty(service, CFSTR("LocationID")));
    if (event != NULL) {
      out(@"hid.sensor\t%@\t%.2f\tlocation=%@", name ?: @"(no name)", celsius, location ?: @"-");
    } else {
      out(@"hid.sensor\t%@\tNO_EVENT\tlocation=%@", name ?: @"(no name)", location ?: @"-");
    }
  }
  return withValue;
}

// The public SDK declares a "simple" client and a usage test. If that
// client lists the temperature services, enumeration needs no undeclared
// call, and only the two calls that read a value stay undeclared.
// Returns Boolean, which is an unsigned char.
typedef unsigned char (*HIDConformsFn)(void *, uint32_t, uint32_t);

static void probeSimpleHIDClient(const HIDSensors *reference) {
  HIDCreateFn createSimple = (HIDCreateFn)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCreateSimpleClient");
  HIDCopyServicesFn copyServices = (HIDCopyServicesFn)dlsym(RTLD_DEFAULT, "IOHIDEventSystemClientCopyServices");
  HIDConformsFn conforms = (HIDConformsFn)dlsym(RTLD_DEFAULT, "IOHIDServiceClientConformsTo");
  if (createSimple == NULL || copyServices == NULL || conforms == NULL) {
    out(@"hid.simple\tSYMBOL_MISSING");
    return;
  }
  void *client = createSimple(kCFAllocatorDefault);
  if (client == NULL) {
    out(@"hid.simple\tclient NULL (denied or unsupported)");
    return;
  }
  CFArrayRef services = copyServices(client);
  CFIndex total = services != NULL ? CFArrayGetCount(services) : 0;
  int temperature = 0, withValue = 0;
  for (CFIndex index = 0; index < total; index++) {
    void *service = (void *)CFArrayGetValueAtIndex(services, index);
    if (!conforms(service, 0xff00, 5)) continue;
    temperature++;
    if (reference->copyEvent == NULL) continue;
    void *event = reference->copyEvent(service, kProbeHIDTemperatureEvent, 0, 0);
    if (event != NULL) {
      withValue++;
      CFRelease(event);
    }
  }
  out(@"hid.simple\tservices=%ld\ttemperature services=%d\twith a reading=%d",
    (long)total, temperature, withValue);
  if (services != NULL) CFRelease(services);
  CFRelease(client);
}

// The AppleSMC user client. The struct is the 80-byte layout every
// open source SMC reader uses. It is undocumented, and opening the
// client is what the sandbox should deny.
typedef struct { uint8_t major, minor, build, reserved; uint16_t release; } SMCVersion;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } SMCLimitData;
typedef struct { uint32_t dataSize; uint32_t dataType; uint8_t dataAttributes; } SMCKeyInfo;
typedef struct {
  uint32_t key;
  SMCVersion version;
  SMCLimitData limitData;
  SMCKeyInfo keyInfo;
  uint8_t result;
  uint8_t status;
  uint8_t data8;
  uint32_t data32;
  uint8_t bytes[32];
} SMCParam;
_Static_assert(sizeof(SMCParam) == 80, "SMCParam must match the 80-byte kernel layout");

enum { kSMCUserClientCall = 2, kSMCReadBytes = 5, kSMCKeyAtIndex = 8, kSMCKeyInfoCommand = 9 };

static uint32_t fourCC(const char *text) {
  return ((uint32_t)(uint8_t)text[0] << 24) | ((uint32_t)(uint8_t)text[1] << 16)
    | ((uint32_t)(uint8_t)text[2] << 8) | (uint32_t)(uint8_t)text[3];
}

static NSString *fourCCString(uint32_t code) {
  char text[5] = {(char)(code >> 24), (char)(code >> 16), (char)(code >> 8), (char)code, 0};
  return @(text) ?: @"????";
}

static kern_return_t smcCall(io_connect_t connection, SMCParam *input, SMCParam *output) {
  size_t outputSize = sizeof(SMCParam);
  memset(output, 0, sizeof *output);
  return IOConnectCallStructMethod(connection, kSMCUserClientCall, input, sizeof(SMCParam), output, &outputSize);
}

static BOOL smcRead(io_connect_t connection, uint32_t key, SMCParam *value) {
  SMCParam input;
  memset(&input, 0, sizeof input);
  input.key = key;
  input.data8 = kSMCKeyInfoCommand;
  SMCParam info;
  if (smcCall(connection, &input, &info) != KERN_SUCCESS || info.result != 0) return NO;
  input.keyInfo.dataSize = info.keyInfo.dataSize;
  input.data8 = kSMCReadBytes;
  if (smcCall(connection, &input, value) != KERN_SUCCESS || value->result != 0) return NO;
  value->keyInfo = info.keyInfo;
  return YES;
}

static BOOL smcDecode(const SMCParam *value, double *celsius) {
  uint32_t type = value->keyInfo.dataType;
  if (type == fourCC("flt ") && value->keyInfo.dataSize == 4) {
    float number;
    memcpy(&number, value->bytes, sizeof number);
    *celsius = number;
    return YES;
  }
  if (type == fourCC("sp78") && value->keyInfo.dataSize == 2) {
    int16_t fixed = (int16_t)(((uint16_t)value->bytes[0] << 8) | value->bytes[1]);
    *celsius = fixed / 256.0;
    return YES;
  }
  return NO;
}

static io_connect_t openSMC(BOOL report) {
  io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
  if (service == IO_OBJECT_NULL) {
    if (report) out(@"smc.service\tNOT_FOUND");
    return IO_OBJECT_NULL;
  }
  io_connect_t connection = IO_OBJECT_NULL;
  kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
  IOObjectRelease(service);
  if (report) out(@"smc.open\tkr=0x%x (%s)", result, mach_error_string(result));
  return result == KERN_SUCCESS ? connection : IO_OBJECT_NULL;
}

// Returns the temperature keys so the cost pass can re-read them.
static NSArray<NSNumber *> *smcTemperatureKeys(io_connect_t connection, BOOL print) {
  NSMutableArray<NSNumber *> *keys = [NSMutableArray array];
  SMCParam countValue;
  if (!smcRead(connection, fourCC("#KEY"), &countValue)) {
    if (print) out(@"smc.keyCount\tUNREADABLE");
    return keys;
  }
  uint32_t total = ((uint32_t)countValue.bytes[0] << 24) | ((uint32_t)countValue.bytes[1] << 16)
    | ((uint32_t)countValue.bytes[2] << 8) | countValue.bytes[3];
  if (print) out(@"smc.keyCount\t%u", total);
  for (uint32_t index = 0; index < total; index++) {
    SMCParam input;
    memset(&input, 0, sizeof input);
    input.data8 = kSMCKeyAtIndex;
    input.data32 = index;
    SMCParam found;
    if (smcCall(connection, &input, &found) != KERN_SUCCESS || found.result != 0) continue;
    if ((found.key >> 24) != 'T') continue;
    SMCParam value;
    if (!smcRead(connection, found.key, &value)) continue;
    double celsius = 0;
    if (smcDecode(&value, &celsius)) {
      [keys addObject:@(found.key)];
      if (print) out(@"smc.key\t%@\t%.2f\ttype=%@", fourCCString(found.key), celsius,
        fourCCString(value.keyInfo.dataType));
    } else if (print) {
      out(@"smc.key\t%@\tUNDECODED\ttype=%@ size=%u", fourCCString(found.key),
        fourCCString(value.keyInfo.dataType), value.keyInfo.dataSize);
    }
  }
  return keys;
}

static void probeSensors(void) {
  out(@"## thermal state (public API)");
  out(@"thermal.state\t%ld\t(0 nominal, 1 fair, 2 serious, 3 critical)",
    (long)NSProcessInfo.processInfo.thermalState);
  int token = 0;
  uint64_t pressure = 0;
  if (notify_register_check("com.apple.system.thermalpressurelevel", &token) == NOTIFY_STATUS_OK) {
    uint32_t status = notify_get_state(token, &pressure);
    // An unreadable name also reads 0 with status 0, so a zero proves
    // nothing. Compare the bundles while the control reads 1 or more.
    out(@"thermal.notifyPressureLevel\t%llu\tstatus=%u\t(0 is also what an unreadable name returns)",
      pressure, status);
    notify_cancel(token);
  } else {
    out(@"thermal.notifyPressureLevel\tREGISTER_FAILED");
  }
  // A third public signal, which Chromium reads beside the thermal state.
  // Resolved by name so a missing header can't break the build.
  typedef kern_return_t (*CPUPowerStatusFn)(CFDictionaryRef *);
  CPUPowerStatusFn cpuPowerStatus = (CPUPowerStatusFn)dlsym(RTLD_DEFAULT, "IOPMCopyCPUPowerStatus");
  if (cpuPowerStatus == NULL) {
    out(@"thermal.cpuPowerStatus\tSYMBOL_MISSING");
  } else {
    CFDictionaryRef status = NULL;
    kern_return_t result = cpuPowerStatus(&status);
    NSDictionary *values = CFBridgingRelease(status);
    NSString *text = values == nil ? @"(none)"
      : [[NSString stringWithFormat:@"%@", values] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    out(@"thermal.cpuPowerStatus\tkr=0x%x\t%@", result, text);
  }

  out(@"## HID temperature sensors (undeclared calls)");
  HIDSensors sensors;
  if (openHIDSensors(&sensors, YES)) {
    out(@"hid.services\t%ld", (long)CFArrayGetCount(sensors.services));
    out(@"hid.sensorsWithValue\t%d", readHIDSensors(&sensors, YES));
  } else {
    out(@"hid.services\tUNAVAILABLE");
  }
  out(@"## HID temperature services through the SDK's simple client");
  probeSimpleHIDClient(&sensors);

  out(@"## SMC temperature keys (user client)");
  io_connect_t connection = openSMC(YES);
  if (connection != IO_OBJECT_NULL) {
    NSArray *keys = smcTemperatureKeys(connection, YES);
    out(@"smc.temperatureKeys\t%lu", (unsigned long)keys.count);
    IOServiceClose(connection);
  }
}

// MARK: cost

static void hostOnlySample(void) {
  static host_t host = MACH_PORT_NULL;
  if (host == MACH_PORT_NULL) host = mach_host_self();
  host_cpu_load_info_data_t load;
  mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
  host_statistics(host, HOST_CPU_LOAD_INFO, (host_info_t)&load, &count);
  vm_statistics64_data_t vm;
  count = HOST_VM_INFO64_COUNT;
  host_statistics64(host, HOST_VM_INFO64, (host_info64_t)&vm, &count);
  struct xsw_usage swap;
  size_t size = sizeof swap;
  sysctlbyname("vm.swapusage", &swap, &size, NULL, 0);
  int level = 0;
  size = sizeof level;
  sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, NULL, 0);
  (void)NSProcessInfo.processInfo.thermalState;
}

// mode 0: resident size only. 1: plus footprint by rusage. 2: plus
// footprint by task name port, the route that may work in the sandbox.
// A denied read returns faster than a real one, so each footprint sweep
// also reports how many reads succeeded.
static int gFootprintsRead;

static int processSweep(int mode) {
  size_t count = 0;
  struct kinfo_proc *table = copyProcessTable(&count);
  if (table == NULL) return 0;
  uid_t ownUID = geteuid();
  int read = 0, footprints = 0;
  for (size_t index = 0; index < count; index++) {
    if (table[index].kp_eproc.e_ucred.cr_uid != ownUID) continue;
    pid_t pid = table[index].kp_proc.p_pid;
    if (residentBytes(pid) < 0) continue;
    read++;
    if (mode == 1) {
      int failure = 0;
      footprintViaRusage(pid, RUSAGE_INFO_V2, &failure);
      if (failure == 0) footprints++;
    } else if (mode == 2) {
      if (footprintViaPort(nil, task_name_for_pid, pid, NO) > 0) footprints++;
    }
  }
  free(table);
  gFootprintsRead = footprints;
  return read;
}

static void reportCost(NSString *label, int iterations, void (^work)(void)) {
  work();  // warm up
  uint64_t start = nowNanos();
  for (int index = 0; index < iterations; index++) work();
  double micros = (double)(nowNanos() - start) / iterations / 1000.0;
  out(@"cost\t%@\t%.1f microseconds per pass\t(%d passes)", label, micros, iterations);
}

static void probeCost(void) {
  out(@"## cost: wall time per pass, single thread, this process");
  int failure = 0;
  uint64_t footprintBefore = footprintViaRusage(getpid(), RUSAGE_INFO_V2, &failure);

  reportCost(@"host-only sample (cpu ticks, vm stats, swap, pressure, thermal state)", 2000, ^{
    hostOnlySample();
  });

  // The kernel serves host_statistics from a cache once a third-party
  // process has called it a few times in one second, so the burst above
  // times the cached path. These passes are spaced out to time the real one.
  const int spacedPasses = 8;
  uint64_t spacedTotal = 0;
  for (int index = 0; index < spacedPasses; index++) {
    usleep(1100000);
    uint64_t passStart = nowNanos();
    hostOnlySample();
    spacedTotal += nowNanos() - passStart;
  }
  out(@"cost\thost-only sample, one pass every 1.1 seconds\t%.1f microseconds per pass\t(%d passes)",
    (double)spacedTotal / spacedPasses / 1000.0, spacedPasses);

  __block int processesRead = 0;
  reportCost(@"process sweep, resident size only", 100, ^{ processesRead = processSweep(0); });
  out(@"cost\tprocess sweep read\t%d same-user processes", processesRead);
  reportCost(@"process sweep, resident size plus footprint by rusage", 100, ^{ processSweep(1); });
  out(@"cost\tfootprints read by rusage in that sweep\t%d of %d", gFootprintsRead, processesRead);
  reportCost(@"process sweep, resident size plus footprint by task name port", 100, ^{ processSweep(2); });
  out(@"cost\tfootprints read by task name port in that sweep\t%d of %d", gFootprintsRead, processesRead);

  HIDSensors sensors;
  uint64_t openStart = nowNanos();
  BOOL opened = openHIDSensors(&sensors, NO);
  out(@"cost\tHID client open and match\t%.1f microseconds\t(once)", (nowNanos() - openStart) / 1000.0);
  if (opened) {
    const HIDSensors *borrowed = &sensors;
    reportCost(@"HID read of every temperature sensor", 200, ^{ readHIDSensors(borrowed, NO); });
  }
  // Released here so the footprint delta below isn't holding a live client.
  if (sensors.services != NULL) CFRelease(sensors.services);
  if (sensors.client != NULL) CFRelease(sensors.client);

  io_connect_t connection = openSMC(NO);
  if (connection != IO_OBJECT_NULL) {
    NSArray<NSNumber *> *keys = smcTemperatureKeys(connection, NO);
    reportCost([NSString stringWithFormat:@"SMC read of %lu temperature keys", (unsigned long)keys.count],
      200, ^{
        for (NSNumber *key in keys) {
          SMCParam value;
          smcRead(connection, key.unsignedIntValue, &value);
        }
      });
    IOServiceClose(connection);
  } else {
    out(@"cost\tSMC\tUNAVAILABLE");
  }

  uint64_t footprintAfter = footprintViaRusage(getpid(), RUSAGE_INFO_V2, &failure);
  out(@"cost\tprobe footprint before=%llu after=%llu delta=%lld", footprintBefore, footprintAfter,
    (long long)footprintAfter - (long long)footprintBefore);
}

// MARK: exec

// Can this process launch the oracle tools? top and ps are both setuid
// root, and the plan needs to know whether a sandboxed test host could
// run them. The answer is the exit status and the last line each prints.
static void probeExec(void) {
  out(@"## launching the oracle tools from this process");
  NSString *ownPID = [NSString stringWithFormat:@"%d", getpid()];
  NSArray<NSArray<NSString *> *> *commands = @[
    @[@"/usr/bin/top", @"-l", @"1", @"-pid", ownPID, @"-stats", @"pid,mem"],
    @[@"/bin/ps", @"-o", @"rss=", @"-p", ownPID],
  ];
  for (NSArray<NSString *> *command in commands) {
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:command[0]];
    task.arguments = [command subarrayWithRange:NSMakeRange(1, command.count - 1)];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = pipe;
    NSError *error = nil;
    if (![task launchAndReturnError:&error]) {
      out(@"exec\t%@\tLAUNCH_FAILED\t%@", command[0], error.localizedDescription);
      continue;
    }
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFileAndReturnError:NULL] ?: [NSData data];
    [task waitUntilExit];
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
    NSString *lastLine = @"";
    for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
      if (line.length > 0) lastLine = line;
    }
    out(@"exec\t%@\texit=%d\treason=%ld\tlast line: %@", command[0], task.terminationStatus,
      (long)task.terminationReason, lastLine);
  }
}

// MARK: watch

// xnu sets this bit in pbi_flags while App Nap suppresses a process. Its
// name, PROC_FLAG_SUPPRESSED, lives in a private header, so the value is
// copied here from bsd/sys/proc_info_private.h. Probe use only.
#define FB_PROC_FLAG_SUPPRESSED 0x800000u

// Average CPU, wakeups, and memory of another process over a window,
// plus how much of the window App Nap had it suppressed.
// Run it from the unsandboxed build: rusage is denied in the sandbox.
static void probeWatch(pid_t pid, int seconds) {
  mach_timebase_info_data_t timebase;
  mach_timebase_info(&timebase);
  struct proc_taskinfo before, after;
  struct rusage_info_v2 usageBefore, usageAfter;
  memset(&usageBefore, 0, sizeof usageBefore);
  memset(&usageAfter, 0, sizeof usageAfter);
  if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &before, sizeof before) != (int)sizeof before) {
    out(@"watch\tFAILED to read pid %d errno=%d", pid, errno);
    return;
  }
  int rusageBefore = proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&usageBefore);
  uint64_t start = nowNanos();
  int napChecks = 0, napped = 0;
  for (int second = 0; second < seconds; second++) {
    sleep(1);
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) == (int)sizeof info) {
      napChecks++;
      if (info.pbi_flags & FB_PROC_FLAG_SUPPRESSED) napped++;
    }
  }
  uint64_t wall = nowNanos() - start;
  if (proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &after, sizeof after) != (int)sizeof after) {
    out(@"watch\tpid %d exited during the window", pid);
    return;
  }
  int rusageAfter = proc_pid_rusage(pid, RUSAGE_INFO_V2, (rusage_info_t *)&usageAfter);

  uint64_t ticks = (after.pti_total_user + after.pti_total_system)
    - (before.pti_total_user + before.pti_total_system);
  double cpuNanos = (double)ticks * timebase.numer / timebase.denom;
  out(@"watch\tpid=%d\twindow=%.1fs", pid, wall / 1e9);
  out(@"watch\tcpu\t%.3f percent of one core, averaged over the window", cpuNanos / (double)wall * 100.0);
  out(@"watch\tresident\t%llu bytes", after.pti_resident_size);
  if (napChecks > 0) {
    out(@"watch\tapp nap\tsuppressed at %d of %d one-second checks (kernel flag 0x800000)", napped, napChecks);
  } else {
    out(@"watch\tapp nap\tUNAVAILABLE (proc_pidinfo returned no flags)");
  }
  if (rusageBefore == 0 && rusageAfter == 0) {
    double elapsed = wall / 1e9;
    uint64_t idle = usageAfter.ri_pkg_idle_wkups - usageBefore.ri_pkg_idle_wkups;
    uint64_t interrupt = usageAfter.ri_interrupt_wkups - usageBefore.ri_interrupt_wkups;
    out(@"watch\tfootprint\t%llu bytes", usageAfter.ri_phys_footprint);
    out(@"watch\tidle wakeups\t%.2f per second (the count top's IDLEW and POWER use)", idle / elapsed);
    out(@"watch\tinterrupt wakeups\t%.2f per second", interrupt / elapsed);
  } else {
    out(@"watch\tfootprint and wakeups\tUNAVAILABLE (rusage denied; run the unsandboxed build)");
  }
}

int main(int argc, const char *argv[]) {
  @autoreleasepool {
    NSString *command = argc > 1 ? @(argv[1]) : @"";
    if ([command isEqualToString:@"table"]) {
      probeSandboxProof();
      probeTable();
    } else if ([command isEqualToString:@"apps"]) {
      probeSandboxProof();
      probeApps();
    } else if ([command isEqualToString:@"matrix"]) {
      probeSandboxProof();
      probeMatrix();
    } else if ([command isEqualToString:@"sensors"]) {
      probeSandboxProof();
      probeSensors();
    } else if ([command isEqualToString:@"cost"]) {
      probeSandboxProof();
      probeCost();
    } else if ([command isEqualToString:@"exec"]) {
      probeSandboxProof();
      probeExec();
    } else if ([command isEqualToString:@"watch"] && argc > 3) {
      probeWatch(atoi(argv[2]), atoi(argv[3]));
    } else {
      out(@"usage: fbprobe matrix | table | apps | sensors | cost | exec | watch <pid> <seconds>");
      return 64;
    }
  }
  return 0;
}
