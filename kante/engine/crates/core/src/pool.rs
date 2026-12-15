//! Working memory of searches, shared by the threads that search.
//!
//! A search keeps its working memory (labels per stop, blocks per walk state) for the next one, so that it need not
//! allocate and clear it again. Kept per thread, every thread that ever searched would hold its own for good: the
//! engine answers on many threads (one per request, and the threads a plan splits its departures over), so tens of
//! working sets of 20–60 MB each stayed after a burst of requests. A [`Pool`] holds them apart from the threads: a
//! search takes one (or makes one when none is free) and gives it back, so there are as many as searches ran at once,
//! and [`trim`] lets go of those nobody took for a while.

use std::sync::{Mutex, Once};
use std::time::{Duration, Instant};

/// Working sets of `T`, made by `make` when none is free.
pub struct Pool<T: Send + 'static> {
    /// Free ones, the one given back last at the end, with when it was given back.
    idle: Mutex<Vec<(Instant, Box<T>)>>,
    make: fn() -> T,
    listed: Once,
}

trait Trim: Sync {
    fn trim(&self, now: Instant, after: Duration) -> usize;
}

static POOLS: Mutex<Vec<&'static dyn Trim>> = Mutex::new(Vec::new());

impl<T: Send + 'static> Pool<T> {
    pub const fn new(make: fn() -> T) -> Self {
        Pool { idle: Mutex::new(Vec::new()), make, listed: Once::new() }
    }

    /// A free working set (the one given back last: its memory is the likeliest to be in the cache), or a new one.
    pub fn take(&'static self) -> Box<T> {
        self.listed.call_once(|| POOLS.lock().unwrap_or_else(|e| e.into_inner()).push(self));
        let free = self.idle.lock().unwrap_or_else(|e| e.into_inner()).pop();
        free.map(|(_, s)| s).unwrap_or_else(|| Box::new((self.make)()))
    }

    /// Gives a working set back for the next search.
    pub fn give(&'static self, s: Box<T>) {
        self.idle.lock().unwrap_or_else(|e| e.into_inner()).push((Instant::now(), s));
    }

    /// Runs `f` with a working set of the pool. (One that `f` panics with is dropped.)
    pub fn with<R>(&'static self, f: impl FnOnce(&mut T) -> R) -> R {
        let mut s = self.take();
        let r = f(&mut s);
        self.give(s);
        r
    }

    /// Drops up to `n` free working sets, the longest unused first: a search that makes its own takes their room.
    pub fn shed(&'static self, n: usize) {
        let old: Vec<(Instant, Box<T>)> = {
            let mut idle = self.idle.lock().unwrap_or_else(|e| e.into_inner());
            let n = n.min(idle.len());
            idle.drain(..n).collect()
        };
        drop(old);
    }
}

impl<T: Send + 'static> Trim for Pool<T> {
    fn trim(&self, now: Instant, after: Duration) -> usize {
        let old: Vec<(Instant, Box<T>)> = {
            let mut idle = self.idle.lock().unwrap_or_else(|e| e.into_inner());
            let (keep, old) = std::mem::take(&mut *idle).into_iter().partition(|(t, _)| now.saturating_duration_since(*t) < after);
            *idle = keep;
            old
        };
        // dropped here, with the lock let go
        old.len()
    }
}

/// Drops the working sets of every pool that nobody took for `after`; how many.
pub fn trim(after: Duration) -> usize {
    let pools: Vec<&'static dyn Trim> = POOLS.lock().unwrap_or_else(|e| e.into_inner()).clone();
    let now = Instant::now();
    pools.iter().map(|p| p.trim(now, after)).sum()
}

/// Memory a search let go of goes back to the system now (glibc keeps freed blocks of up to 32 MB in its arenas until
/// trimmed), not at the next [`trim`].
pub fn released() {
    #[cfg(all(target_os = "linux", target_env = "gnu"))]
    // SAFETY: malloc_trim only releases free heap memory; no Rust object is touched.
    unsafe {
        libc::malloc_trim(0);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    static P: Pool<Vec<u32>> = Pool::new(|| vec![0; 4]);

    #[test]
    fn reuses_and_trims() {
        let a = P.with(|v| {
            v[0] = 7;
            v.as_ptr() as usize
        });
        // the same one again, as left
        assert_eq!(P.with(|v| (v.as_ptr() as usize, v[0])), (a, 7));
        // two at once: a second is made
        let x = P.take();
        let y = P.take();
        assert_ne!(x.as_ptr(), y.as_ptr());
        P.give(x);
        P.give(y);
        assert_eq!(trim(Duration::from_secs(3600)), 0);
        assert_eq!(trim(Duration::ZERO), 2);
        assert_eq!(P.with(|v| v[0]), 0);
        // shed: the oldest first, no more than there are
        let (x, y) = (P.take(), P.take());
        let yp = y.as_ptr();
        P.give(x);
        P.give(y);
        P.shed(1);
        let z = P.take();
        assert_eq!(z.as_ptr(), yp);
        P.shed(5);
        assert_eq!(trim(Duration::ZERO), 0);
    }
}
