//! One decision per event. The caller retains the two answers and any errors.
//! No request bytes, locations or identifiers cross this boundary.
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Question {
    method: String,
    #[serde(default)]
    vias: usize,
    #[serde(default)]
    live_only: bool,
    ready: bool,
    away_for_ms: Option<i64>,
    event: Event,
    #[serde(default)]
    state: State,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Event {
    Start,
    Timer,
    Server,
    Down,
    Busy,
    Rejected,
    Live,
    Timetable,
    Miss,
    Unavailable,
    Refused,
}

#[derive(Default, Deserialize, Serialize)]
struct State {
    server: Server,
    local: Local,
    late: bool,
}

#[derive(Default, PartialEq, Deserialize, Serialize)]
enum Server {
    #[default]
    Idle,
    Running,
    Down,
    Busy,
    Rejected,
}

#[derive(Default, PartialEq, Deserialize, Serialize)]
enum Local {
    #[default]
    Idle,
    Delayed,
    Live,
    Either,
    Spent,
    Refused,
}

#[derive(Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Decision {
    state: State,
    server: bool,
    within_ms: Option<u32>,
    timetable: bool,
    after_ms: Option<u32>,
    online: Option<bool>,
    finish: Option<&'static str>,
    alone: bool,
}

// On the same network as the phone, the server won all 30 plans, 90% within 343 ms.
// Let it answer before starting a second plan and loading the walking graph.
const HEAD_START: u32 = 343;
/// The app has just been started, perhaps by a link: its engine is there in a few seconds, or it says that it does not open.
const OPENING: u32 = 15_000;

impl Decision {
    fn ask_server(&mut self) {
        self.server = true;
        self.state.server = Server::Running;
    }

    fn ask_local(&mut self, timetable: bool, within: u32) {
        self.state.local = if timetable { Local::Either } else { Local::Live };
        self.timetable = timetable;
        self.within_ms = Some(within);
    }

    fn finish(mut self, answer: &'static str) -> Self {
        self.finish = Some(answer);
        self
    }
}

impl Question {
    pub(super) fn next(self) -> Decision {
        let mut d = Decision { state: self.state, ..Decision::default() };
        let method = self.method.as_str();
        let late = match method {
            "Plan" => match self.vias {
                0 => 7000,
                1 => 12_000,
                _ => 22_000,
            },
            "PlanWalk" | "Reach" | "Departures" | "GetTrip" | "Refresh" => 3500,
            "Reverse" => 1200,
            "Search" => 700,
            _ => return d.finish("direct"),
        };
        let away = self.away_for_ms.is_some_and(|ms| ms < 30_000);
        // The server knows more search terms. Several waypoints cost many plans.
        let preferred = method == "Search" || (method == "Plan" && self.vias > 0);
        match self.event {
            Event::Start => {
                if self.ready && away && !self.live_only {
                    d.ask_local(true, 60_000);
                    d.after_ms = Some(late / 2);
                } else {
                    d.ask_server();
                    d.after_ms = Some(late);
                    if self.ready && !preferred {
                        if method == "Plan" {
                            d.state.local = Local::Delayed;
                            d.after_ms = Some(HEAD_START);
                        } else {
                            d.ask_local(false, late + 1000);
                        }
                    }
                }
                return d;
            }
            Event::Timer if d.state.local == Local::Delayed && d.state.server == Server::Running => {
                d.after_ms = Some(late - HEAD_START);
                d.state.local = Local::Idle;
                if self.ready {
                    d.ask_local(false, late - HEAD_START + 1000);
                }
                return d;
            }
            Event::Timer => d.state.late = true,
            Event::Server => {
                d.online = Some(true);
                return d.finish("server");
            }
            Event::Live => return d.finish("local"),
            Event::Timetable if !self.live_only => {
                d.alone = method != "Search" || away;
                return d.finish("local");
            }
            Event::Timetable | Event::Unavailable => d.state.local = Local::Spent,
            Event::Miss => {
                d.state.local = if d.state.local == Local::Either { Local::Spent } else { Local::Idle };
            }
            Event::Refused => d.state.local = Local::Refused,
            Event::Rejected => d.state.server = Server::Rejected,
            Event::Busy => d.state.server = Server::Busy,
            Event::Down => {
                d.online = Some(false);
                d.state.server = Server::Down;
            }
        }

        // A quick refusal or a busy server ends the head start, not the live attempt.
        if d.state.local == Local::Delayed && self.ready && matches!(d.state.server, Server::Rejected | Server::Busy) {
            d.ask_local(false, late + 1000);
            return d;
        }
        let working = matches!(d.state.local, Local::Live | Local::Either);
        if d.state.server == Server::Idle && (d.state.late || !working) {
            d.ask_server();
        }
        if working || (d.state.server == Server::Running && !d.state.late) {
            return d;
        }
        if d.state.server == Server::Rejected {
            return d.finish("failure");
        }
        let may_ask = self.ready || d.state.server == Server::Down;
        if may_ask && !self.live_only && matches!(d.state.local, Local::Idle | Local::Delayed) {
            if !preferred && d.state.server == Server::Running {
                d.online = Some(false);
            }
            d.ask_local(true, if self.ready { 60_000 } else { OPENING });
        } else if d.state.server != Server::Running {
            let refused = d.state.local == Local::Refused;
            return d.finish(if refused { "refusal" } else { "failure" });
        }
        d
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{json, Value};

    fn race(mut q: Value) -> impl FnMut(&str) -> Value {
        move |event| {
            q["event"] = json!(event);
            let response: Value = serde_json::from_str(&crate::answer(&json!({"sides": q}).to_string())).unwrap();
            assert!(response["wrong"].is_null(), "{response}");
            let d = response["is"].clone();
            q["state"] = d["state"].clone();
            d
        }
    }

    #[test]
    fn a_fast_plan_spares_the_device_but_a_slow_one_gets_help() {
        let mut ask = race(json!({"method":"Plan","ready":true}));
        let start = ask("start");
        assert_eq!(start["server"], true);
        assert_eq!(start["afterMs"], 343);
        assert!(start["withinMs"].is_null());
        let next = ask("timer");
        assert_eq!(next["timetable"], false);
        assert!(next["withinMs"].is_number());
        assert_eq!(next["afterMs"], 7000 - 343);
        assert_eq!(ask("live")["finish"], "local");
        let mut ask = race(json!({"method":"Plan","ready":true}));
        ask("start");
        ask("timer");
        assert!(ask("miss")["withinMs"].is_null());
        assert_eq!(ask("timer")["timetable"], true);
        assert_eq!(ask("timetable")["alone"], true);
    }

    #[test]
    fn a_quick_refusal_or_busy_server_still_gives_the_live_plan_a_chance() {
        for event in ["rejected", "busy"] {
            for timer in [false, true] {
                let mut ask = race(json!({"method":"Plan","ready":true}));
                ask("start");
                let live = if timer { ask("timer") } else { ask(event) };
                assert!(live["withinMs"].is_number() && live["timetable"] == false);
                if timer {
                    assert!(ask(event)["finish"].is_null());
                }
                assert_eq!(ask("live")["finish"], "local");
            }
        }
        let mut ask = race(json!({"method":"Plan","ready":true}));
        ask("start");
        ask("busy");
        assert_eq!(ask("miss")["timetable"], true);
        assert_eq!(ask("timetable")["finish"], "local");
    }

    #[test]
    fn no_timetable_replaces_a_known_delay_even_after_a_failure() {
        let mut ask = race(json!({"method":"GetTrip","ready":true,"liveOnly":true,"awayForMs":1}));
        assert_eq!(ask("start")["server"], true);
        let waiting = ask("timer");
        assert!(waiting["withinMs"].is_null() && waiting["finish"].is_null());
        assert!(ask("timetable")["finish"].is_null());
        assert_eq!(ask("down")["finish"], "failure");
    }

    #[test]
    fn busy_is_not_offline_and_a_local_refusal_is_more_useful_than_no_connection() {
        let mut ask = race(json!({"method":"Departures","ready":true}));
        let start = ask("start");
        assert!(start["withinMs"].is_number());
        let busy = ask("busy");
        assert_ne!(busy["online"], false);
        assert!(busy["finish"].is_null());
        let again = ask("miss");
        assert_eq!(again["timetable"], true);
        assert_ne!(again["online"], false);
        assert_eq!(ask("refused")["finish"], "refusal");
    }

    #[test]
    fn slow_search_does_not_put_the_app_offline() {
        let mut ask = race(json!({"method":"Search","ready":true}));
        let start = ask("start");
        assert!(start["withinMs"].is_null());
        assert_eq!(start["afterMs"], 700);
        let next = ask("timer");
        assert_eq!(next["timetable"], true);
        assert!(next["online"].is_null());
        assert_eq!(ask("timetable")["alone"], false);
        for event in ["unavailable", "miss"] {
            let mut ask = race(json!({"method":"Search","ready":true}));
            ask("start");
            ask("timer");
            let wait = ask(event);
            assert!(wait["withinMs"].is_null() && wait["finish"].is_null());
            assert_eq!(ask("server")["finish"], "server");
        }
    }

    #[test]
    fn a_local_miss_retries_once_then_waits_for_the_server() {
        for (method, late) in [("Departures", 3500), ("Reach", 3500), ("PlanWalk", 3500), ("Reverse", 1200)] {
            let mut ask = race(json!({"method":method,"ready":true}));
            let start = ask("start");
            assert_eq!(start["withinMs"], late + 1000);
            assert_eq!(start["afterMs"], late);
            let miss = ask("miss");
            assert!(miss["withinMs"].is_null() && miss["finish"].is_null());
            let fallback = ask("timer");
            assert_eq!(fallback["withinMs"], 60_000);
            assert_eq!(fallback["online"], false);
            let waiting = ask("miss");
            assert!(waiting["withinMs"].is_null() && waiting["finish"].is_null());
            let answer = ask("server");
            assert_eq!(answer["finish"], "server");
            assert_eq!(answer["online"], true);
        }
    }

    #[test]
    fn a_refusal_does_not_discard_an_answer_still_on_its_way() {
        for missing in ["refused", "unavailable", "miss"] {
            let mut ask = race(json!({"method":"Reach","ready":true}));
            ask("start");
            assert!(ask(missing)["finish"].is_null());
            assert_eq!(ask("server")["finish"], "server");
        }
        let mut ask = race(json!({"method":"Reach","ready":true}));
        ask("start");
        assert!(ask("rejected")["finish"].is_null());
        assert_eq!(ask("live")["finish"], "local");
        let mut ask = race(json!({"method":"Reach","ready":true}));
        ask("start");
        ask("refused");
        assert_eq!(ask("rejected")["finish"], "failure");
        let mut ask = race(json!({"method":"Reverse","ready":true}));
        ask("start");
        ask("unavailable");
        assert!(ask("timer")["withinMs"].is_null());
        assert_eq!(ask("down")["finish"], "failure");
    }

    #[test]
    fn offline_starts_here_and_recovers_on_timeout_or_local_failure() {
        for event in ["timer", "miss", "refused", "unavailable"] {
            let mut ask = race(json!({"method":"Reverse","ready":true,"awayForMs":29999}));
            let start = ask("start");
            assert_eq!(start["server"], false);
            assert_eq!(start["timetable"], true);
            assert_eq!(start["afterMs"], 600);
            assert_eq!(ask(event)["server"], true);
            assert_eq!(ask("server")["alone"], false);
        }
        let mut ask = race(json!({"method":"Search","ready":true,"awayForMs":30000}));
        assert_eq!(ask("start")["server"], true);
        let lost = ask("down");
        assert_eq!(lost["online"], false);
        assert_eq!(lost["timetable"], true);
        let mut offline = race(json!({"method":"Search","ready":true,"awayForMs":1}));
        offline("start");
        assert_eq!(offline("timetable")["alone"], true);
    }

    #[test]
    fn reserve_the_device_for_eligible_queries() {
        for (vias, late) in [(1, 12_000), (2, 22_000), (3, 22_000)] {
            let mut ask = race(json!({"method":"Plan","vias":vias,"ready":true}));
            let start = ask("start");
            assert_eq!(start["afterMs"], late);
            assert!(start["withinMs"].is_null());
            assert_eq!(ask("timer")["timetable"], true);
        }
        let mut direct = race(json!({"method":"Vehicles","ready":true}));
        assert_eq!(direct("start")["finish"], "direct");
        let mut closed = race(json!({"method":"Plan","ready":false,"awayForMs":1}));
        assert_eq!(closed("start")["server"], true);
        let opening = closed("down");
        assert_eq!((&opening["withinMs"], &opening["timetable"]), (&json!(15_000), &json!(true)));
        assert_eq!(closed("miss")["finish"], "failure");
        let mut other = race(json!({"method":"Plan","ready":false}));
        other("start");
        assert_eq!(other("rejected")["finish"], "failure");
        let mut only = race(json!({"method":"Refresh","ready":true,"liveOnly":true}));
        only("start");
        only("miss");
        assert_eq!(only("down")["finish"], "failure");
    }
}
