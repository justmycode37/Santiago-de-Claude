//! How much memory the engine holds: the heap it has allocated (counted by [`CountingAlloc`], when a binary
//! installs it as its global allocator) and what the operating system says the process holds ([`os`]).
//!
//! The two answer different questions. The heap is what the engine's own structures take, byte for byte, and is the
//! same on every machine. The operating system's numbers add what the allocator keeps but does not use, the stacks
//! and the code, and split what is resident into private memory (only this process has it; it must stay in RAM or
//! go to swap) and pages of files mapped into memory (the system can drop them whenever it needs the room and read
//! them again later).

use std::alloc::{GlobalAlloc, Layout, System};
use std::sync::atomic::{AtomicUsize, Ordering::Relaxed};

static LIVE: AtomicUsize = AtomicUsize::new(0);
static PEAK: AtomicUsize = AtomicUsize::new(0);

/// The system allocator, counting the bytes allocated and not yet freed. Install it with
/// `#[global_allocator] static A: kante_core::mem::CountingAlloc = kante_core::mem::CountingAlloc;`.
pub struct CountingAlloc;

#[inline]
fn grew(n: usize) {
    let now = LIVE.fetch_add(n, Relaxed) + n;
    if now > PEAK.load(Relaxed) {
        PEAK.fetch_max(now, Relaxed);
    }
}

// SAFETY: every call is passed on to `System` unchanged; only the counters are added.
unsafe impl GlobalAlloc for CountingAlloc {
    #[inline]
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        let p = System.alloc(l);
        if !p.is_null() {
            grew(l.size());
        }
        p
    }
    #[inline]
    unsafe fn alloc_zeroed(&self, l: Layout) -> *mut u8 {
        let p = System.alloc_zeroed(l);
        if !p.is_null() {
            grew(l.size());
        }
        p
    }
    #[inline]
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        System.dealloc(p, l);
        LIVE.fetch_sub(l.size(), Relaxed);
    }
    #[inline]
    unsafe fn realloc(&self, p: *mut u8, l: Layout, new: usize) -> *mut u8 {
        let q = System.realloc(p, l, new);
        if !q.is_null() {
            if new >= l.size() {
                grew(new - l.size());
            } else {
                LIVE.fetch_sub(l.size() - new, Relaxed);
            }
        }
        q
    }
}

/// Bytes on the heap now (0 when [`CountingAlloc`] is not the global allocator).
pub fn heap() -> usize {
    LIVE.load(Relaxed)
}

/// The most bytes there were on the heap at once since the process started (or [`reset_peak`]).
pub fn heap_peak() -> usize {
    PEAK.load(Relaxed)
}

/// Starts the heap's peak again from what is allocated now.
pub fn reset_peak() {
    PEAK.store(LIVE.load(Relaxed), Relaxed);
}

/// What the operating system says the process holds, in bytes (0 where it does not say).
#[derive(Clone, Copy, Debug, Default)]
pub struct Os {
    /// Resident memory that only this process has (Linux: `RssAnon`; Windows: the private bytes committed, resident
    /// or not).
    pub private: u64,
    /// Resident pages of files mapped into memory (Linux: `RssFile`; Windows: the working set less the private bytes,
    /// at least 0, an estimate).
    pub file: u64,
    /// All resident memory (Linux: `VmRSS`; Windows: the working set).
    pub resident: u64,
    /// The most resident memory there was at once (Linux: `VmHWM`; Windows: the peak working set).
    pub peak_resident: u64,
}

#[cfg(target_os = "linux")]
pub fn os() -> Os {
    let s = std::fs::read_to_string("/proc/self/status").unwrap_or_default();
    let kb = |k: &str| -> u64 {
        s.lines().find_map(|l| l.strip_prefix(k)).and_then(|v| v.split_whitespace().next()?.parse::<u64>().ok()).unwrap_or(0) * 1024
    };
    Os { private: kb("RssAnon:"), file: kb("RssFile:") + kb("RssShmem:"), resident: kb("VmRSS:"), peak_resident: kb("VmHWM:") }
}

#[cfg(windows)]
pub fn os() -> Os {
    #[repr(C)]
    #[derive(Default)]
    struct Counters {
        cb: u32,
        page_fault_count: u32,
        peak_working_set: usize,
        working_set: usize,
        quota_peak_paged_pool: usize,
        quota_paged_pool: usize,
        quota_peak_non_paged_pool: usize,
        quota_non_paged_pool: usize,
        pagefile: usize,
        peak_pagefile: usize,
        private: usize,
    }
    #[link(name = "kernel32")]
    extern "system" {
        fn GetCurrentProcess() -> isize;
        fn K32GetProcessMemoryInfo(process: isize, counters: *mut Counters, cb: u32) -> i32;
    }
    let mut c = Counters { cb: std::mem::size_of::<Counters>() as u32, ..Default::default() };
    // SAFETY: the pseudo handle of the current process, and a buffer of the size `cb` says.
    let ok = unsafe { K32GetProcessMemoryInfo(GetCurrentProcess(), &mut c, c.cb) } != 0;
    if !ok {
        return Os::default();
    }
    Os {
        private: c.private as u64,
        file: (c.working_set as u64).saturating_sub(c.private as u64),
        resident: c.working_set as u64,
        peak_resident: c.peak_working_set as u64,
    }
}

#[cfg(not(any(target_os = "linux", windows)))]
pub fn os() -> Os {
    Os::default()
}

/// Megabytes (10⁶ bytes), for logs.
pub fn mb(b: impl TryInto<u64>) -> f64 {
    b.try_into().unwrap_or(0) as f64 / 1e6
}

/// One line for a log: the heap and the operating system's numbers.
pub fn line() -> String {
    let o = os();
    format!(
        "heap {:.0} MB (peak {:.0}), private {:.0} MB, file-backed {:.0} MB, resident {:.0} MB (peak {:.0})",
        mb(heap()),
        mb(heap_peak()),
        mb(o.private),
        mb(o.file),
        mb(o.resident),
        mb(o.peak_resident)
    )
}

/// Whether `KANTE_MEM` is set: the engine then loads its caches one after the other and logs the memory each takes.
pub fn report() -> bool {
    std::env::var_os("KANTE_MEM").is_some_and(|v| !v.is_empty() && v != "0")
}

/// Logs (with [`report`]) how much the heap grew while `f` ran: what `f` built and kept.
pub fn step<T>(what: &str, f: impl FnOnce() -> T) -> T {
    if !report() {
        return f();
    }
    let h0 = heap();
    let r = f();
    let h1 = heap();
    eprintln!("  mem: {what}: +{:.1} MB heap; {}", (h1 as f64 - h0 as f64) / 1e6, line());
    r
}

/// Working memory kept by searches between requests, per kind (bytes), as the searches report it with
/// [`scratch`]: what a thread keeps so that its next search need not allocate again.
static SCRATCH: [std::sync::atomic::AtomicIsize; 4] = [const { std::sync::atomic::AtomicIsize::new(0) }; 4];
static SCRATCH_N: [std::sync::atomic::AtomicIsize; 4] = [const { std::sync::atomic::AtomicIsize::new(0) }; 4];
pub const SCRATCH_WALK: usize = 0;
pub const SCRATCH_PLAN: usize = 1;
pub const SCRATCH_BOUNDS: usize = 2;
pub const SCRATCH_SEARCH: usize = 3;
const SCRATCH_NAMES: [&str; 4] = ["walk", "plan", "lower bounds", "search"];

/// A search's working memory of `kind` grew by `bytes` (less when negative); `n` working sets of it more (less).
pub fn scratch(kind: usize, bytes: isize, n: isize) {
    SCRATCH[kind].fetch_add(bytes, Relaxed);
    SCRATCH_N[kind].fetch_add(n, Relaxed);
}

/// The working memory searches keep, for logs.
pub fn scratch_line() -> String {
    let parts: Vec<String> = (0..4).map(|k| format!("{} {:.0} MB in {}", SCRATCH_NAMES[k], SCRATCH[k].load(Relaxed) as f64 / 1e6, SCRATCH_N[k].load(Relaxed))).collect();
    format!("scratch: {}", parts.join(", "))
}

/// Releases unused free heap pages back to the OS (glibc `malloc_trim(0)` on Linux; no-op elsewhere).
#[inline]
pub fn trim_os_heap() {
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    // SAFETY: glibc `malloc_trim(0)` only releases free heap pages back to the OS.
    unsafe {
        extern "C" {
            fn malloc_trim(pad: usize) -> i32;
        }
        malloc_trim(0);
    }
}

/// The bytes one working set of kind `K` keeps, reported to [`scratch`] as they change and when it is dropped.
#[derive(Default, Debug)]
pub struct Kept<const K: usize> {
    bytes: usize,
}

impl<const K: usize> Kept<K> {
    /// The working set now keeps `bytes`.
    pub fn set(&mut self, bytes: usize) {
        if bytes != self.bytes {
            let n = (bytes > 0) as isize - (self.bytes > 0) as isize;
            scratch(K, bytes as isize - self.bytes as isize, n);
            self.bytes = bytes;
        }
    }
}

impl<const K: usize> Drop for Kept<K> {
    fn drop(&mut self) {
        self.set(0);
    }
}
