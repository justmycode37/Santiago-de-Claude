//! What there is to read on the level that is shown: the numbers of its platforms, its sectors, passages, ways out and shops,
//! at the height of its floor.
use super::standing::{Pit, Standing};
use crate::layers::Frame;
use crate::transit::paint::{disc, plate, rgba, stroke};
use glam::{DVec2, DVec3};
use kante_station::architecture::levels::{signs::Sign, COVER};
use kurbo::{BezPath, PathEl};
use serde_json::json;

/// Seconds one takes to come or go.
const TAKES: f64 = 0.2;
/// A name longer than this has two lines, points.
const LONG: f32 = 150.;
/// Points from a platform's sign within which a tap is meant for it.
const NEAR: f64 = 22.;
/// On the light map and on the dark one: letters, what is behind them, the edge of a plate and what it says.
const INK: [u32; 2] = [0x444444, 0xe5e5e5];
const PAPER: [u32; 2] = [0xffffff, 0x212121];
const ACCENT: [u32; 2] = [0x176b87, 0x65b5ce];

/// Which one stays where two would lie on each other (the lower), and its words' size.
fn look(kind: &str) -> (u8, f32) {
    match kind {
        "platform" | "island" => (0, 13.),
        "passage" => (1, 13.),
        "exit" | "up" => (2, 12.),
        "shop" => (4, 11.),
        "sector" => (5, 11.),
        "tickets" => (6, 0.),
        _ => (3, 0.),
    }
}
/// What is drawn on a disc before the words, 18 points wide.
fn glyph(kind: &str) -> &'static str {
    match kind {
        "exit" => "M-3.2 5V-5H3.2V5M-5 5H5M1.2 0V.6",
        "up" => "M0 4.5V-4.5M-3.8 -.7L0 -4.5L3.8 -.7",
        "lockers" => "M-4.5 -2.5H4.5V4H-4.5ZM-1.8 -2.5V-4.5H1.8V-2.5",
        "info" => "M0 -.8V4M0 -3.8V-3.7",
        "meeting-point" => "M-5 0H-1.8M5 0H1.8M0 -5V-1.8M0 5V1.8M0 0V.1",
        "tickets" => "M-5 -3H5V-1A1 1 0 0 0 5 1V3H-5V1A1 1 0 0 0 -5 -1Z",
        _ => "",
    }
}

struct Mark {
    sign: usize,
    rank: u8,
    lines: Vec<String>,
    /// From its spot to its left upper and its right lower corner.
    ends: [DVec2; 2],
    glyph: Vec<[DVec2; 2]>,
    much: f64,
    /// Where it is in the picture; `None`: not there.
    seen: Option<DVec2>,
}
#[derive(Default)]
pub struct Signs {
    /// Of which station and floor they are.
    of: Option<(usize, usize)>,
    marks: Vec<Mark>,
    /// Those of platforms as they are asked for: what is told, and its box.
    taps: Vec<(DVec2, f64, String)>,
    last: f64,
}

/// Where it is broken in two lines, if it is too long for one.
fn broken(text: &str, size: f32, f: &mut Frame) -> Vec<String> {
    let mut wide = |s: &str| f.measure(s.trim(), size)[0];
    let whole = vec![text.to_owned()];
    if wide(text) <= LONG {
        return whole;
    }
    let after = |(i, c): (usize, char)| matches!(c, ' ' | '/' | '-').then_some(i + c.len_utf8());
    let two = text.char_indices().filter_map(after).filter(|i| *i < text.len()).map(|i| text.split_at(i));
    let best = two.map(|(a, b)| (wide(a).max(wide(b)), a, b)).min_by(|a, b| a.0.total_cmp(&b.0));
    best.map_or(whole, |(_, a, b)| vec![a.trim().into(), b.trim().into()])
}
impl Mark {
    fn new(n: usize, s: &Sign, f: &mut Frame) -> Option<Self> {
        let (rank, size) = look(&s.kind);
        let glyph = glyph(&s.kind);
        let is_plate = rank == 0;
        let lines = if size > 0. && !s.text.is_empty() { broken(&s.text, size, f) } else { vec![] };
        let lines = if is_plate { vec![s.text.clone()] } else { lines };
        let wide = lines.iter().map(|l| f.measure(l, size)[0]).fold(0., f32::max);
        let half = DVec2::new(f64::from(wide), lines.len() as f64 * f64::from(size) * 1.2) / 2.;
        let has_disc = !glyph.is_empty() || s.kind == "toilets";
        let ends = if is_plate {
            let half = DVec2::new((half.x + 4.5).max(10.), 10.);
            [-half, half]
        } else if has_disc {
            let words = if lines.is_empty() { 0. } else { 4. + half.x * 2. };
            [DVec2::new(-9., -half.y.max(9.)), DVec2::new(9. + words, half.y.max(9.))]
        } else if lines.is_empty() {
            return None;
        } else {
            [-half, half]
        };
        Some(Self { sign: n, rank, lines, ends, glyph: strokes(glyph), much: 0., seen: None })
    }
    fn draw(&self, p: DVec2, s: &Sign, f: &mut Frame) {
        let (dark, much) = (usize::from(f.dark), self.much);
        let (ink, paper) = (rgba(INK[dark], much), rgba(PAPER[dark], much));
        let size = look(&s.kind).1;
        if self.rank == 0 {
            plate(f, p, self.ends[1], 6., rgba([0xc8cbcc, 0x4a4c4e][dark], much));
            plate(f, p, self.ends[1] - 0.8, 5., paper);
            f.text(p.as_vec2().into(), &s.text, size, rgba(ACCENT[dark], much), [0; 4], 0.);
            return;
        }
        let has_disc = self.ends[0].x == -9. && (!self.glyph.is_empty() || s.kind == "toilets");
        if has_disc {
            disc(f, p + DVec2::Y * 0.5, 9.8, rgba(0, 0.12 * much));
            disc(f, p, 9., paper);
            self.glyph.iter().for_each(|[a, b]| stroke(f, p + *a, p + *b, 1.6, ink));
            if s.kind == "toilets" {
                f.text(p.as_vec2().into(), "WC", 9., ink, [0; 4], 0.);
            }
        }
        let halo = rgba([0xffffff, 0x151515][dark], 0.9 * much);
        for (n, line) in self.lines.iter().enumerate() {
            let down = (n as f64 - (self.lines.len() - 1) as f64 / 2.) * f64::from(size) * 1.2;
            let right = if has_disc { 13. + f64::from(f.measure(line, size)[0]) / 2. } else { 0. };
            f.text((p + DVec2::new(right, down)).as_vec2().into(), line, size, ink, halo, 1.5);
        }
    }
}
fn strokes(path: &str) -> Vec<[DVec2; 2]> {
    let path = BezPath::from_svg(path).unwrap_or_default();
    let (mut out, mut first, mut last) = (vec![], DVec2::ZERO, DVec2::ZERO);
    let at = |p: kurbo::Point| DVec2::new(p.x, p.y) * 0.95;
    kurbo::flatten(path, 0.1, |e| match e {
        PathEl::MoveTo(p) => (first, last) = (at(p), at(p)),
        PathEl::LineTo(p) => {
            // (a dot is a line as long as it is wide)
            let to = at(p);
            let more = if to.distance(last) < 1. { DVec2::new(0., 0.8) } else { DVec2::ZERO };
            out.push([last - more, to + more]);
            last = to;
        }
        PathEl::ClosePath => {
            out.push([last, first]);
            last = first;
        }
        _ => {}
    });
    out
}

impl Signs {
    /// Returns: whether some come or go.
    pub fn draw(&mut self, s: &Standing, floor: usize, pit: &Pit, f: &mut Frame) -> bool {
        let (scene, eye) = (&s.scene, f.eye);
        let signs = &scene.signs;
        if self.of != Some((s.n, floor)) {
            let own = signs.iter().enumerate().filter(|(_, x)| x.floor == floor);
            let mut marks: Vec<_> = own.filter_map(|(n, x)| Mark::new(n, x, f)).collect();
            marks.sort_by_key(|m| m.rank);
            *self = Self { of: Some((s.n, floor)), marks, last: f.now, ..Self::default() };
        }
        // Names and numbers on the land where it is open are out of the way. (A square that is seen from the side is taken as if
        // from above: rather a name too few)
        for p in &scene.floors[floor].cover {
            if let Some((p, far)) = eye.spot(s.there(*p)) {
                let half = COVER / 2. * eye.pixels(s.place) / eye.camera.far() / far;
                f.reserve([p.x - half, p.y - half, p.x + half, p.y + half].map(|v| v as f32));
            }
        }
        let step = if f.calm { 1. } else { (f.now - self.last).clamp(0., 0.05) / TAKES };
        self.last = f.now;
        self.taps.clear();
        let (clip, zoom, size) = (eye.clip(s.place), eye.camera.zoom, eye.camera.size);
        let up = s.sea(&eye) + (scene.floors[floor].z + 0.3) * pit.lift;
        let (mut taken, mut moves): (Vec<[DVec2; 2]>, _) = (vec![], false);
        for m in &mut self.marks {
            let sign = &signs[m.sign];
            m.seen = eye.camera.on_screen(&clip, DVec3::new(sign.xy[0], sign.xy[1], up)).map(|p| p.0);
            let Some(p) = m.seen else { continue };
            let [a, b] = m.ends.map(|e| p + e);
            let is_free = taken.iter().all(|t| !(a.cmplt(t[1]).all() && b.cmpgt(t[0]).all()));
            let fits = zoom >= sign.from
                && sign.to.is_none_or(|to| zoom < to)
                && b.cmpgt(DVec2::ZERO).all()
                && a.cmplt(size).all()
                && is_free;
            if fits {
                taken.push([a - 1., b + 1.]);
            }
            let goal = f64::from(u8::from(fits && pit.share() > 0.4));
            m.much += (goal - m.much).clamp(-step, step);
            moves |= m.much != goal;
            if m.much <= 0. {
                continue;
            }
            m.draw(p, sign, f);
            if goal > 0. {
                f.reserve_name([a.x, a.y, b.x, b.y].map(|v| v as f32));
                if let Some(stop) = &sign.stop {
                    let platform = Some(&sign.text).filter(|_| sign.kind == "platform");
                    let told = json!({"stop": stop, "platform": platform});
                    self.taps.push((p, (b.x - a.x) / 2., told.to_string()));
                }
            }
        }
        moves
    }
    pub fn hit(&self, at: DVec2) -> Option<String> {
        let far = |(p, half, _): &(DVec2, f64, String)| {
            DVec2::new(((p.x - at.x).abs() - half + 8.).max(0.), p.y - at.y).length()
        };
        let all = self.taps.iter().map(|t| (far(t), &t.2)).filter(|t| t.0 < NEAR);
        all.min_by(|a, b| a.0.total_cmp(&b.0)).map(|t| t.1.clone())
    }
}
