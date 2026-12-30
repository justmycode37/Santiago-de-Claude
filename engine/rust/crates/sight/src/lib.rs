//! What the AR camera sees, worked out once for all three apps: which stop a sign names ([`sign`]) and which departure a
//! vehicle's display shows ([`display`]), in one picture. The app reads the text and says what is around; nothing here asks a
//! server, a clock or a file. The same camera follows each vehicle across pictures.
//!
//! docs/ar-matching.md says what the three apps did differently and why it is so here.

mod boarding;
pub mod display;
pub mod door;
mod follow;
mod history;
mod scan;
pub mod sign;
pub mod text;

/// A box in a picture as shares of its width and height, from the top left.
#[derive(Clone, Copy, Debug, PartialEq, Default)]
pub struct Area {
    pub x: f64,
    pub y: f64,
    pub w: f64,
    pub h: f64,
}

impl Area {
    pub const fn new(x: f64, y: f64, w: f64, h: f64) -> Self {
        Self { x, y, w, h }
    }
    pub fn right(&self) -> f64 {
        self.x + self.w
    }
    pub fn bottom(&self) -> f64 {
        self.y + self.h
    }
    fn mid(&self) -> (f64, f64) {
        (self.x + self.w / 2.0, self.y + self.h / 2.0)
    }
    /// (a picture's box, and not one of sides that are no numbers)
    fn is_real(&self) -> bool {
        self.w > 0.0 && self.h > 0.0 && [self.x, self.y, self.w, self.h].iter().all(|v| v.abs() < 100.0)
    }
    fn holds(&self, (x, y): (f64, f64)) -> bool {
        x >= self.x && x < self.right() && y >= self.y && y < self.bottom()
    }
    fn contains(&self, b: &Area) -> bool {
        b.x >= self.x && b.y >= self.y && b.right() <= self.right() && b.bottom() <= self.bottom()
    }
    fn union(&self, b: &Area) -> Area {
        let (x, y) = (self.x.min(b.x), self.y.min(b.y));
        Area { x, y, w: self.right().max(b.right()) - x, h: self.bottom().max(b.bottom()) - y }
    }
    fn overlap(&self, b: &Area) -> f64 {
        let w = self.right().min(b.right()) - self.x.max(b.x);
        let h = self.bottom().min(b.bottom()) - self.y.max(b.y);
        w.max(0.0) * h.max(0.0)
    }
    /// The shared part of two boxes as a share of both together.
    fn alike(&self, b: &Area) -> f64 {
        let both = self.overlap(b);
        both / (self.w * self.h + b.w * b.h - both).max(1e-9)
    }
}

/// A piece of text the camera read: what, where, and how sure the reader is (0 to 1).
#[derive(Clone, Debug, PartialEq)]
pub struct Seen {
    pub text: String,
    pub at: Area,
    pub score: f64,
}

impl Seen {
    /// (no reader gives one that long)
    fn is_usable(&self) -> bool {
        self.at.is_real() && self.text.len() <= 200
    }
}

/// Pieces of text that stand beside each other, left to right: one row of a sign or a display. A row's first piece decides what
/// belongs to it: about as high (`share`: how far the middles may be apart, by the taller one's height) and not of quite another size.
fn rows<'a>(texts: impl Iterator<Item = &'a Seen>, share: f64) -> Vec<Vec<&'a Seen>> {
    let mut sorted: Vec<&Seen> = texts.collect();
    sorted.sort_by(|a, b| a.at.mid().1.total_cmp(&b.at.mid().1));
    let mut rows: Vec<Vec<&Seen>> = Vec::new();
    for t in sorted {
        let beside = |r: &Vec<&Seen>| {
            let (a, b) = (&r[0].at, &t.at);
            (a.mid().1 - b.mid().1).abs() <= a.h.max(b.h) * share && (0.45..=2.2).contains(&(b.h / a.h))
        };
        match rows.iter_mut().find(|r| beside(r)) {
            Some(r) => r.push(t),
            None => rows.push(vec![t]),
        }
    }
    for r in &mut rows {
        r.sort_by(|a, b| a.at.x.total_cmp(&b.at.x));
    }
    rows
}
