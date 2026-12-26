#include "AllocHook.h"
#include <pthread.h>
#include <stdatomic.h>

typedef void(malloc_logger_t)(uint32_t type, uintptr_t arg1, uintptr_t arg2, uintptr_t arg3, uintptr_t result, uint32_t num_hot_frames_to_skip);
extern malloc_logger_t *malloc_logger;

#define MALLOC_LOG_TYPE_ALLOCATE   2
#define MALLOC_LOG_TYPE_DEALLOCATE 4
#define MALLOC_LOG_TYPE_CLEARED    64

static pthread_once_t g_install_once = PTHREAD_ONCE_INIT;
static pthread_t g_tracked_thread;
static _Atomic int g_active = 0;
static _Atomic uint64_t g_count = 0;
static _Atomic uint64_t g_bytes = 0;
static malloc_logger_t *g_prev_logger = 0;

static void bench_malloc_logger(uint32_t type, uintptr_t arg1, uintptr_t arg2, uintptr_t arg3, uintptr_t result, uint32_t skip) {
    if (g_prev_logger) {
        g_prev_logger(type, arg1, arg2, arg3, result, skip);
    }
    if (!atomic_load_explicit(&g_active, memory_order_acquire)) return;
    if (!pthread_equal(pthread_self(), g_tracked_thread)) return;
    uint32_t base = type & (MALLOC_LOG_TYPE_ALLOCATE | MALLOC_LOG_TYPE_DEALLOCATE);
    if (base == MALLOC_LOG_TYPE_ALLOCATE) {
        uint64_t sz = (type & MALLOC_LOG_TYPE_CLEARED) ? ((uint64_t)arg2 * (uint64_t)arg3) : (uint64_t)arg2;
        atomic_fetch_add_explicit(&g_count, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&g_bytes, sz, memory_order_relaxed);
    } else if (base == (MALLOC_LOG_TYPE_ALLOCATE | MALLOC_LOG_TYPE_DEALLOCATE)) {
        // realloc
        atomic_fetch_add_explicit(&g_count, 1, memory_order_relaxed);
        atomic_fetch_add_explicit(&g_bytes, (uint64_t)arg3, memory_order_relaxed);
    }
}

static void bench_install_logger(void) {
    if (malloc_logger != bench_malloc_logger) {
        g_prev_logger = malloc_logger;
        malloc_logger = bench_malloc_logger;
    }
}

void bench_alloc_begin(void) {
    pthread_once(&g_install_once, bench_install_logger);
    g_tracked_thread = pthread_self();
    atomic_store_explicit(&g_count, 0, memory_order_relaxed);
    atomic_store_explicit(&g_bytes, 0, memory_order_relaxed);
    atomic_store_explicit(&g_active, 1, memory_order_release);
}

void bench_alloc_end(uint64_t *out_count, uint64_t *out_bytes) {
    atomic_store_explicit(&g_active, 0, memory_order_release);
    if (out_count) *out_count = atomic_load_explicit(&g_count, memory_order_relaxed);
    if (out_bytes) *out_bytes = atomic_load_explicit(&g_bytes, memory_order_relaxed);
}
