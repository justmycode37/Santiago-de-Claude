//! The way of the vehicle someone is on, stop after stop, as one line that is measured in metres: where the phone is becomes one number on it, and so does the vehicle. It is made of the hops that the engine's answers tell
//! of, or of all of a planned ride at once, and grows as the vehicle goes on. A place on it is the middle of the vehicle: at a stop it stands at the end of a piece.
use super::hop::{Hop, HopWay, Laid, Marks, Onward, Path};
use super::motion::{Mode, Motion};
use crate::geo::{between, dist_m, off_segment, offset, seg_at, xy, Line, Place};
use crate::vehicle_map::body;
use std::collections::BTreeSet;
use std::ops::Range;
use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::Arc;

/// Metres that are looked at beyond both ends of a run: half of the longest train.
pub const BEYOND: f64 = 210.0;
/// So many pieces that lie behind are kept.
const MOST: usize = 8;
pub const ANYWHERE: (f64, f64) = (f64::NEG_INFINITY, f64::INFINITY);

/// From one stop to the next.
#[derive(Clone)]
pub struct Piece {
    /// The stop it leads to, by its number in the trip.
    pub name: Option<String>,
    pub seq: i64,
    pub from: Place,
    pub to: Place,
    /// Its times, where they are known.
    pub times: Option<(f64, f64)>,
    pub way: HopWay,
    pub on_request: bool,
    /// Where a tram's cab halts at its two ends.
    pub marks: [Option<Place>; 2],
    /// Metres of all of it, and where it begins.
    pub length: f64,
    pub start: f64,
    line: Arc<Line>,
}

impl Piece {
    pub fn end(&self) -> f64 {
        self.start + self.length
    }
    /// As the map's vehicles have it.
    fn laid(&self) -> body::Way {
        let w = &self.way;
        let survey = w.survey.as_ref();
        let line = |l: Option<&Laid>| l.map(|l| Arc::new(Line::new(l.0.clone())));
        let [tail, lead] = [survey.and_then(|s| s.tail.as_ref()), survey.and_then(|s| s.lead.as_ref())].map(line);
        let rope = survey.and_then(|s| s.rope.as_deref()?.try_into().ok());
        let room = survey.map_or([None; 2], |s| [s.before, s.after]);
        body::Way::measured([Some(self.line.clone()), tail, lead], [w.start, w.end], room, rope)
    }
    /// What it is without times counts as time nought, as an answer without them does.
    pub fn dep(&self) -> f64 {
        self.times.map_or(0.0, |t| t.0)
    }
    pub fn arr(&self) -> f64 {
        self.times.map_or(0.0, |t| t.1)
    }
}

/// A part of the way without a stop where it turns round: a train that does goes back over the tracks it stands on.
#[derive(Clone)]
struct Run {
    pieces: Range<usize>,
    points: Vec<Place>,
    at: Vec<f64>,
    /// Nothing is known of the way from the point before to this one.
    gaps: BTreeSet<usize>,
}

/// A place that stays the same when the way before it becomes longer or shorter.
#[derive(Clone, Copy)]
pub struct Mark {
    pub seq: i64,
    pub share: f64,
}

#[derive(Clone, Copy)]
pub struct Hit {
    /// Metres along the way, also a little beyond the run's ends; metres to the right of it; and the way's course there.
    pub s: f64,
    pub right: f64,
    pub course: f64,
}

#[derive(Clone, Copy)]
pub struct Halt {
    pub seq: i64,
    pub at: f64,
    pub on_request: bool,
}

#[derive(Clone)]
pub struct Way {
    pub pieces: Vec<Piece>,
    runs: Vec<Run>,
    pub mode: Mode,
    /// Another number for each way that was ever laid: who draws a piece of it keeps that as long as this stays.
    pub revision: u32,
}
static LAID: AtomicU32 = AtomicU32::new(0);

impl Way {
    pub fn new(mode: Mode) -> Self {
        Self { pieces: vec![], runs: vec![], mode, revision: 0 }
    }
    pub fn is_empty(&self) -> bool {
        self.pieces.is_empty()
    }
    pub fn start(&self) -> f64 {
        self.pieces.first().map_or(0.0, |p| p.start)
    }
    pub fn end(&self) -> f64 {
        self.pieces.last().map_or(0.0, Piece::end)
    }

    // What it is made of

    /// Takes the hops an answer tells of. false: they have nothing to do with what was known, and it begins anew with them.
    pub fn take(&mut self, all: &[Hop]) -> bool {
        let mut joins = true;
        for v in all {
            let mut new = vec![];
            let m = v.marks;
            let here = m.to.or(m.from);
            if v.stands() {
                new.extend(v.behind.as_ref().and_then(|w| piece(v, v.seq, w, (None, v.from), None, [None, here])));
            } else {
                if !self.pieces.iter().any(|p| p.seq < v.seq) {
                    new.extend(
                        v.behind.as_ref().and_then(|w| piece(v, v.seq - 1, w, (None, v.from), None, [None, m.from])),
                    );
                }
                let times = Some((v.dep, v.arr));
                new.extend(piece(v, v.seq, &v.way, (Some(v.from), v.to), times, [m.from, m.to]));
            }
            if let Some(o) = &v.onward {
                let from = if v.stands() { v.from } else { v.to };
                new.extend(piece(v, o.seq, &o.way, (Some(from), o.to), Some((o.dep, o.arr)), [here, m.onward]));
            }
            for p in new {
                if let Err(p) = self.put(p) {
                    (self.pieces, joins) = (vec![*p], false);
                }
            }
        }
        self.lay(None);
        joins
    }

    /// Puts one where it belongs. Err: it leads neither on from the last one nor to the first one.
    fn put(&mut self, p: Piece) -> Result<(), Box<Piece>> {
        let (Some(first), Some(last)) = (self.pieces.first(), self.pieces.last()) else {
            self.pieces.push(p);
            return Ok(());
        };
        let near = if self.mode == Mode::Rail { 1000.0 } else { 300.0 };
        if let Some(k) = self.pieces.iter().position(|x| x.seq == p.seq) {
            if dist_m(self.pieces[k].to, p.to) >= near {
                return Err(p.into());
            }
            self.pieces[k].renew(p);
        } else if p.seq > last.seq {
            if dist_m(last.to, p.from) >= near {
                return Err(p.into());
            }
            self.pieces.push(p);
        } else if p.seq < first.seq {
            if dist_m(p.to, first.from) >= near {
                return Err(p.into());
            }
            self.pieces.insert(0, p);
        }
        // (a stop it makes after all, between two that were known: the way through it is there already)
        Ok(())
    }

    /// Lets go what lies far behind `s`.
    pub fn forget(&mut self, behind: f64) {
        let k = self.index(behind);
        if k > MOST {
            self.pieces.drain(..k - MOST);
            self.lay(Some(self.pieces[0].start));
        }
    }

    pub fn mark(&self, s: f64) -> Option<Mark> {
        let p = self.pieces.get(self.index(s))?;
        Some(Mark { seq: p.seq, share: (s - p.start) / p.length })
    }
    pub fn metres(&self, m: Mark) -> Option<f64> {
        self.pieces.iter().find(|p| p.seq == m.seq).map(|p| p.start + m.share * p.length)
    }

    /// Measures it, and joins the pieces to runs.
    fn lay(&mut self, start: Option<f64>) {
        self.revision = LAID.fetch_add(1, Ordering::Relaxed).wrapping_add(1);
        self.runs.clear();
        let Some(first) = self.pieces.first() else { return };
        let mut at = start.unwrap_or(first.start);
        for p in &mut self.pieces {
            p.start = at;
            at += p.length;
        }
        let mut from = 0;
        for k in 1..self.pieces.len() {
            if turns(&self.pieces[k - 1], &self.pieces[k]) {
                self.runs.push(self.run(from..k));
                from = k;
            }
        }
        self.runs.push(self.run(from..self.pieces.len()));
    }

    fn run(&self, range: Range<usize>) -> Run {
        let mut r = Run { pieces: range.clone(), points: vec![], at: vec![], gaps: BTreeSet::new() };
        for k in range.clone() {
            let (p, n) = (&self.pieces[k], self.pieces[k].line.km());
            if k > range.start && (p.way.start > 0.001 || self.pieces[k - 1].way.end < 0.999) {
                r.gaps.insert(r.at.len());
            }
            for (at, cum) in p.line.points.iter().zip(&p.line.cum) {
                let f = p.way.start + if n > 0.0 { cum / n } else { 0.0 } * (p.way.end - p.way.start);
                // Invert the renderer's rope transform at measured loop vertices.
                let rope = p.way.survey.as_ref().and_then(|s| s.rope.as_deref()?.try_into().ok());
                let mut share = f;
                if rope.is_some() && f > 0. && f < 1. {
                    let (mut lo, mut hi) = (0., 1.);
                    for _ in 0..24 {
                        let mid = (lo + hi) * 0.5;
                        if crate::vehicle_map::body::rope(mid, p.way.start, p.way.end, rope) < f {
                            lo = mid;
                        } else {
                            hi = mid;
                        }
                    }
                    share = (lo + hi) * 0.5;
                }
                r.add(*at, p.start + share * p.length);
            }
        }
        if r.points.len() < 2 {
            return r;
        }
        // Use surveyed tracks beyond the terminus before extrapolating.
        let (a, b) = (&self.pieces[range.start], &self.pieces[range.end - 1]);
        if a.way.start <= 0.0 {
            let mut before = vec![];
            if let Some(points) = a.way.survey.as_ref().and_then(|s| s.tail.as_ref()) {
                let l = Line::new(points.0.clone());
                for (point, km) in l.points.iter().zip(&l.cum).rev().skip(1) {
                    before.push((*point, a.start - (l.km() - km) * 1000.));
                }
            }
            let (first, s) = before.last().copied().unwrap_or((r.points[0], r.at[0]));
            let prev = before.iter().rev().nth(1).map_or(r.points[usize::from(before.is_empty())], |p| p.0);
            if s > a.start - BEYOND {
                let m = s - a.start + BEYOND + 5.0;
                before.push((straight(prev, first, m), s - m));
            }
            r.gaps = r.gaps.iter().map(|g| g + before.len()).collect();
            r.points.splice(..0, before.iter().rev().map(|p| p.0));
            r.at.splice(..0, before.iter().rev().map(|p| p.1));
        }
        if b.way.end >= 1.0 {
            if let Some(points) = b.way.survey.as_ref().and_then(|s| s.lead.as_ref()) {
                let l = Line::new(points.0.clone());
                for (point, km) in l.points.iter().zip(&l.cum).skip(1) {
                    r.add(*point, b.end() + km * 1000.);
                }
            }
            let (n, s) = (r.points.len(), r.at[r.at.len() - 1]);
            if s < b.end() + BEYOND {
                let m = b.end() + BEYOND + 5.0 - s;
                r.add(straight(r.points[n - 2], r.points[n - 1], m), s + m);
            }
        }
        r
    }

    // Places

    /// The piece a place is on; at a stop the one that leads there.
    pub fn index(&self, s: f64) -> usize {
        let last = self.pieces.len().saturating_sub(1);
        self.pieces.partition_point(|p| p.end() < s).min(last)
    }
    pub fn piece(&self, s: f64) -> &Piece {
        &self.pieces[self.index(s)]
    }
    /// A piece as a hop by itself.
    pub fn plain(&self, i: usize) -> Hop {
        let p = &self.pieces[i];
        Hop {
            seq: p.seq,
            from: p.from,
            to: p.to,
            dep: p.dep(),
            arr: p.arr(),
            way: p.way.clone(),
            mode: self.mode,
            on_request: p.on_request,
            name: p.name.clone(),
            marks: Marks { from: p.marks[0], to: p.marks[1], onward: None },
            behind: None,
            onward: None,
        }
    }
    /// …and with the one before it and the one it goes on with, as a map draws it.
    pub fn hop(&self, i: usize) -> Hop {
        let next = self.pieces.get(i + 1);
        let mut hop = self.plain(i);
        hop.marks.onward = next.and_then(|n| n.marks[1]);
        hop.behind = i.checked_sub(1).map(|i| self.pieces[i].way.clone());
        hop.onward = next.map(|n| Onward { seq: n.seq, to: n.to, dep: n.dep(), arr: n.arr(), way: n.way.clone() });
        hop
    }
    fn run_of(&self, k: usize) -> Option<usize> {
        self.runs.iter().position(|r| r.pieces.contains(&k))
    }
    pub fn run_at(&self, s: f64) -> usize {
        self.run_of(self.index(s)).unwrap_or(0)
    }
    /// The run that leads to a stop.
    pub fn run_to(&self, seq: i64) -> Option<usize> {
        self.run_of(self.pieces.iter().position(|p| p.seq == seq)?)
    }
    /// The number of the last stop of a run: as more or less of the way is known the run may have another place among them.
    pub fn stop_of_run(&self, n: usize) -> i64 {
        self.pieces[self.runs[n].pieces.end - 1].seq
    }
    pub fn run_count(&self) -> usize {
        self.runs.len()
    }
    /// Where a run begins and ends (m).
    pub fn bounds(&self, n: usize) -> (f64, f64) {
        let r = &self.runs[n].pieces;
        (self.pieces[r.start].start, self.pieces[r.end - 1].end())
    }

    /// The nearest place to `p` of a run, of those between two metres.
    pub fn project(&self, p: Place, run: usize, (from, to): (f64, f64)) -> Option<Hit> {
        let r = self.runs.get(run).filter(|r| r.points.len() > 1)?;
        let mut best: Option<(f64, Hit)> = None;
        let first = if from.is_finite() { seg_at(&r.at, from) } else { 1 };
        for k in first..r.points.len() {
            if r.at[k - 1] > to {
                break;
            }
            if r.gaps.contains(&k) {
                continue;
            }
            let (a, b) = (r.points[k - 1], r.points[k]);
            let Some(off) = off_segment(p, a, b) else { continue };
            if best.is_none_or(|(d, _)| off.d < d - 1e-9) {
                let s = (r.at[k - 1] + off.t * (r.at[k] - r.at[k - 1])).max(from).min(to);
                let right = if off.is_left { -off.d } else { off.d };
                best = Some((off.d, Hit { s, right, course: crate::geo::bearing(a, b) }));
            }
        }
        best.map(|b| b.1)
    }

    /// All places near `p` that a run comes by, each time the nearest: a line that crosses itself comes by twice.
    pub fn passes(&self, p: Place, run: usize, (from, to): (f64, f64), within: f64) -> Vec<Hit> {
        let (mut out, mut from) = (Vec::<Hit>::new(), from.max(self.start() - BEYOND));
        let to = to.min(self.end() + BEYOND);
        // (piece by piece: what is nearest in two that follow each other is one place)
        while from < to {
            let next = to.min(from + 400.0);
            if let Some(h) = self.project(p, run, (from, next)).filter(|h| h.right.abs() < within) {
                match out.last_mut().filter(|was| h.s - was.s < 250.0) {
                    Some(was) if h.right.abs() < was.right.abs() => *was = h,
                    Some(_) => {}
                    None => out.push(h),
                }
            }
            from = next;
        }
        out
    }

    pub fn point(&self, s: f64) -> Option<Place> {
        self.point_on(s, self.run_at(s))
    }
    pub fn point_on(&self, s: f64, run: usize) -> Option<Place> {
        let r = self.runs.get(run).filter(|r| r.points.len() > 1)?;
        let k = seg_at(&r.at, s);
        let u = ((s - r.at[k - 1]) / (r.at[k] - r.at[k - 1])).clamp(0.0, 1.0);
        Some(between(r.points[k - 1], r.points[k], u))
    }

    /// Where the middle of one of a length is that halts at a stop, as it is drawn: a tram's front halts at its mark, a train's end stands before the buffer.
    pub fn stand(&self, stop: f64, length: f64) -> f64 {
        let k = self.index(stop);
        let Some(p) = self.pieces.get(k).filter(|p| p.way.path.is_some()) else { return stop };
        let next = self.pieces.get(k + 1);
        let plan = body::Plan {
            mode: self.mode.number(),
            from: p.from,
            to: p.to,
            raw: p.way.survey.is_none(),
            way: Some(p.laid()),
            behind: k.checked_sub(1).map(|k| self.pieces[k].laid()),
            ahead: next.map(Piece::laid),
            goes_on: next.is_some(),
            start_mark: p.marks[0],
            end_mark: p.marks[1],
            f: (stop - p.start) / p.length,
            len: length,
            way_len: p.length,
            ..Default::default()
        };
        let Some(m) = plan.middle() else { return stop };
        let at = p.start + (p.way.start + m / (p.line.km() * 1000.0) * (p.way.end - p.way.start)) * p.length;
        // (further from it than half its length is a mistake somewhere)
        if (at - stop).abs() < length / 2.0 + 5.0 {
            at
        } else {
            stop
        }
    }

    // Times

    /// Where it is by its times.
    pub fn timed(&self, t: f64) -> Option<f64> {
        let first = self.pieces.iter().find(|p| p.times.is_some())?;
        let on = self.pieces.iter().rev().find(|p| p.times.is_some_and(|(dep, _)| dep <= t));
        let Some(p) = on.filter(|_| t > first.dep()) else { return Some(first.start) };
        let span = p.arr() - p.dep();
        let f = if span > 0.0 { p.way.share(span, (t - p.dep()) / span) } else { 1.0 };
        Some(p.start + p.length * f)
    }

    /// When it is at a place by its times: at a stop from when until when.
    pub fn when(&self, s: f64) -> Option<(f64, f64)> {
        let k = self.index(s);
        let (p, next) = (self.pieces.get(k)?, self.pieces.get(k + 1));
        let room = (p.length / 4.0).min(3.0);
        let goes_on = next.and_then(|n| n.times);
        if s >= p.end() - room && (p.times.is_some() || goes_on.is_some()) {
            let arr = p.times.map_or(f64::NEG_INFINITY, |t| t.1);
            let dep = goes_on.map_or(if next.is_none() { f64::INFINITY } else { arr }, |t| t.0);
            return Some((arr.min(dep), dep));
        }
        let (dep, arr) = p.times?;
        if s <= p.start + room {
            let came = k.checked_sub(1).and_then(|k| self.pieces[k].times);
            return Some((came.map_or(f64::NEG_INFINITY, |t| t.1.min(dep)), dep));
        }
        let (want, span) = ((s - p.start) / p.length, arr - dep);
        let (mut a, mut b) = (0.0, 1.0);
        for _ in 0..20 {
            let m = (a + b) / 2.0;
            if p.way.share(span, m) < want {
                a = m;
            } else {
                b = m;
            }
        }
        let t = dep + span * (a + b) / 2.0;
        Some((t, t))
    }

    /// Seconds it is later at `t` than its times say, being at a place; 0 at a stop where it may stand then.
    pub fn late(&self, s: f64, t: f64) -> Option<f64> {
        let (from, to) = self.when(s).filter(|w| *w != ANYWHERE)?;
        Some(if t > to {
            t - to
        } else if t < from {
            t - from
        } else {
            0.0
        })
    }

    /// The stops on it, where the vehicle stands with its middle: the start of the first piece, and the end of each.
    pub fn halts(&self) -> impl Iterator<Item = Halt> + '_ {
        let first = self.pieces.first().map(|p| Halt { seq: p.seq - 1, at: p.start, on_request: false });
        first.into_iter().chain(self.pieces.iter().map(|p| Halt { seq: p.seq, at: p.end(), on_request: p.on_request }))
    }
}

impl Run {
    fn add(&mut self, p: Place, s: f64) {
        if self.at.last().is_none_or(|last| s > last + 0.001) {
            self.points.push(p);
            self.at.push(s);
        }
    }
}

fn piece(
    v: &Hop,
    seq: i64,
    way: &HopWay,
    (from, to): (Option<Place>, Place),
    times: Option<(f64, f64)>,
    marks: [Option<Place>; 2],
) -> Option<Piece> {
    let mut way = way.clone();
    let surveyed = way.survey.as_ref().filter(|l| l.points.0.len() > 1).map(|l| {
        let points = l.points.0.clone();
        let cum = l
            .cum
            .clone()
            .filter(|c| c.len() == points.len() && c.first() == Some(&0.) && c.windows(2).all(|v| v[0] <= v[1]));
        Arc::new(match cum {
            Some(cum) => Line { points, cum },
            None => Line::new(points),
        })
    });
    let line = match surveyed.or_else(|| way.path.as_ref().map(|p| p.line())).filter(|l| l.points.len() > 1) {
        Some(line) => line,
        None => {
            let from = from.filter(|f| dist_m(*f, to) > 1.0)?;
            way = HopWay { motion: way.motion, run: way.run, ..HopWay::default() };
            Arc::new(Line::new(vec![from, to]))
        }
    };
    if way.end <= way.start || line.km() <= 0.001 {
        return None;
    }
    let length = line.km() * 1000.0 / (way.end - way.start);
    let seconds = times.map_or(0.0, |(dep, arr)| arr - dep);
    way.timed(v.mode, seconds);
    way.motion = way.motion.or_else(|| Motion::of(v.mode).hop(length, seconds));
    let on_request = v.on_request && seq == v.seq;
    let from = from.unwrap_or(line.points[0]);
    Some(Piece { name: v.name.clone(), seq, from, to, times, way, on_request, marks, length, start: 0.0, line })
}

impl Piece {
    /// What an answer tells anew of one that was known.
    fn renew(&mut self, p: Piece) {
        self.on_request |= p.on_request;
        self.marks = [0, 1].map(|k| p.marks[k].or(self.marks[k]));
        if p.times.is_some() {
            self.times = p.times;
            // (how fast it goes hangs on them: else one that has more time now would be there early and wait before the stop)
            self.way.motion = p.way.motion;
            self.way.table.clone_from(&p.way.table);
        }
        // (all of it is kept as it was: of one known in part more may have come, or a train goes to another platform now)
        let (a, b) = (&self.way, &p.way);
        if a.path == b.path && a.survey == b.survey {
            return;
        }
        // (of a long one the engine tells only the part around the vehicle, another one each time)
        if let Some((way, line)) = joined(self, &p) {
            self.length = line.km() * 1000.0 / (way.end - way.start);
            (self.way, self.line) = (way, line);
        } else if b.end - b.start > a.end - a.start + 0.001
            || b.start <= a.start
                && b.end >= a.end
                && b.path.is_some()
                && (a.path.is_none() || b.survey.is_some() && a.survey != b.survey)
        {
            if p.times.is_some() {
                self.from = p.from;
            }
            (self.way, self.line, self.length, self.to) = (p.way, p.line, p.length, p.to);
        }
    }
}

/// The two parts of the same way that are known as one: what was known, and what the newer one has before and after that. None: neither has more than the other, or there is too much between them.
fn joined(old: &Piece, new: &Piece) -> Option<(HopWay, Arc<Line>)> {
    let (a, b, la, lb) = (&old.way, &new.way, &old.line, &new.line);
    let (least, room) = (0.0005, 300.0 / old.length.max(1.0));
    let has_more = b.start < a.start - least || b.end > a.end + least;
    let is_part = a.start > 0.0 || a.end < 1.0;
    let is_all_new = b.start <= a.start && b.end >= a.end;
    let is_near = b.start < a.end + room && a.start < b.end + room;
    if a.survey.as_ref().and_then(|s| s.side.as_ref()) != b.survey.as_ref().and_then(|s| s.side.as_ref())
        || [a, b].iter().any(|w| w.survey.as_ref().is_some_and(|s| s.rope.is_some()))
        || a.path.is_none()
        || b.path.is_none()
        || !is_part
        || !has_more
        || is_all_new
        || !is_near
    {
        return None;
    }
    // (each with its level)
    let points = |l: &Line, w: &HopWay, from: f64, to: f64| -> Vec<(Place, u8)> {
        let levels = w.survey.as_ref().and_then(|s| s.levels.as_ref()).filter(|v| v.len() == l.points.len());
        let n = l.km();
        let share = |cum: f64| w.start + if n > 0.0 { cum / n } else { 0.0 } * (w.end - w.start);
        let some = l.cum.iter().enumerate().filter(|(_, cum)| (share(**cum) > from) && share(**cum) <= to);
        some.map(|(k, _)| (l.points[k], levels.map_or(0, |v| v[k]))).collect()
    };
    let (mut out, mut way) = (points(la, a, -1.0, 2.0), a.clone());
    // (over the last of a part it is less sure which track it is: they change over a little before)
    if b.end > a.end + least {
        let c = ((b.start + a.end) / 2.0).max(a.end - 1.5 * room);
        out = points(la, a, -1.0, c);
        out.extend(points(lb, b, c, 2.0));
        way.end = b.end;
    }
    if b.start < a.start - least {
        let c = ((a.start + b.end) / 2.0).min(a.start + 1.5 * room);
        let mut before = points(lb, b, -1.0, c);
        before.extend(out.iter().skip(points(la, a, -1.0, c).len()));
        out = before;
        way.start = b.start;
    }
    if out.len() < 2 {
        return None;
    }
    let (out, levels): (Vec<_>, Vec<_>) = out.into_iter().unzip();
    let path = Path::laid(out);
    let line = path.line();
    way.path = Some(Arc::new(path));
    if let Some(survey) = &mut way.survey {
        survey.points.0.clone_from(&line.points);
        survey.cum = Some(line.cum.clone());
        // (they are of the part that was known; how it runs is told anew with each answer)
        survey.limits = None;
        let is_known = [a, b].iter().any(|w| w.survey.as_ref().is_some_and(|s| s.levels.is_some()));
        survey.levels = is_known.then_some(levels);
        if let Some(new) = &b.survey {
            survey.lead.clone_from(&new.lead);
            survey.lead_levels.clone_from(&new.lead_levels);
            survey.after = new.after;
        }
    }
    Some((way, line))
}

fn turns(a: &Piece, b: &Piece) -> bool {
    if a.way.end < 1.0 || b.way.start > 0.0 {
        return false;
    }
    let (Some(p), Some(q)) = (a.line.at_km(a.line.km() - 0.03), b.line.at_km(0.03)) else { return false };
    let (u, v) = (xy(a.line.points[a.line.points.len() - 1], p), xy(q, b.line.points[0]));
    u.0 * v.0 + u.1 * v.1 < -0.5 * u.0.hypot(u.1) * v.0.hypot(v.1)
}

/// So many metres on from b as it came from a.
fn straight(a: Place, b: Place, metres: f64) -> Place {
    let v = xy(b, a);
    let l = v.0.hypot(v.1).max(0.001);
    offset(b, v.0 / l * metres, v.1 / l * metres)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::own::hop::Survey;
    use serde_json::{json, Value};

    /// Metres to the east.
    fn east(m: f64) -> Place {
        offset([47.0, 8.0].into(), m, 0.0)
    }
    /// One that goes a kilometre in 90 s.
    fn hop(mode: &str, more: Value) -> Hop {
        let mut hop = json!({"mode":mode,"from":east(0.),"to":east(1000.),"dep":100,"arr":190,"seq":2,
            "way":{"path":crate::geo::encode(&[east(0.), east(1000.)])}});
        for (k, v) in more.as_object().unwrap() {
            hop[k] = v.clone()
        }
        serde_json::from_value(hop).unwrap()
    }
    fn way(hop: Hop) -> Way {
        let mut way = Way::new(hop.mode);
        way.take(&[hop]);
        way
    }
    /// Metres before its last stop.
    fn short(way: &Way, length: f64) -> f64 {
        way.end() - way.stand(way.end(), length)
    }

    #[test]
    fn a_tram_halts_with_its_front_at_the_mark() {
        let plain = way(hop("tram", json!({})));
        assert!(short(&plain, 42.0).abs() < 0.01);
        let marked = way(hop("tram", json!({"marks":{"to":east(1000.)}})));
        // (the path is told to the metre)
        assert!((short(&marked, 42.0) - 21.0).abs() < 0.5, "{}", short(&marked, 42.0));
        // (an answer that does not tell of the mark takes none away)
        let mut later = marked.clone();
        later.take(&[hop("tram", json!({}))]);
        assert_eq!(short(&later, 42.0), short(&marked, 42.0));
    }

    #[test]
    fn a_bus_stands_on_its_road_where_it_ends() {
        let last = way(hop("bus", json!({})));
        assert!((short(&last, 18.0) - 9.0).abs() < 0.5, "{}", short(&last, 18.0));
        let on = json!({"onward":{"seq":3,"to":east(2000.),"dep":200,"arr":290,
            "way":{"path":crate::geo::encode(&[east(1000.), east(2000.)])}}});
        let through = way(hop("bus", on));
        assert!((through.stand(through.pieces[0].end(), 18.0) - through.pieces[0].end()).abs() < 0.01);
    }

    #[test]
    fn a_train_stands_before_the_buffer() {
        let to = |after: f64| {
            let points = crate::geo::encode_at(&[east(0.), east(1000.)], crate::geo::FINE);
            let survey = json!({"points":points,"after":after,"passes":false});
            let path = crate::geo::encode(&[east(0.), east(1000.)]);
            way(hop("rail", json!({"way":{"path":path,"survey":survey}})))
        };
        // (of 200 m half stands beyond the stop, where there are ten metres)
        assert!((short(&to(10.0), 200.0) - 90.0).abs() < 0.5, "{}", short(&to(10.0), 200.0));
        assert!(short(&to(300.0), 200.0).abs() < 0.01);
    }

    #[test]
    fn it_runs_by_the_engine_s_motion_and_as_a_recording_says() {
        let path = crate::geo::encode(&[east(0.), east(1000.)]);
        let motion = json!({"accel":0.9,"brake":0.9,"cruise":20,"lenM":1000});
        let of = |run: Value| {
            let way = way(hop("rail", json!({"way":{"path":path,"motion":motion,"run":run}})));
            way.pieces[0].way.clone()
        };
        let (run, none) = (of(Value::Null), of(json!([])));
        assert!(run.table.is_some() && none.table.is_none());
        assert_eq!(none.share(90.0, 0.3), super::super::motion::way_share(none.motion, 90.0, 0.3));
        assert!((run.share(90.0, 0.3) - none.share(90.0, 0.3)).abs() > 0.001);
        // Where the engine tells of no motion nothing is made up.
        let plain = way(hop("rail", json!({})));
        assert!(plain.pieces[0].way.table.is_none() && plain.pieces[0].way.motion.is_some());
        // The next answer has it later: the run is of the new time.
        let mut later = way(hop("rail", json!({"way":{"path":path,"motion":motion}})));
        later.take(&[hop("rail", json!({"arr":250,"way":{"path":path,"motion":motion}}))]);
        assert_ne!(later.pieces[0].way.table, run.table);
    }

    #[test]
    fn two_parts_of_a_way_keep_their_tunnels() {
        // A way of 40 pieces along a meridian: of the first part the last places are in a tunnel, of the second all but the last ones.
        let at = |k: usize| Place { lat: 47.0 + k as f64 * 0.0005, lon: 8.0 };
        let part = |from: usize, to: usize, level: fn(usize) -> u8| {
            let points: Vec<_> = (from..=to).map(at).collect();
            let survey: Survey = serde_json::from_value(serde_json::json!({
                "points": String::from(super::super::hop::Laid(points.clone())), "passes": false,
                "levels": (from..=to).map(level).collect::<Vec<_>>(), "tail": "", "lead": "", "leadLevels": [to],
            }))
            .unwrap();
            let way = HopWay {
                path: Some(Arc::new(Path::laid(points))),
                start: from as f64 / 40.0,
                end: to as f64 / 40.0,
                survey: Some(survey),
                ..HopWay::default()
            };
            let v: Hop = serde_json::from_value(serde_json::json!({
                "from": at(0), "to": at(40), "dep": 0, "arr": 100, "seq": 1, "mode": "rail"
            }))
            .unwrap();
            piece(&v, 1, &way, (Some(at(0)), at(40)), Some((0.0, 100.0)), [None, None]).unwrap()
        };
        let level = |k: usize| u8::from((15..=30).contains(&k));
        let (a, b) = (part(0, 20, level), part(12, 40, level));
        for (old, new) in [(&a, &b), (&b, &a)] {
            let (way, line) = joined(old, new).unwrap();
            let survey = way.survey.unwrap();
            assert_eq!(line.points.len(), 41);
            assert_eq!(survey.levels.unwrap(), (0..=40).map(level).collect::<Vec<_>>());
            assert_eq!(survey.lead_levels, new.way.survey.as_ref().unwrap().lead_levels);
        }
    }
}
