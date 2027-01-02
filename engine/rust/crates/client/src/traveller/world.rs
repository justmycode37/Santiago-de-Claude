//! What is really so: where they are, when it is, what gets through to the phone. And what must always hold of an app in it.
use super::phone::{self, Disk, Phone, Trip};
use super::town::{self, apart, between, Spot, Town};
use crate::pb;
use serde_json::{json, Value};

/// How fast they walk (m/s), and how precisely the phone knows where (m).
const PACE: f64 = 1.35;
const ACC: f64 = 8.;
const SECOND: i64 = 1000;

pub struct Me {
    pub at: Spot,
    /// The leg of their journey that they are at.
    leg: usize,
    /// The vehicle they are in, and the place where they get off it.
    pub aboard: Option<(String, Spot)>,
    /// All that they have been in.
    rode: Vec<String>,
    /// They go this way, whatever the journey says.
    pub strays: Option<Spot>,
    /// They get on whatever leaves from here next.
    pub hops: bool,
}
pub struct World {
    /// Milliseconds since 1970, as it really is.
    pub now: i64,
    pub town: Town,
    pub me: Me,
    pub disk: Disk,
    /// The phone gets positions, and a connection. How long its engine takes (ms), and that it fails.
    pub gps: bool,
    pub online: bool,
    pub late: i64,
    pub fails: bool,
    /// How far the phone's clock is ahead of the time, and by how much the app puts that right (ms).
    pub skew: i64,
    pub right: i64,
    /// It measures that each time, as on an iPhone: some time goes by between the looks at the two clocks.
    pub anew: bool,
    /// When and where a position reached the app.
    pub fixes: Vec<(i64, Spot)>,
    /// The question that they want the answer of. None: they ended it all.
    pub wanted: Option<u32>,
    pub broken: Option<String>,
}
impl World {
    pub fn new() -> Self {
        let me = Me { at: town::HOME, leg: 0, aboard: None, rode: vec![], strays: None, hops: false };
        Self {
            now: town::at(8, 0) * 1000,
            town: Town::new(),
            me,
            disk: Disk::default(),
            gps: true,
            online: true,
            late: 200,
            fails: false,
            skew: 0,
            right: 0,
            anew: false,
            fixes: vec![],
            wanted: None,
            broken: None,
        }
    }
    /// The time as the app has it: by the phone's clock, and put right by what it measured.
    pub fn clock(&self) -> i64 {
        self.now + self.skew + self.right
    }
    pub fn clock_s(&self) -> u32 {
        (self.clock() / 1000) as u32
    }
    pub fn offset(&self) -> f64 {
        let apart = if self.anew { ((self.now / SECOND * 37) % 100) as f64 / 250. } else { 0. };
        self.right as f64 + apart
    }
    pub fn breaks(&mut self, why: String) {
        self.broken.get_or_insert(why);
    }

    // ---- what must hold

    /// A journey takes the place of what was followed.
    pub fn installs(&mut self, question: u32) {
        match self.wanted {
            None => self.breaks("an ended journey came back".into()),
            Some(q) if q != question => {
                self.breaks(format!("the answer to question {question} came in the place of that to {q}"))
            }
            _ => self.me.leg = 0,
        }
    }
    /// Another way begins where they were seen, or in a vehicle or at a stop that they can have come to from there.
    pub fn replans_from(&mut self, trip: &Trip, show: &Value, leg_of: &dyn Fn(&Value) -> usize) {
        let (on, start) = (&show["onward"], show["onward"]["start"].as_str().unwrap());
        let Some(&(seen, here)) = self.fixes.last() else { return };
        let place = |p: &Value| town::spot(serde_json::from_value(p.clone()).unwrap());
        let wrong = match start {
            "position" | "restart" => {
                let p = place(if start == "position" { &show["fix"]["ll"] } else { &on["restart"]["ll"] });
                let near = self.fixes.iter().rev().map(|f| apart(f.1, p)).fold(f64::INFINITY, f64::min);
                (near > 60.).then(|| format!("{near:.0} m from wherever they were seen"))
            }
            _ => {
                let to = if start == "vehicle" { &on["aboard"]["step"] } else { &on["last"]["step"] };
                let to = leg_of(to);
                // (as far as the app can know: its clock may be wrong)
                let seen = (seen + self.skew + self.right) as f64 / 1000.;
                let can = trip.rides().filter(|r| r.0 <= to).any(|(_, r)| {
                    let stops: Vec<_> = phone::calls(r).map(|c| town::spot(phone::stands(c))).collect();
                    let left = phone::leaves(r) as f64 - seen;
                    // (`onboard`: it was planned for who is in it already)
                    r.onboard
                        || self.me.rode.contains(&r.trip_id)
                        || stops.windows(2).any(|s| off(here, s[0], s[1]) < 150.)
                        || apart(here, stops[0]) < ACC + 30. + 1.6 * (left + 60.).max(0.)
                });
                (!can).then(|| format!("seen last at {here:.0?}, from where they cannot have come to it"))
            }
        };
        if let Some(why) = wrong {
            self.breaks(format!("another way begins at an invented place ({start}): {why}"));
        }
    }

    /// It ended by itself: not while they are on their way with it.
    pub fn ends_by_itself(&mut self, trip: &Trip) {
        let rides = self.me.aboard.as_ref().is_some_and(|on| trip.rides().any(|r| r.1.trip_id == on.0));
        if rides {
            self.breaks("it ended by itself while they were in one of its vehicles".into());
        }
        self.wanted = None;
    }
    /// It ends half an hour after its last time, once that was asked for again. Or after they are there by a way from where they were.
    pub fn should_be_over(&mut self, trip: &Trip, show: &Value) {
        let last = |l: &pb::Leg| match (phone::ride(l), phone::walk(l)) {
            (Some(r), _) => r.to.as_ref().unwrap().arr.unwrap(),
            (_, w) => w.unwrap().duration_s as u32,
        };
        // (when its last vehicle is there, or it begins, and then what is left to walk)
        let ride = trip.legs.iter().rposition(|l| phone::ride(l).is_some());
        let end = ride.map_or(trip.dep(), |n| last(&trip.legs[n]));
        let end = end + trip.legs[ride.map_or(0, |n| n + 1)..].iter().map(last).sum::<u32>();
        let steps = show["trip"]["steps"].as_array().into_iter().flatten();
        let there = steps.filter_map(|s| s["eta"].as_f64()).fold(f64::from(end), f64::max);
        if f64::from(self.clock_s()) > there + 35. * 60. {
            self.breaks("it does not come to an end".into());
        }
    }
    /// It went on by itself, and has them somewhere else.
    pub fn is_elsewhere(&mut self, trip: &Trip) {
        let here = self.me.at;
        let way =
            trip.rides().flat_map(|(_, r)| phone::calls(r).map(|c| town::spot(phone::stands(c))).collect::<Vec<_>>());
        let way: Vec<_> = way.collect();
        if way.windows(2).any(|s| off(here, s[0], s[1]) < 2900.) {
            self.breaks("they are on the way, and were thought to be somewhere else".into());
        }
    }

    // ---- what they do

    /// So many seconds until the vehicle leaves that they wait for.
    pub fn waits(&self, trip: &Trip) -> Option<i64> {
        let r = phone::ride(trip.legs.get(self.me.leg)?).filter(|_| self.me.aboard.is_none())?;
        Some(phone::leaves(r) - self.now / 1000).filter(|s| *s > 0)
    }

    /// A second goes by.
    pub fn goes_on(&mut self, phone: &mut Phone) {
        self.now += SECOND;
        let was = self.me.at;
        self.move_on(phone.trip.as_deref());
        if !self.gps || self.now / SECOND % 2 == 1 {
            return;
        }
        let (at, k) = (self.me.at, (self.now / SECOND) as f64);
        let seen = [at[0] + 3. * (k * 1.7).sin(), at[1] + 3. * (k * 2.3).cos()];
        let (east, north) = (at[0] - was[0], at[1] - was[1]);
        let speed = east.hypot(north);
        let course = (speed > 0.5).then(|| east.atan2(north).to_degrees().rem_euclid(360.));
        self.fixes.push((self.now, seen));
        let t = self.now + self.skew;
        phone.fix(json!({"ll":town::place(seen),"t":t,"acc":ACC,"speed":speed,"course":course}));
    }
    fn boards(&mut self, on: (String, Spot)) {
        self.me.rode.push(on.0.clone());
        self.me.aboard = Some(on);
    }
    fn move_on(&mut self, trip: Option<&Trip>) {
        let (now, before) = (self.now / 1000, self.now / 1000 - 1);
        let leg = trip.and_then(|t| t.legs.get(self.me.leg));
        if let Some((id, exit)) = &self.me.aboard {
            // (where the journey has them get off, if it has this vehicle)
            let exit = leg
                .and_then(phone::ride)
                .filter(|r| r.trip_id == *id)
                .map_or(*exit, |r| town::spot(phone::stands(r.to.as_ref().unwrap())));
            self.me.at = self.town.vehicle(id, now as f64);
            let calls = self.town.calls(id);
            let there = calls.iter().find(|c| c.1 <= now && c.1 > before);
            let out = there.is_some_and(|c| apart(c.0, exit) < 30. || self.me.strays.is_some());
            if out || calls[calls.len() - 1].1 <= now {
                self.me.leg += usize::from(leg.and_then(phone::ride).is_some_and(|r| r.trip_id == *id));
                self.me.aboard = None;
            }
            return;
        }
        if self.me.hops {
            let leaves = |id: &String| {
                let calls = self.town.calls(id);
                let on = calls[..calls.len() - 1].iter().any(|c| c.1 == now && apart(c.0, self.me.at) < 60.);
                on.then(|| (id.clone(), calls[calls.len() - 1].0))
            };
            if let Some(on) = self.town.trips().iter().find_map(leaves) {
                self.me.hops = false;
                self.boards(on);
            }
            return;
        }
        if let Some(d) = self.me.strays {
            self.me.at = [self.me.at[0] + d[0] * PACE, self.me.at[1] + d[1] * PACE];
            return;
        }
        let Some(leg) = leg else { return };
        let to = match (phone::ride(leg), phone::walk(leg)) {
            (Some(r), _) => {
                let [stop, exit] = [&r.from, &r.to].map(|c| town::spot(phone::stands(c.as_ref().unwrap())));
                let late = self.town.late.get(&r.trip_id).is_some_and(|l| l.cancelled);
                let leaves = self.town.calls(&r.trip_id).iter().any(|c| c.1 == now && apart(c.0, stop) < 1.);
                if leaves && !late && apart(self.me.at, stop) < 15. {
                    return self.boards((r.trip_id.clone(), exit));
                }
                stop
            }
            (_, w) => town::spot(phone::ends(w.unwrap())[1]),
        };
        let m = apart(self.me.at, to);
        if m > PACE {
            self.me.at = between(self.me.at, to, PACE / m);
        } else {
            self.me.at = to;
            self.me.leg += usize::from(phone::ride(leg).is_none());
        }
    }
}
/// How far `p` is from the line from a to b (m).
fn off(p: Spot, a: Spot, b: Spot) -> f64 {
    let d = [b[0] - a[0], b[1] - a[1]];
    let k = ((p[0] - a[0]) * d[0] + (p[1] - a[1]) * d[1]) / (d[0] * d[0] + d[1] * d[1]);
    apart(p, between(a, b, k.clamp(0., 1.)))
}
