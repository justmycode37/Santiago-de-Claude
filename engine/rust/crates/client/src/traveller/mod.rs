//! Somebody uses Santiago for a day, without a phone: the engine and the rules are the real ones, the town, the clock, the positions and whatever goes wrong are made up.
//! The same day goes the same way each time. docs/shared-logic.md says how a failed one is gone through again.
mod chance;
mod map;
mod phone;
mod scenes;
pub(crate) mod town;
mod world;

use phone::Phone;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use world::World;

/// What happens in a day.
#[derive(Clone, Copy, Debug, Deserialize, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
enum Event {
    /// So many seconds go by.
    Go(i64),
    /// The phone gets positions, or a connection, or not.
    Gps(bool),
    Net(bool),
    /// Its engine takes so long (ms), or fails.
    Slow(i64),
    Fail(bool),
    /// This ride of the journey is so many minutes late, or does not run.
    Delay(usize, i32),
    Cancel(usize),
    /// The phone's clock is put forward or back (s), and the app finds out.
    Clock(i64),
    Heard,
    /// It measures its clock each time, or not until it hears of another (ms more or less).
    Anew(bool),
    /// They walk off towards there (degrees), and come back to their journey.
    Stray(u16),
    Return,
    /// They get on whatever leaves next from where they are.
    Hop,
    Seen(bool),
    Restart,
    /// They are asked whether to go on with the journey of before the restart, and want to.
    GoOn,
    Replan,
    Accept,
    Dismiss,
    /// They want other journeys than until now.
    Options,
    End,
    Plan,
}
use Event::*;

struct Day {
    w: World,
    phone: Phone,
    map: map::Map,
}
impl Day {
    /// At eight, with the journey asked for.
    fn new() -> Self {
        static CLOCK: std::sync::Once = std::sync::Once::new();
        CLOCK.call_once(|| kante_answer::moment::set_clock(town::at(8, 0)));
        let mut w = World::new();
        let phone = Phone::new(&mut w);
        let mut day = Self { w, phone, map: map::Map::new() };
        day.does(Plan);
        day
    }
    fn show(&self) -> &Value {
        &self.phone.show
    }
    fn keys(&self) -> Vec<String> {
        self.phone.trip.as_ref().map(|t| t.keys()).unwrap_or_default()
    }
    /// Everything works again, and there is time for all that is still to come.
    fn settles(&mut self) {
        self.go(&[Net(true), Gps(true), Fail(false), Slow(100), Go(90)]);
        if self.phone.owed {
            self.w.breaks("an offer they took came to nothing, and nobody said so".into());
        }
    }
    fn is_well(&mut self) {
        self.settles();
        assert_eq!(self.w.broken, None);
    }
    fn go(&mut self, events: &[Event]) -> &mut Self {
        for e in events {
            self.does(*e);
        }
        self
    }
    fn does(&mut self, e: Event) {
        let (w, p) = (&mut self.w, &mut self.phone);
        match e {
            Go(s) => {
                for _ in 0..s {
                    w.goes_on(p);
                    p.tick(w);
                    self.map.goes_on(w, p);
                }
                return;
            }
            Gps(on) => w.gps = on,
            Net(on) => w.online = on,
            Slow(ms) => w.late = ms,
            Fail(on) => w.fails = on,
            Delay(ride, min) => late(w, p, ride, |l| l.s = min * 60),
            Cancel(ride) => late(w, p, ride, |l| l.cancelled = true),
            Clock(s) => w.skew += s * 1000,
            Heard => w.right = -w.skew,
            Anew(on) => w.anew = on,
            Stray(to) => {
                let to = f64::from(to).to_radians();
                w.me.strays = Some([to.sin(), to.cos()]);
            }
            Return => (w.me.strays, w.me.hops) = (None, false),
            Hop => w.me.hops = w.me.aboard.is_none(),
            Seen(on) => p.seen = on,
            Restart => {
                let held = |t: &Option<std::sync::Arc<phone::Trip>>| t.as_ref().map(|t| t.keys());
                let (before, known) = (held(&p.trip), on(&p.show));
                let goes_on = p.trip.as_ref().is_some_and(|t| t.end(w.clock()) > w.clock() / 1000);
                // (no place is kept on the disk, on purpose: by the timetable alone they may be anywhere on the way)
                w.fixes.clear();
                *p = Phone::new(w);
                // (one that should be over is asked for first)
                let after = held(if goes_on { &p.trip } else { &p.left });
                if before.is_some() && (before != after || goes_on && known != on(&p.show)) {
                    w.breaks(format!("a restart made {after:?} of {before:?}"));
                }
            }
            GoOn => p.goes_on(w),
            Replan => p.replan(w),
            Accept => p.accept(w),
            Dismiss => drop(p.tell(w, json!({"dismiss":true}))),
            Options => p.options += 1,
            End => {
                p.end(w);
                w.wanted = None;
            }
            Plan => p.plan_from_home(w),
        }
        p.tick(w);
        p.tell(w, json!({}));
        if p.ends.len() > 1 {
            w.breaks(format!("an offer they took ended in all of {:?}", p.ends));
        }
    }
}
/// What they have been on, what left without them, and where they got off last.
fn on(show: &Value) -> [Value; 3] {
    ["riding", "gone", "passed"].map(|k| show[k].clone())
}
/// A ride of the journey is other than planned. Not once it is under way: nobody goes back to where they were.
fn late(w: &mut World, p: &Phone, ride: usize, how: impl Fn(&mut town::Late)) {
    let Some(r) = p.trip.as_ref().and_then(|t| t.rides().nth(ride)).map(|r| r.1) else { return };
    if w.town.calls(&r.trip_id)[0].1 * 1000 > w.now + 60_000 {
        how(w.town.late.entry(r.trip_id.clone()).or_default());
    }
}
