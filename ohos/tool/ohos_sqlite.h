#pragma once
#include <stddef.h>

// SQLite3MC expects explicit_bzero on Linux musl. The OHOS NDK does not
// export it. Match the portable fallback in the SQLite3MC amalgamation.
static inline void sb_explicit_bzero(void *address, size_t size) {
    volatile unsigned char *p = (volatile unsigned char *) address;
    while (size-- != 0) *p++ = 0;
}
#define explicit_bzero sb_explicit_bzero
