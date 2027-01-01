//! Where the app sent the camera, and what is chosen on the map: what becomes of both when a card comes over it, later
//! than the camera was sent, or higher than anybody knew. Every app only says what lies over the map now (`Touch::cover`).
use crate::camera::Camera;
use glam::DVec2;

/// Seconds in which the camera goes along with a sheet.
pub(crate) const SHEET: f64 = 0.5;
/// Where the camera was sent counts for so many looks after it has come to rest, so many seconds apart. They are looks and
/// not a time: where frames come late, as while the app builds the very card that is to come, nothing has passed.
const LOOKS: u8 = 3;
const APART: f64 = 0.4;
/// What is chosen has this much room between it and what lies over the map: left, top, right, bottom. A pin stands over
/// its place.
const ROOM: [f64; 4] = [20., 60., 20., 40.];
/// Points in height of which nothing can be made use of.
const STRIP: f64 = 80.;
/// What is fitted has this much at least, points and of the whole, and if that is less, the share: first the room round it gets
/// less, then it goes under what lies over the edges.
const LEAST: (f64, f64) = (68., 0.22);

/// What the camera is to show.
#[derive(Clone, Debug, PartialEq)]
pub enum Goal {
    View(Camera),
    /// All of these, so far from what lies over the edges, and no nearer than `nearest`. `bearing`: no number, as it is.
    Places {
        places: Vec<DVec2>,
        apart: [f64; 4],
        nearest: f64,
        bearing: f64,
    },
}
impl Goal {
    /// The camera that shows it while `covered` lies over the edges. `None`: there is nothing to show.
    pub fn with(&self, camera: &Camera, covered: [f64; 4], lies: impl Fn(f64) -> f64) -> Option<Camera> {
        match self {
            Self::View(to) => Some(Camera { covered, size: camera.size, ..*to }),
            Self::Places { places, apart, nearest, bearing } => {
                let free = edges(camera.size, covered, *apart);
                let bearing = if bearing.is_finite() { *bearing } else { camera.bearing };
                Camera { covered, bearing, ..*camera }.fit(places, free, *nearest, lies)
            }
        }
    }
}

/// What the places keep clear of: all of what lies over the edges and the room round them, where there is enough of it.
fn edges(size: DVec2, covered: [f64; 4], apart: [f64; 4]) -> [f64; 4] {
    let mut out = [0.; 4];
    for (k, all) in [(0, size.x), (1, size.y)] {
        let (under, round) = (covered[k] + covered[k + 2], apart[k] + apart[k + 2]);
        let most = all - LEAST.0.min(all * LEAST.1);
        let (cover, room) = (share(most, under), share(most - under, round));
        for i in [k, k + 2] {
            out[i] = covered[i] * cover + apart[i] * room;
        }
    }
    out
}
/// How much of it there can be, 0…1.
fn share(room: f64, of: f64) -> f64 {
    if of <= room {
        1.
    } else {
        (room / of).max(0.)
    }
}

/// Where the camera was sent last. What comes over the map in the next moments still belongs to that (`is_fresh`).
#[derive(Clone, Debug)]
pub(crate) struct Aim {
    pub goal: Goal,
    looks: u8,
    /// When the next look is due; `None`: it is not at rest there.
    pub next: Option<f64>,
}
impl Aim {
    pub fn new(goal: Goal) -> Self {
        Self { goal, looks: LOOKS, next: None }
    }
    pub fn is_fresh(&self) -> bool {
        self.looks > 0
    }
    /// A frame in which the camera rests where it was sent.
    pub fn look(&mut self, now: f64) {
        match self.next {
            Some(at) if now < at => return,
            Some(_) => self.looks = self.looks.saturating_sub(1),
            None => {}
        }
        self.next = self.is_fresh().then_some(now + APART);
    }
}

/// What was told while the camera could not do anything about it: what lay over the edges before, and whether what is
/// chosen was chosen only then.
#[derive(Clone, Copy, Debug)]
pub(crate) struct Late {
    pub was: [f64; 4],
    pub is_new: bool,
}

pub(crate) fn alike(a: [f64; 4], b: [f64; 4]) -> bool {
    a.iter().zip(b).all(|(a, b)| (a - b).abs() < 0.2)
}
pub(crate) fn lies_in([low, high]: [DVec2; 2], p: DVec2) -> bool {
    p.cmpge(low).all() && p.cmple(high).all()
}

/// The camera that has `chosen` in the middle of the free part, moved up or down only. `None`: it is well seen, or it is
/// not for the camera to bring it back: what the traveller has moved away from stays there.
/// - `covered`: what lies over the edges now; `was`: before
pub(crate) fn bring_out(
    camera: &Camera,
    chosen: DVec2,
    covered: [f64; 4],
    Late { was, is_new }: Late,
) -> Option<Camera> {
    let (p, _) = camera.see(&camera.clip(), chosen)?;
    let [low, high] = camera.free(covered);
    if high.y - low.y <= STRIP || !lies_in([DVec2::ZERO, camera.size], p) {
        return None;
    }
    let [_, top, _, bottom] = ROOM.map(|r| r.min((high.y - low.y) / 2. - 1.));
    if (low.y + top..=high.y - bottom).contains(&p.y) || !(is_new || lies_in(camera.free(was), p)) {
        return None;
    }
    let middle = camera.place(DVec2::new((low.x + high.x) / 2., p.y))?;
    Some(Camera { middle, covered, ..*camera })
}

/// Whether a place is well seen with this camera.
pub fn is_in_sight(camera: &Camera, place: DVec2, covered: [f64; 4]) -> bool {
    let [low, high] = camera.free(covered);
    let [left, top, right, bottom] = ROOM;
    let seen = camera.see(&camera.clip(), place);
    seen.is_some_and(|(p, _)| lies_in([low + DVec2::new(left, top), high - DVec2::new(right, bottom)], p))
}

#[cfg(test)]
mod tests;
