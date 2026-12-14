//! The engine's content hash: what a cache is keyed or named by, the same on every build and machine (no random
//! seed, no hash-map order).

/// Deterministic 128-bit hash builder (two independent FNV-1a / SplitMix64 lanes).
#[derive(Clone, Copy)]
pub struct Hasher128(u64, u64);

impl Hasher128 {
    pub fn new(seed: u64) -> Self {
        Hasher128(0xcbf2_9ce4_8422_2325 ^ seed, 0x9e37_79b9_7f4a_7c15 ^ seed.rotate_left(29))
    }
    #[inline]
    pub fn u64(&mut self, v: u64) {
        self.0 = (self.0 ^ v).wrapping_mul(0x0000_0100_0000_01b3);
        let z = v.wrapping_add(0x9e37_79b9_7f4a_7c15);
        self.1 = (self.1 ^ z.rotate_left(17)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    }
    #[inline]
    pub fn u32(&mut self, v: u32) {
        self.u64(v as u64);
    }
    #[inline]
    pub fn i32(&mut self, v: i32) {
        self.u64(v as u32 as u64);
    }
    /// The length, then the bytes eight at a time.
    #[inline]
    pub fn bytes(&mut self, b: &[u8]) {
        self.u64(b.len() as u64);
        for c in b.chunks(8) {
            self.u64(c.iter().fold(0u64, |acc, &b| (acc << 8) | b as u64));
        }
    }
    #[inline]
    pub fn str(&mut self, s: &str) {
        self.bytes(s.as_bytes());
    }
    #[inline]
    pub fn finish(self) -> [u64; 2] {
        let mix = |mut x: u64| {
            x ^= x >> 30;
            x = x.wrapping_mul(0xbf58_476d_1ce4_e5b9);
            x ^= x >> 27;
            x = x.wrapping_mul(0x94d0_49bb_1331_11eb);
            x ^ (x >> 31)
        };
        [mix(self.0), mix(self.1)]
    }
}

#[cfg(test)]
mod tests {
    use super::Hasher128;

    #[test]
    fn the_same_input_gives_the_same_hash() {
        let h = |f: &dyn Fn(&mut Hasher128)| {
            let mut h = Hasher128::new(7);
            f(&mut h);
            h.finish()
        };
        assert_eq!(h(&|h| h.str("Bern")), h(&|h| h.bytes(b"Bern")));
        assert_ne!(h(&|h| h.str("Bern")), h(&|h| h.str("Bern ")));
        // the length is hashed: chunks that fold to the same word differ by it
        assert_ne!(h(&|h| h.bytes(&[0])), h(&|h| h.bytes(&[0, 0])));
        assert_ne!(Hasher128::new(1).finish(), Hasher128::new(2).finish());
    }
}
