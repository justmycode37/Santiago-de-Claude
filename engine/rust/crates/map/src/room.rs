//! Which signs over the map have room, and where their names go: the same for those the engine draws (src/transit) and
//! those a host draws itself (`HostSigns`).
use crate::land::Eye;
use crate::mercator;
use glam::DVec2;
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};

/// Left, top, right, bottom, points.
#[derive(Clone, Copy, Default, Serialize, Deserialize, Debug, PartialEq)]
pub(crate) struct Rect(pub [f64; 4]);
impl Rect {
    pub fn new(p: DVec2, h: DVec2) -> Self {
        Self([p.x - h.x, p.y - h.y, p.x + h.x, p.y + h.y])
    }
    pub fn center(self) -> DVec2 {
        let [a, b, c, d] = self.0;
        DVec2::new(a + c, b + d) / 2.
    }
    pub fn half(self) -> DVec2 {
        let [a, b, c, d] = self.0;
        DVec2::new(c - a, d - b) / 2.
    }
    /// Less than two points are between them.
    pub fn meets(self, b: Self) -> bool {
        ((self.center() - b.center()).abs() - (self.half() + b.half())).max_element() < 2.
    }
    pub fn distance(self, p: DVec2) -> f64 {
        ((p - self.center()).abs() - self.half()).max(DVec2::ZERO).length()
    }
    pub fn inside(self, view: Self) -> bool {
        let [x, y, r, b] = self.0;
        let [l, t, w, h] = view.0;
        x >= l && y >= t && r <= w && b <= h
    }
    fn at(self, p: DVec2) -> Self {
        let [x, y, r, b] = self.0;
        Self([x + p.x, y + p.y, r + p.x, b + p.y])
    }
    fn with(self, o: Self) -> Self {
        let ([a, b, c, d], [e, f, g, h]) = (self.0, o.0);
        Self([a.min(e), b.min(f), c.max(g), d.max(h)])
    }
}

/// Where a name goes: the first of its sides that is free; what is chosen says its name even over its neighbours.
pub(crate) fn side(
    mut sides: impl Iterator<Item = (usize, Rect)> + Clone,
    is_free: impl Fn(Rect) -> bool,
    always: bool,
) -> Option<(usize, Rect)> {
    let free = sides.clone().find(|(_, name)| is_free(*name));
    free.or_else(|| sides.next().filter(|_| always))
}

/// A sign that the host draws.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Sign {
    id: String,
    /// Longitude and latitude.
    at: [f64; 2],
    /// From its place.
    icon: Rect,
    /// Where its name can go, the best place first, from its place too.
    names: Vec<Rect>,
    /// Smaller goes first.
    order: f64,
    /// It is not there where it has no room: of two that would lie on each other only one is.
    #[serde(default)]
    gives: bool,
    /// The one that is chosen is there, and says its name, whatever it covers.
    #[serde(default)]
    always: bool,
    /// It is on its way somewhere: the map's own names do not make room for it.
    #[serde(default)]
    moves: bool,
}
#[derive(Default, Deserialize)]
struct Told {
    signs: Vec<Sign>,
    /// What of the host's lies over the map: no sign and no name is there.
    boxes: Vec<Rect>,
}

/// Two round signs may touch, and this share of their size more.
const TOUCH: f64 = 0.08;
/// Names are looked after so far beyond the edges of the screen.
const BESIDE: f64 = 60.;
/// A sign so many times as far away as the middle is none to be read.
const FAR: f64 = 8.;
const GONE: i32 = -2;
const BARE: i32 = -1;

/// The signs of a host that draws them itself: it says what there is, and asks where there is room.
#[derive(Default)]
pub(crate) struct HostSigns {
    told: Told,
    /// What each was given last.
    given: FxHashMap<String, i32>,
    /// What those with a name cover, from their place in the world.
    taken: Vec<(DVec2, Rect)>,
}

impl HostSigns {
    pub fn update(&mut self, json: &str) -> bool {
        let told = serde_json::from_str(json).map_err(|e| log::error!("the signs cannot be read: {e}"));
        told.map(|t| self.told = t).is_ok()
    }

    /// What those that have a name cover in this frame.
    pub fn seen<'a>(&'a self, eye: &'a Eye) -> impl Iterator<Item = Rect> + 'a {
        self.taken.iter().filter_map(|(place, r)| Some(r.at(eye.spot(*place)?.0)))
    }

    /// For each of them, as they were told: -2 it has no room, -1 its name has none, else which of `names` it has.
    pub fn lay(&mut self, eye: &Eye) -> String {
        let Told { signs, boxes } = &self.told;
        let seen: Vec<_> = signs
            .iter()
            .map(|s| eye.spot(mercator(s.at[0], s.at[1])).filter(|(_, far)| *far < FAR).map(|(p, _)| p))
            .collect();
        let was = |i: usize| self.given.get(&signs[i].id).copied().unwrap_or(GONE);
        let mut order: Vec<usize> = (0..signs.len()).collect();
        // (one that is seen goes before one that is not: none comes and goes while others come into view)
        order.sort_by(|&a, &b| {
            let first = |i: usize| (!signs[i].always, signs[i].gives && was(i) == GONE);
            let (x, y) = (&signs[a], &signs[b]);
            first(a).cmp(&first(b)).then(x.order.total_cmp(&y.order)).then_with(|| x.id.cmp(&y.id))
        });
        let mut round: Vec<(DVec2, f64)> = vec![];
        let mut out = vec![GONE; signs.len()];
        for &i in &order {
            let (s, Some(p)) = (&signs[i], seen[i]) else { continue };
            let icon = s.icon.at(p);
            let (at, r) = (icon.center(), icon.half().x);
            if s.gives {
                let is_taken = || {
                    boxes.iter().any(|b| b.distance(at) < r)
                        || round.iter().any(|(o, q)| o.distance(at) < (q + r) * (1. - TOUCH))
                };
                if !s.always && is_taken() {
                    continue;
                }
                round.push((at, r));
            }
            out[i] = BARE;
        }
        let screen = Rect([0., 0., eye.camera.size.x, eye.camera.size.y]);
        let is_near = |p: DVec2| screen.distance(p) <= BESIDE;
        let there = |i: usize| seen[i].filter(|p| out[i] != GONE && is_near(*p));
        let mut taken: Vec<_> = (0..signs.len()).filter_map(|i| Some((i, signs[i].icon.at(there(i)?)))).collect();
        order.sort_by(|&a, &b| {
            let (x, y) = (&signs[a], &signs[b]);
            y.always.cmp(&x.always).then(x.order.total_cmp(&y.order)).then(a.cmp(&b))
        });
        let mut names = vec![];
        for i in order {
            let (s, Some(p)) = (&signs[i], there(i)) else { continue };
            // (where it was it stays while there is room: it does not hop)
            let last = usize::try_from(was(i)).ok().filter(|n| *n < s.names.len());
            let sides = last.into_iter().chain(0..s.names.len()).map(|n| (n, s.names[n].at(p)));
            let is_free = |r: Rect| {
                !boxes.iter().any(|b| r.meets(*b)) && !taken.iter().any(|(owner, t)| *owner != i && r.meets(*t))
            };
            let Some((n, name)) = side(sides, is_free, s.always) else { continue };
            taken.push((i, name));
            names.push((i, n));
        }
        self.taken.clear();
        for (i, n) in names {
            out[i] = n as i32;
            let s = &signs[i];
            if !s.moves {
                self.taken.push((mercator(s.at[0], s.at[1]), s.icon.with(s.names[n])));
            }
        }
        self.given = signs.iter().zip(&out).map(|(s, n)| (s.id.clone(), *n)).collect();
        serde_json::to_string(&out).unwrap_or_default()
    }
}

#[cfg(test)]
mod tests;
