/* The scorecard's fixed clock (tools/scorecard.sh; docs/perf/README.md): preloaded into each measuring process only,
 * beside the fixed seed, it answers clock_gettime - every clock - with a time that advances exactly 1 us a read, the
 * same in every run. The real clock moved the instructions: a read through the vDSO retires a varying number of them,
 * and what is read decides what code runs (single blocks of a cycle +20 .. +400 in about 1 process of 30). Measurement
 * hygiene; never linked into an app. The measuring process probes it (Scorecard.fixed_clock: two reads 1 us apart). */
#include <time.h>

static unsigned long long reads;

int clock_gettime(clockid_t clock, struct timespec *ts) {
    (void)clock;
    /* a plain increment: the measuring process has one thread, and a lock-prefixed add was the one source of the
     * hardware counter's rare overcounts in the window (docs/perf/README.md) */
    unsigned long long n = ++reads;
    ts->tv_sec = (time_t)(1000000 + n / 1000000);
    ts->tv_nsec = (long)(n % 1000000) * 1000;
    return 0;
}
