// TaskFootprintBridge.h: reads a same-user process's physical footprint
// via public Mach APIs (`task_name_for_pid` + `task_info(TASK_VM_INFO)`).
// Measured December 30, 2026 inside a shipping App Sandbox bundle:
// succeeds for 948 of 949 same-user processes (SANDBOX_NOTES.md).
// Wrapping the call in C avoids Swift 6 strict-concurrency diagnostics on
// the `mach_task_self_` global and guarantees the task name port is always
// deallocated before returning.
#ifndef TASK_FOOTPRINT_BRIDGE_H
#define TASK_FOOTPRINT_BRIDGE_H

#include <mach/mach.h>
#include <stdbool.h>
#include <stdint.h>

static inline bool HeadroomReadTaskPhysicalFootprint(int32_t pid, uint64_t *footprint) {
  task_name_t taskName = MACH_PORT_NULL;
  kern_return_t kr = task_name_for_pid(mach_task_self(), pid, &taskName);
  if (kr != KERN_SUCCESS || taskName == MACH_PORT_NULL) {
    return false;
  }
  task_vm_info_data_t info;
  mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
  kr = task_info(taskName, TASK_VM_INFO, (task_info_t)&info, &count);
  mach_port_deallocate(mach_task_self(), taskName);
  if (kr != KERN_SUCCESS) {
    return false;
  }
  *footprint = info.phys_footprint;
  return true;
}

#endif
