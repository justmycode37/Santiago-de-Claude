#ifndef BENCH_ALLOC_HOOK_H
#define BENCH_ALLOC_HOOK_H

#include <stdint.h>

void bench_alloc_begin(void);
void bench_alloc_end(uint64_t *out_count, uint64_t *out_bytes);

#endif
