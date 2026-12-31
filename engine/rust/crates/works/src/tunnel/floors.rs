//! How high the way lies in tunnels: whoever goes through one stands on its floor, not on the hill over it. In short ones and
//! underpasses, whose floor is known from both mouths, that is told by place and direction (`floor`); in the long ones of roads,
//! which may have streets over them, only to a ride that goes in at one mouth and comes out of the other (`through`).
use super::file::{degrees, File, Way};
use crate::line::way;
use crate::{cross, Frame, Goes};
use glam::{DVec2, DVec3, IVec2, Vec3Swizzles as _};
use rustc_hash::FxHashMap;
use serde::{Deserialize, Serialize};

/// A straight piece of a floor: where it begins and where it leads, metres round the country's middle; how long, how high and how
/// steep it is, and how far beside its middle one is still in it.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
struct Piece {
    from: DVec2,
    along: DVec2,
    long: f64,
    sea: f64,
    rise: f64,
    half: f64,
    way: Way,
}
/// An end of a long tunnel, and which way it goes in there.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
struct Mouth {
    at: DVec2,
    inward: DVec2,
    passage: usize,
    is_last: bool,
}
type Cells<T> = FxHashMap<IVec2, Vec<T>>;

#[derive(Clone, Debug, Serialize, Deserialize)]
pub struct Floors {
    frame: Frame,
    cells: Cells<Piece>,
    /// The ways that go over them nearly along them (without a height; `half`: how far beside one is still on it).
    over: Cells<Piece>,
    mouths: Cells<Mouth>,
    /// The long tunnels, and how many metres in each of their places is.
    passages: Vec<(Vec<DVec3>, Vec<f64>)>,
}

const CELL: f64 = 64.;
/// Metres the ways of the maps and the survey's may be apart.
const ROOM: f64 = 2.;
/// Metres that may be missing between what the file has of a floor from both mouths.
const GAP: f64 = 12.;
/// Metres a ride's way may pass beside the middle of a mouth it goes into.
const BESIDE: f64 = 12.;
/// Metres it counts as beside a way, for each radian one goes another way than that. (A railway may cross over another at 10°, 200 m
/// long: where they cross only the direction tells which one is on.)
const TURN: f64 = 15.;

fn square(p: DVec2) -> IVec2 {
    (p / CELL).floor().as_ivec2()
}
fn put<T: Copy>(cells: &mut Cells<T>, low: DVec2, high: DVec2, it: T) {
    let (low, high) = (square(low), square(high));
    for y in low.y..=high.y {
        for x in low.x..=high.x {
            cells.entry(IVec2::new(x, y)).or_default().push(it);
        }
    }
}
fn add(cells: &mut Cells<Piece>, a: DVec3, b: DVec3, half: f64, way: Way) {
    let (p, q) = (a.xy(), b.xy());
    let long = p.distance(q);
    if long > 0.05 {
        let it = Piece { from: p, along: (q - p) / long, long, sea: a.z, rise: (b.z - a.z) / long, half, way };
        put(cells, p.min(q) - half, p.max(q) + half, it);
    }
}
/// So many metres in.
fn place(line: &[DVec3], run: &[f64], s: f64) -> DVec3 {
    let k = run.iter().position(|r| *r >= s).unwrap_or(run.len() - 1).max(1);
    let l = run[k] - run[k - 1];
    line[k - 1].lerp(line[k], if l > 0. { ((s - run[k - 1]) / l).clamp(0., 1.) } else { 0. })
}

/// How far one is from being on a piece, by place and by direction; how far along it one is, and how far beside its middle.
struct Away {
    metres: f64,
    along: f64,
    beside: f64,
}
impl Piece {
    /// None: not on it. `more`: metres beyond its ends.
    fn away(&self, p: DVec2, toward: DVec2, goes: Goes, more: f64) -> Option<Away> {
        let long = toward.length();
        if long == 0. || !goes.is_in(self.way) {
            return None;
        }
        let v = p - self.from;
        let (along, beside) = (v.dot(self.along), cross(v, self.along).abs());
        let straight = toward.dot(self.along).abs() / long;
        if along < -more || along > self.long + more || straight <= 0.85 || beside >= self.half {
            return None;
        }
        // (on foot one is on the path rather than on the road that lies under it)
        let is_path = goes == Goes::Path && self.way == Way::Path;
        let metres = beside + TURN * straight.min(1.).acos() - if is_path { 1. } else { 0. };
        Some(Away { metres, along, beside })
    }
}

impl Floors {
    pub fn new(file: &File) -> Self {
        let frame = Frame::new(DVec2::new(8.2, 46.8));
        let (cells, over) = (Cells::default(), Cells::default());
        let mut out = Self { frame, cells, over, mouths: Cells::default(), passages: vec![] };
        /// A floor from its mouth inwards, and which way it goes at its inner end.
        struct Half {
            line: Vec<DVec3>,
            toward: DVec2,
            half: f64,
            way: Way,
            front: usize,
        }
        let (mut some, mut ends): (Vec<Half>, Cells<usize>) = (vec![], Cells::default());
        for (front, f) in file.fronts.iter().enumerate() {
            let (at, scale) = (frame.metres(f.place()), Frame::new(f.place()).metre / frame.metre);
            for h in &file.holes[f.holes.clone()] {
                let to = |p: &DVec3| (at + p.xy() * scale).extend(f.sea + p.z);
                let line: Vec<_> = file.points[h.line.clone()].iter().map(to).collect();
                let [.., a, b] = line[..] else { continue };
                if a.xy().distance(b.xy()) > 0.01 {
                    ends.entry(square(b.xy())).or_default().push(some.len());
                    let toward = way((b - a).xy());
                    some.push(Half { line, toward, half: (h.wide / 2. + ROOM) * scale, way: h.way, front });
                }
            }
        }
        for (i, h) in some.iter().enumerate() {
            // The half that comes towards it from the other mouth.
            let end = h.line[h.line.len() - 1];
            let (low, high) = (square(end.xy() - GAP), square(end.xy() + GAP));
            let near = (low.y..=high.y).flat_map(|y| (low.x..=high.x).map(move |x| IVec2::new(x, y)));
            let other = near.filter_map(|c| ends.get(&c)).flatten().filter_map(|&j| {
                let (o, q) = (&some[j], some[j].line[some[j].line.len() - 1]);
                let is_other = o.front != h.front && o.way.is_rail() == h.way.is_rail();
                let away = q.xy().distance(end.xy());
                (is_other && away < GAP && (q.z - end.z).abs() < 1.5 && o.toward.dot(h.toward) < -0.7)
                    .then_some((j, q, away))
            });
            let Some((j, q, _)) = other.min_by(|a, b| a.2.total_cmp(&b.2)) else { continue };
            h.line.windows(2).for_each(|w| add(&mut out.cells, w[0], w[1], h.half, h.way));
            if i < j {
                add(&mut out.cells, end, q, h.half, h.way);
            }
        }
        for o in &file.overs {
            let line: Vec<_> = o.line.iter().map(|q| frame.metres(degrees(q.xy())).extend(0.)).collect();
            line.windows(2).for_each(|w| add(&mut out.over, w[0], w[1], ROOM + 4., o.way));
        }
        for p in &file.passages {
            let at = |q: &glam::IVec3| frame.metres(degrees(q.xy())).extend(f64::from(q.z) / 100.);
            let line: Vec<DVec3> = p.line.iter().map(at).collect();
            let mut run = vec![0.];
            line.windows(2).for_each(|w| run.push(run[run.len() - 1] + w[0].xy().distance(w[1].xy())));
            let long = run[run.len() - 1];
            if long <= 50. {
                continue;
            }
            for is_last in [false, true] {
                // (which way it goes in there, over some metres)
                let ends = if is_last { [long, long - 15.] } else { [0., 15.] };
                let [at, to] = ends.map(|s| place(&line, &run, s).xy());
                if at.distance(to) > 5. {
                    let m = Mouth { at, inward: way(to - at), passage: out.passages.len(), is_last };
                    put(&mut out.mouths, at - BESIDE, at + BESIDE, m);
                }
            }
            out.passages.push((line, run));
        }
        out
    }

    /// Calls `f` with the height of each floor one may be on here (longitude and latitude), metres above the sea, and how far beside
    /// its middle it is; with none that a way goes over nearly along it which is nearer still.
    /// - `toward`: where one goes, of any length: what only crosses is another way; zero: not known, and so none
    pub fn each(&self, p: DVec2, toward: DVec2, goes: Goes, mut f: impl FnMut(f64, f64)) {
        let p = self.frame.metres(p);
        let Some(near) = self.cells.get(&square(p)) else { return };
        let above = self.above(p, toward, goes);
        for (n, a) in
            near.iter().filter_map(|n| Some((n, n.away(p, toward, goes, 0.)?))).filter(|(_, a)| a.metres <= above)
        {
            f(n.sea + n.rise * a.along, a.beside);
        }
    }
    /// How far one is from being on the nearest way that goes over a floor here.
    fn above(&self, p: DVec2, toward: DVec2, goes: Goes) -> f64 {
        let over = self.over.get(&square(p)).into_iter().flatten();
        over.filter_map(|o| o.away(p, toward, goes, 1.)).fold(f64::INFINITY, |m, a| m.min(a.metres))
    }
    /// The floor one is on here: the nearest, by place and by direction. None: there is none, or a way that goes over it nearly along
    /// it is nearer still.
    pub fn floor(&self, p: DVec2, toward: DVec2, goes: Goes) -> Option<f64> {
        let p = self.frame.metres(p);
        let near = self.cells.get(&square(p))?.iter().filter_map(|n| Some((n, n.away(p, toward, goes, 0.)?)));
        let (n, a) = near.min_by(|a, b| a.1.metres.total_cmp(&b.1.metres))?;
        (a.metres <= self.above(p, toward, goes)).then_some(n.sea + n.rise * a.along)
    }

    /// The floor, metres above the sea, at each place of a way (longitude and latitude) that is in a long tunnel. It is in one if it
    /// goes in at one mouth and comes out of the other after as many metres as the tunnel is long: a street over it does neither, and
    /// a road over the pass is longer.
    /// - `step`: metres from one place to the next
    pub fn through(&self, places: &[DVec2], step: f64) -> Vec<Option<f64>> {
        /// The place where it passes a mouth, and how far beside that.
        #[derive(Clone, Copy)]
        struct Pass {
            k: usize,
            away: f64,
        }
        let mut out = vec![None; places.len()];
        // (some places in a row are near a mouth: the nearest one counts)
        const SAME: usize = 10;
        let line: Vec<DVec2> = places.iter().map(|p| self.frame.metres(*p)).collect();
        let mut into: FxHashMap<(usize, bool), Pass> = FxHashMap::default();
        let mut found: Vec<(Pass, Pass, (usize, bool))> = vec![];
        for (k, p) in line.iter().enumerate() {
            let toward = way(line[(k + 1).min(line.len() - 1)] - line[k.saturating_sub(1)]);
            for m in self.mouths.get(&square(*p)).into_iter().flatten() {
                let (away, goes) = (p.distance(m.at), toward.dot(m.inward));
                if away >= BESIDE || goes.abs() <= 0.7 {
                    continue;
                }
                if goes > 0. {
                    let was = into.get(&(m.passage, m.is_last));
                    if was.is_none_or(|w| k - w.k > SAME || w.away > away) {
                        into.insert((m.passage, m.is_last), Pass { k, away });
                    }
                    continue;
                }
                let (start, run) = ((m.passage, !m.is_last), &self.passages[m.passage].1);
                let (Some(from), long) = (into.get(&start), run[run.len() - 1]) else { continue };
                if ((k - from.k) as f64 * step - long).abs() >= 40. + 0.05 * long {
                    continue;
                }
                match found.iter_mut().rfind(|f| f.2 == start).filter(|f| k - f.1.k <= SAME) {
                    Some(f) if away < f.1.away => f.1 = Pass { k, away },
                    Some(_) => {}
                    None => found.push((*from, Pass { k, away }, start)),
                }
            }
        }
        // (of two tubes side by side the one it is nearer to)
        found.sort_by(|a, b| (b.0.away + b.1.away).total_cmp(&(a.0.away + a.1.away)));
        for (from, to, (passage, is_last)) in found {
            let (line, run) = &self.passages[passage];
            let long = run[run.len() - 1];
            for (k, up) in out[from.k..=to.k].iter_mut().enumerate() {
                let s = k as f64 / (to.k - from.k).max(1) as f64 * long;
                *up = Some(place(line, run, if is_last { long - s } else { s }).z);
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bridge::tests::data;

    #[test]
    fn floors_are_where_the_iphone_has_them() {
        let file = File::read(&data("tunnels.bin")).unwrap();
        assert!(file.fronts.len() > 3500 && file.holes.len() > file.fronts.len() && file.roofs.len() > 700);
        // (as swisstopo's map has them)
        let places = [
            (8.5888, 46.6628, Way::Rail, 1106.),
            (8.5924, 46.6717, Way::Motorway, 1065.),
            (8.0070, 46.3246, Way::Rail, 682.),
        ];
        for (x, y, way, sea) in places {
            let frame = Frame::new(DVec2::new(x, y));
            let of = file.fronts.iter().filter(|f| file.holes[f.holes.clone()].iter().any(|h| h.way == way));
            let near = of.min_by_key(|f| frame.metres(f.place()).length() as i64).unwrap();
            assert!(frame.metres(near.place()).length() < 40. && (near.sea - sea).abs() < 4.);
        }
        // The 624 goes under Brig's station, below two groups of tracks with some open metres between them.
        let floors = Floors::new(&file);
        let at = |y, toward| floors.floor(DVec2::new(7.98647, y), toward, Goes::Road);
        assert!(
            (at(46.31955, DVec2::Y).unwrap() - 672.).abs() < 0.6
                && (at(46.3198, DVec2::NEG_Y).unwrap() - 672.1).abs() < 0.6
        );
        assert!(
            at(46.31964, DVec2::Y).is_none() && at(46.31955, DVec2::X).is_none() && at(f64::NAN, DVec2::Y).is_none()
        );
        // Through the Gotthard on the road.
        let frame = Frame::new(DVec2::new(8.5924, 46.6717));
        let away = |p: &super::super::file::Passage| {
            let end = |q: &glam::IVec3| frame.metres(degrees(q.xy())).length() as i64;
            end(&p.line[0]).min(end(&p.line[p.line.len() - 1]))
        };
        let own: Vec<DVec2> =
            file.passages.iter().min_by_key(|p| away(p)).unwrap().line.iter().map(|q| degrees(q.xy())).collect();
        let mut places = vec![own[0]];
        for w in own.windows(2) {
            let n = (Frame::new(w[0]).metres(w[1]).length() / 5.).round().max(1.) as usize;
            places.extend((1..=n).map(|k| w[0].lerp(w[1], k as f64 / n as f64)));
        }
        let sea: Vec<f64> = floors.through(&places, 5.).into_iter().flatten().collect();
        assert!(
            sea.len() > 3300 && sea.iter().all(|z| (1060. ..1200.).contains(z)),
            "{} of {}",
            sea.len(),
            places.len()
        );
    }
}
