//! Letters: swisstopo's typefaces as pictures of distances to their edge, packed into one image, and how a text is set
//! from them.
use crate::rule::SMALLER;
use crate::tile::{zigzag, Damaged, Field, Wire};
use rustc_hash::{FxHashMap, FxHashSet};
use std::sync::Arc;

/// Pixels of an em in the font files, and of the border round each letter in which the distances run out.
pub const EM: f32 = 24.;
pub const BORDER: f32 = 3.;
/// Pixels of the image's side.
pub const SHEET: u32 = 1024;

#[derive(Clone, Copy, Debug)]
pub struct Letter {
    /// Pixels in the sheet with the border; width 0: nothing to draw.
    pub at: [u16; 4],
    pub left: f32,
    pub top: f32,
    pub wide: f32,
}

/// 256 letters of a typeface.
pub type Range = (Arc<str>, u16);

#[derive(Default)]
pub struct Letters {
    fonts: FxHashMap<Arc<str>, FxHashMap<char, Letter>>,
    /// Which came; the others are asked for once they are needed.
    here: FxHashSet<Range>,
    pub wanted: FxHashSet<Range>,
    pub pixels: Vec<u8>,
    /// Rows of the sheet that changed.
    pub changed: Option<[u32; 2]>,
    /// The next free place: x, y, and how high this row is.
    free: [u32; 3],
}

impl Letters {
    pub fn new() -> Self {
        Self { pixels: vec![0; (SHEET * SHEET) as usize], ..Default::default() }
    }

    /// The letters of a text, `None` until all it needs are here.
    fn all(&mut self, font: &Arc<str>, text: &str) -> bool {
        let mut there = true;
        for c in text.chars().filter(|c| !c.is_control()) {
            let range = (font.clone(), (c as u32 / 256).min(255) as u16);
            if !self.here.contains(&range) {
                self.wanted.insert(range);
                there = false;
            }
        }
        there
    }

    /// A font file. `None`: there is none, and its letters are left out.
    pub fn add(&mut self, range: Range, file: Option<&[u8]>) {
        self.wanted.remove(&range);
        let letters = file.and_then(|f| read(&crate::tile::plain(f)).ok()).unwrap_or_default();
        for (c, l, picture) in letters {
            let (w, h) = (l.at[2], l.at[3]);
            let place = if w > 0 { self.room(w.into(), h.into()) } else { Some([0, 0]) };
            // (full: with our five typefaces' Latin letters it is a third. What has no room is not written.)
            let Some([x, y]) = place else { continue };
            for row in 0..usize::from(h) {
                let to = (y as usize + row) * SHEET as usize + x as usize;
                self.pixels[to..to + usize::from(w)]
                    .copy_from_slice(&picture[row * usize::from(w)..][..usize::from(w)]);
            }
            if h > 0 {
                let [low, high] = self.changed.unwrap_or([y, y]);
                self.changed = Some([low.min(y), high.max(y + u32::from(h))]);
            }
            let letter = Letter { at: [x as u16, y as u16, w, h], ..l };
            self.fonts.entry(range.0.clone()).or_default().insert(c, letter);
        }
        self.here.insert(range);
    }

    fn room(&mut self, w: u32, h: u32) -> Option<[u32; 2]> {
        let [x, y, high] = self.free;
        let [x, y, high] = if x + w > SHEET { [0, y + high + 1, 0] } else { [x, y, high] };
        if y + h > SHEET {
            return None;
        }
        self.free = [x + w + 1, y, high.max(h)];
        Some([x, y])
    }
}

type Read = Vec<(char, Letter, Vec<u8>)>;

fn read(file: &[u8]) -> Result<Read, Damaged> {
    let mut out = vec![];
    let mut wire = Wire(file);
    while let Some(field) = wire.field()? {
        let (1, Field::Bytes(stack)) = field else { continue };
        let mut wire = Wire(stack);
        while let Some(field) = wire.field()? {
            let (3, Field::Bytes(letter)) = field else { continue };
            let (mut c, mut picture, mut n) = (0, &[][..], [0i64; 5]);
            let mut wire = Wire(letter);
            while let Some(field) = wire.field()? {
                match field {
                    (1, Field::Number(v)) => c = v as u32,
                    (2, Field::Bytes(b)) => picture = b,
                    // Width, height, then from the pen to its left and its top, and how far the pen goes on.
                    (key @ (3 | 4 | 7), Field::Number(v)) => n[key as usize - 3] = v as i64,
                    (key @ (5 | 6), Field::Number(v)) => n[key as usize - 3] = zigzag(v),
                    _ => {}
                }
            }
            let side = |v: i64| if v > 0 { (v as usize).saturating_add(2 * BORDER as usize) } else { 0 };
            let (w, h) = (side(n[0]), side(n[1]));
            let Some(c) = char::from_u32(c) else { continue };
            let fits = w <= 256 && h <= 256 && w * h == picture.len() && w > 0;
            let at = if fits { [0, 0, w as u16, h as u16] } else { [0; 4] };
            let letter = Letter { at, left: n[2] as f32, top: n[3] as f32, wide: n[4] as f32 };
            out.push((c, letter, if fits { picture.to_vec() } else { vec![] }));
        }
    }
    Ok(out)
}

/// How a text is to be set; lengths in em.
#[derive(Clone, Debug, PartialEq)]
pub struct Setting {
    pub font: Arc<str>,
    pub line: f32,
    pub widest: f32,
    pub apart: f32,
    /// 0 to the left, 0.5 in the middle, 1 to the right.
    pub justify: f32,
}

#[derive(Clone, Copy, Debug)]
pub struct Set {
    pub letter: Letter,
    /// Where the letter hangs, pixels of the font file from the top left of the block.
    pub x: f32,
    pub y: f32,
    pub scale: f32,
}

/// A text that is set.
#[derive(Clone, Debug, Default)]
pub struct Block {
    pub letters: Vec<Set>,
    /// Pixels of the font file.
    pub size: [f32; 2],
}

/// From the middle of a line up to where the letters' `top` counts from, as MapLibre has it.
const HANG: f32 = 17.;

impl Letters {
    /// `None` until its letters are here.
    pub fn set(&mut self, text: &str, how: &Setting) -> Option<Block> {
        if !self.all(&how.font, text) {
            return None;
        }
        let empty = FxHashMap::default();
        let font = self.fonts.get(&how.font).unwrap_or(&empty);
        let apart = how.apart * EM;
        let mut lines: Vec<(Vec<Set>, f32)> = vec![];
        let mut scale = 1.;
        for paragraph in text.split('\n') {
            // (the sizes go on over a line break)
            let mut letters: Vec<(char, Option<Letter>, f32)> = vec![];
            for c in paragraph.chars() {
                if SMALLER.contains(c) {
                    scale = 0.75;
                } else {
                    letters.push((c, font.get(&c).copied(), scale));
                }
            }
            let wide = |l: &(char, Option<Letter>, f32)| l.1.map_or(0., |g| g.wide * l.2 + apart);
            let mut from = 0;
            for to in breaks(&letters.iter().map(|l| (l.0, wide(l))).collect::<Vec<_>>(), how.widest * EM) {
                let mut x = 0.;
                let mut line = vec![];
                let words = letters[from..to].iter().skip_while(|l| l.0.is_whitespace());
                for l in words {
                    if let Some(letter) = l.1 {
                        line.push(Set { letter, x, y: 0., scale: l.2 });
                    }
                    x += wide(l);
                }
                // (a space at the end counts for nothing)
                while line.last().is_some_and(|s| s.letter.at[2] == 0) {
                    x = line.pop().map_or(x, |s| s.x);
                }
                lines.push((line, (x - apart).max(0.)));
                from = to;
            }
        }
        let widest = lines.iter().map(|l| l.1).fold(0., f32::max);
        let high = how.line * EM;
        let mut out = Block { letters: vec![], size: [widest, 0.] };
        for (line, long) in lines {
            let left = (widest - long) * how.justify;
            let most = line.iter().map(|s| s.scale).reduce(f32::max).unwrap_or(1.);
            // (smaller ones stand on the same line)
            let top = out.size[1] + high / 2. - HANG;
            let hung = line.into_iter().map(|s| Set { x: s.x + left, y: top + (most - s.scale) * EM, ..s });
            out.letters.extend(hung);
            out.size[1] += high * most;
        }
        Some(out)
    }
}

/// Where a line ends: after which letters. All of them about as long, none much longer than `widest`.
fn breaks(letters: &[(char, f32)], widest: f32) -> Vec<usize> {
    let whole: f32 = letters.iter().map(|l| l.1).sum();
    if whole <= widest || widest <= 0. {
        return vec![letters.len()];
    }
    let ideal = whole / (whole / widest).ceil();
    // The best way to come to each place where a line may end: (place, its x, cost, the one before).
    let mut best: Vec<(usize, f32, f32, usize)> = vec![(0, 0., 0., 0)];
    let mut x = 0.;
    for (i, &(c, wide)) in letters.iter().enumerate() {
        let is_last = i + 1 == letters.len();
        let may = c.is_whitespace() || matches!(c, '-' | '/' | '\u{ad}' | '\u{2013}');
        if !c.is_whitespace() {
            x += wide;
        }
        if may || is_last {
            let cost = |long: f32| {
                let off = (long - ideal).powi(2);
                match (is_last, long < ideal) {
                    (true, true) => off / 2.,
                    (true, false) => off * 2.,
                    _ => off,
                }
            };
            let (from, cost) = (0..best.len())
                .map(|b| (b, best[b].2 + cost(x - best[b].1)))
                .min_by(|a, b| a.1.total_cmp(&b.1))
                .unwrap_or((0, 0.));
            best.push((i + 1, if c.is_whitespace() { x + wide } else { x }, cost, from));
        }
        if c.is_whitespace() {
            x += wide;
        }
    }
    let mut out = vec![];
    let mut at = best.len() - 1;
    while at > 0 {
        out.push(best[at].0);
        at = best[at].3;
    }
    out.reverse();
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn lines_are_broken_evenly() {
        let text: Vec<(char, f32)> = "Bern Wankdorf Nord".chars().map(|c| (c, 10.)).collect();
        assert_eq!(breaks(&text, 500.), [18]);
        // (a short last line is less bad than a long one)
        assert_eq!(breaks(&text, 100.), [14, 18]);
        assert_eq!(breaks(&text, 70.), [5, 14, 18]);
        let long: Vec<(char, f32)> = "Eisenbahnviadukt".chars().map(|c| (c, 10.)).collect();
        assert_eq!(breaks(&long, 50.), [16]);
    }
}
