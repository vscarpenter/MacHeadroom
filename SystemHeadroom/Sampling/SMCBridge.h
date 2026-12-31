// SMCBridge.h: the AppleSMC user client's one struct call, for reading
// the chip's temperature keys. The interface is undocumented. The layout
// below is the one every open-source SMC reader declares, and the probe
// in Evidence/temperature-spike/ ran it on an M4 Pro on December 20, 2026.
//
// Calling HeadroomSMCOpen opens a user client. The App Sandbox denies
// it with kIOReturnNotPermitted (SANDBOX_NOTES.md, December 20, 2026),
// so this header is compile-gated behind DIRECT_SMC_TEMPERATURE (set in
// Configuration/Direct.xcconfig) and absent from Mac App Store binaries.
#ifndef SMC_BRIDGE_H
#define SMC_BRIDGE_H

#ifdef DIRECT_SMC_TEMPERATURE

#include <IOKit/IOKitLib.h>
#include <mach/mach.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

typedef struct {
  uint8_t major, minor, build, reserved;
  uint16_t release;
} HeadroomSMCVersion;

typedef struct {
  uint16_t version, length;
  uint32_t cpuPLimit, gpuPLimit, memPLimit;
} HeadroomSMCPLimitData;

typedef struct {
  uint32_t dataSize;
  uint32_t dataType;
  uint8_t dataAttributes;
} HeadroomSMCKeyInfoData;

typedef struct {
  uint32_t key;
  HeadroomSMCVersion vers;
  HeadroomSMCPLimitData pLimitData;
  HeadroomSMCKeyInfoData keyInfo;
  uint8_t result;
  uint8_t status;
  uint8_t data8;
  uint32_t data32;
  uint8_t bytes[32];
} HeadroomSMCParam;

// The layout is the ABI. A size change means a field moved.
_Static_assert(sizeof(HeadroomSMCParam) == 80, "HeadroomSMCParam must match AppleSMC");

enum {
  kHeadroomSMCSelector = 2,
  kHeadroomSMCReadBytes = 5,
  kHeadroomSMCReadKeyAtIndex = 8,
  kHeadroomSMCReadKeyInfo = 9,
};

// Opens the SMC. On failure `connection` is left untouched and the IOKit
// error is returned.
static inline kern_return_t HeadroomSMCOpen(io_connect_t *connection) {
  io_service_t service =
    IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
  if (service == IO_OBJECT_NULL) {
    return kIOReturnNotFound;
  }
  io_connect_t opened = IO_OBJECT_NULL;
  kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &opened);
  IOObjectRelease(service);
  if (result == KERN_SUCCESS) {
    *connection = opened;
  }
  return result;
}

static inline void HeadroomSMCClose(io_connect_t connection) {
  if (connection != IO_OBJECT_NULL) {
    IOServiceClose(connection);
  }
}

// One round trip. False when the call fails or the SMC reports an error,
// such as an unknown key.
static inline bool HeadroomSMCCall(
  io_connect_t connection, HeadroomSMCParam *input, HeadroomSMCParam *output
) {
  size_t outputSize = sizeof(HeadroomSMCParam);
  kern_return_t result = IOConnectCallStructMethod(
    connection, kHeadroomSMCSelector, input, sizeof(HeadroomSMCParam), output, &outputSize);
  return result == KERN_SUCCESS && output->result == 0;
}

// `type` is a four-character code such as 'flt '.
static inline bool HeadroomSMCKeyInfo(
  io_connect_t connection, uint32_t key, uint32_t *type, uint32_t *size
) {
  HeadroomSMCParam input;
  HeadroomSMCParam output;
  memset(&input, 0, sizeof(input));
  memset(&output, 0, sizeof(output));
  input.key = key;
  input.data8 = kHeadroomSMCReadKeyInfo;
  if (!HeadroomSMCCall(connection, &input, &output)) {
    return false;
  }
  *type = output.keyInfo.dataType;
  *size = output.keyInfo.dataSize;
  return true;
}

static inline bool HeadroomSMCReadBytes(
  io_connect_t connection, uint32_t key, uint32_t size, uint8_t bytes[32]
) {
  HeadroomSMCParam input;
  HeadroomSMCParam output;
  memset(&input, 0, sizeof(input));
  memset(&output, 0, sizeof(output));
  input.key = key;
  input.keyInfo.dataSize = size;
  input.data8 = kHeadroomSMCReadBytes;
  if (!HeadroomSMCCall(connection, &input, &output)) {
    return false;
  }
  memcpy(bytes, output.bytes, 32);
  return true;
}

// How many keys this SMC holds. The count is the big-endian value of
// the "#KEY" key.
static inline bool HeadroomSMCKeyCount(io_connect_t connection, uint32_t *count) {
  const uint32_t countKey = 0x234B4559;  // '#KEY'
  uint32_t type = 0;
  uint32_t size = 0;
  uint8_t bytes[32] = {0};
  if (!HeadroomSMCKeyInfo(connection, countKey, &type, &size) || size != 4
    || !HeadroomSMCReadBytes(connection, countKey, size, bytes)) {
    return false;
  }
  *count = ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16)
    | ((uint32_t)bytes[2] << 8) | (uint32_t)bytes[3];
  return true;
}

static inline bool HeadroomSMCKeyAtIndex(io_connect_t connection, uint32_t index, uint32_t *key) {
  HeadroomSMCParam input;
  HeadroomSMCParam output;
  memset(&input, 0, sizeof(input));
  memset(&output, 0, sizeof(output));
  input.data8 = kHeadroomSMCReadKeyAtIndex;
  input.data32 = index;
  if (!HeadroomSMCCall(connection, &input, &output)) {
    return false;
  }
  *key = output.key;
  return true;
}

// Reads a 'flt ' key: four bytes, a float in host byte order. The caller
// checks the key's type first.
static inline bool HeadroomSMCReadFloat(io_connect_t connection, uint32_t key, float *value) {
  uint8_t bytes[32] = {0};
  if (!HeadroomSMCReadBytes(connection, key, 4, bytes)) {
    return false;
  }
  memcpy(value, bytes, sizeof(float));
  return true;
}

#endif  // DIRECT_SMC_TEMPERATURE

#endif
