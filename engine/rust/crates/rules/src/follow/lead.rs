//! What the map needs to go along with them: where they are on the journey, and which way it goes there. An app hands it on unread to the map, which
//! decides what the camera makes of it (`kante-map`, `along.rs`).
use super::{Line, Live, Session};
use crate::geo::{bearing, dist_m, turn, Place};
use crate::motion::{self, Fix, Need};
use crate::tracking::follow::View;
use serde::Serialize;
use serde_json::json;

/// Nearer to the line than this (m) they are at it.
const BESIDE: f64 = 60.;
/// So far on (m) the line says which way it goes: a bend of the path or track does not swing it. On a ride it is four seconds: the corners of a line
/// drawn from point to point are none for the eye, and into a curve the map begins to turn as the vehicle does.
const AHEAD: f64 = 25.;
/// From here on (degrees) it is a bend, and further away than this (m) nobody looks for one.
const BEND: f64 = 35.;
const SEEN: usize = 400;

#[derive(Serialize)]
struct Lead {
    here: Option<Spot>,
    clock: Option<Spot>,
    course: Option<Facing>,
}
#[derive(Serialize)]
struct Facing {
    deg: f64,
    spread: f64,
}
/// In the words of the map (`along.rs`, `Spot`).
#[derive(Serialize)]
struct Spot {
    at: Place,
    ride: bool,
    old: bool,
    bearing: Option<f64>,
    bend: Option<f64>,
    span: Option<(f64, usize)>,
    fix: Option<f64>,
    acc: Option<f64>,
    speed: Option<f64>,
}
impl Spot {
    fn at(at: Place) -> Self {
        let (bearing, bend, span, fix, acc, speed) = Default::default();
        Self { at, ride: false, old: false, bearing, bend, span, fix, acc, speed }
    }
}

/// The way they go by their fixes: measured between two that are good and far enough apart, or as the phone says it from 1 m/s. It stays until a newer
/// one, or until they stand.
#[derive(Clone, Copy, Default)]
pub(super) struct Course {
    way: Option<motion::Course>,
    /// The fix that the next one is measured from.
    from: Option<Fix>,
}
impl Course {
    /// It counts for so long (ms); for a walk that is asked for, for so long and if it is so sure.
    const LASTS: f64 = 20_000.;
    const WALK: (f64, f64) = (10_000., 45.);
    const NEED: Need = Need { within_ms: 30_000., max_acc: 30., min_m: 8., course_min_v: 1. };
    /// Nobody walks faster (m/s).
    const ON_FOOT: f64 = 3.;

    pub(super) fn note(&mut self, fix: Fix) {
        if self.way.is_some_and(|w| fix.t < w.at) {
            return;
        }
        // (a rough one is no place to measure from)
        let good = (fix.acc <= Self::NEED.max_acc).then_some(fix);
        if fix.speed.is_some_and(|v| v < 0.5) {
            (self.way, self.from) = (None, good);
            return;
        }
        // (on foot the phone's own course is no better than its place: below a roof both hop)
        let is_poor = good.is_none() && fix.speed.unwrap_or(0.) < Self::ON_FOOT;
        let seen = Fix { course: fix.course.filter(|_| !is_poor), ..fix };
        if let Some(way) = motion::course(self.from.into_iter().chain([seen]), Self::NEED) {
            (self.way, self.from) = (Some(way), good);
        } else if good.is_some() && self.from.is_none_or(|f| fix.t - f.t > Self::NEED.within_ms || fix.t <= f.t) {
            self.from = good;
        }
    }
    fn fresh(&self, now: f64) -> Option<Facing> {
        self.way.filter(|w| now - w.at < Self::LASTS).map(|w| Facing { deg: w.deg, spread: w.spread })
    }
    /// For a walk from the fix that was taken then.
    pub(super) fn on_foot(&self, fix: f64) -> Option<f64> {
        let (age, spread) = Self::WALK;
        self.way.filter(|w| (-1000. ..=age).contains(&(fix - w.at)) && w.spread <= spread).map(|w| w.deg)
    }
}

/// Which way the line goes there; none where it is too short to say.
fn way(line: &Line, km: f64, ahead: f64) -> Option<f64> {
    let (a, b) = (line.at(km)?, line.at(km + ahead / 1000.)?);
    (dist_m(a, b) > 8.).then(|| bearing(a, b))
}
/// How far it is to the next bend (m); none: straight on for as far as one could see.
fn bend(line: &Line, km: f64) -> Option<f64> {
    let there = way(line, km, AHEAD)?;
    let turns = |m: f64| way(line, km + m / 1000., AHEAD).is_some_and(|w| turn(w, there) >= BEND);
    (10..=SEEN).step_by(10).map(|m| m as f64).find(|m| turns(*m)).map(|m| m + AHEAD)
}
/// How far it is from where a ride is boarded to where they get off (m), and its stops.
fn span(line: &Line, st: &Live) -> Option<(f64, usize)> {
    Some((dist_m(st.from?, st.to?), line.stops.len()))
}

impl Session {
    /// - `device`: now by the clock that the fixes have
    pub(super) fn lead(&self, view: &View, steps: &[Live], device: f64) -> String {
        let (here, clock) = (self.here(view, steps), self.by_clock(view, steps));
        json!({"trip": Lead { here, clock, course: self.course.fresh(device) }}).to_string()
    }
    /// None: nobody knows, or a ride goes on where no fix comes, and the map stays as it is.
    fn here(&self, view: &View, steps: &[Live]) -> Option<Spot> {
        let (fix, ..) = self.fix?;
        let at = view.dot?;
        let mut s = Spot { fix: Some(fix.t), acc: Some(fix.acc), speed: fix.speed, ..Spot::at(at) };
        let rides = |i: usize| self.layout[i].ride();
        if !view.usable {
            // (a phone that lies still tells no new place, nor one underground; whether they ride says the clock)
            if view.clock.is_some_and(|c| rides(c.i)) {
                return None;
            }
            s.old = true;
            if view.clock.is_none() {
                s.bearing = self.way_from(at).0;
            }
            return Some(s);
        }
        // (before it begins they are at most on its first walk: who lives beside its line does not ride yet, nor go where its last walk goes)
        let is_begun = |i: usize| view.clock.is_some() || i == 0 && !rides(0);
        let Some(t) = self.m.track.filter(|t| t.counts.on_route && is_begun(t.snap.i)) else {
            // (long before the journey too: it is begun where they are)
            if view.clock.is_none() {
                (s.bearing, s.bend) = self.way_from(at);
            }
            return Some(s);
        };
        if !view.gps || t.arrived {
            return Some(s);
        }
        let (i, km, line) = (t.snap.i, t.snap.km_in, &self.layout[t.snap.i]);
        // (where no way is mapped nobody knows how far along they are)
        let goes = way(line, km, AHEAD).filter(|_| t.snap.walked_km_in.is_none());
        s.ride = rides(i) && t.missed.is_none() && km > 0.;
        s.bearing = goes;
        if s.ride {
            s.span = span(line, &steps[i]);
            let ahead = (4. * s.speed.unwrap_or(15.)).clamp(40., 200.);
            s.bearing = goes.map(|w| way(line, km, ahead).unwrap_or(w));
        } else if !rides(i) {
            s.bend = bend(line, km);
        }
        Some(s)
    }
    /// Where the journey begins, or by the clock has come to: for while nobody knows where they are.
    fn by_clock(&self, view: &View, steps: &[Live]) -> Option<Spot> {
        let (i, km) = view.clock.map_or((0, 0.), |c| (c.i, c.km_in));
        let line = self.layout.get(i)?;
        let mut s = Spot { bearing: way(line, km, AHEAD), ..Spot::at(line.at(km)?) };
        if !line.ride() {
            s.bend = bend(line, km);
        } else if km > 0. {
            (s.ride, s.span) = (true, span(line, &steps[i]));
        }
        Some(s)
    }
    /// Which way it goes for who is not on it yet: along it where they stand at its first walk, or where its first ride begins, else towards it.
    fn way_from(&self, p: Place) -> (Option<f64>, Option<f64>) {
        let Some((line, (d, km))) = self.layout.first().and_then(|l| Some((l, l.beside(p)?))) else {
            return (None, None);
        };
        if d <= BESIDE && (!line.ride() || km * 1000. <= BESIDE) {
            return (way(line, km, AHEAD), if line.ride() { None } else { bend(line, km) });
        }
        (line.at(0.).map(|there| bearing(p, there)), None)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::follow::tests::{journey, App};
    use serde_json::Value;

    fn lead(out: &Value) -> Value {
        serde_json::from_str::<Value>(out["show"]["lead"].as_str().unwrap()).unwrap()["trip"].clone()
    }
    fn is(got: &Value, wanted: f64, by: f64) -> bool {
        got.as_f64().is_some_and(|g| (g - wanted).abs() < by)
    }
    fn goes(app: &mut App, now: i64, p: [f64; 2], speed: f64) -> Value {
        app.with(now, json!({"fixes":[{"ll":p,"t":now,"acc":6,"speed":speed}]}))
    }

    #[test]
    fn on_a_walk_it_says_where_that_goes_and_bends() {
        let mut app = journey();
        // (an hour before the start, at home 500 m to the south: towards it)
        let far = lead(&app.at(-3_600_000, [-0.0045, 0.]));
        assert!(is(&far["here"]["bearing"], 0., 0.1) && far["here"]["bend"].is_null(), "{far}");
        // (at its beginning, still before it: along it)
        let at = lead(&app.at(-3_500_000, [0., 0.0001]));
        assert!(is(&at["here"]["bearing"], 90., 0.1) && at["here"]["ride"] == false, "{at}");
        assert!(is(&at["clock"]["at"][1], 0., 1e-9) && is(&at["clock"]["bearing"], 90., 0.1), "{at}");

        let mut app = journey();
        app.layout[0] = json!({"mode":"foot","points":[[0,0],[0,0.001],[0.001,0.001]],"km":[0,0.111,0.222]});
        app.q["steps"][0]["to"] = json!([0.001, 0.001]);
        let on = lead(&goes(&mut app, 50_000, [0., 0.0005], 1.3));
        assert!(is(&on["here"]["bearing"], 90., 0.1) && is(&on["here"]["bend"], 75., 0.1), "{on}");
        assert!(is(&on["here"]["speed"], 1.3, 0.01) && on["here"]["fix"] == 50_000. && on["here"]["old"] == false);
        // Nobody follows who only looks at it.
        let seen = app.with(51_000, json!({"browsing":true}));
        assert!(seen["show"]["lead"].is_null());
    }

    #[test]
    fn who_lives_beside_the_line_is_not_on_it_before_the_journey() {
        for first_walk in [true, false] {
            let mut app = journey();
            if !first_walk {
                app.q["steps"].as_array_mut().unwrap().remove(0);
                app.layout.as_array_mut().unwrap().remove(0);
            }
            for s in [-600, -590, -580] {
                let out = lead(&app.at(s * 1000, [0.0001, 0.018]));
                assert!(out["here"]["ride"] == false && is(&out["here"]["bearing"], 270., 1.), "{first_walk} {out}");
            }
        }
    }

    #[test]
    fn on_a_ride_it_looks_further_ahead_and_says_how_long_that_is() {
        let mut app = journey();
        app.layout[1]["points"] = json!([[0, 0.002], [0, 0.012], [0.009, 0.012]]);
        app.layout[1]["km"] = json!([0, 1.112, 2.112]);
        app.at(380_000, [0., 0.002]);
        for s in (395..488).step_by(5) {
            goes(&mut app, s * 1000, [0., 0.002 + (s - 390) as f64 * 0.0001], 11.);
        }
        let on = lead(&goes(&mut app, 488_000, [0., 0.0118], 25.));
        let here = &on["here"];
        assert_eq!((&here["ride"], &here["span"][1]), (&json!(true), &json!(3)), "{on}");
        assert!(is(&here["span"][0], 2226., 5.));
        // (22 m before the bend, 100 m on)
        assert!(here["bearing"].as_f64().is_some_and(|b| (5. ..25.).contains(&b)), "{on}");
        assert!(is(&on["course"]["deg"], 90., 1.), "{on}");
        // In a tunnel the map stays: nobody knows where they are, and the clock has them on the ride.
        let gone = lead(&app.tick(590_000));
        assert_eq!((&gone["here"], &gone["clock"]["ride"]), (&Value::Null, &json!(true)));
        assert!(gone["course"].is_null());
        // At home with a phone that lies still: an old place, which is better than none.
        let mut app = journey();
        app.at(-3_600_000, [0., 0.0001]);
        let old = lead(&app.tick(-3_400_000));
        assert_eq!(old["here"]["old"], true, "{old}");
    }

    #[test]
    fn a_course_is_measured_between_good_fixes_and_gone_as_they_stand() {
        let fix = |t: f64, east: f64, acc: f64, speed: Option<f64>, course: Option<f64>| Fix {
            ll: crate::geo::offset(Place { lat: 47., lon: 8. }, east, 0.),
            t: t * 1000.,
            acc,
            speed,
            course,
        };
        let mut c = Course::default();
        c.note(fix(0., 0., 5., None, None));
        c.note(fix(4., 5., 5., None, None));
        assert!(c.fresh(4000.).is_none(), "too near");
        c.note(fix(10., 14., 5., None, None));
        assert!(c.fresh(10_000.).is_some_and(|w| (w.deg - 90.).abs() < 0.1));
        assert!(c.fresh(31_000.).is_none() && c.on_foot(10_000.).is_some() && c.on_foot(21_000.).is_none());
        // What the phone says counts from 1 m/s, on foot only where it is exact.
        c.note(fix(12., 16., 60., Some(1.4), Some(200.)));
        assert!(c.fresh(12_000.).is_some_and(|w| (w.deg - 90.).abs() < 0.1));
        c.note(fix(13., 17., 60., Some(9.), Some(200.)));
        assert!(c.fresh(13_000.).is_some_and(|w| w.deg == 200.));
        c.note(fix(14., 17., 8., Some(0.1), None));
        assert!(c.fresh(14_000.).is_none(), "they stand");
    }
}
