//! Numbers, each less than a limit of its own, as one long number in letters and digits: nothing is lost between them, as it would be with whole bits.

const LETTERS: &[u8; 62] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
/// (a trip with all there can be in one is shorter)
const LONGEST: usize = 4000;

/// `n = n * by + plus`, the lowest part first.
fn grow(n: &mut Vec<u32>, by: u32, plus: u32) {
    let mut over = u64::from(plus);
    for part in n.iter_mut() {
        let v = u64::from(*part) * u64::from(by) + over;
        (*part, over) = (v as u32, v >> 32);
    }
    if over > 0 {
        n.push(over as u32);
    }
}
/// `n = n / by`, and what is left.
fn split(n: &mut Vec<u32>, by: u32) -> u32 {
    let mut left = 0u64;
    for part in n.iter_mut().rev() {
        let v = (left << 32) | u64::from(*part);
        (*part, left) = ((v / u64::from(by)) as u32, v % u64::from(by));
    }
    while n.last() == Some(&0) {
        n.pop();
    }
    left as u32
}

#[derive(Default)]
pub struct Fields(Vec<(u32, u32)>);
impl Fields {
    pub fn len(&self) -> usize {
        self.0.len()
    }
    pub fn put(&mut self, value: u32, less_than: u32) {
        debug_assert!(value < less_than);
        self.0.push((value, less_than));
    }
    pub fn text(&self) -> String {
        let (mut n, mut out) = (Vec::new(), Vec::new());
        for &(value, less_than) in self.0.iter().rev() {
            grow(&mut n, less_than, value);
        }
        while !n.is_empty() {
            out.push(char::from(LETTERS[split(&mut n, 62) as usize]));
        }
        out.iter().rev().collect()
    }
}

/// Read in the order in which they were put.
pub struct Digits(Vec<u32>);
impl Digits {
    pub fn of(text: &str) -> Option<Digits> {
        if text.is_empty() || text.len() > LONGEST {
            return None;
        }
        let mut n = Vec::new();
        for b in text.bytes() {
            grow(&mut n, 62, LETTERS.iter().position(|&l| l == b)? as u32);
        }
        Some(Digits(n))
    }
    pub fn take(&mut self, less_than: u32) -> u32 {
        split(&mut self.0, less_than)
    }
}
