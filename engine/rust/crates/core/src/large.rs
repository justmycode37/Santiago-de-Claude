//! The allocator of the phones' engine. Those of iOS and Android keep large blocks that were freed for the next ones, and the
//! system counts them as the app's: after a few questions more than what the engine itself held. Here each large block is a
//! mapping of its own that goes back at once. (Not the server's: each new block costs the system some work.)
use std::alloc::{GlobalAlloc, Layout, System};
use std::ptr::null_mut;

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
/// # Safety
/// `len` bytes from `p` on came from `map`, and nobody uses them any more.
unsafe fn unmap(p: *mut u8, len: usize) {
    unsafe { libc::munmap(p.cast(), len) };
}

// SAFETY: which of the two a block is from follows from its layout alone; a mapping starts at a page, so it is aligned to 4096.
unsafe impl GlobalAlloc for Straight {
    unsafe fn alloc(&self, l: Layout) -> *mut u8 {
        if is_large(l.size(), l.align()) {
            map(null_mut(), whole(l.size()))
        } else {
            unsafe { System.alloc(l) }
        }
    }
    unsafe fn alloc_zeroed(&self, l: Layout) -> *mut u8 {
        if is_large(l.size(), l.align()) {
            map(null_mut(), whole(l.size()))
        } else {
            unsafe { System.alloc_zeroed(l) }
        }
    }
    unsafe fn dealloc(&self, p: *mut u8, l: Layout) {
        if is_large(l.size(), l.align()) {
            unsafe { unmap(p, whole(l.size())) }
        } else {
            unsafe { System.dealloc(p, l) }
        }
    }
    unsafe fn realloc(&self, p: *mut u8, l: Layout, new: usize) -> *mut u8 {
        let to = unsafe { Layout::from_size_align_unchecked(new, l.align()) };
        match (is_large(l.size(), l.align()), is_large(new, l.align())) {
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
                    let q = unsafe { libc::mremap(p.cast(), had, wants, libc::MREMAP_MAYMOVE) };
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
}
