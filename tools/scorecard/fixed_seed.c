/* The scorecard's fixed hash seed (tools/scorecard.sh; docs/perf/README.md): preloaded into each measuring process
 * only, it answers getrandom with a constant, so Crystal's hasher seed - and with it every large Hash's probing - is
 * the same in every run. Measurement hygiene beside ASLR off; never linked into an app. */
#include <stddef.h>
#include <string.h>
#include <sys/random.h>
#include <sys/types.h>

ssize_t getrandom(void *buf, size_t length, unsigned int flags) {
    (void)flags;
    memset(buf, 0x5a, length);
    return (ssize_t)length;
}
