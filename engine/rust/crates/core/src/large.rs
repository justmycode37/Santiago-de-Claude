//! The allocator of the phones' engine. Those of iOS and Android keep large blocks that were freed for the next ones, and the
//! system counts them as the app's: after a few questions more than what the engine itself held. Here each large block is a
//! mapping of its own that goes back at once. (Not the server's: each new block costs the system some work.)
use crate::flat::Aside;
use crate::mem;
use std::alloc::{GlobalAlloc, Layout, System};
use std::cell::Cell;
use std::ptr::null_mut;
use std::sync::atomic::{AtomicUsize, Ordering::*};

/// From here on (the pages of iOS have 16 KB).
const LARGE: usize = 64 << 10;

pub struct Straight;

fn is_large(size: usize, align: usize) -> bool {
    size >= LARGE && align <= 4096
}
/// What is mapped for so many bytes. (A `Layout` is at most `isize::MAX`: it does not overflow.)
fn whole(size: usize) -> usize {
    size.next_multiple_of(LARGE)
}
/// New pages, all zero, at `at` if the system can; null if there are none.
fn map(at: *mut u8, len: usize) -> *mut u8 {
    // SAFETY: without `MAP_FIXED` nothing that is mapped is touched.
    let p = unsafe {
        libc::mmap(at.cast(), len, libc::PROT_READ | libc::PROT_WRITE, libc::MAP_PRIVATE | libc::MAP_ANON, -1, 0)
    };
    if p == libc::MAP_FAILED {
        null_mut()
    } else {
        p.cast()
    }
}
// (the crate `libc` does not have it for Android)
#[cfg(any(target_os = "linux", target_os = "android"))]
extern "C" {
    fn mremap(p: *mut libc::c_void, had: usize, wants: usize, how: libc::c_int, ...) -> *mut libc::c_void;
}
#[cfg(any(target_os = "linux", target_os = "android"))]
const MAY_MOVE: libc::c_int = 1;

/// # Safety
/// `len` bytes from `p` on came from `map`, and nobody uses them any more.
unsafe fn unmap(p: *mut u8, len: usize) {
    unsafe { libc::munmap(p.cast(), len) };
}

/// Where what `apart` makes lies: at `start`, 0 if there is none. All are as long as each other, so that one number says it.
struct Place {
    start: AtomicUsize,
    /// Blocks in it, and one more while it is being filled. The last to go takes it along.
    live: AtomicUsize,
}
const PLACE: usize = 48 << 20;
/// So much of the file is made at once.
const STEP: usize = 1 << 20;
/// Two: an engine, and the one that takes its place.
static PLACES: [Place; 2] = [const { Place { start: AtomicUsize::new(0), live: AtomicUsize::new(0) } }; 2];

impl Place {
    /// Which one a block is in. (While it is there its place is too, and nothing else has these addresses.)
    fn of(p: *mut u8) -> Option<&'static Place> {
        PLACES.iter().find(|x| {
            let start = x.start.load(Acquire);
            start != 0 && (p as usize).wrapping_sub(start) < PLACE
        })
    }
    fn went(&self) {
        if self.live.fetch_sub(1, AcqRel) == 1 {
            let start = self.start.load(Relaxed);
            // (nobody asks for a block here any more; the addresses are free for others only after this)
            self.start.store(0, Release);
            // SAFETY: `make` mapped it, and the last block has gone.
            unsafe { unmap(start as *mut u8, PLACE) };
        }
    }
}
/// A place that is being filled, by one thread.
struct Filled {
    aside: Aside,
    file: Option<std::fs::File>,
    place: Option<&'static Place>,
    /// Of its bytes: those given away, those the file has.
    used: usize,
    made: usize,
}
thread_local!(static FILLED: Cell<*mut Filled> = const { Cell::new(null_mut()) });

impl Filled {
    fn make(&mut self) -> Option<()> {
        // SAFETY: new addresses, nothing behind them yet.
        let start =
            unsafe { libc::mmap(null_mut(), PLACE, libc::PROT_NONE, libc::MAP_PRIVATE | libc::MAP_ANON, -1, 0) };
        if start == libc::MAP_FAILED {
            return None;
        }
        // (who has the number 1 has the place, before there is an address)
        match PLACES.iter().find(|x| x.live.compare_exchange(0, 1, AcqRel, Relaxed).is_ok()) {
            Some(x) if x.start.load(Acquire) == 0 => {
                x.start.store(start as usize, Release);
                self.place = Some(x);
                Some(())
            }
            other => {
                // (one that is just being taken along)
                if let Some(x) = other {
                    x.live.store(0, Release);
                }
                unsafe { unmap(start.cast(), PLACE) };
                None
            }
        }
    }
    fn grow(&mut self) -> Option<()> {
        use std::os::fd::AsRawFd;
        if self.file.is_none() {
            self.file = Some(self.aside.file().ok()?);
            self.make()?;
        }
        let (file, start) = (self.file.as_ref()?, self.place?.start.load(Relaxed));
        if self.made + STEP > PLACE {
            return None;
        }
        // (written, not only made longer: a page for which the disk has no room would end the program)
        crate::flat::full(file, STEP).ok()?;
        // SAFETY: within the addresses that `make` got, where nothing is yet.
        let p = unsafe {
            libc::mmap(
                (start + self.made) as *mut _,
                STEP,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_SHARED | libc::MAP_FIXED,
                file.as_raw_fd(),
                self.made as libc::off_t,
            )
        };
        if p == libc::MAP_FAILED {
            return None;
        }
        self.made += STEP;
        Some(())
    }
    fn block(&mut self, l: Layout) -> Option<*mut u8> {
        let at = self.used.checked_next_multiple_of(l.align())?;
        let end = at.checked_add(l.size()).filter(|&end| end <= PLACE && l.align() <= 4096)?;
        while self.made < end {
            self.grow()?;
        }
        self.used = end;
        let place = self.place?;
        place.live.fetch_add(1, Relaxed);
        Some((place.start.load(Relaxed) + at) as *mut u8)
    }
}
/// Zeros, if this thread is in `apart` and there is room.
fn block(l: Layout) -> Option<*mut u8> {
    FILLED
        .try_with(|f| {
            // (what making room itself asks for comes from the system)
            let now = f.replace(null_mut());
            // SAFETY: `apart` further up on this thread's stack has it, and nobody else while it is taken out here.
            let p = unsafe { now.as_mut() }.and_then(|x| x.block(l));
            f.set(now);
            p
        })
        .ok()
        .flatten()
}
/// What `f` makes on this thread and leaves behind lies in a file without a name in the folder of `aside`, for as long as any
/// of it is there: for values that stay for long and have pointers in them, which `Aside::keep` cannot take. What `f`
/// frees leaves a hole. Only with `Straight` as the program's allocator; otherwise, and without room, it is as any other memory.
pub fn apart<T>(aside: &Aside, f: impl FnOnce() -> T) -> T {
    struct Done(*mut Filled, *mut Filled);
    impl Drop for Done {
        fn drop(&mut self) {
            let _ = FILLED.try_with(|f| f.set(self.0));
            // SAFETY: made below, and this thread no longer has it anywhere.
            if let Some(x) = unsafe { Box::from_raw(self.1) }.place {
                x.went();
            }
        }
    }
    if aside.is_memory() {
        return f();
    }
    let now = Box::into_raw(Box::new(Filled { aside: aside.clone(), file: None, place: None, used: 0, made: 0 }));
    let _done = Done(FILLED.with(|f| f.replace(now)), now);
    f()
}

impl mem::Gives for Straight {
    fn is_own(&self, p: *mut u8) -> bool {
        Place::of(p).is_none()
    }
}
// SAFETY: which of the three a block is from follows from its address and its layout; a mapping starts at a page, so it is
// aligned to 4096.
unsafe impl GlobalAlloc for Straight {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        if let Some(p) = block(l) {
            return p;
        }
        if is_large(l.size(), l.align()) {
            map(null_mut(), whole(l.size()))
        } else {
            unsafe { System.alloc(l) }
        }
    }
    unsafe fn alloc_zeroed(&self, l: Layout) -> *mut u8 {
        // (each byte of a place is given away once)
        if let Some(p) = block(l) {
            return p;
        }
        if is_large(l.size(), l.align()) {
            map(null_mut(), whole(l.size()))
        } else {
            unsafe { System.alloc_zeroed(l) }
        }
    }
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        if let Some(x) = Place::of(p) {
            return x.went();
        }
        if is_large(l.size(), l.align()) {
            unsafe { unmap(p, whole(l.size())) }
        } else {
            unsafe { System.dealloc(p, l) }
        }
    }
    unsafe fn realloc(&self, p: *mut u8, l: Layout, new: usize) -> *mut u8 {
        let to = unsafe { Layout::from_size_align_unchecked(new, l.align()) };
        let is_apart = Place::of(p).is_some();
        if is_apart && new <= l.size() {
            return p;
        }
        match (is_large(l.size(), l.align()), is_large(new, l.align())) {
            _ if is_apart => {}
            (false, false) => return unsafe { System.realloc(p, l, new) },
            (true, true) => {
                let (had, wants) = (whole(l.size()), whole(new));
                if wants <= had {
                    if wants < had {
                        unsafe { unmap(p.add(wants), had - wants) };
                    }
                    return p;
                }
                #[cfg(any(target_os = "linux", target_os = "android"))]
                {
                    // SAFETY: the whole mapping, which only the caller has.
                    let q = unsafe { mremap(p.cast(), had, wants, MAY_MOVE) };
                    return if q == libc::MAP_FAILED { null_mut() } else { q.cast() };
                }
                #[cfg(not(any(target_os = "linux", target_os = "android")))]
                {
                    let end = p.wrapping_add(had);
                    let more = map(end, wants - had);
                    if more == end {
                        return p;
                    }
                    if !more.is_null() {
                        unsafe { unmap(more, wants - had) };
                    }
                }
            }
            _ => {}
        }
        // SAFETY: both hold at least the smaller of the two sizes, and the new one is not the old one.
        unsafe {
            let q = self.alloc(to);
            if !q.is_null() {
                std::ptr::copy_nonoverlapping(p, q, l.size().min(new));
                self.dealloc(p, l);
            }
            q
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn blocks_keep_what_is_in_them() {
        let sizes = [
            1,
            100,
            LARGE - 1,
            LARGE,
            LARGE + 1,
            3 * LARGE,
            40 * LARGE + 5,
            2 * LARGE,
            LARGE,
            7,
            9 * LARGE,
            9 * LARGE - 1,
        ];
        // SAFETY: each block is used within its size and freed with its layout.
        unsafe {
            for align in [1, 8, 4096, 2 * LARGE] {
                let of = |n| Layout::from_size_align(n, align).unwrap();
                let (mut p, mut size) = (Straight.alloc_zeroed(of(sizes[0])), sizes[0]);
                for (k, &n) in sizes.iter().enumerate() {
                    p.write_bytes(k as u8, size);
                    let q = Straight.realloc(p, of(size), n);
                    assert!(!q.is_null() && q as usize % align == 0);
                    let kept = std::slice::from_raw_parts(q, n.min(size));
                    assert!(kept.iter().all(|&b| b == k as u8), "{size} to {n}, aligned to {align}");
                    q.write_bytes(1, n);
                    (p, size) = (q, n);
                }
                Straight.dealloc(p, of(size));
                let z = Straight.alloc_zeroed(of(2 * LARGE));
                assert!(std::slice::from_raw_parts(z, 2 * LARGE).iter().all(|&b| b == 0));
                Straight.dealloc(z, of(2 * LARGE));
            }
        }
    }

    #[test]
    fn what_is_apart_goes_with_its_last_block() {
        let folder = std::env::temp_dir().join(format!("kante-apart-{}", std::process::id()));
        std::fs::create_dir_all(&folder).unwrap();
        let aside = Aside::new(Some(&folder));
        let of = |n| Layout::from_size_align(n, 8).unwrap();
        // SAFETY: as above.
        unsafe {
            for _ in 0..5 {
                let mut blocks: Vec<(*mut u8, usize)> = {
                    let mut out = Vec::with_capacity(3000);
                    apart(&aside, || {
                        for n in (1..3000).map(|k| k * 7 % 2900 + 1) {
                            let p = Straight.alloc_zeroed(of(n));
                            assert!(p as usize % 8 == 0 && std::slice::from_raw_parts(p, n).iter().all(|&b| b == 0));
                            p.write_bytes(n as u8, n);
                            out.push((p, n));
                        }
                        // grows out of its place, and into it
                        let (p, n) = out[5];
                        out[5] = (Straight.realloc(p, of(n), 3 * LARGE), 3 * LARGE);
                        assert!(std::slice::from_raw_parts(out[5].0, n).iter().all(|&b| b == n as u8));
                        out[5].0.write_bytes(out[5].1 as u8, out[5].1);
                        // more than there is room for
                        let huge = Straight.alloc(of(PLACE + 1));
                        assert!(Place::of(huge).is_none());
                        Straight.dealloc(huge, of(PLACE + 1));
                    });
                    out
                };
                assert!(blocks.iter().all(|b| Place::of(b.0).is_some()));
                let (p, n) = blocks.swap_remove(7);
                let q = Straight.realloc(p, of(n), 4000);
                assert!(Place::of(q).is_none() && std::slice::from_raw_parts(q, n).iter().all(|&b| b == n as u8));
                Straight.dealloc(q, of(4000));
                assert_eq!(std::fs::read_dir(&folder).unwrap().count(), 0);
                let (first, rest) = blocks.split_at(1500);
                let ends = [first.to_vec(), rest.to_vec()].map(|part| {
                    let part: Vec<(usize, usize)> = part.iter().map(|b| (b.0 as usize, b.1)).collect();
                    std::thread::spawn(move || {
                        for (p, n) in part {
                            assert!(std::slice::from_raw_parts(p as *mut u8, n).iter().all(|&b| b == n as u8));
                            Straight.dealloc(p as *mut u8, of(n));
                        }
                    })
                });
                ends.into_iter().for_each(|t| t.join().unwrap());
                assert!(PLACES.iter().all(|x| x.start.load(Relaxed) == 0));
            }
        }
        std::fs::remove_dir_all(folder).unwrap();
    }
}
