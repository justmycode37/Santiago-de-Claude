//! Signs of the host's own over the map: the places, areas and lines of an add-on. They make way for all that the
//! journey and the stops have there, and the map's names make way for them.
use super::paint::{rgba, Icon, Mark, Scene};
use super::{art, valid, world, Art, Hit, Point, View};
use crate::layers::Frame;
use glam::DVec2;
use serde::Deserialize;
use std::collections::BTreeMap;

/// Over all that a traveller asked for: see the priorities in `Transit::render`.
pub(super) const PRIORITY: u8 = 11;
/// Zooms in which it comes.
const FADE: f64 = 0.3;
/// Points from one name along a line to the next, as the map lies at a whole zoom.
const APART: f64 = 320.;
const SIZE: f32 = 12.;

#[derive(Deserialize)]
#[serde(default, rename_all = "camelCase", deny_unknown_fields)]
pub(super) struct Sign {
    id: String,
    at: Point,
    /// As a pin's; none: only its name is written, `room` points from the middle of what the host has there.
    glyph: String,
    room: f64,
    name: String,
    /// The name is written along this line instead.
    along: Vec<Point>,
    /// From, and up to.
    zooms: [f64; 2],
    /// From which zoom it says its name.
    named: f64,
    /// Of two that have no room together, the lower one is there.
    order: usize,
    alpha: f64,
    #[serde(skip)]
    art: Art,
    #[serde(skip)]
    place: DVec2,
    #[serde(skip)]
    line: Line,
}
impl Default for Sign {
    fn default() -> Self {
        Self {
            id: String::new(),
            at: [0.; 2],
            glyph: String::new(),
            room: 0.,
            name: String::new(),
            along: vec![],
            zooms: [0., 99.],
            named: 0.,
            order: 0,
            alpha: 1.,
            art: Art::new(),
            place: DVec2::ZERO,
            line: Line::default(),
        }
    }
}

/// In the measure of the world.
#[derive(Default)]
struct Line {
    points: Vec<DVec2>,
    length: f64,
    low: DVec2,
    high: DVec2,
}
impl Line {
    fn new(points: Vec<DVec2>) -> Self {
        Self {
            length: points.windows(2).map(|w| w[0].distance(w[1])).sum(),
            low: points.iter().copied().reduce(DVec2::min).unwrap_or_default(),
            high: points.iter().copied().reduce(DVec2::max).unwrap_or_default(),
            points,
        }
    }
}

type Sets = BTreeMap<String, Vec<Sign>>;

/// Reads once what each frame needs of them.
pub(super) fn ready(mut list: Vec<Sign>) -> Vec<Sign> {
    list.retain(|s| if s.along.is_empty() { valid(s.at) } else { s.along.iter().all(|p| valid(*p)) });
    for s in &mut list {
        s.art = art(&s.glyph);
        s.place = world(s.at);
        s.line = Line::new(std::mem::take(&mut s.along).into_iter().map(world).collect());
    }
    list
}

impl Sign {
    fn alpha(&self, zoom: f64) -> f64 {
        let [from, to] = self.zooms;
        if zoom >= to {
            return 0.;
        }
        self.alpha * ((zoom - from) / FADE).clamp(0., 1.)
    }
}

pub(super) fn show<'a>(v: &View<'_>, sets: &'a Sets, scene: &mut Scene<'a>) {
    for (set, signs) in sets {
        for s in signs.iter().filter(|s| s.line.points.is_empty()) {
            let alpha = s.alpha(v.zoom);
            if alpha <= 0. || s.place.cmplt(v.low).any() || s.place.cmpgt(v.high).any() {
                continue;
            }
            let Some(p) = v.see(s.place) else { continue };
            let icon = if s.glyph.is_empty() { Icon::Name(s.room) } else { Icon::Glyph(&s.art, 0) };
            let mut mark = Mark::new(p, icon, PRIORITY);
            (mark.order, mark.alpha) = (s.order, alpha);
            if !s.id.is_empty() {
                mark.hit = Some(Hit::new("sign", &format!("{set}/{}", s.id), s.at, &s.name));
            }
            if v.zoom >= s.named {
                mark.label(&s.name, SIZE);
            }
            scene.marks.push(mark);
        }
    }
}

/// The names along lines, where all else has left room.
pub(super) fn write(v: &View<'_>, sets: &Sets, f: &mut Frame<'_>) {
    let apart = APART / (512. * v.zoom.floor().exp2());
    let rgb = v.ink();
    for s in sets.values().flatten().filter(|s| !s.name.is_empty() && !s.line.points.is_empty()) {
        let alpha = s.alpha(v.zoom);
        let l = &s.line;
        if alpha <= 0. || v.zoom < s.named || l.high.cmplt(v.low).any() || l.low.cmpgt(v.high).any() {
            continue;
        }
        // (an odd number of them: one is always in the middle)
        let half = (l.length / 2. / apart) as i32;
        for i in -half..=half {
            let share = 0.5 + f64::from(i) * apart / l.length;
            let Some(p) = point(&l.points, share * l.length) else { continue };
            if p.cmplt(v.low).any() || p.cmpgt(v.high).any() || v.see(p).is_none() {
                continue;
            }
            f.along((&l.points, share), &s.name, SIZE - 1., rgba(rgb, alpha), rgba(v.paper(), alpha * 0.9), 1.5);
        }
    }
}
fn point(line: &[DVec2], mut far: f64) -> Option<DVec2> {
    for w in line.windows(2) {
        let long = w[0].distance(w[1]);
        if far <= long && long > 0. {
            return Some(w[0].lerp(w[1], far / long));
        }
        far -= long;
    }
    None
}
