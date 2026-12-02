#include <stddef.h>

#if defined(_MSC_VER)
#define NOINLINE __declspec(noinline)
#else
#define NOINLINE __attribute__((noinline))
#endif

// Volatile so the compiler cannot prove the store is UB and drop it.
static int *volatile crash_target = NULL;

// Each caller does work after the call so none of these become tail calls.
NOINLINE int crash_level_3(int depth) {
    *crash_target = depth;
    return depth;
}

NOINLINE int crash_level_2(int depth) { return crash_level_3(depth + 1) + 1; }

NOINLINE int crash_level_1(int depth) { return crash_level_2(depth + 1) + 1; }

NOINLINE int crash_entry(int depth) { return crash_level_1(depth + 1) + 1; }

#if defined(__aarch64__) && defined(__linux__) && defined(__ARM_FEATURE_PAC_DEFAULT)
#include <sys/auxv.h>
// Built with pac-ret, so return addresses are signed iff the CPU+kernel expose PAC (HWCAP_PACA).
int pac_ret_active(void) { return (getauxval(AT_HWCAP) & (1UL << 30)) != 0; }
#else
int pac_ret_active(void) { return 0; }
#endif
