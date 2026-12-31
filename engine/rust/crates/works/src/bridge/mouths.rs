//! Where a way goes into a covered bridge and out of it (`bridge-mouths.txt`, made by `make-bridge-mouths.py`).
//!
//! swisstopo has a covered bridge as a closed box among its houses: a road or a path would run against a wall. An opening is one
//! face just before that wall, in which the shader draws what one would see behind it. The houses themselves stay as they are.
use super::index::{Square, LEVEL};
use super::mesh::{Corner, Layer, Maker, MOUTH};
use crate::mercator;
use glam::{DVec2, DVec3};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize)]
pub struct Mouth {
    /// The middle of its floor, on the wall: longitude and latitude, and metres above the sea there.
    pub place: DVec2,
    pub floor: f64,
    /// Where the wall looks: out of the bridge, east and north, of one metre.
    pub out: DVec2,
    pub wide: f64,
    /// Metres above the floor, for whoever stands before it: at its left edge, where it is highest, and at its right edge; and how
    /// far to the right of its middle it is highest.
    pub left: f64,
    pub peak: f64,
    pub right: f64,
    pub apex: f64,
    /// Metres straight in to where one sees out again; 0: one does not.
    pub through: f64,
    /// The house, by the first eight digits of its number.
    pub house: u32,
}
/// By the squares of the bridges.
#[derive(Clone, Debug, Default, Serialize, Deserialize)]
pub struct Mouths(pub FxHashMap<Square, Vec<Mouth>>);

impl Mouth {
    /// Longitude, latitude, metres above the sea of its floor, the degrees its wall looks to, how wide it is, how high (or left, peak,
    /// right and where that is), how far it is to the other end, the house.
    fn read(line: &str) -> Option<Self> {
        let w: Vec<&str> = line.split_whitespace().collect();
        let [lon, lat, floor, turn, wide, high, through, house] = w[..] else { return None };
        let number = |s: &str| s.parse::<f64>().ok().filter(|v| v.is_finite());
        let h = high.split(',').map(number).collect::<Option<Vec<_>>>()?;
        let (left, peak, right, apex) = match h[..] {
            [a] => (a, a, a, 0.),
            [a, b, c, d] => (a, b, c, d),
            _ => return None,
        };
        let turn = number(turn).filter(|t| t.abs() <= 360.)?.to_radians();
        let out = Self {
            place: DVec2::new(number(lon)?, number(lat)?),
            floor: number(floor)?,
            out: DVec2::new(turn.sin(), turn.cos()),
            wide: number(wide)?,
            left,
            peak,
            right,
            apex,
            through: number(through)?,
            house: u32::from_str_radix(house, 16).ok()?,
        };
        let is_right = out.place.x.abs() < 180.
            && out.place.y.abs() < 85.
            && (-500. ..5000.).contains(&out.floor)
            && (0.5..40.).contains(&out.wide)
            && (0. ..1000.).contains(&out.through)
            && [left, peak, right].iter().all(|h| (0.5..12.).contains(h))
            && apex.abs() <= out.wide / 2.;
        is_right.then_some(out)
    }
}
impl Mouths {
    /// One to a line. A line that says something else is left out.
    pub fn read(text: &str) -> Self {
        let mut out: FxHashMap<Square, Vec<Mouth>> = FxHashMap::default();
        for m in text.lines().filter_map(Mouth::read) {
            let at = mercator(m.place) * f64::from(1 << LEVEL);
            out.entry([at.x as u32, at.y as u32]).or_default().push(m);
        }
        Self(out)
    }
}

/// Metres an opening's face stands before its wall. (The houses' corners are rounded to a tenth of a metre, so it may still lie in
/// one by 2 cm: that it hides the wall is the depth's doing, in the shader.) And how far it goes down below its floor: the road there
/// is as high as the survey has it, give or take some decimetres, and hides what is too much.
const BEFORE: f64 = 0.05;
const BELOW: f64 = 0.35;
/// Metres that a unit of the normal's last part is of the way through.
const DEEP: f64 = 254.;
/// What `edge` holds of a mouth: half its width in the lower ten bits, 2 cm each, and in the others how high it is, 20 cm each
/// (rather too high: its own upper edge is never over the roof).
fn size(half: f64, high: f64) -> f64 {
    (half / 0.02).round().min(1023.) + 1024. * (high / 0.2 - 1e-6).ceil().min(63.)
}

impl Maker<'_> {
    /// The openings of covered bridges: two triangles each, one more up to a gable.
    pub fn mouths<'m>(&mut self, some: impl Iterator<Item = &'m Mouth>) {
        self.layer = Layer::Near;
        for m in some {
            let at = self.base.frame.metres(m.place) + m.out * BEFORE;
            let (right, half) = (DVec2::new(-m.out.y, m.out.x), m.wide / 2.);
            let (size, n) = (size(half, m.peak) / 100., m.out.extend((m.through / DEEP).min(1.)));
            let mut corner = |x: f64, up: f64| {
                let p: DVec3 = (at + right * x).extend(m.floor + up);
                self.put(Corner::new(p, n, MOUTH, up).of(x, size))
            };
            let (a, b) = (corner(-half, -BELOW), corner(half, -BELOW));
            let (c, d) = (corner(-half, m.left), corner(half, m.right));
            let is_gabled = m.peak > m.left.max(m.right) + 0.01 || m.left != m.right;
            let top = is_gabled.then(|| corner(m.apex, m.peak));
            self.quad([a, b, c, d]);
            if let Some(top) = top {
                self.quad([c, d, top, d]);
            }
        }
        self.layer = Layer::Solid;
    }
}
