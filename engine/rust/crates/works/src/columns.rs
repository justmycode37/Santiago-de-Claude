//! The files hold columns of numbers, one after the other, each with its length in bytes before it, all of it packed.
use std::io::Read;

/// What is in a file of this name and version; nothing for anything else, and for a damaged one.
pub fn unpack(file: &[u8], name: &[u8; 4], version: u32, most: usize) -> Option<Vec<u8>> {
    let word = |at: usize| Some(u32::from_le_bytes(file.get(at..at + 4)?.try_into().ok()?));
    let long = word(8)? as usize;
    if file.get(..4)? != name || word(4)? != version || long >= most {
        return None;
    }
    let mut raw = Vec::with_capacity(long);
    flate2::read::DeflateDecoder::new(&file[12..]).take(long as u64 + 1).read_to_end(&mut raw).ok()?;
    (raw.len() == long).then_some(raw)
}

pub struct Columns<'a> {
    all: &'a [u8],
    at: usize,
    end: usize,
    /// Something was not there.
    pub broken: bool,
}
impl<'a> Columns<'a> {
    /// - `head`: how many numbers of four bytes come before the first column
    pub fn new(all: &'a [u8], head: usize) -> (Vec<usize>, Self) {
        let mut out = Self { all, at: 0, end: head * 4, broken: all.len() < head * 4 };
        ((0..head).map(|_| out.word() as usize).collect(), out)
    }
    /// All is read, and nothing comes after it.
    pub fn is_done(&self) -> bool {
        !self.broken && self.at == self.end && self.end == self.all.len()
    }
    /// The next column begins.
    pub fn next(&mut self) {
        self.broken |= self.at != self.end;
        (self.at, self.end) = (self.end, self.end + 4);
        let long = self.word() as usize;
        self.end = self.end.saturating_add(long);
        if self.end > self.all.len() {
            (self.broken, self.end) = (true, self.at);
        }
    }
    pub fn word(&mut self) -> u32 {
        let Some(b) = self.all.get(self.at..self.at + 4).filter(|_| self.at + 4 <= self.end) else {
            self.broken = true;
            return 0;
        };
        self.at += 4;
        u32::from_le_bytes([b[0], b[1], b[2], b[3]])
    }
    pub fn byte(&mut self) -> u8 {
        if self.at >= self.end {
            self.broken = true;
            return 0;
        }
        self.at += 1;
        self.all[self.at - 1]
    }
    /// What is left of the column.
    pub fn rest(&mut self) -> &'a [u8] {
        &self.all[std::mem::replace(&mut self.at, self.end)..self.end]
    }
    pub fn number(&mut self) -> i64 {
        let (mut out, mut shift) = (0, 0);
        loop {
            let b = self.byte();
            out |= i64::from(b & 127) << shift;
            shift += 7;
            if b < 128 {
                return out;
            }
            if shift > 28 {
                self.broken = true;
                return 0;
            }
        }
    }
    /// One that may be less than none.
    pub fn signed(&mut self) -> i64 {
        let v = self.number();
        (v >> 1) ^ -(v & 1)
    }
}
