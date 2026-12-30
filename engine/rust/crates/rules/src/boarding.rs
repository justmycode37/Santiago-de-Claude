//! Whether somebody already stands where their next ride is boarded: one answer for what is said, for hurrying, for the line on the map and for asking
//! for another way. A position is off by some tens of metres and hops: they are there by standing for a while on or beside the platform, not by one
//! fix, and it takes more than one to have them leave. One caller-owned state per follower, in memory on the device only.
//! Positions are [longitude, latitude], times milliseconds on one clock.
use serde::{Deserialize, Serialize};

type Point = [f64; 2];

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Question {
    pub(super) state: Option<String>,
    /// The ride and its platform: another one is another place.
    pub(super) key: String,
    pub(super) now: f64,
    /// Where it is boarded, and on along its line as far as the platform may go.
    pub(super) axis: Vec<Point>,
    /// A train: its platform goes on behind that place too, and has others beside it.
    pub(super) rail: bool,
    /// The other platforms of the stop, and this one's own sign: it tells on which side of the track the platform lies.
    #[serde(default)]
    pub(super) others: Vec<Point>,
    #[serde(default)]
    pub(super) own: Option<Point>,
    /// The platform their last ride has just brought them to, from its end back along the line.
    #[serde(default)]
    pub(super) came: Vec<Point>,
    /// Where the walk to it ends: a stop's platform reaches from there to where the ride begins.
    #[serde(default)]
    pub(super) walk_end: Option<Point>,
    /// Metres of the walk that are left, and whether stairs, a ramp or a lift are among them.
    pub(super) left: f64,
    pub(super) climbs: bool,
    /// What the station's own model says, if it knows of this moment where they are (`matched`): they are on that platform; or surely
    /// on another one, or on another level.
    #[serde(default)]
    pub(super) matched: bool,
    #[serde(default)]
    pub(super) on_platform: bool,
    #[serde(default)]
    pub(super) elsewhere: bool,
    /// nil: no new one.
    pub(super) fix: Option<Fix>,
}

#[derive(Deserialize)]
pub(super) struct Fix {
    pub(super) at: f64,
    pub(super) p: Point,
    pub(super) acc: f64,
    /// As the phone measures it, m/s.
    pub(super) speed: Option<f64>,
}

#[derive(Default, Deserialize, Serialize)]
struct State {
    key: String,
    there: bool,
    /// They have left the platform their last ride brought them to.
    #[serde(default)]
    gone: bool,
    /// The station's model has had them on this platform: it knows it, and from then on it also says when they are not. Since when it has not.
    #[serde(default)]
    knows: bool,
    #[serde(default)]
    apart: Option<f64>,
    fixes: Vec<Seen>,
}

/// A fix in metres east and north of the boarding place.
#[derive(Clone, Copy, Deserialize, Serialize)]
struct Seen {
    at: f64,
    x: f64,
    y: f64,
    acc: f64,
    speed: Option<f64>,
}

#[derive(Serialize)]
pub(super) struct Decision {
    pub(super) state: String,
    pub(super) there: bool,
    /// They are, or they stand where by a good position they may well be: the station's walk may still have them on the last stairs. Nobody
    /// is told to hurry then, though it takes longer to be sure that they are there.
    pub(super) fits: bool,
    /// They stand at another stop in the street, which is clearly nearer: that the walk is nearly over does not make it theirs. (Where nobody
    /// knows the others this is not said.)
    pub(super) other: bool,
}

/// So long fixes count (ms); coarser ones (m) say nothing.
const WINDOW: f64 = 45_000.;
const COARSE: f64 = 50.;
/// So good (m) and new (ms) fixes tell at once where somebody stands.
const CLEAR: f64 = 15.;
const NEW: f64 = 10_000.;
/// With stairs still ahead a fix has to be this good (m): from the passage below it looks the same.
const CLIMBS: f64 = 25.;
/// A train's platform goes this far behind the place (m), another stop's this far; so near the place the platform is wide.
const BEHIND: f64 = 200.;
/// (a tram halts with its whole length at a stop, and the stop's point lies at either end of it)
const STREET: f64 = 45.;
/// Further than this before that stretch (m) it is not the stop, however near its end.
const BEFORE: f64 = 10.;
const BESIDE: f64 = 30.;
const CORE: f64 = 60.;
/// Further than this from where the ride begins a walk ends somewhere else (m).
const ONE_STOP: f64 = 120.;
/// Slower than this (m/s) nobody walks, faster than that somebody does.
const STANDS: f64 = 0.5;
const WALKS: f64 = 0.8;
/// Standing by the phone's own speed (ms), by the fixes alone, and further along the platform.
const MEASURED: f64 = 6000.;
const BY_FIXES: f64 = 15_000.;
const FAR_ALONG: f64 = 15_000.;
/// They have left it once so many metres away, by fixes over so long (ms).
const AWAY: f64 = 60.;
const LEAVES: f64 = 8000.;
/// So far beside the platform their last ride brought them to they have left it.
const LEFT: f64 = 40.;
/// So far off two fixes are enough.
const FAR_OFF: f64 = 100.;
/// On another platform for so long (ms) by where the fixes have them on average, or by the station's model.
const ELSEWHERE: f64 = 20_000.;
const APART: f64 = 3000.;
/// Two edges of one island are at most this far apart (m); a sign this near the track does not tell its side.
const ISLAND: f64 = 15.;
const NO_SIDE: f64 = 1.5;
/// By how much (m) another platform has to be nearer than this one: across a track, or where it may be the other edge of the same island.
const ACROSS: f64 = 4.;
const MAYBE_SAME: f64 = 12.;
/// The same of a stop in the street, beyond half of what the fixes are off by; a sign nearer than this to its platform is its own.
const NEXT_BAY: f64 = 8.;
/// So near to each other beside the line (m) two signs are on one kerb.
const KERB: f64 = 5.;
/// So near its end (m) a walk is over.
const END: f64 = 30.;
/// Here it is over also for who still walks.
const OVER: f64 = 15.;

fn metres(o: Point, p: Point) -> (f64, f64) {
    let k = 111_195.08;
    ((p[0] - o[0]) * o[1].to_radians().cos() * k, (p[1] - o[1]) * k)
}

/// The platform's line, from behind the place to as far as it goes on.
struct Axis(Vec<(f64, f64)>, Option<(f64, f64)>);

/// How far beside the platform's line, on which side (left is above 0), and how far from the place along it.
#[derive(Clone, Copy)]
struct On {
    d: f64,
    side: f64,
    along: f64,
}

impl Axis {
    fn new(q: &Question) -> Option<Self> {
        let o = *q.axis.first()?;
        let mut axis = Self::through(o, &q.axis, q.rail)?;
        axis.1 = q.walk_end.filter(|_| !q.rail).map(|p| metres(o, p)).filter(|p| p.0.hypot(p.1) <= ONE_STOP);
        Some(axis)
    }

    /// In metres from `o`.
    fn through(o: Point, line: &[Point], rail: bool) -> Option<Self> {
        let mut pts: Vec<_> = line.iter().map(|&p| metres(o, p)).collect();
        pts.dedup_by(|a, b| (a.0 - b.0).hypot(a.1 - b.1) < 0.5);
        // (the line's first metres may lead over a switch: its course is taken over a hundred)
        let first = *pts.first()?;
        let off = |p: (f64, f64)| (p.0 - first.0, p.1 - first.1);
        let to = pts.iter().map(|&p| off(p)).find(|p| p.0.hypot(p.1) >= 100.).or(pts.last().map(|&p| off(p)))?;
        let l = to.0.hypot(to.1);
        if l > 1. {
            let back = if rail { BEHIND } else { STREET };
            pts.insert(0, (first.0 - to.0 / l * back, first.1 - to.1 / l * back));
        }
        Some(Self(pts, None))
    }

    fn on(&self, (x, y): (f64, f64)) -> On {
        // (behind the place: one piece, up to the first point)
        let start = match self.0[..] {
            [(ax, ay), (bx, by), ..] => -(bx - ax).hypot(by - ay),
            _ => 0.,
        };
        let mut best = On { d: x.hypot(y), side: 0., along: 0. };
        if self.0.len() > 1 {
            best.d = f64::INFINITY;
        }
        let mut s = start;
        for w in self.0.windows(2) {
            let ((ax, ay), (bx, by)) = (w[0], w[1]);
            let (dx, dy) = (bx - ax, by - ay);
            let l = dx.hypot(dy);
            if l > 0. {
                let t = (((x - ax) * dx + (y - ay) * dy) / (l * l)).clamp(0., 1.);
                let d = (ax + t * dx - x).hypot(ay + t * dy - y);
                if d < best.d {
                    best = On { d, side: (dx * (y - ay) - dy * (x - ax)) / l, along: s + t * l };
                }
            }
            s += l;
        }
        if self.1.is_some() {
            best.d = best.d.min(self.stop((x, y)));
        }
        best
    }

    /// How far before the beginning of the line.
    fn before(&self, (x, y): (f64, f64)) -> f64 {
        let [(ax, ay), (bx, by), ..] = self.0[..] else { return 0. };
        let (dx, dy) = (bx - ax, by - ay);
        (-((x - ax) * dx + (y - ay) * dy) / dx.hypot(dy).max(1.)).max(0.)
    }

    /// How far from a stop's place, or from its platform where that is known to reach to the walk's end.
    fn stop(&self, (x, y): (f64, f64)) -> f64 {
        let (ex, ey) = self.1.unwrap_or_default();
        let t = ((x * ex + y * ey) / (ex * ex + ey * ey).max(1.)).clamp(0., 1.);
        (x - t * ex).hypot(y - t * ey)
    }
}

/// The middle of some fixes, the better ones weigh more; and what they are off by.
fn middle(some: &[Seen]) -> ((f64, f64), f64) {
    let (mut x, mut y, mut acc, mut all) = (0., 0., 0., 0.);
    for f in some {
        let w = 1. / f.acc.max(5.).powi(2);
        x += w * f.x;
        y += w * f.y;
        acc += w * f.acc;
        all += w;
    }
    ((x / all, y / all), acc / all)
}

impl State {
    /// The fixes of the last `ms`, if they go back that far.
    fn since(&self, ms: f64) -> Option<&[Seen]> {
        let last = self.fixes.last()?;
        let k = self.fixes.iter().rposition(|f| last.at - f.at >= ms)?;
        Some(&self.fixes[k..])
    }

    /// The fixes while which they stood, for at least `measured` or `by_fixes` ms.
    fn stood(&self, measured: f64, by_fixes: f64) -> Option<&[Seen]> {
        if let Some(some) = self.since(measured) {
            if some.len() > 2 && some.iter().all(|f| f.speed.is_some_and(|v| v < STANDS)) {
                return Some(some);
            }
        }
        let some = self.since(by_fixes)?;
        // (as far as the phone says their speed, it is not that of walking)
        if some.len() < 4 || some.iter().filter(|f| f.speed.is_some_and(|v| v > WALKS)).count() * 4 > some.len() {
            return None;
        }
        let (a, b) = some.split_at(some.len() / 2);
        let (((ax, ay), _), ((bx, by), _)) = (middle(a), middle(b));
        let mean = |s: &[Seen]| s.iter().map(|f| f.at).sum::<f64>() / s.len() as f64;
        ((bx - ax).hypot(by - ay) < STANDS * (mean(b) - mean(a)) / 1000.).then_some(some)
    }

    /// These fixes have them on or beside the platform, and on no other one.
    fn on_it(&self, q: &Question, axis: &Axis, some: &[Seen]) -> bool {
        let (at, acc) = middle(some);
        let on = axis.on(at);
        let reach = if q.rail && on.along.abs() > CORE {
            acc.clamp(12., 20.)
        } else {
            (acc + 15.).clamp(if q.rail { 25. } else { 30. }, 40.)
        };
        // (still where the train let them out: with a walk ahead that is another platform)
        let came = !self.gone && came(q).is_some_and(|a| a.on(at).d < on.d);
        let is_before = !q.rail && axis.before(at) > BEFORE && axis.stop(at) > reach;
        on.d <= reach && !is_before && !came && !other(q, axis, at, acc)
    }

    /// The last two fixes are good, and have them stand on it.
    fn fits(&self, q: &Question, axis: &Axis) -> bool {
        let [.., a, b] = &self.fixes[..] else { return false };
        q.now - b.at <= NEW
            && b.at - a.at <= NEW
            && [a, b].iter().all(|f| f.acc <= CLEAR && f.speed.is_some_and(|v| v < STANDS))
            && self.on_it(q, axis, &[*a, *b])
    }

    /// (of trains it is not said: platforms are nearer to each other than a fix may be off)
    fn stands_at_another(&self, q: &Question, axis: &Axis) -> bool {
        !q.rail
            && self.fixes.last().is_some_and(|f| q.now - f.at <= WINDOW)
            && self.stood(MEASURED, BY_FIXES).is_some_and(|some| {
                let (at, acc) = middle(some);
                other(q, axis, at, acc)
            })
    }

    fn arrives(&self, q: &Question, axis: &Axis) -> bool {
        let Some(last) = self.fixes.last() else { return false };
        let near = |some: &[Seen]| {
            let (at, acc) = middle(some);
            self.on_it(q, axis, some) && (!q.climbs || acc <= CLIMBS) && !unsure(q, axis, at, acc)
        };
        // (the walk is over, by two fixes)
        if q.left <= OVER && self.since(1000.).is_some_and(|some| some.iter().all(|f| near(&[*f]))) {
            return true;
        }
        let Some(some) = self.stood(MEASURED, BY_FIXES) else { return false };
        // (who waits at a light beside the tracks stands too, but not for long)
        near(some)
            && ((if q.rail { -CORE..=CORE } else { -BESIDE..=CORE }).contains(&axis.on((last.x, last.y)).along)
                || self.stood(FAR_ALONG, FAR_ALONG).is_some_and(near))
    }

    fn leaves(&self, q: &Question, axis: &Axis) -> bool {
        let off = |f: &Seen| axis.on((f.x, f.y)).d;
        if let [.., a, b] = &self.fixes[..] {
            if [a, b].iter().all(|f| off(f) > FAR_OFF + f.acc) {
                return true;
            }
        }
        // (or on the next platform: no further off than fixes hop, but there for a while)
        if self.since(ELSEWHERE).is_some_and(|some| {
            // (in the first half of that time as in the second)
            let (a, b) = some.split_at(some.len() / 2);
            some.len() > 4
                && [a, b].iter().all(|half| {
                    let (at, acc) = middle(half);
                    axis.on(at).d > acc.clamp(10., 20.) && other(q, axis, at, acc)
                })
        }) {
            return true;
        }
        self.since(LEAVES).is_some_and(|some| some.len() > 2 && some.iter().all(|f| off(f) > AWAY.max(f.acc + 15.)))
    }
}

/// The platform their last ride brought them to, in metres from where the next one is boarded.
fn came(q: &Question) -> Option<Axis> {
    Axis::through(q.axis[0], &q.came, true)
}

/// Another platform is clearly nearer than this one.
fn other(q: &Question, axis: &Axis, at: (f64, f64), acc: f64) -> bool {
    let o = q.axis[0];
    if !q.rail {
        // The next bay along the same kerb: from sign to sign. One across the street: from there to where the vehicle halts, however far
        // that is from its own sign (two platforms' signs often stand at their two ends).
        let own = q.own.map(|p| axis.on(metres(o, p)).side).filter(|s| s.abs() >= NO_SIDE);
        let far = (axis.stop(at), axis.on(at).d);
        return q.others.iter().map(|&p| metres(o, p)).any(|p| {
            let e = axis.on(p);
            let same_kerb = own.map_or(e.d < KERB, |s| s * e.side > 0. && (e.side - s).abs() < KERB);
            let own = if same_kerb { far.0 } else { far.1 };
            axis.stop(p) > NEXT_BAY && (at.0 - p.0).hypot(at.1 - p.1) + NEXT_BAY + acc / 2. < own
        });
    }
    // Those of trains lie side by side: how far along them nobody knows. On the same island the other edge is some ten metres off,
    // and as good; one on the far side of the track is as near, and another platform.
    let on = axis.on(at);
    let own = q.own.map(|p| axis.on(metres(o, p)).side).filter(|s| s.abs() >= NO_SIDE);
    q.others.iter().map(|&p| axis.on(metres(o, p)).side).any(|e| {
        let is_across = own.is_some_and(|s| s * e < 0. || (e - s).abs() > ISLAND);
        let by = if q.climbs || is_across { ACROSS } else { MAYBE_SAME };
        e.abs() > 3. && (on.side - e).abs() + by < on.side.abs()
    })
}
/// With stairs ahead, and nobody knows the other platforms: they have to be right on this one.
fn unsure(q: &Question, axis: &Axis, at: (f64, f64), acc: f64) -> bool {
    q.rail && q.others.is_empty() && q.climbs && axis.on(at).d > acc.min(12.)
}

impl Question {
    pub(super) fn next(self) -> Decision {
        let mut s: State = self.state.as_deref().and_then(|v| serde_json::from_str(v).ok()).unwrap_or_default();
        if s.key != self.key {
            // (the fixes were measured from the other place)
            s = State { key: self.key.clone(), ..State::default() };
        }
        let (mut fits, mut is_other) = (false, false);
        if let Some(axis) = Axis::new(&self) {
            let last = s.fixes.last().map_or(f64::NEG_INFINITY, |f| f.at);
            if let Some(f) = self.fix.as_ref().filter(|f| f.acc > 0. && f.acc <= COARSE && f.at > last) {
                let (x, y) = metres(self.axis[0], f.p);
                s.fixes.push(Seen { at: f.at, x, y, acc: f.acc, speed: f.speed.filter(|v| *v >= 0.) });
            }
            // (one more than that long ago says that they go back that far)
            let old = s.fixes.iter().rposition(|f| self.now - f.at > WINDOW).unwrap_or(0);
            s.fixes.drain(..old);
            // (a short walk may well end at the other edge of the same platform)
            s.gone |= self.left <= END
                || s.fixes.last().is_some_and(|f| came(&self).is_none_or(|a| a.on((f.x, f.y)).d > LEFT + f.acc));
            s.knows |= self.on_platform;
            s.apart = (self.matched && !self.on_platform).then(|| s.apart.unwrap_or(self.now));
            let is_apart = s.knows && s.apart.is_some_and(|t| self.now - t >= APART);
            s.there = if self.elsewhere || is_apart {
                false
            } else {
                self.on_platform || if s.there { !s.leaves(&self, &axis) } else { s.arrives(&self, &axis) }
            };
            fits = s.there || s.fits(&self, &axis);
            is_other = !s.there && s.stands_at_another(&self, &axis);
        }
        Decision { there: s.there, fits, other: is_other, state: serde_json::to_string(&s).unwrap() }
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{json, Value};

    const O: [f64; 2] = [7.4405, 46.9485];
    fn at(x: f64, y: f64) -> [f64; 2] {
        let k = 111_195.08;
        [O[0] + x / (k * O[1].to_radians().cos()), O[1] + y / k]
    }

    struct Phone {
        state: Value,
        t: f64,
        q: Value,
        there: bool,
        fits: bool,
        other: bool,
    }

    impl Phone {
        /// A platform that goes to the east; the walk to it still has 90 m.
        fn new(more: Value) -> Self {
            let mut q = json!({"key": "0|2", "axis": [at(0., 0.), at(100., 0.), at(200., 0.)], "rail": true,
                "left": 90., "climbs": false});
            for (k, v) in more.as_object().unwrap() {
                q[k] = v.clone();
            }
            Self { state: Value::Null, t: 0., q, there: false, fits: false, other: false }
        }

        fn ask(&mut self, fix: Value) -> bool {
            let mut q = self.q.clone();
            (q["state"], q["now"], q["fix"]) = (self.state.clone(), json!(self.t), fix);
            let a: Value = serde_json::from_str(&crate::answer(&json!({ "boarding": q }).to_string())).unwrap();
            assert!(a["wrong"].is_null(), "{a}");
            self.state = a["is"]["state"].clone();
            self.there = a["is"]["there"].as_bool().unwrap();
            self.fits = a["is"]["fits"].as_bool().unwrap();
            self.other = a["is"]["other"].as_bool().unwrap();
            self.there
        }

        fn fix(&mut self, x: f64, y: f64, acc: f64, speed: Option<f64>) -> bool {
            self.t += 1000.;
            self.ask(json!({"at": self.t, "p": at(x, y), "acc": acc, "speed": speed}))
        }

        /// Seconds until they are there, of `n` in which they stand and the position hops up to `hop` m round where it has them.
        fn stands(&mut self, x: f64, y: f64, hop: f64, acc: f64, speed: Option<f64>, n: i32) -> Option<i32> {
            (1..=n).find(|&i| {
                let a = f64::from(i) * 2.4;
                self.fix(x + hop * a.cos(), y + hop * (a * 1.7).sin(), acc, speed)
            })
        }
    }

    #[test]
    fn who_stands_on_the_platform_is_there_wherever_along_it() {
        for (x, y, hop, acc) in [(0., 5., 3., 15.), (-150., 8., 3., 15.), (170., -9., 4., 19.), (20., 30., 6., 25.)] {
            let s = Phone::new(json!({})).stands(x, y, hop, acc, Some(0.1), 60);
            assert!(s.is_some_and(|s| s <= 20), "{x} {y}: {s:?}");
        }
    }

    #[test]
    fn a_stop_in_the_street_is_reached_though_its_position_wanders() {
        for (x, y) in [(0., 20.), (-25., 10.), (30., -18.)] {
            let s = Phone::new(json!({"rail": false, "left": 40.})).stands(x, y, 9., 12., None, 60);
            assert!(s.is_some_and(|s| s <= 45), "{x} {y}: {s:?}");
        }
    }

    /// The walk ends at one end of the stop's platform and the ride begins at the other.
    #[test]
    fn a_stop_reaches_from_the_walks_end_to_where_the_ride_begins() {
        let stands = |more: Value, y| Phone::new(more).stands(-60., y, 6., 12., None, 60);
        let long = json!({"rail": false, "left": 40., "walkEnd": at(-90., 0.)});
        assert!(stands(long.clone(), 14.).is_some_and(|s| s <= 20));
        assert_eq!(stands(long, 45.), None, "across the street");
        assert_eq!(stands(json!({"rail": false, "left": 40.}), 14.), None, "nobody knows that it is one platform");
        assert_eq!(stands(json!({"rail": false, "left": 40., "walkEnd": at(-200., 0.)}), 14.), None, "another stop");
    }

    #[test]
    fn who_still_stands_where_their_train_let_them_out_is_not() {
        // Its platform crosses above the next one; there are 150 m to walk and nothing says that a stair is among them.
        let came = json!([at(-20., -10.), at(80., 90.), at(130., 140.)]);
        let q = |left: f64| json!({"came": came, "left": left});
        assert_eq!(Phone::new(q(150.)).stands(-6., 3., 3., 14., Some(0.1), 60), None);
        assert_eq!(Phone::new(q(150.)).stands(-41., -30., 3., 14., Some(0.1), 60), None, "past the end of its line");
        assert!(Phone::new(q(12.)).stands(-6., 3., 3., 14., Some(0.1), 60).is_some(), "the walk is over");
        assert!(Phone::new(q(150.)).stands(90., 3., 3., 14., Some(0.1), 60).is_some(), "they are on the other one");
    }

    #[test]
    fn two_fixes_far_off_are_enough_to_leave() {
        let mut p = Phone::new(json!({}));
        assert!(p.stands(0., 3., 3., 12., Some(0.1), 30).is_some());
        assert!(p.fix(0., 300., 12., None), "one may be wrong");
        p.t += 5000.;
        assert!(!p.fix(5., 300., 12., None));
    }

    #[test]
    fn who_walks_by_is_not() {
        // below the platform, across the tracks, and along the street beside them
        for (dx, dy) in [(0., 1.3), (1.3, 0.)] {
            for speed in [Some(1.3), None] {
                let mut p = Phone::new(json!({"climbs": true}));
                for i in 0..90 {
                    let s = f64::from(i) - 45.;
                    assert!(!p.fix(s * dx, s * dy + dx * 10., 12., speed), "{dx} {dy} {speed:?} after {i} s");
                }
            }
        }
    }

    #[test]
    fn the_platform_across_the_tracks_is_another_one() {
        let other = json!([at(10., 22.), at(-5., 31.)]);
        let q = json!({"climbs": true, "others": other});
        assert_eq!(Phone::new(q.clone()).stands(20., 23., 4., 12., Some(0.), 120), None);
        assert!(Phone::new(q).stands(20., 6., 4., 12., Some(0.), 120).is_some());
        // (nobody knows the others: with stairs ahead they have to be on it)
        assert_eq!(Phone::new(json!({"climbs": true})).stands(20., 23., 4., 12., Some(0.), 120), None);
    }

    #[test]
    fn a_hop_and_a_gap_do_not_take_them_away_but_walking_off_does() {
        let mut p = Phone::new(json!({}));
        assert!(p.stands(0., 5., 3., 15., Some(0.), 20).is_some());
        assert!(p.fix(140., 120., 15., None));
        assert!(p.fix(0., 28., 20., None));
        p.t += 240_000.;
        assert!(p.ask(Value::Null));
        assert!((1..=120).any(|i| !p.fix(0., 5. + 1.3 * f64::from(i), 12., Some(1.3))));
        assert!(!p.there);
    }

    #[test]
    fn the_station_knows_better_and_another_platform_is_another_place() {
        let mut p = Phone::new(json!({"onPlatform": true}));
        assert!(p.ask(Value::Null));
        p.q["onPlatform"] = json!(false);
        assert!(p.ask(Value::Null));
        p.q["key"] = json!("0|7");
        assert!(!p.ask(Value::Null));
        p.q["elsewhere"] = json!(true);
        assert_eq!(p.stands(0., 3., 3., 10., Some(0.), 60), None);
    }

    /// The station had them on the platform, and has them walk about somewhere else now: not by one look, but soon.
    #[test]
    fn the_station_that_put_them_there_also_takes_them_away() {
        let mut p = Phone::new(json!({"onPlatform": true, "matched": true}));
        assert!(p.ask(Value::Null));
        p.q["onPlatform"] = json!(false);
        assert!(p.ask(Value::Null), "one look");
        p.t += 1000.;
        assert!(p.ask(Value::Null));
        p.t += 2500.;
        assert!(!p.ask(Value::Null));
        // (nor do fixes through the roof put them back while it knows better)
        assert_eq!(p.stands(0., 3., 3., 10., Some(0.), 60), None);
        // it has never known this platform: what the fixes say counts
        let mut q = Phone::new(json!({"matched": true}));
        assert!(q.stands(0., 3., 3., 10., Some(0.), 60).is_some());
    }

    /// Up on the platform, and the station still has them on the stairs: not there yet, but nobody needs to hurry them.
    #[test]
    fn who_stands_there_need_not_hurry_before_it_is_sure() {
        let stairs =
            json!({"matched": true, "elsewhere": true, "climbs": true, "others": [at(5., 25.)], "own": at(5., 3.)});
        let mut p = Phone::new(stairs.clone());
        p.fix(-1., 4., 9., Some(1.2));
        assert!(!p.fits, "they still walk");
        p.fix(0., 4., 9., Some(0.1));
        assert!(!p.fits, "one fix");
        p.fix(0., 5., 9., Some(0.1));
        assert!(p.fits && !p.there);
        p.t += 15_000.;
        p.ask(Value::Null);
        assert!(!p.fits, "nobody knows any more");
        let fits = |more: Value, x: f64, y: f64, acc: f64| {
            let mut p = Phone::new(more);
            p.fix(x, y, acc, Some(0.1));
            p.fix(x, y, acc, Some(0.1));
            p.fits
        };
        assert!(!fits(stairs.clone(), 0., 4., 30.), "through the roof");
        assert!(!fits(stairs.clone(), 0., 26., 9.), "on the next platform");
        assert!(!fits(stairs.clone(), 0., 90., 9.), "far away");
        assert!(!fits(json!({"left": 400.}), -290., 4., 9.), "far before it");
    }

    /// Through the underpass to the next platform while they wait: 25 m, no further than a fix may hop.
    #[test]
    fn who_goes_over_to_the_next_platform_has_left() {
        let q = json!({"own": at(5., 3.), "others": [at(5., 25.), at(5., 33.)]});
        let mut p = Phone::new(q);
        assert!(p.stands(0., 4., 3., 12., Some(0.1), 30).is_some());
        let left = (1..=60).find(|&i| !p.fix(3. * f64::from(i).cos(), 26. + 3. * f64::from(i).sin(), 12., Some(0.1)));
        assert!(left.is_some_and(|s| (15..=45).contains(&s)), "{left:?}");
        // who walks up and down on their own does not
        let mut p = Phone::new(json!({"own": at(5., 3.), "others": [at(5., 25.), at(5., 33.)]}));
        assert!(p.stands(0., 4., 3., 12., Some(0.1), 30).is_some());
        assert!((1..=90).all(|i| p.fix(60. * (f64::from(i) / 15.).sin(), 5. + 3. * f64::from(i).cos(), 12., None)));
    }

    /// The other edge of the island is as good; the platform across one track is as near and is not.
    #[test]
    fn across_the_track_is_not_the_same_island() {
        let island = json!({"own": at(5., 3.), "others": [at(5., 11.)]});
        assert!(Phone::new(island).stands(10., 11., 3., 10., Some(0.), 60).is_some());
        let across = json!({"own": at(5., -3.), "others": [at(5., 11.)]});
        assert_eq!(Phone::new(across).stands(10., 11., 3., 10., Some(0.), 60), None);
    }

    /// A stop in the street: the one on the other side, and the next bay.
    #[test]
    fn another_stop_that_is_clearly_nearer_is_not_theirs() {
        let q = |o: [f64; 2]| json!({"rail": false, "left": 40., "others": [o]});
        assert_eq!(Phone::new(q(at(0., 20.))).stands(0., 20., 3., 10., Some(0.), 60), None, "across the street");
        assert_eq!(Phone::new(q(at(28., 0.))).stands(28., 2., 3., 10., Some(0.), 60), None, "the next bay");
        assert!(Phone::new(q(at(0., 20.))).stands(0., 5., 3., 10., Some(0.), 60).is_some());
        assert!(Phone::new(q(at(0., 20.))).stands(0., 11., 3., 10., Some(0.), 60).is_some(), "nobody can tell");
        // the platform reaches from the walk's end to the ride's start: a sign on it is no other stop
        let long = json!({"rail": false, "left": 40., "walkEnd": at(-90., 0.), "others": [at(-60., 5.)]});
        assert!(Phone::new(long).stands(-60., 5., 4., 12., Some(0.), 60).is_some());
    }

    /// Their ride leaves from the next bay now: they stand at a known other one, which is more than not to be there yet.
    #[test]
    fn standing_at_another_bay_is_said() {
        let stands = |others: Value, x: f64, speed: f64| {
            let mut p = Phone::new(json!({"rail": false, "left": 5., "others": others}));
            p.stands(x, 3., 3., 10., Some(speed), 30);
            (p.there, p.other)
        };
        assert_eq!(stands(json!([at(-40., 0.)]), -40., 0.1), (false, true));
        assert_eq!(stands(json!([at(-40., 0.)]), 0., 0.1), (true, false));
        assert!(!stands(json!([]), -40., 0.1).1, "nobody knows of another one");
        assert!(!stands(json!([at(-40., 0.)]), -40., 1.3).1, "they walk by");
    }

    /// A tram's platform: its sign is at the front, that of the other direction at the back, across the tracks. They stand at the back.
    #[test]
    fn anywhere_along_the_halting_tram_is_the_stop() {
        let q = |own: f64| json!({"rail": false, "left": 45., "own": at(0., own), "others": [at(-45., -own * 3.)]});
        for (x, y) in [(-46., 20.), (-32., 11.), (0., 5.), (30., 12.)] {
            let after = Phone::new(q(3.)).stands(x, y, 3., 8., None, 60);
            assert!(after.is_some_and(|s| s <= 25), "{x} {y}: {after:?}");
        }
        assert_eq!(Phone::new(q(3.)).stands(-46., -32., 3., 8., None, 60), None, "on the far side of the other one");
        assert_eq!(Phone::new(q(3.)).stands(-90., 5., 3., 8., None, 60), None, "before it");
    }

    #[test]
    fn a_walk_that_is_over_is_over() {
        let mut p = Phone::new(json!({"left": 20.}));
        assert!(!p.fix(-20., 5., 10., Some(1.3)));
        assert!(!p.fix(-19., 5., 10., Some(1.3)), "they still walk");
        p.q["left"] = json!(12.);
        assert!(p.fix(-12., 5., 10., Some(1.3)));
    }
}
