//! Local notifications. Hosts keep the journey, localized text, permission and OS alarm IDs.
//! All times are Unix seconds on the same clock, except the OS alarm query (phone milliseconds).
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};

const LEAD: f64 = 60.0;
const OFFER: f64 = 180.0;
const MOVE: f64 = 30.0;
const SNOOZE: f64 = 300.0;
const WARN: f64 = 1800.0;
const SOONER: f64 = 300.0;
pub(super) const HOME_METRES: f64 = 500.0;
const RIDING_MPS: f64 = 5.0;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Minutes {
        leave: f64,
        now: f64,
    },
    Home(Home),
    Quiet {
        metres: f64,
        destination: Option<f64>,
        speed: Option<f64>,
        following: bool,
    },
    Awaited {
        start: f64,
        now: f64,
    },
    Timing {
        leave: Leave,
        now: f64,
    },
    Departure(Departure),
    Alarm {
        fire: i64,
        now: i64,
        #[serde(default)]
        delivered: bool,
    },
    BoardingCancelled {
        first: Option<usize>,
        skipped: bool,
        cancelled: Vec<usize>,
        alerts: Vec<Option<usize>>,
    },
    Boarding {
        rides: String,
    },
    TripId {
        destination: String,
        departure: i64,
        ride: Option<(String, String)>,
    },
    Limits {},
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Minutes { leave, now } => json!(minutes(leave, now)),
            Self::Home(home) => home.answer(),
            Self::Quiet { metres, destination, speed, following } => json!(
                metres < HOME_METRES
                    || speed.is_some_and(|s| s > RIDING_MPS)
                    || destination.is_some_and(|m| m < HOME_METRES || following)
            ),
            // Ask at most five minutes apart, every 30 seconds in the live window.
            Self::Awaited { start, now } => json!((start - 1800.0 - now).clamp(30.0, 300.0)),
            Self::Timing { leave, now } => json!({
                "comes": leave.comes(), "fire": leave.comes().max(now), "ends": leave.ends(),
                "moving": leave.moving(now), "waiting": !leave.auto && now < leave.ends(),
                "retain": leave.retain(now),
            }),
            Self::Departure(d) => json!(d.decide()),
            Self::Alarm { fire, now, delivered } => alarm(fire, now, delivered),
            Self::BoardingCancelled { first, skipped, cancelled, alerts } => {
                // An unscoped alert is about boarding only if no cancelled leg explains it.
                json!(
                    skipped
                        || first.is_some_and(|i| cancelled.contains(&i))
                        || alerts.iter().any(|leg| if leg.is_some() { *leg == first } else { cancelled.is_empty() })
                )
            }
            Self::Boarding { rides } => json!(boarding(&rides)),
            Self::TripId { destination, departure, ride } => match ride {
                Some((key, stop)) => {
                    // Keep legacy keys intact so a restored notification still opens its journey.
                    let id = boarding(&key).unwrap_or(key);
                    json!(format!("{destination}|{id}|{stop}"))
                }
                None => json!(format!("{destination}|{departure}|")),
            },
            Self::Limits {} => json!({"lead": LEAD, "snooze": SNOOZE, "move": MOVE}),
        }
    }
}

/// Exclude the alighting stop and later transfers from the departure identity.
fn boarding(rides: &str) -> Option<String> {
    let parts: Vec<_> = rides.split(' ').next()?.split('|').collect();
    match parts.as_slice() {
        [station, dep, _, line] => Some(format!("{station}@{dep}@{line}")),
        _ => None,
    }
}

/// Count whole minutes to the displayed minute. A traveller must never be promised extra time.
pub(super) fn minutes(leave: f64, now: f64) -> Option<i64> {
    let left = (leave / 60.0).floor() * 60.0 - now;
    (left < 3600.0).then(|| (left.max(0.0) / 60.0).floor() as i64)
}

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Leave {
    at: f64,
    fire: Option<f64>,
    departs: Option<f64>,
    same: bool,
    delivered: bool,
    auto: bool,
    snoozed: bool,
    off: bool,
}

impl Leave {
    fn comes(&self) -> f64 {
        self.fire.unwrap_or(if self.snoozed { self.at } else { self.at - LEAD })
    }

    fn ends(&self) -> f64 {
        if self.off && !self.snoozed {
            self.comes().max(self.departs.unwrap_or(self.at))
        } else {
            self.comes()
        }
    }

    fn moving(&self, now: f64) -> bool {
        !self.snoozed && now < self.ends()
    }

    fn retain(&self, now: f64) -> bool {
        now < self.at.max(self.ends())
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Event {
    Offer,
    Toggle,
    Follow,
    Sync,
    Snooze,
    Drop,
    Started,
    Stop,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Departure {
    event: Event,
    now: f64,
    previous: Option<Leave>,
    at: Option<f64>,
    #[serde(flatten)]
    facts: Facts,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
struct Facts {
    // A second snooze may coexist with the primary reminder.
    beside: bool,
    wanted: bool,
    live: bool,
    followed: bool,
    blocked: bool,
    off: bool,
    heard: bool,
    changed: bool,
    // A single boarding alarm ends on cancellation. A tracked trip can recover.
    boarding_only: bool,
    walk_changed: bool,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
struct Decision {
    offer: bool,
    forget: bool,
    clear_beside: bool,
    update: &'static str,
    fire: Option<f64>,
    orders: Vec<&'static str>,
}

impl Decision {
    fn cancel(&mut self, previous: Option<&Leave>) {
        if let Some(old) = previous {
            self.forget = true;
            self.orders.push("cancel");
            if old.off {
                self.orders.push("cancelOff");
            }
        }
    }

    fn book(&mut self, update: &'static str, at: f64, now: f64) {
        self.update = update;
        self.fire = Some((at - LEAD).max(now));
        self.orders.push("book");
    }
}

impl Departure {
    fn decide(self) -> Decision {
        use Event::*;
        let f = self.facts;
        let now = self.now;
        let mut d = Decision { update: "keep", ..Decision::default() };
        let old = self.previous.as_ref().filter(|l| {
            d.forget = matches!(self.event, Follow | Snooze) && !l.same && !l.retain(now);
            !d.forget
        });
        let same = old.is_some_and(|l| {
            l.same
                && (!f.boarding_only
                    || (!l.delivered && (!matches!(self.event, Toggle) || (!f.walk_changed && l.comes() > now))))
        });
        let set = same || f.beside;
        d.offer = self.at.is_some_and(|at| if set { at > now } else { at - now > OFFER && !f.off && !f.blocked });
        match self.event {
            Offer => {}
            Stop => d.cancel(old.filter(|l| l.auto)),
            Snooze => {
                let beside = old.is_some() && !same;
                d.clear_beside = !beside && f.beside;
                d.update = if beside { "snoozeBeside" } else { "snooze" };
                d.fire = Some(now + SNOOZE);
            }
            Toggle if !set => {
                if let Some(at) = self.at {
                    if f.boarding_only && at - LEAD <= now {
                        d.update = "late";
                    } else if f.boarding_only && (f.off || f.blocked) {
                        d.update = "unavailable";
                    } else {
                        d.book("book", at, now);
                    }
                }
            }
            Drop | Started | Toggle => {
                d.cancel(old.filter(|l| l.same && (!matches!(self.event, Started) || l.snoozed)));
                if f.beside {
                    d.clear_beside = true;
                    d.orders.push("cancelBeside");
                }
            }
            Follow if !same && old.is_some_and(|l| !l.auto) => {}
            Follow if f.live => d.cancel(old.filter(|l| !l.snoozed)),
            Follow if !same => {
                if let Some(at) = self.at.filter(|_| f.wanted && !f.beside && d.offer) {
                    d.book("auto", at, now);
                } else {
                    d.cancel(old);
                }
            }
            Follow | Sync => {
                let (Some(was), Some(at)) = (old.filter(|_| same), self.at) else { return d };
                if f.boarding_only && f.off {
                    // A cancelled boarding can be reported without the original access walk.
                    d.cancel(old);
                    d.orders.push("off");
                } else if was.moving(now) && !f.walk_changed {
                    d.update = "departs";
                    if f.off {
                        d.update = "suspend";
                        if !was.off {
                            d.orders.push("cancel");
                            if !f.followed {
                                d.orders.push("off");
                            }
                        }
                    } else if was.off && f.heard {
                        // A restored timetable without a live answer cannot undo a cancellation.
                        if now > at {
                            d.update = "move";
                            d.orders.push(if f.followed { "cancelOff" } else { "recovered" });
                        } else {
                            d.orders.push("cancelOff");
                            d.book("move", at, now);
                        }
                    } else if !was.off && (f.changed || (at - LEAD - was.comes()).abs() >= MOVE) {
                        if f.boarding_only && at <= now {
                            d.cancel(old);
                        } else {
                            d.book("move", at, now);
                        }
                    }
                }
            }
        }
        d
    }
}

fn alarm(fire: i64, now: i64, delivered: bool) -> Value {
    let left = fire.saturating_sub(now);
    let minute = 60_000;
    let pending = !delivered && left > 0;
    let restore = !delivered && left >= -((LEAD as i64) * 1000);
    let check = [15 * minute, 5 * minute]
        .into_iter()
        .find(|&before| pending && left > before + minute)
        .map(|before| left - before);
    json!({
        "pending": pending, "restore": restore, "due": restore && left <= 2000,
        "expired": left < -120 * minute, "refresh": pending && left <= 90 * minute, "check": check,
    })
}

#[derive(Default, Deserialize, Serialize)]
struct Way {
    leave: f64,
    ride: f64,
}

#[derive(Deserialize)]
pub struct Home {
    now: f64,
    leave: f64,
    ride: f64,
    told: Option<Way>,
    booked: Option<Way>,
    moved: Option<f64>,
    #[serde(default)]
    changed: bool,
}

pub(super) fn home_minutes(leave: f64, now: f64) -> Option<i64> {
    (leave - now <= WARN).then(|| minutes(leave, now)).flatten()
}

pub(super) fn home_refresh(leave: f64, ride: f64, now: f64) -> u16 {
    if leave - now < WARN && now - ride < WARN {
        60
    } else {
        600
    }
}

impl Home {
    fn answer(self) -> Value {
        let Self { now, leave, ride, told, booked, moved, changed } = self;
        // Budget a second per metre moved since the route was requested.
        let start = leave - moved.unwrap_or_default().max(0.0);
        let mut told = told.unwrap_or_default();
        let gone = ride <= now;
        let comes = leave - WARN;
        let mut news = None;
        let lost = booked.as_ref().filter(|_| leave <= now);
        if let Some(old) = lost {
            told.leave = told.leave.max(old.leave);
            told.ride = told.ride.max(old.ride);
        }
        if !gone {
            // A delayed train may still be cancelled after its original departure.
            told.ride = told.ride.max(ride);
        }
        let sooner = leave < told.leave - SOONER;
        if gone && told.ride > now && sooner {
            news = Some("left");
        } else if !gone && (leave > now || lost.is_some()) && comes <= now && (leave > told.leave + WARN || sooner) {
            news = Some("by");
        }
        if news.is_some() {
            told = Way { leave, ride };
        }
        let order = if changed && booked.is_some_and(|old| old.leave - WARN > now) {
            if comes <= now {
                "cancel"
            } else {
                "book"
            }
        } else {
            "keep"
        };
        json!({
            "gone": gone, "minutes": home_minutes(leave, now), "refresh": home_refresh(leave, ride, now),
            "comes": comes, "offer": comes - now > OFFER, "order": order,
            "start": (start > now).then_some(start),
            "news": news, "told": told,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    // Exercise the same JSON boundary as the three hosts.
    fn ask(q: Value) -> Value {
        let answer = crate::answer(&json!({"reminders": q}).to_string());
        let response: Value = serde_json::from_str(&answer).unwrap();
        assert!(response.get("wrong").is_none(), "{response}");
        response["is"].clone()
    }

    fn decide(input: Value) -> Value {
        ask(json!({"departure":input}))
    }

    #[test]
    fn departure_identity_and_offer() {
        for rides in ["st:1|123|st:2|S1", "st:1|123|st:3|S1 st:3|456|st:4|B3"] {
            assert_eq!(ask(json!({"boarding":{"rides":rides}})), "st:1@123@S1");
        }
        assert!(ask(json!({"boarding":{"rides":""}})).is_null());
        let id = |ride: Value| ask(json!({"tripId":{"destination":"Biel","departure":123,"ride":ride}}));
        assert_eq!(id(json!(["st:1|123|st:2|S1", "Bern"])), "Biel|st:1@123@S1|Bern");
        assert_eq!(id(json!(["legacy", "Bern"])), "Biel|legacy|Bern");
        assert_eq!(id(Value::Null), "Biel|123|");
        let mut request = json!({"event":"offer","at":300,"now":120});
        assert_eq!(decide(request.clone())["offer"], false);
        request["now"] = json!(119.99);
        assert_eq!(decide(request.clone())["offer"], true);
        request["blocked"] = json!(true);
        assert_eq!(decide(request.clone())["offer"], false);
        request["previous"] = json!({"at":300,"same":true});
        assert_eq!(decide(request.clone())["offer"], true);
        request["event"] = json!("toggle");
        assert_eq!(decide(request)["orders"], json!(["cancel"]));
    }

    #[test]
    fn retime_until_the_alarm_and_never_for_another_trip() {
        let mut q = json!({"event":"toggle","at":300,"now":0});
        assert_eq!(decide(q.clone())["fire"], 240.0);
        q["event"] = json!("sync");
        q["previous"] = json!({"at":300,"same":true});
        q["at"] = json!(329);
        assert_eq!(decide(q.clone())["orders"], json!([]));
        q["changed"] = json!(true);
        assert_eq!(decide(q.clone())["fire"], 269.0);
        q["changed"] = json!(false);
        q["at"] = json!(330);
        assert_eq!(decide(q.clone())["fire"], 270.0);
        q["now"] = json!(240);
        assert_eq!(decide(q.clone())["orders"], json!([]));
        q["now"] = json!(30);
        q["previous"]["same"] = json!(false);
        assert_eq!(decide(q)["orders"], json!([]));
    }

    #[test]
    fn disruption_is_announced_once_and_only_a_live_answer_can_restore() {
        let mut q = json!({"event":"sync","now":100,"at":300,"off":true,
            "previous":{"same":true,"at":300,"departs":600}});
        assert_eq!(decide(q.clone())["orders"], json!(["cancel", "off"]));
        q["followed"] = json!(true);
        assert_eq!(decide(q.clone())["orders"], json!(["cancel"]));
        q["followed"] = json!(false);
        q["previous"]["off"] = json!(true);
        assert_eq!(decide(q.clone())["orders"], json!([]));
        q["off"] = json!(false);
        assert_eq!(decide(q.clone())["orders"], json!([]));
        q["heard"] = json!(true);
        q["now"] = json!(270);
        let result = decide(q.clone());
        assert_eq!(result["orders"], json!(["cancelOff", "book"]));
        assert_eq!(result["fire"], 270.0);
        q["now"] = json!(480);
        assert_eq!(decide(q.clone())["orders"], json!(["recovered"]));
        q["now"] = json!(600);
        assert_eq!(decide(q)["orders"], json!([]));
    }

    #[test]
    fn a_later_cancellation_does_not_cancel_a_boarding_alarm() {
        let cancelled = |alerts: Value, legs: Value| {
            ask(json!({"boardingCancelled":{
                "first":1,"skipped":false,"cancelled":legs,"alerts":alerts
            }}))
        };
        assert_eq!(cancelled(json!([2, null]), json!([2])), false);
        assert_eq!(cancelled(json!([1]), json!([])), true);
        assert_eq!(cancelled(json!([null]), json!([])), true);
        assert_eq!(cancelled(json!([]), json!([1])), true);
    }

    #[test]
    fn boarding_alarm_requires_the_same_walk_except_for_a_cancelled_boarding() {
        let mut q = json!({"event":"sync","now":100,"at":600,"boardingOnly":true,
            "previous":{"same":true,"at":300,"fire":240},"walkChanged":true});
        assert_eq!(decide(q.clone())["orders"], json!([]));
        q["off"] = json!(true);
        let result = decide(q.clone());
        assert_eq!(result["forget"], true);
        assert_eq!(result["orders"], json!(["cancel", "off"]));
        q["walkChanged"] = json!(false);
        q["off"] = json!(false);
        q["at"] = json!(130);
        assert_eq!(decide(q.clone())["fire"], 100.0);
        q["at"] = json!(100);
        assert_eq!(decide(q)["orders"], json!(["cancel"]));
    }

    #[test]
    fn a_manual_reminder_survives_following_and_snoozing_another_trip() {
        let mut q = json!({"event":"follow","wanted":true,"at":1200,"now":100,"previous":{"at":600}});
        assert_eq!(decide(q.clone())["update"], "keep");
        q["event"] = json!("snooze");
        let result = decide(q.clone());
        assert_eq!(result["update"], "snoozeBeside");
        assert_eq!(result["fire"], 400.0);
        q["event"] = json!("started");
        q["beside"] = json!(true);
        assert_eq!(decide(q.clone())["orders"], json!(["cancelBeside"]));
        q["event"] = json!("follow");
        q["beside"] = json!(false);
        q["now"] = json!(600);
        let new = decide(q);
        assert_eq!(new["forget"], true);
        assert_eq!(new["update"], "auto");
        assert_eq!(new["fire"], 1140.0);
        let stop = decide(json!({"event":"stop","now":0,"previous":{"at":1200,"auto":true}}));
        assert_eq!(stop["orders"], json!(["cancel"]));
        let fixed = ask(json!({"timing":{"now":300,"leave":{"at":400,"snoozed":true}}}));
        assert_eq!(fixed["comes"], 400.0);
        assert_eq!(fixed["moving"], false);
        assert_eq!(fixed["waiting"], true);
    }

    #[test]
    fn snooze_always_supplies_an_alarm_and_delivered_boardings_never_move() {
        for previous in [Value::Null, json!({"at":900,"same":true}), json!({"at":900,"same":false})] {
            let d = decide(json!({"event":"snooze","now":100,"previous":previous}));
            assert_eq!(d["fire"], 100. + SNOOZE);
            assert!(matches!(d["update"].as_str(), Some("snooze" | "snoozeBeside")));
        }
        let d = decide(json!({"event":"sync","boardingOnly":true,"now":100,"at":900,"off":true,
            "previous":{"at":800,"delivered":true,"same":true}}));
        assert_eq!(d["orders"], json!([]));
        assert_eq!(d["update"], "keep");
    }

    #[test]
    fn refresh_and_delivery_use_phone_milliseconds() {
        let minute = 60_000;
        let at = |left: i64| ask(json!({"alarm":{"now":1_000_000,"fire":1_000_000 + left}}));
        assert_eq!(at(40 * minute)["check"], 25 * minute);
        assert_eq!(at(16 * minute)["check"], 11 * minute);
        assert!(at(6 * minute)["check"].is_null());
        assert_eq!(at(90 * minute)["refresh"], true);
        assert_eq!(at(90 * minute + 1)["refresh"], false);
        assert_eq!(at(2001)["due"], false);
        assert_eq!(at(2000)["due"], true);
        assert_eq!(at(-minute)["due"], true);
        assert_eq!(at(-minute - 1)["restore"], false);
        assert_eq!(at(-120 * minute)["expired"], false);
        assert_eq!(at(-120 * minute - 1)["expired"], true);
        let delivered = ask(json!({"alarm":{"now":0,"fire":0,"delivered":true}}));
        assert_eq!(delivered["due"], false);
        assert_eq!(delivered["restore"], false);
    }

    #[test]
    fn whole_minutes_and_last_way_home_warnings_are_shared() {
        assert_eq!(ask(json!({"minutes":{"leave":340,"now":60.05}})), 3);
        assert!(ask(json!({"minutes":{"leave":3600,"now":0}})).is_null());
        let mut home = json!({"now":4200,"leave":6000,"ride":6600});
        let first = ask(json!({"home":home}));
        assert_eq!(first["minutes"], 30);
        assert_eq!(first["news"], "by");
        home["told"] = first["told"].clone();
        home["now"] = json!(4201);
        let second = ask(json!({"home":home}));
        assert_eq!(second["minutes"], 29);
        assert!(second["news"].is_null());
        home["leave"] = json!(5700);
        assert!(ask(json!({"home":home}))["news"].is_null());
        home["leave"] = json!(5699);
        assert_eq!(ask(json!({"home":home}))["news"], "by");
        home["ride"] = json!(4100);
        home["leave"] = json!(3500);
        let lost = ask(json!({"home":home}));
        assert_eq!(lost["news"], "left");
        home["told"] = lost["told"].clone();
        assert!(ask(json!({"home":home}))["news"].is_null());
    }

    #[test]
    fn quiet_on_board_or_at_home_and_allow_time_for_movement() {
        assert_eq!(ask(json!({"quiet":{"metres":500,"following":false,"speed":5}})), false);
        assert_eq!(ask(json!({"quiet":{"metres":499,"following":false}})), true);
        assert_eq!(ask(json!({"quiet":{"metres":800,"destination":1200,"following":true}})), true);
        assert_eq!(ask(json!({"quiet":{"metres":800,"following":false,"speed":6}})), true);
        let home = ask(json!({"home":{"leave":2000,"ride":2100,"now":1400,"moved":300}}));
        assert_eq!(home["start"], 1700.0);
        for (start, wait) in [(10_000, 300.0), (2000, 200.0), (1801, 30.0), (0, 30.0)] {
            assert_eq!(ask(json!({"awaited":{"start":start,"now":0}})), wait);
        }
    }

    #[test]
    fn last_way_notification_moves_until_it_fires() {
        let mut q = json!({"now":4000,"leave":6100,"ride":6800,"booked":{"leave":6000,"ride":6600},"changed":true});
        let moved = ask(json!({"home":q}));
        assert_eq!(moved["order"], "book");
        assert_eq!(moved["comes"], 4300.0);
        q["leave"] = json!(3900);
        let near = ask(json!({"home":q}));
        assert_eq!(near["order"], "cancel");
        assert_eq!(near["news"], "by");
        q["now"] = json!(4200);
        assert_eq!(ask(json!({"home":q}))["order"], "keep");
    }
}
