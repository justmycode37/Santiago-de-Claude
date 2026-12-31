//! A hole of a tunnel's front as it is built: for what is drawn of it and for the land round it, which have to agree to the
//! centimetre. Metres round the front's middle, and above its floor.
use super::file::{File, Front, Hole};
use crate::line::way;
use crate::right;
use glam::{DVec2, DVec3, Vec3Swizzles as _};

/// Metres from the front to the back of its wall.
pub const WALL: f64 = 0.65;
/// Metres one looks in; behind that nothing is built but the outside of a tube that stands free for longer.
pub const INSIDE: f64 = 36.;

#[derive(Clone)]
pub struct Mouth<'a> {
    pub front: &'a Front,
    pub hole: &'a Hole,
    /// Of its file's.
    pub number: usize,
    /// The middle of its floor, from the front inwards.
    pub line: Vec<DVec3>,
    /// How high its ceiling is there, metres above the floor: it comes down behind the front where the land over it does.
    pub high: Vec<f64>,
    /// Where it goes in.
    pub way: DVec2,
    /// How much of a metre along the front is one across the way in, and how far the front leans: metres further in for each metre
    /// to the right.
    pub share: f64,
    pub lean: f64,
    /// Its middle on the front, metres to the right of the front's, and half of what it takes up there.
    pub middle: f64,
    pub half: f64,
    /// Metres behind the front the land's step stands, inside of the wall; more where the tube stands free before the slope.
    pub step: f64,
}

/// A section of a tube: its middle, what is to its right there, along the front where that is askew, and straight across the way;
/// how far inside it is, and how high there.
#[derive(Clone, Copy)]
pub struct Section {
    pub p: DVec3,
    pub right: DVec2,
    pub across: DVec2,
    pub along: f64,
    pub high: f64,
}

impl<'a> Mouth<'a> {
    /// None: the file has nothing of which that could be told.
    fn new(file: &'a File, front: &'a Front, number: usize) -> Option<Self> {
        let hole = &file.holes[number];
        let line = file.points[hole.line.clone()].to_vec();
        let high = file.lower[hole.line.clone()].iter().map(|l| hole.high - l).collect();
        let [a, b, ..] = line[..] else { return None };
        let way = way((b - a).xy());
        // (the file has none that lies flatter against its front than some 60°)
        let share = front.right.dot(right(way));
        (share > 0.4).then(|| Self {
            number,
            way,
            share,
            high,
            lean: front.right.dot(way) / share,
            middle: a.xy().dot(front.right),
            half: hole.wide / 2. / share,
            step: if hole.deep > 1.05 { hole.deep } else { 0.35 },
            front,
            hole,
            line,
        })
    }
    /// Those of a front from left to right.
    pub fn all(file: &'a File, front: &'a Front) -> Vec<Self> {
        let mut all: Vec<_> = front.holes.clone().filter_map(|h| Self::new(file, front, h)).collect();
        all.sort_by(|a, b| a.middle.total_cmp(&b.middle));
        all
    }
    pub fn is_free(&self) -> bool {
        self.step > 1.
    }
    /// Metres its floor rises for each metre inwards.
    pub fn rise(&self) -> f64 {
        let v = self.line[1] - self.line[0];
        v.z / v.xy().length().max(0.1)
    }
    /// Metres its way outside climbs for each metre out from the front.
    pub fn slope(&self) -> f64 {
        let v = self.hole.before - self.line[0];
        let long = v.xy().length();
        (if long > 3. { v.z / long } else { -self.rise() }).clamp(-0.25, 0.25)
    }
    /// Metres above its floor up to which something is built before the land that is left out: the front's wall, or the tube's outside
    /// with the slope round it.
    pub fn crown(&self) -> f64 {
        if self.is_free() {
            self.hole.high + 0.4
        } else {
            self.front.top - 0.15 - self.line[0].z
        }
    }
    /// How far the front's wall reaches from its middle to both sides.
    pub fn walls(&self) -> [f64; 2] {
        [self.middle + self.front.ends[0], self.front.ends[1] - self.middle]
    }
    /// Where its line is after so many metres, and which way it goes there.
    pub fn end(&self, far: f64) -> (DVec3, DVec2) {
        let (mut out, mut left) = ((self.line[0], self.way), far);
        for w in self.line.windows(2).filter(|w| w[0].xy() != w[1].xy()) {
            if left <= 0.05 {
                break;
            }
            let long = w[0].xy().distance(w[1].xy());
            out = (w[0].lerp(w[1], (left / long).min(1.)), way((w[1] - w[0]).xy()));
            left -= long;
        }
        out
    }
    /// A place so far along the way in from the front and so far to the right, both along the front's own lie.
    pub fn place(&self, inside: f64, right: f64) -> DVec2 {
        self.line[0].xy() + self.way * (inside / self.share) + self.front.right * right
    }

    /// The sections along the tube, up to so many metres. The first lies on the front, however askew that is, and so does the last
    /// when the other end is seen: the two halves meet there.
    pub fn sections(&self, far: f64) -> Vec<Section> {
        let l = &self.line;
        let long: f64 = l.windows(2).map(|w| w[0].xy().distance(w[1].xy())).sum();
        let stays = self.half * self.lean.abs() * self.share > long * 0.7;
        let (mut out, mut s): (Vec<Section>, f64) = (vec![], 0.);
        for i in 0..l.len() {
            if i > 0 {
                s += l[i].xy().distance(l[i - 1].xy());
            }
            let d = if i == 0 { self.way } else { way((l[(i + 1).min(l.len() - 1)] - l[i - 1]).xy()) };
            let lean = self.lean * if stays { 1. } else { 1. - s / long };
            let now = Section { p: l[i], right: right(d) + d * lean, across: right(d), along: s, high: self.high[i] };
            if s > far + 0.5 && i > 0 {
                let a = out[out.len() - 1];
                let t = (far - a.along) / (s - a.along);
                if t >= 0.01 {
                    out.push(Section {
                        p: a.p.lerp(now.p, t),
                        right: a.right.lerp(now.right, t),
                        across: way(a.across.lerp(now.across, t)),
                        along: far,
                        high: a.high + (now.high - a.high) * t,
                    });
                }
                break;
            }
            out.push(now);
        }
        out
    }
}

/// The opening of a hole, from its left foot over its top to the right one: metres to the right of its middle, and above its floor.
/// - `out`: metres outside of that
pub fn opening(h: &Hole, out: f64) -> Vec<DVec2> {
    let (half, high) = (h.wide / 2., h.high);
    let k = DVec2::new(1. + out / half, 1. + out / high);
    let mut all = vec![DVec2::new(-half, 0.)];
    if h.is_arch {
        // (as high as they are wide the usual ones are half a circle; wide ones are flatter)
        let (round, n) = (half.min(high * 0.55), 8);
        all.extend((0..=n).map(|i| {
            let (y, x) = (std::f64::consts::PI * (1. - f64::from(i) / f64::from(n))).sin_cos();
            DVec2::new(x * half, high - round + y * round)
        }));
    } else {
        all.extend([DVec2::new(-half, high), DVec2::new(half, high)]);
    }
    all.push(DVec2::new(half, 0.));
    all.into_iter().map(|p| p * k).collect()
}

impl Front {
    /// Between which places, metres to the right of its middle, its wall is as high as `top`: over its openings and a little beside
    /// them.
    pub fn flat(&self, mouths: &[Mouth]) -> [f64; 2] {
        let from = mouths.iter().map(|m| m.middle - m.half).fold(f64::INFINITY, f64::min);
        let to = mouths.iter().map(|m| m.middle + m.half).fold(f64::NEG_INFINITY, f64::max);
        [(from - 0.9).max(-self.ends[0]), (to + 0.9).min(self.ends[1])]
    }
    /// The top of its wall from left to right: metres to the right of its middle, and over its sea.
    pub fn brow(&self, mouths: &[Mouth]) -> Vec<DVec2> {
        let [a, b] = self.flat(mouths);
        let mut line = vec![DVec2::new(a, self.top), DVec2::new(b, self.top)];
        if self.ends[0] > -a + 0.1 {
            line.insert(0, DVec2::new(-self.ends[0], self.ends_up[0]));
        }
        if self.ends[1] > b + 0.1 {
            line.push(DVec2::new(self.ends[1], self.ends_up[1]));
        }
        line
    }
}
/// The height of a line of corners from left to right.
pub fn height(line: &[DVec2], v: f64) -> f64 {
    match line.iter().position(|p| p.x >= v) {
        None => line[line.len() - 1].y,
        Some(0) => line[0].y,
        Some(i) => {
            let (a, b) = (line[i - 1], line[i]);
            a.y + (b.y - a.y) * (v - a.x) / (b.x - a.x).max(1e-6)
        }
    }
}
