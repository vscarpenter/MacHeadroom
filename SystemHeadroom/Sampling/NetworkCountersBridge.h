// NetworkCountersBridge.h: reads 64-bit per-interface network byte counters
// via public `sysctl(CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0)` (`if_msghdr2`
// / `if_data64`). Unlike `getifaddrs()`'s 32-bit `if_data`, this avoids 4 GiB
// wraparound. Verified allowed across unsandboxed and shipping App Sandbox
// bundles on December 30, 2026 (SANDBOX_NOTES.md).
#ifndef NETWORK_COUNTERS_BRIDGE_H
#define NETWORK_COUNTERS_BRIDGE_H

#include <net/if.h>
#include <net/if_dl.h>
#include <net/route.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

typedef struct {
  char name[IFNAMSIZ];
  uint32_t flags;
  uint64_t bytesIn;
  uint64_t bytesOut;
} HeadroomInterfaceCounter;

static inline int HeadroomReadNetworkInterfaceCounters(
  HeadroomInterfaceCounter *out, int capacity
) {
  if (out == NULL || capacity <= 0) {
    return 0;
  }
  int mib[6] = { CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0 };
  size_t length = 0;
  if (sysctl(mib, 6, NULL, &length, NULL, 0) != 0 || length == 0) {
    return -1;
  }
  char *buffer = (char *)malloc(length);
  if (buffer == NULL) {
    return -1;
  }
  if (sysctl(mib, 6, buffer, &length, NULL, 0) != 0) {
    free(buffer);
    return -1;
  }

  int count = 0;
  char *cursor = buffer;
  char *end = buffer + length;
  while (cursor + sizeof(struct if_msghdr) <= end && count < capacity) {
    struct if_msghdr *ifm = (struct if_msghdr *)cursor;
    if (ifm->ifm_msglen == 0 || cursor + ifm->ifm_msglen > end) {
      break;
    }
    if (ifm->ifm_type == RTM_IFINFO2 && ifm->ifm_msglen >= sizeof(struct if_msghdr2)) {
      struct if_msghdr2 *if2 = (struct if_msghdr2 *)ifm;
      if ((char *)(if2 + 1) + offsetof(struct sockaddr_dl, sdl_data) <= cursor + ifm->ifm_msglen) {
        struct sockaddr_dl *sdl = (struct sockaddr_dl *)(if2 + 1);
        size_t maxName = (size_t)(cursor + ifm->ifm_msglen - sdl->sdl_data);
        size_t nameLen = sdl->sdl_nlen < maxName ? sdl->sdl_nlen : maxName;
        if (nameLen >= IFNAMSIZ) {
          nameLen = IFNAMSIZ - 1;
        }
        memset(&out[count], 0, sizeof(HeadroomInterfaceCounter));
        if (nameLen > 0) {
          memcpy(out[count].name, sdl->sdl_data, nameLen);
          out[count].name[nameLen] = '\0';
          out[count].flags = (uint32_t)if2->ifm_flags;
          out[count].bytesIn = if2->ifm_data.ifi_ibytes;
          out[count].bytesOut = if2->ifm_data.ifi_obytes;
          count++;
        }
      }
    }
    cursor += ifm->ifm_msglen;
  }

  free(buffer);
  return count;
}

#endif
