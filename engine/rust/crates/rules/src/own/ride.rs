//! The vehicle someone is in, where the phone says it is: moved on from fix to fix, smoothly and never back, by its own times where there is no signal, and with the phone always at the same place in it.
//! Times are Unix seconds on the engine's clock. A place is where the middle of the vehicle is, in metres of its way.
use super::filter::{self, Filter, Taken};
use super::hop::Hop;
use super::motion::{Mode, Motion};
use super::times::Time;
use super::way::{Hit, Way, BEYOND};
use super::Fix;
use crate::geo::{bearing, dist_m, turn, Place};
use serde::Serialize;

/// A fix as accurate as this (m) says where the vehicle is.
const GOOD: f64 = 65.0;
/// Seconds after the last fix from which it goes on by its times: while it goes or stands at a stop, and while it stands on the open track.
const BLIND: f64 = 4.0;
const BLIND_STANDING: f64 = 25.0;
/// In how many seconds the lateness it had goes over into what the engine says (what was measured holds for long: a train five minutes late is not in time at the end of a tunnel), and the speed it had into the usual one.
const BACK_S: f64 = 3000.0;
const KEEP_S: f64 = 180.0;
/// A fix as accurate as this (m) counts when they are beside the way, so many of them over so long (s); and so long they may be there however they move.
const SHARP: f64 = 20.0;
const BESIDE_FIXES: usize = 3;
const BESIDE_S: f64 = 30.0;
const BESIDE_STANDING_S: f64 = 75.0;
const BESIDE_MOST_S: f64 = 150.0;
/// A rougher one counts from so many times its accuracy on. And so long, and so far (m), somebody goes on foot who is not in it any more.
const CLEAR: f64 = 4.0;
const ON_FOOT_S: f64 = 75.0;
const ON_FOOT_M: f64 = 70.0;
/// How far from the middle of the platform a train halts, and how far from its mark any other (m), more or less, and how much further off it is to be known at each stop.
const HALTS_OFF_RAIL: f64 = 25.0;
const HALTS_OFF: f64 = 10.0;
const WALKS_OFF: f64 = 6.0;
/// A long wait alone is weak evidence of arrival.
const HELD_S: f64 = 60.0;
/// A train is surely at its stop within so many metres of where it halts, and once the place in it is known as well as this (m). Any other may be held at a signal before it, and is given so much longer (s).
const SURELY_M: f64 = 35.0;
const SURELY_SEAT: f64 = 30.0;
const LIKELY_STANDS_S: f64 = 8.0;
const LIKELY_EARLY_S: f64 = 5.0;
/// From a signal it takes at least so long to the stop (s).
const MOVES_UP_S: f64 = 20.0;
/// So much doubt (`weigh`), and they are out of it.
const DOUBTS: f64 = 5.0;
/// So long after a good fix has said that the phone stands still (s) it still does.
const STILL_S: f64 = 30.0;
/// For so long (s) they have to say that it is elsewhere on its way.
const MOVES_S: f64 = 4.0;

/// What says that they are not in it any more.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Out {
    Beside,
    OnFoot,
    Platform,
    Overdue,
    Unlikely,
    Forgotten,
}

/// The stop it stands at or stood at last, since when, from when on it stood at the same place, and what was known of the seat before that.
#[derive(Clone, Copy)]
struct Halt {
    stop: f64,
    from: f64,
    since: f64,
    seat: f64,
    variance: f64,
}

/// Without a signal: where it is by the last speed and its times.
#[derive(Clone, Copy)]
struct Coast {
    s: f64,
    v: f64,
    t: f64,
    since: f64,
    late: f64,
    extra: f64,
    arrived: Option<f64>,
}

/// How the map had both as it became known: the vehicle's middle, and the dot, along the way and beside it (m).
#[derive(Clone, Copy)]
pub struct Entry {
    pub body: Option<f64>,
    pub dot: f64,
    pub east: f64,
    pub north: f64,
    /// Since when it goes on, and where the dot was last: it never goes back. From then on the other two say how far each was behind its place.
    since: Option<(f64, f64)>,
    /// Since when the dot goes back to it all the same.
    returns: Option<f64>,
}

/// So long it takes (s), and as far as this the vehicle glides to them (m): from further off, and from ahead of them, it is put there.
const ENTRY_S: f64 = 1.2;
const GLIDES: std::ops::RangeInclusive<f64> = -60.0..=3.0;
/// So long the dot then waits where it was for the vehicle to come up, and in so long it goes back to it if that does not (s). Only from so far ahead (m): nearer than this it waits until its place has come.
const ENTRY_WAITS_S: f64 = 4.0;
const ENTRY_BACK_S: f64 = 3.0;
const HANGS: f64 = 25.0;

impl Entry {
    pub fn new(body: Option<f64>, dot: f64, (east, north): (f64, f64)) -> Self {
        Self { body, dot, east, north, since: None, returns: None }
    }
}

/// How late it left the last stop, to which one it goes since, and for how long it was held on the way there (s).
#[derive(Clone, Copy)]
struct Left {
    seq: i64,
    late: f64,
    held: f64,
}

/// The fixes are on its way, but far from where it is thought to be: since when and where, and the last of them.
#[derive(Clone, Copy)]
struct Moved {
    since: f64,
    s: f64,
    last: f64,
}

/// A stop by its number, and since when.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Copy, Debug, PartialEq, Serialize, serde::Deserialize)]
pub struct At {
    pub seq: i64,
    pub since: f64,
}

/// Where it is shown, its speed, and where in it the phone is.
#[derive(Clone, Copy)]
pub struct Now {
    pub s: f64,
    pub v: f64,
    pub seat: f64,
    /// It was put there, as it had been too far off to go there.
    pub jumped: bool,
}

#[derive(Clone)]
pub struct Ride {
    /// `tripID|serviceDate`
    pub id: String,
    pub way: Way,
    /// Where its middle halts, as somebody else says it (a recording). None: that follows from its way (`Way::stand`).
    pub told: Option<Vec<super::wire::Stand>>,
    /// The same for the way as it was laid then (`Way::revision`).
    stands: (u32, Vec<super::wire::Stand>),
    /// Metres of the vehicle.
    pub length: f64,
    /// The phone along the way, by its fixes.
    filter: Filter,
    /// The run of the way it is on: from one stop where the vehicle turns round to the next.
    run: usize,
    /// Metres the phone is ahead of the middle of the vehicle, and how sure that is; `drawn`: as it is shown, which follows softly.
    pub seat: f64,
    seat_variance: f64,
    pub seat_drawn: f64,
    halt: Option<Halt>,
    stood_since: Option<f64>,
    /// It has not gone on from that stop yet; since when it should have, with somebody there.
    is_at_halt: bool,
    overdue: Option<f64>,
    /// Since when it is surely at that stop, and not held before it.
    arrived_at: Option<f64>,
    guessed_at: Option<f64>,
    /// …and nothing but the stop explains where it stands: a train held at a signal may have its last coaches as far before a platform as some halt there.
    is_sure: bool,
    /// It has gone on since it stood there, by the speed the phone gives.
    has_gone_on: bool,
    /// They were not to get off here yet: that it creeps in a jam is no walk, only going away from its way is.
    pub needs_proof: bool,
    /// When a good fix said last that the phone itself stands still.
    still_at: f64,
    /// What is shown.
    place: Option<f64>,
    speed: f64,
    at: Option<f64>,
    /// Since when it is drawn far ahead of where it is.
    behind: Option<f64>,
    /// They have just got in: the vehicle comes to them, and the dot goes on from where it was (`enter`).
    entry: Option<Entry>,
    /// Metres the dot is ahead of its place in the vehicle, and beside the way (east, north), while that lasts.
    pub ahead: f64,
    pub aside: (f64, f64),
    coast: Option<Coast>,
    /// How much later it is than its times say (s), and when that was seen last.
    pub late: Option<f64>,
    late_at: f64,
    left: Option<Left>,
    /// How late it is likely to be at the next stop.
    late_next: Option<f64>,
    /// The fixes beside the way: when, where, how far.
    off: Vec<(f64, Place, f64)>,
    /// Since when somebody walks at the stop, and from where along the way.
    walked: Option<(f64, f64)>,
    /// After a gap: a place far from where it is thought to be, until a second fix says the same (when, where).
    strange: Option<(f64, f64)>,
    moved: Option<Moved>,
    /// How many times likelier it is that they are out of it than in it (the logarithm), by the last fixes; and when that was weighed.
    pub doubt: f64,
    weighed_at: f64,
    weighed: Option<Fix>,
    is_odd: bool,
    has_speeds: bool,
    /// Since when somebody goes on foot, and from where.
    foot: Option<(f64, Place)>,
    /// When a fix on its way came last.
    pub fixed_at: f64,
    pub out: Option<Out>,
}

/// So far beside its way (m) a vehicle goes: over the water nobody has laid a track.
pub fn wide(m: Mode) -> f64 {
    if m == Mode::Boat {
        90.0
    } else {
        20.0
    }
}

fn halts_off(m: Mode) -> f64 {
    if m == Mode::Rail {
        HALTS_OFF_RAIL
    } else {
        HALTS_OFF
    }
}

fn pull(m: Mode) -> f64 {
    match m {
        Mode::Rail => 0.45,
        Mode::Boat | Mode::Cableway | Mode::Lift | Mode::Funicular => 0.3,
        _ => 0.8,
    }
}

impl Ride {
    pub fn new(id: &str, way: Way, length: f64, run: usize, fix: &Fix, s: f64) -> Self {
        let filter = Filter::new(filter::Start {
            s,
            v: fix.speed.unwrap_or(0.0),
            t: fix.t(),
            sigma: fix.accuracy.max(5.0),
            speed_sigma: if fix.speed.is_none() { 8.0 } else { 1.5 },
            pull: pull(way.mode),
        });
        Self {
            id: id.into(),
            way,
            told: None,
            stands: (0, vec![]),
            length,
            filter,
            run,
            seat: 0.0,
            seat_variance: (length / 4.0).powi(2),
            seat_drawn: 0.0,
            halt: None,
            stood_since: None,
            is_at_halt: false,
            overdue: None,
            arrived_at: None,
            guessed_at: None,
            is_sure: false,
            has_gone_on: false,
            needs_proof: false,
            still_at: f64::NEG_INFINITY,
            place: None,
            speed: 0.0,
            at: None,
            behind: None,
            entry: None,
            ahead: 0.0,
            aside: (0.0, 0.0),
            coast: None,
            late: None,
            late_at: 0.0,
            left: None,
            late_next: None,
            off: vec![],
            walked: None,
            strange: None,
            moved: None,
            doubt: 0.0,
            weighed_at: 0.0,
            weighed: None,
            is_odd: false,
            has_speeds: false,
            foot: None,
            fixed_at: fix.t(),
            out: None,
        }
    }

    /// `shown`: where the map has it now: it goes on from there.
    pub fn shown(mut self, shown: Option<f64>, entry: Option<Entry>) -> Self {
        (self.place, self.entry) = (shown, entry);
        self
    }

    /// Where in it they sit is known from the one before.
    pub fn seated(mut self, seat: f64) -> Self {
        self.seat = self.room(seat);
        (self.seat_drawn, self.seat_variance) = (self.seat, 144.0);
        self
    }

    /// Nobody sits before the front or behind the rear.
    fn room(&self, x: f64) -> f64 {
        let most = (self.length / 2.0 - 3.0).max(0.0);
        x.clamp(-most, most)
    }

    fn anew(&mut self, s: f64, v: f64, t: f64, sigma: f64, speed_sigma: f64) {
        self.filter = Filter::new(filter::Start { s, v, t, sigma, speed_sigma, pull: pull(self.way.mode) });
    }

    // What comes in

    /// More of its way, or other times. What has nothing to do with the way it is on changes nothing.
    pub fn take_hops(&mut self, hops: &[Hop]) {
        let was = self.way.clone();
        let marks = [Some(self.filter.s), self.place, self.coast.map(|c| c.s), self.halt.map(|h| h.stop)]
            .map(|s| s.and_then(|s| was.mark(s)));
        // (where it turns round two runs meet: it is on the one it was on)
        let on = if was.is_empty() { 0 } else { was.piece(self.middle_by_fixes(self.filter.t).0).seq };
        if !self.way.take(hops) {
            self.way = was;
            return;
        }
        // (the same place on it: where more of its way is known, that is longer or shorter by some metres)
        let new = |k: usize| {
            let (m, way) = (marks[k]?, &self.way);
            let s = way.metres(m)?;
            let hit = || {
                let p = was.point(was.metres(m)?)?;
                way.project(p, way.run_at(s), (s - 150.0, s + 150.0)).filter(|h| h.right.abs() < 15.0)
            };
            let is_between = k < 3 && m.share > 0.0 && m.share < 1.0;
            Some(if is_between { hit().map_or(s, |h| h.s) } else { s })
        };
        let new = [new(0), new(1), new(2), new(3)];
        // (the engine has it later than before: that is what was measured already, and not added to it. What it says beyond that is news)
        let p = self.way.piece(new[1].or(new[0]).unwrap_or(self.way.start()));
        // (of two with the same number the first one counts)
        let then = was.pieces.iter().find(|x| x.seq == p.seq && x.times.is_some()).map(|x| x.arr());
        if let (Some((_, arr)), Some(then)) = (p.times, then) {
            self.heard(arr - then);
        }
        if let Some(s) = new[0] {
            self.filter.shift(s - self.filter.s);
        }
        if let Some(s) = new[1] {
            self.place = Some(s);
        }
        if let (Some(s), Some(c)) = (new[2], &mut self.coast) {
            c.s = s;
        }
        if let (Some(s), Some(h)) = (new[3], &mut self.halt) {
            h.stop = s;
        }
        if let Some(s) = self.place {
            self.way.forget(s);
        }
        self.run = self.way.run_to(on).unwrap_or(self.run.min(self.way.run_count() - 1));
    }

    fn heard(&mut self, more: f64) {
        if more.abs() <= 1.0 {
            return;
        }
        let told = |l: f64| if l > 0.0 { (l - more).max(0.0) } else { (l - more).min(0.0) };
        self.late = self.late.map(told);
        self.late_next = self.late_next.map(told);
        if let Some(l) = &mut self.left {
            let known = l.held.min(more.max(0.0));
            (l.late, l.held) = (l.late - (more - known), l.held - known);
        }
        if let Some(c) = &mut self.coast {
            c.late = told(c.late);
        }
    }

    /// The middle of the vehicle at `now` by the fixes alone, and its speed.
    fn middle_by_fixes(&self, now: f64) -> (f64, f64) {
        let (x, (from, to)) = (self.filter.ahead(now), self.way.bounds(self.run));
        ((x.s - self.seat).max(from).min(to), x.v)
    }

    pub fn take(&mut self, fix: &Fix) {
        let t = fix.t();
        if fix.accuracy > GOOD || t <= self.filter.t + 0.05 || self.turned(fix) {
            return;
        }
        if self.told.is_none() && self.stands.0 != self.way.revision {
            let halts = self.way.halts();
            let stands = halts.map(|h| super::wire::Stand { stop: h.at, at: self.way.stand(h.at, self.length) });
            self.stands = (self.way.revision, stands.collect());
        }
        let goes = self.goes(fix);
        let pace = fix.speed.or((goes.0 > 0.0).then_some(goes.0));
        self.weigh(fix, goes);
        let (guess, gap, mode) = (self.filter.ahead(t).s, t - self.filter.t, self.way.mode);
        // (after a tunnel it may be anywhere on it)
        let most = (wide(mode) + 10.0).max(2.5 * fix.accuracy);
        let hit = match self.coast {
            Some(c) => {
                let end = self.way.bounds(self.run).1;
                let range = (guess.min(end) - 3000.0 - 60.0 * gap, end + BEYOND);
                self.again(fix, range, most, gap, c.s + self.seat)
            }
            None => {
                let wide = 150.0 + 4.0 * fix.accuracy + 15.0 * gap.min(60.0);
                self.way.project(fix.at, self.run, (guess - wide, guess + wide))
            }
        };
        let Some(hit) = hit.filter(|h| h.right.abs() < most) else { return self.elsewhere(fix, guess) };
        self.off.clear();
        self.moved = None;
        if t - self.fixed_at > 35.0 {
            (self.overdue, self.foot) = (None, None);
        }
        self.fixed_at = t;
        self.goes_on_foot(fix, pace, hit.right.abs());
        // (after a tunnel the first good fix says where it is)
        let miss = self.coast.map(|c| ((hit.s - self.seat - c.s).abs(), c.v)).filter(|m| m.0 > 40.0 || gap > 20.0);
        if let Some((miss, v)) = miss {
            let v = fix.speed.unwrap_or(v);
            if fix.accuracy > 25.0 && miss > 600.0 {
                return;
            }
            // (further off than it can have gone wrong in that time: a second one has to say the same)
            let is_the_same =
                |(at, s): (f64, f64)| t - at < 60.0 && (hit.s - s - v * (t - at)).abs() < 60.0 + 6.0 * (t - at);
            if miss > 60.0 + 8.0 * gap + fix.accuracy && !self.strange.is_some_and(is_the_same) {
                self.strange = Some((t, hit.s));
                return;
            }
            self.anew(hit.s, v, t, fix.accuracy.max(4.0), if fix.speed.is_none() { 6.0 } else { 1.5 });
        } else if self.filter.take(hit.s, fix.accuracy, fix.speed, fix.speed_accuracy, t) == Taken::Off {
            return;
        }
        (self.strange, self.coast) = (None, None);
        self.stand(fix, pace);
        if self.stop().is_some() && self.is_held(t) {
            // (maybe: how late it is there nobody knows before it has come)
            if let Some(left) = self.left.as_mut().filter(|_| fix.speed.unwrap_or(0.0) < 0.7) {
                left.held += (t - self.late_at).clamp(0.0, 30.0);
            }
            self.late_at = t;
            return;
        }
        self.is_late(fix);
    }

    /// (at a stop it is as late as the stop says, wherever at the platform it stands)
    fn is_late(&mut self, fix: &Fix) {
        let t = fix.t();
        if let Some(at) = self.stands_at() {
            self.late = self.way.late(at, t).or(self.late);
            (self.late_next, self.late_at) = (self.late, t);
            let next = self.way.pieces.iter().find(|p| p.start > at - 1.0);
            self.left = next.map(|p| Left { seq: p.seq, late: self.late.unwrap_or(0.0), held: 0.0 });
            return;
        }
        let (s, v) = self.middle_by_fixes(t);
        let Some(l) = self.way.late(s, t) else { return };
        let since = (t - self.late_at).max(0.0);
        if let Some(left) = self.left.as_mut().filter(|_| fix.speed.unwrap_or(v) < 0.7) {
            left.held += since.min(30.0);
        }
        // (at a stop it may be early or in time: what counts is when it goes)
        let late = if l == 0.0 { 0.0 } else { self.late.map_or(l, |was| was + (l - was) * (since / 10.0).min(1.0)) };
        (self.late, self.late_at) = (Some(late), t);
        self.late_next = Some(self.arrives(late, s, t));
    }

    /// How late it is likely to be at the next stop, being so late now: nobody knows how fast it goes where, and what it is behind in the middle of a long way is made up for before the next stop, but for what it was held for.
    fn arrives(&mut self, late: f64, s: f64, t: f64) -> f64 {
        let p = self.way.piece(s);
        let Some((dep, span)) = p.times.map(|(dep, arr)| (dep, arr - dep)).filter(|x| x.1 > 1.0) else { return late };
        if self.left.is_some_and(|l| l.seq != p.seq) {
            self.left = self.left.filter(|l| l.seq < p.seq).map(|_| Left { seq: p.seq, late, held: 0.0 });
        }
        // (one that they were found in on its way may have been as late all along)
        let Some(l) = self.left else { return late };
        let f = ((t - late - dep) / span).clamp(0.0, 1.0);
        let odd = (0.2 * span).powi(2) * 4.0 * f * (1.0 - f);
        let real = 400.0 + (0.03 * span).powi(2);
        let sure = l.late + l.held;
        sure + (late - sure) * real / (real + odd)
    }

    /// Where a fix after a gap is on the way: a line that crosses itself comes by there twice, and it is on the pass that lies in its direction and near where it should be by now.
    fn again(&self, fix: &Fix, range: (f64, f64), most: f64, gap: f64, to: f64) -> Option<Hit> {
        let odd = |h: &Hit| {
            let turned = fix.course.filter(|_| fix.speed.unwrap_or(0.0) > 2.5).map_or(0.0, |c| turn(c, h.course));
            (h.right / (4.0 + fix.accuracy)).powi(2) / 2.0
                + ((h.s - to) / (80.0 + 6.0 * gap)).powi(2) / 2.0
                + if turned > 50.0 { 20.0 } else { 0.0 }
        };
        let passes = self.way.passes(fix.at, self.run, range, most);
        passes.into_iter().min_by(|a, b| odd(a).total_cmp(&odd(b)))
    }

    /// On its way all the same, but far from where it is thought to be: what came before was wrong, once some seconds say so.
    fn elsewhere(&mut self, fix: &Fix, guess: f64) {
        let t = fix.t();
        let is_far =
            |h: &Hit| h.right.abs() < wide(self.way.mode) + 10.0 && fix.course.is_none_or(|c| turn(c, h.course) < 40.0);
        let v = fix.speed.filter(|v| *v > 3.0 && self.coast.is_none() && fix.accuracy <= 25.0);
        let there = || self.way.project(fix.at, self.run, (guess - 3000.0, guess + 3000.0)).filter(is_far);
        let Some((v, there)) = v.and_then(|v| Some((v, there()?))) else { return self.beside(fix, guess) };
        let on = self
            .moved
            .filter(|w| t - w.last < 10.0 && (there.s - w.s - v * (t - w.since)).abs() < 40.0 + 4.0 * (t - w.since));
        self.moved = Some(Moved { last: t, ..on.unwrap_or(Moved { since: t, s: there.s, last: t }) });
        if on.is_none_or(|w| t - w.since < MOVES_S) {
            return self.beside(fix, guess);
        }
        self.anew(there.s, v, t, fix.accuracy.max(4.0), 1.5);
        self.off.clear();
        (self.moved, self.late, self.late_next, self.fixed_at) = (None, None, None, t);
    }

    /// A fix beside the way. Between houses it may be a hundred metres off for a minute and call itself good: they are out of the vehicle where they go on foot there, or stay there after a stop, or come away from its way, or stay beside it for long.
    fn beside(&mut self, fix: &Fix, guess: f64) {
        let t = fix.t();
        // (how fast they go is right all the same; but whoever is out of it may go on in another one)
        if let Some(v) = fix.speed.filter(|_| self.off.first().is_none_or(|a| t - a.0 < 60.0)) {
            self.filter.go(v, fix.speed_accuracy, t);
        }
        let near = self.way.project(fix.at, self.run, (guess - 1500.0, guess + 1500.0)).map(|h| h.right.abs());
        let Some(near) = near.filter(|n| fix.accuracy <= SHARP || *n > CLEAR * fix.accuracy) else { return };
        self.off.push((t, fix.at, near));
        let (since, from, beside) = self.off[0];
        let long = t - since;
        if self.off.len() < BESIDE_FIXES || long < BESIDE_S {
            return;
        }
        let gone = dist_m(from, fix.at);
        let pace = gone / long;
        let is_slow = pace < 2.2 && fix.speed.unwrap_or(pace) < 2.3;
        if is_slow && (gone > 25.0 + fix.accuracy / 2.0 || self.halt.is_some() && long > BESIDE_STANDING_S)
            || near > (beside + 150.0).max(300.0)
            || long > BESIDE_MOST_S
        {
            self.out = Some(Out::Beside);
        }
    }

    /// Each fix says a little of whether they are still in it: how far beside its way it is, measured by how wrong it may be, whether it goes another way, and whether they go on foot. What is wrong now is so for some 25 s: only
    /// what lasts counts, however rough the fixes are.
    fn weigh(&mut self, fix: &Fix, (v, course): (f64, Option<f64>)) {
        let t = fix.t();
        let (guess, since, wide) = (self.filter.ahead(t).s, t - self.weighed_at, wide(self.way.mode));
        self.weighed_at = t;
        let around = |r: f64| self.way.project(fix.at, self.run, (guess - r, guess + r));
        let mut near = around(1500.0);
        let is_against = |h: &Hit| course.is_some_and(|c| turn(c, h.course) > 55.0);
        // (a road that it drives in and back out lies there twice: the pass on which they are thought to be counts while it fits, though the other one is nearer)
        if v > 3.0 && near.as_ref().is_some_and(is_against) {
            let here = around(30.0 + 2.0 * fix.accuracy)
                .filter(|h| h.right.abs() < (wide + 10.0).max(2.5 * fix.accuracy) && !is_against(h));
            near = here.or(near);
        }
        let beside = (near.map_or(500.0, |h| h.right.abs()) - wide / 2.0).max(0.0) / (0.55 * fix.accuracy + 3.0);
        let mut says = (beside * beside / 2.0 - 1.0).min(2.0);
        if v > 3.0 {
            // (errors that stay for a while do not change where it goes)
            says = match near.filter(|_| course.is_some()) {
                Some(h) if is_against(&h) => fix.speed.map_or(1.0, |_| 6.0),
                Some(_) if says > 0.0 => says * 0.2,
                None if says > 0.0 => says * 0.5,
                _ => -6.0,
            };
        } else if v > 0.5 && v < 2.3 {
            says += if self.needs_proof && !self.is_from_stop() && beside == 0.0 { 2.0 } else { 3.0 };
        }
        // (one alone may be a cell tower's, and so is one without a speed from a phone that gives speeds)
        let (was_odd, is_tower) = (self.is_odd, self.has_speeds && fix.speed.is_none());
        self.has_speeds |= fix.speed.is_some();
        if !is_tower {
            self.is_odd = says > 0.0;
        }
        let most = if says > 0.0 && !was_odd { 2.0 } else { 15.0 };
        self.doubt = (self.doubt + says * since.min(most) / if is_tower { 100.0 } else { 25.0 }).max(0.0);
        if self.doubt > DOUBTS {
            self.out = Some(if v > 3.0 { Out::Beside } else { Out::OnFoot });
        }
    }

    /// How fast and where to somebody goes: what the phone says, else by the places of the last seconds, as far as they are further apart than they may be wrong.
    fn goes(&mut self, fix: &Fix) -> (f64, Option<f64>) {
        let was = *self.weighed.get_or_insert(*fix);
        let was = if fix.time - was.time > 40_000.0 { *fix } else { was };
        self.weighed = Some(was);
        if let Some(v) = fix.speed {
            self.weighed = Some(*fix);
            return (v, fix.course);
        }
        let (s, d) = (fix.t() - was.t(), dist_m(was.at, fix.at));
        if s < 8.0 {
            return (0.0, None);
        }
        if s > 15.0 {
            self.weighed = Some(*fix);
        }
        if d > 1.5 * (was.accuracy + fix.accuracy) {
            (d / s, Some(bearing(was.at, fix.at)))
        } else {
            (0.0, None)
        }
    }

    /// It has stood at a stop and has not gone on since: who moves now may as well have got off there.
    fn is_from_stop(&self) -> bool {
        self.halt.is_some() && !self.has_gone_on
    }

    /// No vehicle goes at the pace of somebody on foot for more than a minute.
    fn goes_on_foot(&mut self, fix: &Fix, pace: Option<f64>, beside: f64) {
        let t = fix.t();
        if !pace.is_some_and(|v| v < 2.3 && (v > 0.4 || self.foot.is_some())) {
            self.foot = None;
            return;
        }
        let (since, from) = *self.foot.get_or_insert((t, fix.at));
        let gone = dist_m(from, fix.at);
        // (but in a jam, past works or into a harbour: there it is no proof before their stop)
        let is_proven =
            !self.needs_proof || self.is_from_stop() || beside > wide(self.way.mode) / 2.0 + fix.accuracy / 2.0;
        if is_proven && t - since > ON_FOOT_S && gone > ON_FOOT_M + fix.accuracy {
            self.out = Some(Out::OnFoot);
        }
        // (it stands, or they do)
        if t - since > 20.0 && gone < 0.4 * (t - since) {
            self.foot = None;
        }
    }

    /// At the end of a run the train goes back the way it came, and who sat in front sits at the back.
    fn turned(&mut self, fix: &Fix) -> bool {
        if self.run + 1 >= self.way.run_count() || fix.speed.unwrap_or(2.0) <= 1.5 {
            return false;
        }
        let end = self.way.bounds(self.run).1;
        let is_there = self.halt.is_some_and(|h| h.stop == end);
        if !is_there && self.coast.map_or(self.filter.s - self.seat, |c| c.s) <= end - 60.0 {
            return false;
        }
        let least = (1.2 * fix.accuracy).max(if fix.speed.is_none() { 25.0 } else { 12.0 });
        let was = if is_there { end + self.seat } else { self.filter.s };
        let old = self.way.project(fix.at, self.run, (end - 700.0, end + BEYOND));
        if old.is_none_or(|h| h.s >= was - least) {
            return false;
        }
        let most = (wide(self.way.mode) + 10.0).max(2.5 * fix.accuracy);
        let hit = self.way.project(fix.at, self.run + 1, (end - BEYOND, end + 900.0));
        let Some(hit) = hit.filter(|h| h.right.abs() < most) else { return false };
        self.turn();
        self.fixed_at = fix.t();
        self.anew(hit.s, fix.speed.unwrap_or(3.0), fix.t(), fix.accuracy.max(4.0), 1.5);
        self.coast = None;
        self.place = Some(self.place.unwrap_or(end).max(end));
        true
    }
    fn turn(&mut self) {
        self.run += 1;
        (self.seat, self.seat_drawn) = (-self.seat, -self.seat_drawn);
        self.guessed_at = None;
        (self.halt, self.stood_since, self.arrived_at, self.foot, self.walked) = (None, None, None, None, None);
        (self.is_at_halt, self.is_sure, self.has_gone_on) = (false, false, false);
    }

    /// Where the middle of it is when it halts at a stop: there, or where it is drawn, a little off that.
    fn stand_at(&self, stop: f64) -> f64 {
        let stands = self.told.as_ref().unwrap_or(&self.stands.1);
        stands
            .iter()
            .filter(|s| (s.stop - stop).abs() < 5.)
            .min_by(|a, b| (a.stop - stop).abs().total_cmp(&(b.stop - stop).abs()))
            .map_or(stop, |s| stop + (s.at - s.stop))
    }

    /// Standing at a stop tells where in the vehicle the phone is: that stands at its place there. And who walks along the platform has got off.
    fn stand(&mut self, fix: &Fix, pace: Option<f64>) {
        let (t, f, seat, length) = (fix.t(), self.filter.s, self.seat, self.length);
        let u = fix.speed.unwrap_or(self.filter.v);
        if fix.speed.is_some_and(|v| v < 0.5) && fix.accuracy <= SHARP {
            self.still_at = t;
        }
        // (it has gone on without a signal)
        let gone = self.halt.map(|h| (f - seat - h.stop).abs());
        if gone.is_some_and(|d| d > length + 150.0) {
            self.is_at_halt = false;
        }
        let off = |at: f64| (self.stand_at(at) + seat - f).abs();
        let stop = self.way.halts().map(|h| h.at).min_by(|a, b| off(*a).total_cmp(&off(*b)));
        let there = stop.filter(|s| off(*s) < length / 2.0 + 60.0);
        // (through the standing train one walks as well: they are out of it once they are beyond its ends, or still go about there when it should be gone)
        if pace.is_some_and(|u| u > 0.5 && u < 2.3) && there.is_some() && self.halt.is_some() {
            self.walked = self.walked.or(Some((t, f)));
        }
        if u >= 2.3 {
            self.walked = None;
        }
        if let (Some((since, from)), Some(at)) = (self.walked, stop) {
            if t - since > 14.0 && (f - from).abs() > fix.accuracy.max(14.0) {
                let goes = self.way.when(at).map_or(f64::INFINITY, |w| w.1) + self.late.unwrap_or(0.0).max(0.0);
                // (nobody knows for sure how long a train is)
                let half = if self.way.mode == Mode::Rail { length.max(100.0) } else { length / 2.0 };
                if (f - self.stand_at(at)).abs() > half + 25.0 + fix.accuracy / 2.0
                    || t - since > 40.0 && t > goes + 45.0
                {
                    self.out = Some(Out::Platform);
                }
            }
        }
        if u >= 0.5 || self.filter.v >= 0.6 {
            self.stood_since = None;
            if u > 3.0 {
                self.has_gone_on |= fix.speed.is_some() && self.halt.is_some();
                // (one that was held before the stop is under way again at once)
                if gone.is_some_and(|d| self.has_gone_on && self.is_held(t) || d > 40.0) {
                    self.is_at_halt = false;
                }
                self.halt = self.halt.filter(|h| (h.stop - f).abs() <= length + 200.0);
            }
            return;
        }
        let since = *self.stood_since.get_or_insert(t);
        let Some(s) = there.filter(|_| t - since >= 4.0) else { return };
        let expected = self.expected();
        match &mut self.halt {
            Some(h) if h.stop == s && h.since == since => {
                // (so long nothing holds it before a stop, most of the time: that lies elsewhere than the map has it)
                if t - since > HELD_S {
                    self.guessed_at.get_or_insert(t);
                }
                return;
            }
            // (it has moved up at the same stop: that is where it halts)
            Some(h) if h.stop == s => {
                (self.seat, self.seat_variance, h.since) = (h.seat, h.variance, since);
                // (and it has come there only now, if it was held before it)
                if !self.is_sure && self.has_gone_on && expected.is_none_or(|e| h.from < e - LIKELY_EARLY_S) {
                    self.guessed_at = None;
                    (h.from, self.arrived_at, self.overdue) = (since, None, None);
                }
                if !self.is_sure && self.is_near(s) {
                    self.arrived_at = self.arrived_at.or(Some(since));
                }
            }
            _ => {
                self.halt = Some(Halt { stop: s, from: since, since, seat, variance: self.seat_variance });
                self.guessed_at = None;
                self.arrived_at = self.is_near(s).then_some(since);
            }
        }
        (self.is_at_halt, self.has_gone_on) = (true, false);
        let seen = f - self.stand_at(s);
        if seen.abs() >= length / 2.0 + 40.0 {
            return;
        }
        let before = self.seat_variance + WALKS_OFF.powi(2);
        let g = before / (before + halts_off(self.way.mode).powi(2) + self.filter.sigma().powi(2));
        self.seat = self.room(self.seat + g * (seen - self.seat));
        self.seat_variance = before * (1.0 - g);
    }

    /// Whether the place in it, where it halts and the fixes explain where it stands; further off it is held before the stop.
    fn is_near(&mut self, stop: f64) -> bool {
        let gap = (self.stand_at(stop) + self.seat - self.filter.s).abs();
        let seats = (self.length / 2.0).min(2.0 * self.seat_sigma());
        let halts = 2.0 * (halts_off(self.way.mode).powi(2) + self.filter.sigma().powi(2)).sqrt();
        if self.way.mode != Mode::Rail {
            self.is_sure = gap < (seats * seats + halts * halts).sqrt().max(25.0);
            return self.is_sure;
        }
        // (in the last coach of a train that halts further back than others both add up. So they do at a signal: that much says only that it may be there)
        self.is_sure = gap < SURELY_M && self.seat_sigma() < SURELY_SEAT;
        gap < seats + halts
    }

    // Where it is

    /// Moves what is shown on to `now`.
    pub fn show(&mut self, now: f64, trial: bool) -> Now {
        let (is_first, since) = (self.at.is_none(), self.at.map_or(0.0, |at| now - at));
        let dt = since.clamp(0.0, 1.0);
        // (nobody has seen it for a while: it is where it is)
        if since > 2.5 {
            self.place = None;
        }
        self.at = Some(self.at.unwrap_or(now).max(now));
        let (mut s, v) = if self.is_seen(now) {
            let m = self.middle_by_fixes(now);
            (m.0 + self.seat - self.seat_drawn, m.1)
        } else {
            let c = self.go_on(now);
            (c.s, c.v)
        };
        let (from, to) = self.way.bounds(self.run);
        s = s.max(from).min(if self.coast.is_none() { to } else { self.way.end() });
        if let Some(e) = self.entry {
            return self.enter(e, s, v, now, trial);
        }
        // (the place in the train is put right while it goes, a little of the way at a time: nobody sees that)
        let (much, step) = (self.seat - self.seat_drawn, 0.04 * self.speed * dt);
        let Some(was) = self.place else { return self.put(s, v, now) };
        let gap = s - was;
        // (far behind where it is drawn: it waits there until the train has come, and goes back only where good fixes say so for a while, or rough ones for long)
        self.behind = (gap < -(5.0 * v).max(45.0)).then(|| self.behind.unwrap_or(now));
        // (nor does it wait as they get in)
        let patience = if gap > -300.0 && self.weighed.is_none_or(|f| f.accuracy > 25.0) { 45.0 } else { 4.0 };
        if !is_first && self.behind.is_some_and(|b| now - b < patience) {
            self.speed = (self.speed - 4.0 * dt).max(0.0);
            return self.shown_at(was + self.speed * dt);
        }
        if gap > (6.0 * v).max(80.0) || self.behind.is_some() {
            self.behind = None;
            return self.put(s, v, now);
        }
        self.seat_drawn += much.max(-step).min(step);
        // Standing, it stands: the fixes wander about by some metres.
        if v < 0.3 && self.speed < 0.3 && gap < 5.0 {
            self.speed = 0.0;
            return self.shown_at(was);
        }
        // (ahead of its place it goes slower until that has come: it does not stand still while the train goes)
        let least = if v > 3.0 { 0.35 * v } else { 0.0 };
        let want = (v + gap / 1.5).min((1.6 * v).max(v + 6.0)).max(least);
        let pull = (1.5 + gap.abs() / 20.0).min(4.0) * dt;
        self.speed = (self.speed + (want - self.speed).max(-pull).min(pull)).max(0.0);
        self.shown_at(was + self.speed * dt)
    }

    fn shown_at(&mut self, s: f64) -> Now {
        self.place = Some(s);
        Now { s, v: self.speed, seat: self.seat_drawn, jumped: false }
    }

    /// Puts it where it is.
    fn put(&mut self, s: f64, v: f64, now: f64) -> Now {
        self.seat_drawn = self.seat;
        self.speed = v.max(0.0);
        let s = if self.coast.is_none() { self.middle_by_fixes(now).0 } else { s };
        Now { jumped: true, ..self.shown_at(s) }
    }

    /// The first second of it: the vehicle goes to where they are, and never the dot to where the vehicle was drawn.
    fn enter(&mut self, mut e: Entry, s: f64, v: f64, now: f64, trial: bool) -> Now {
        // (what `show` has added for a seat that is not drawn yet)
        let s = s - (self.seat - self.seat_drawn);
        self.seat_drawn = self.seat;
        let is_first = e.since.is_none();
        if is_first {
            e.body = e.body.map(|b| b - s).filter(|gap| GLIDES.contains(gap));
            e.since = Some((now, e.dot));
            e.dot -= s + self.seat;
        }
        let (since, last) = e.since.unwrap_or((now, e.dot));
        let u = ((now - since) / ENTRY_S).clamp(0.0, 1.0);
        let left = 1.0 - u * u * (3.0 - 2.0 * u);
        let on = s + e.body.unwrap_or(0.0) * left;
        let dot = s + self.seat + e.dot * left;
        // (it waits there for the vehicle to come up, as a rough fix may have had it too far on: but not for long, or it would hang ahead of one that halts)
        let gap = last - dot;
        if !trial && e.returns.is_none() && now - since - ENTRY_S - ENTRY_WAITS_S > 0.0 && gap > HANGS {
            e.returns = Some(now);
        }
        let last = if let Some(r) = e.returns {
            dot + gap.max(0.0) * (1.0 - (now - r) / ENTRY_BACK_S).max(0.0)
        } else {
            e.since = Some((since, last.max(dot)));
            last.max(dot)
        };
        self.speed = v.max(0.0);
        (self.ahead, self.aside) = (last - on - self.seat, (e.east * left, e.north * left));
        self.entry = Some(e);
        if u >= 1.0 && dot >= last {
            (self.entry, self.ahead, self.aside) = (None, 0.0, (0.0, 0.0));
        }
        Now { jumped: is_first && e.body.is_none(), ..self.shown_at(on) }
    }

    /// Without a signal it begins with the speed it had.
    fn coasts(&self) -> Coast {
        let (t, a) = (self.filter.t, self.filter.a);
        let (s, v) = self.middle_by_fixes(t);
        // (one that was still speeding up goes on doing so, but no train that is fast already gets much faster; else it keeps its speed at first)
        let extra = |usual: f64| {
            let speeds_up = v < 1.0 || a > 0.3;
            if speeds_up {
                v.max(usual.min((v + 3.0).max(28.0))) - usual
            } else {
                v - usual
            }
        };
        let extra = self.usual(s).map_or(0.0, extra);
        let mut c = Coast { s, v: v.max(0.0), t, since: t, late: self.late.unwrap_or(0.0), extra, arrived: None };
        // (one that was about to halt at a stop does, though it may be a little beyond the place where they do)
        let halts = s + v * v / (2.0 * Motion::of(self.way.mode).brake);
        let near = |a: &f64, b: &f64| (a - halts).abs().total_cmp(&(b - halts).abs());
        let stop = self.way.halts().map(|h| h.at).min_by(near).filter(|_| v < 1.0 || a < -0.15);
        if let Some(e) = stop.filter(|e| (e - halts).abs() < 70.0 && *e > s - 70.0) {
            // (one at a signal has not come there yet)
            if e <= s + 1.0 || v < 1.0 && !(self.stop().is_some() && self.is_unsure()) {
                (c.s, c.v, c.arrived) = (e, 0.0, Some(self.stop().map_or(t, |x| x.since)));
            }
            c.extra = 0.0;
        }
        c
    }

    /// Without a signal: on at the speed it had, which goes over into the usual one, and from as late as it was slowly back to what its times say. It halts at the stops.
    fn go_on(&mut self, now: f64) -> Coast {
        let mut c = self.coast.unwrap_or_else(|| self.coasts());
        let own = Motion::of(self.way.mode);
        while c.t < now - 1e-6 {
            let dt = (now - c.t).min(if now - c.t > 30.0 { 1.0 } else { 0.25 });
            c.t += dt;
            let (t, k) = (c.t, self.way.index(c.s + 0.3));
            let p = &self.way.pieces[k];
            let (up, down) = p.way.motion.map_or((own.accel, own.brake), |m| (m.accel, m.brake));
            let late = c.late * (-(t - c.since) / BACK_S).exp();
            if c.s >= self.way.end() - 0.5 {
                (c.s, c.v, c.arrived) = (self.way.end(), 0.0, c.arrived.or(Some(t)));
                continue;
            }
            if c.s - p.start < 0.5 && c.v < 0.5 {
                // At a stop, until it leaves.
                c.v = 0.0;
                let arrived = *c.arrived.get_or_insert(t);
                if t < p.dep() + late.max(0.0) || k > 0 && t - arrived < own.dwell.min(20.0) {
                    continue;
                }
                // (clear of the stop, or it would be at it again with the next step)
                (c.arrived, c.v, c.s) = (None, 0.5, p.start + (p.length / 2.0).min(0.6));
            }
            let (left, end) = (p.end() - c.s, p.end());
            let soon = (2.0 * down * left.max(0.0)).sqrt();
            let usual = self.usual(c.s).unwrap_or(c.v.max(5.0));
            let keeps = (-(t - c.since) / KEEP_S).exp();
            let behind = self.way.timed(t - late).map_or(0.0, |s| (s - c.s) / 60.0);
            let goes = usual + c.extra * keeps + (1.0 - keeps) * behind.max(-0.25 * usual).min(0.25 * usual);
            let want = goes.max(0.2 * usual).min(soon);
            c.v = (c.v + (want - c.v).max(-1.4 * down * dt).min(up * dt)).max(0.0);
            c.s = (c.s + c.v.max(0.2) * dt).min(end);
            if end - c.s < 0.3 {
                (c.s, c.v) = (end, 0.0);
            }
        }
        self.coast = Some(c);
        // (it has turned round)
        while self.run < self.way.run_at(c.s) {
            self.turn();
        }
        c
    }

    /// How fast it goes there by its times, between speeding up and braking.
    fn usual(&self, s: f64) -> Option<f64> {
        self.way.piece(s + 0.3).way.motion.map(|m| m.cruise)
    }

    // What follows from it

    /// Whether the phone says where it is, or only the times do.
    pub fn is_seen(&self, now: f64) -> bool {
        let is_blind_late = self.filter.v < 0.4 && (self.stop().is_none() || self.is_unsure());
        now - self.filter.t <= if is_blind_late { BLIND_STANDING } else { BLIND }
    }
    /// The place of the middle now, without moving anything.
    pub fn middle(&self) -> f64 {
        self.place.unwrap_or(self.filter.s - self.seat)
    }
    /// The last fixes are beside its way, or somebody walks about.
    pub fn is_aside(&self) -> bool {
        !self.off.is_empty() || self.foot.is_some_and(|f| self.fixed_at - f.0 > 15.0)
    }
    /// Nothing speaks for their being out of it: nobody goes on foot, the last fixes are on its way, and it has not stood longer at a stop than it should. Only then its times are theirs.
    /// `may_wait`: it stands where they do not get off: that it has not gone yet is no more than that, as long as the phone is seen to stand still.
    pub fn is_certain(&self, t: f64, may_wait: bool) -> bool {
        self.doubt < 1.0
            && !self.is_aside()
            && self.walked.is_none_or(|w| t - w.0 < 8.0)
            && (may_wait && t - self.still_at < STILL_S || self.overdue.is_none_or(|o| t - o < 15.0))
    }
    /// The metre of the stop it stands at.
    fn stands_at(&self) -> Option<f64> {
        self.halt.filter(|h| self.stood_since == Some(h.since)).map(|h| h.stop)
    }
    fn halt_at(&self) -> Option<At> {
        let h = self.halt?;
        let p = self.way.pieces.iter().find(|p| (p.end() - h.stop).abs() < 0.5)?;
        Some(At { seq: p.seq, since: h.from })
    }
    /// It stands at a stop: which, and since when.
    fn stop(&self) -> Option<At> {
        self.stands_at().and_then(|_| self.halt_at())
    }
    /// The stop from which it has not gone on, though somebody may walk about there: which, and since when.
    pub fn waits(&self) -> Option<At> {
        self.halt_at().filter(|_| self.is_at_halt)
    }
    /// The same, but only once it is surely there: one at the lights before it is not, and nobody gets off there.
    pub fn is_at(&self) -> Option<At> {
        Some(At { since: self.arrived_at.or(self.guessed_at)?, ..self.waits()? })
    }
    /// The same, where nothing else explains that it stands there: a train that is held at a signal before a platform is not.
    pub fn is_surely_at(&self) -> Option<At> {
        self.is_at().filter(|_| self.is_clear())
    }
    fn is_clear(&self) -> bool {
        self.is_sure || self.way.mode != Mode::Rail
    }
    /// It stands at a stop or is held before it: nobody can tell.
    pub fn is_unsure(&self) -> bool {
        self.waits().is_some() && self.is_surely_at().is_none()
    }
    /// Only that it has stood there for so long says that it has come to its stop.
    pub fn is_guess(&self) -> bool {
        self.arrived_at.is_none() && self.guessed_at.is_some()
    }
    /// When it should be at the stop where it stands: as late as it is, and never early.
    pub fn expected(&self) -> Option<f64> {
        let seq = self.waits()?.seq;
        let (_, arr) = self.way.pieces.iter().find(|p| p.seq == seq)?.times?;
        Some(arr + self.late_next.or(self.late).unwrap_or_default().max(0.0))
    }
    /// An early train may be waiting for the signal before its platform.
    pub fn is_held(&self, now: f64) -> bool {
        self.is_unsure()
            && self.way.mode == Mode::Rail
            && (self.is_at().is_none() || self.expected().is_none_or(|e| now < e - LIKELY_EARLY_S))
    }
    /// The stop it stands at, surely, or as far as can be told by now: it has stood for some seconds, and was expected there by this time. (A notice a little early is better than none.)
    pub fn stands_likely(&self, now: f64) -> Option<i64> {
        if let Some(at) = self.is_surely_at() {
            return Some(at.seq);
        }
        let at = self.is_at()?;
        self.expected()?;
        (!self.is_guess() && self.stop()?.seq == at.seq && now - at.since >= LIKELY_STANDS_S && !self.is_held(now))
            .then_some(at.seq)
    }
    /// How sure the place in it is (m).
    pub fn seat_sigma(&self) -> f64 {
        self.seat_variance.sqrt()
    }
    /// The vehicle still comes to them.
    pub fn is_entering(&self) -> bool {
        self.entry.is_some()
    }
    /// Without a signal: the stop it has come to by its times, and when.
    pub fn coasted_to(&self) -> Option<At> {
        let c = self.coast?;
        let p = self.way.pieces.iter().rev().find(|p| (p.end() - c.s).abs() < 1.0)?;
        Some(At { seq: p.seq, since: c.arrived? })
    }
    /// …and it is one where nobody knows for sure when it goes on: where a train turns round, or a boat lies at the pier.
    pub fn waits_long(&self) -> bool {
        let turns = |stop: f64| self.run + 1 < self.way.run_count() && (self.way.bounds(self.run).1 - stop).abs() < 0.5;
        self.way.mode == Mode::Boat || self.halt.is_some_and(|h| turns(h.stop))
    }

    /// Whether it should have gone long ago from the stop where they still are, for so long (s). It leaves none before its time, nor before it has stood there for a while.
    pub fn is_over(&mut self, t: f64, by: f64, is_exit: bool) -> bool {
        let at = self.waits().and_then(|w| Some((w, self.way.pieces.iter().position(|p| p.seq == w.seq)?)));
        let Some((w, k)) = at else {
            self.overdue = None;
            return false;
        };
        let next = self.way.pieces.get(k + 1).and_then(|p| p.times);
        let (goes, wait) = next.map_or((w.since, 60.0), |(dep, _)| ((w.since + 30.0).max(dep), by));
        if t <= goes || is_exit && (self.is_held(t) || self.is_guess()) {
            self.overdue = None;
            return false;
        }
        let overdue = *self.overdue.get_or_insert(t);
        // (seen there for a while after that)
        t - goes > wait && t - overdue > (wait / 2.0).min(30.0)
    }

    /// When it is at the stops to come, as late as it is now: what it stands longer than it has to it makes up for, and it leaves none before its time.
    pub fn times(&self, now: f64) -> Vec<Time> {
        let Some(late) = self.late.filter(|_| !self.way.is_empty()) else { return vec![] };
        let (m, soon, stop) = (self.middle(), self.late_next.unwrap_or(late), self.stop());
        let mut on = if self.is_seen(now) { soon } else { soon * (-(now - self.late_at) / BACK_S).exp() };
        let least = Motion::of(self.way.mode).dwell;
        let pieces = &self.way.pieces;
        let stop =
            stop.filter(|s| self.coast.is_none_or(|c| pieces.iter().any(|p| p.seq == s.seq && c.s <= p.end() + 0.5)));
        let at = stop.and_then(|s| pieces.iter().position(|p| p.seq == s.seq)).unwrap_or(self.way.index(m));
        // (it may be held at a signal: it has not come to that stop, and nothing is said of when it did)
        let came = self.coast.and_then(|c| c.arrived);
        let is_held = stop.is_some() && self.is_held(now) && came.is_none();
        let soonest = now + if is_held { MOVES_UP_S } else { 0.0 };
        let mut out: Vec<Time> = vec![];
        for (k, p) in pieces.iter().enumerate().skip(at) {
            let next = pieces.get(k + 1).and_then(|n| n.times).map(|t| t.0);
            if out.is_empty() && !is_held && (m >= p.end() - 3.0 || stop.is_some_and(|s| s.seq == p.seq)) {
                // (it stands there)
                let since = came.or_else(|| stop.map(|s| s.since));
                let there = since.unwrap_or(p.arr());
                let dep = next.map(|n| n.max(now));
                out.push(Time { seq: p.seq, arr: dep.map_or(there, |dep| there.min(dep)), dep });
                if let (Some(dep), Some(next)) = (dep, next) {
                    on = dep - next;
                }
                continue;
            }
            let Some((_, told)) = p.times else { continue };
            let arr = (told + on).max(out.last().map_or(soonest, |t| t.dep.unwrap_or(now)));
            let dep = next.map(|n| n.max(arr + (n - told).max(0.0).min(least)));
            out.push(Time { seq: p.seq, arr, dep });
            if let (Some(dep), Some(next)) = (dep, next) {
                on = dep - next;
            }
        }
        out
    }
}
