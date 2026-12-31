//! The parts of a vehicle once it is known where they lie: how wide and how high each is drawn, on which height it
//! stands or hangs, which way its model looks, where it has a cab, a door or a lamp, and what joins it to the next one.
//!
//! The flat map (kante-map) and the rules for the 3D views (kante-rules, `vehicle_map/coaches.rs`) draw by the same
//! numbers. What stays with a host: the land, tunnels and ropes it knows, its models and its shaders.
mod assemble;
#[cfg(test)]
mod tests;
pub use assemble::{Bar, Coach, Joint, Lie, Stood};
use serde::Deserialize;

/// Bits of `Coach::flags`: a cab at its front, or at its rear.
pub const CAB_FRONT: u32 = 1;
pub const CAB_REAR: u32 = 2;
/// Not a part but a mark: its way is not known.
pub const DISC: u32 = 4;
/// Its model's rear is ahead.
pub const TURNED: u32 = 32;
/// The last part, also of one that only goes one way: its red lamps are lit.
pub const TAIL: u32 = 128;
/// It hangs in the air: there is no shade under it.
pub const HANGS: u32 = 512;

/// Two parts further from each other than this are not joined (m).
pub const APART: f64 = 4.;

/// What one is made of, as `formation/fleet.rs` answers it.
#[derive(Clone, Debug, Default, PartialEq, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Make {
    pub length: Option<f64>,
    /// Metres of each part, from the rear.
    pub parts: Vec<f64>,
    pub gap: f64,
    pub width: f64,
    /// At the front, or at both ends.
    pub cabs: u8,
    pub road: bool,
    pub hangs: bool,
    /// Built for its slope: its model's front is always the upper end.
    pub faces_up: bool,
    /// One for each part, or none: then it is a plain shape in its line's colour.
    pub looks: Vec<Look>,
    /// Metres from its rear, on its right side.
    pub doors: Vec<f64>,
    /// Metres from the floor of a cabin to its rope.
    pub arm: f64,
}

#[derive(Clone, Debug, PartialEq, Deserialize)]
#[serde(default)]
pub struct Look {
    /// Its number in the list of cars.
    pub car: i64,
    pub width: f64,
    pub height: f64,
    pub colour: Option<u32>,
    /// One can walk on into the next.
    pub joined: bool,
    /// "sbb-rabe511/end": the file and its name in there.
    pub model: String,
    pub turned: bool,
    /// What joins it to the next one: how wide, and from which height to which (m).
    pub join: Option<[f64; 3]>,
}
impl Default for Look {
    fn default() -> Self {
        let model = String::new();
        Self { car: -1, width: 0., height: 0., colour: None, joined: false, model, turned: false, join: None }
    }
}

/// The shape of one without a model: how long its nose is, how wide that is at its tip, and how high all of it is.
pub struct Plain {
    pub nose: f64,
    pub tip: f64,
    pub high: f64,
}
pub fn plain(mode: i32) -> Plain {
    let (nose, tip, high) = match mode {
        3 | 10 => (0.45, 0.90, 3.1),
        2 | 4 => (1.1, 0.80, 3.4),
        5 => (2., 0.35, 3.),
        7 | 9 => (0.3, 0.85, 2.7),
        _ => (2.6, 0.70, 4.1),
    };
    Plain { nose, tip, high }
}

/// How large a part is drawn (m).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Size {
    pub width: f64,
    pub height: f64,
}

/// As much higher as it is wider, but not so high that it looks like a tower.
fn taller(wider: f64) -> f64 {
    wider.min(2.)
}

impl Make {
    pub fn length(&self) -> f64 {
        let gaps = self.gap * self.parts.len().saturating_sub(1) as f64;
        self.length.unwrap_or_else(|| self.parts.iter().sum::<f64>() + gaps)
    }
    fn width(&self) -> f64 {
        self.width.clamp(0.5, 12.)
    }
    /// How many times as wide as it is it is drawn, `scale` points a metre: from further away wider, but not into the
    /// next track or lane, and never thinner than a line.
    pub fn wider(&self, zoom: f64, scale: f64) -> f64 {
        let w = self.width();
        let lane = if self.road {
            3.3
        } else if w >= 2.8 {
            4.
        } else {
            w + 0.4
        };
        let least = 5. + ((zoom - 15.) * 1.5).clamp(0., 3.);
        w.max(lane.min(least / scale)).max(2.5 / scale) / w
    }
    pub fn size(&self, mode: i32, part: usize, wider: f64) -> Size {
        let look = self.looks.get(part);
        Size {
            width: look.map_or(self.width, |l| l.width).clamp(0.5, 12.) * wider,
            height: look.map_or(plain(mode).high, |l| l.height).clamp(0.2, 15.) * taller(wider),
        }
    }
    /// Whether the rear and the front of a part have a cab, where the parts `seen` are all there is of it.
    pub fn cab(&self, part: usize, [from, to]: [usize; 2]) -> [bool; 2] {
        [part == from && self.cabs == 2, part + 1 == to]
    }
    pub fn is_joined(&self, part: usize) -> bool {
        self.looks.get(part).map_or(self.gap > 0., |l| l.joined)
    }
    /// What hangs stays level, over the higher one of its ends: it does not go into the slope.
    pub fn level(&self, [rear, front]: [f64; 2]) -> [f64; 2] {
        if self.hangs {
            [rear.max(front); 2]
        } else {
            [rear, front]
        }
    }
    /// Whether the model of a part looks back. `up`: whether it goes uphill.
    pub fn is_turned(&self, part: usize, up: bool) -> bool {
        self.looks.get(part).is_some_and(|l| if self.faces_up { !up } else { l.turned })
    }
}

/// Whether one goes uphill, by how high its rear and its front are; where its way is nearly level, as `before`.
pub fn climbs([rear, front]: [f64; 2], length: f64, before: bool) -> bool {
    if (front - rear).abs() < 0.03 * length {
        before
    } else {
        front > rear
    }
}
