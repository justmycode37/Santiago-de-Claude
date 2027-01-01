//! Walking guidance: when a walk is asked for again, and which answer is taken. `follow` keeps one state per journey.
//! Positions are [longitude, latitude]. Fix and clock times are milliseconds on the same clock.
use crate::geo::{off_segment, Line, Place};
use crate::sessions::ticket;
#[cfg(test)]
use serde::{Deserialize, Serialize};

#[cfg_attr(test, derive(serde::Deserialize), serde(rename_all = "camelCase"))]
pub(super) enum Event {
    Fix(Fix),
    Answer(Box<Answer>),
    // A missing fix still allows a refusal to settle. A new step or an
    // independent station route invalidates even a successful reply.
    Idle { reset: bool },
}

type Point = [f64; 2];

#[cfg_attr(test, derive(Deserialize), serde(rename_all = "camelCase"))]
pub(super) struct Fix {
    pub(super) at: f64,
    pub(super) fresh: bool,
    pub(super) p: Point,
    pub(super) acc: f64,
    pub(super) under: bool,
    // Metres off the remaining line, km into the whole step, off-route tolerance in metres.
    pub(super) d: f64,
    pub(super) km: f64,
    pub(super) tol: f64,
    // Shorter of the two distances to the end, along the walk and straight to it.
    pub(super) end_m: f64,
    pub(super) off: bool,
}

#[derive(Default)]
#[cfg_attr(test, derive(Deserialize), serde(default, rename_all = "camelCase"))]
pub(super) struct Answer {
    pub(super) id: u32,
    pub(super) current: Option<i32>,
    pub(super) superseded: bool,
    pub(super) arrived: bool,
    pub(super) missed: bool,
    pub(super) refused: bool,
    pub(super) approximate: bool,
    pub(super) start: Option<f64>,
    // An absent line means the query failed. An empty one is a bad answer.
    pub(super) line: Option<Vec<Place>>,
    pub(super) point: Option<Place>,
    pub(super) at: Option<f64>,
    pub(super) acc: Option<f64>,
    pub(super) done_km: Option<f64>,
}
#[cfg_attr(test, derive(Serialize), serde(rename_all = "camelCase"))]
pub(super) struct Anchor {
    pub(super) km_in: f64,
}

impl Answer {
    fn settle(self, step: i32) -> (Reply, Option<Anchor>) {
        let mut r = Reply { result: ResultKind::Drop, at: self.at, acc: self.acc, d: None, km: None };
        if self.arrived || self.missed || self.current.is_some_and(|i| i != step) {
            return (r, None);
        }
        let Some(points) = self.line else {
            r.result = if self.refused { ResultKind::Refused } else { ResultKind::Down };
            return (r, None);
        };
        if points.len() < 2 || self.approximate || self.start.unwrap_or_default() > 0. {
            r.result = ResultKind::Refused;
            return (r, None);
        }
        // (a failure still counts then: it isn't asked again at once)
        if self.superseded {
            return (r, None);
        }
        let (Some(p), Some(done), Some(_)) = (self.point, self.done_km, self.current) else { return (r, None) };
        let line = Line::new(points);
        let near = line
            .points
            .windows(2)
            .enumerate()
            .filter_map(|(i, w)| {
                let q = off_segment(p, w[0], w[1])?;
                Some((q.d, line.cum[i] + q.t * (line.cum[i + 1] - line.cum[i])))
            })
            .min_by(|a, b| a.0.total_cmp(&b.0));
        let Some((d, on_km)) = near else {
            r.result = ResultKind::Refused;
            return (r, None);
        };
        let km_in = done + on_km;
        r.d = Some(d);
        r.km = Some(km_in);
        r.result = ResultKind::Way;
        (r, Some(Anchor { km_in }))
    }
}

struct Reply {
    result: ResultKind,
    // Only a proposed way needs the latest fix, its distance and position on the redrawn step.
    at: Option<f64>,
    acc: Option<f64>,
    d: Option<f64>,
    km: Option<f64>,
}

enum ResultKind {
    Way,
    Refused,
    Down,
    Drop,
}

#[derive(Clone, Default)]
#[cfg_attr(test, derive(Deserialize, Serialize))]
pub(super) struct State {
    pub(super) step: i32,
    pub(super) version: i64,
    /// The number of the last one asked for.
    asked: u32,
    last_on: Option<(f64, f64)>,
    candidate: Option<Candidate>,
    off_since: Option<f64>,
    flight: Option<Flight>,
    wait: Option<Wait>,
    under: bool,
}

#[derive(Clone)]
#[cfg_attr(test, derive(Deserialize, Serialize))]
struct Candidate {
    n: u32,
    first: f64,
    p: Point,
    d: f64,
    last: f64,
    far: u32,
    far_at: f64,
    from_km: f64,
}

#[derive(Clone)]
#[cfg_attr(test, derive(Deserialize, Serialize))]
struct Flight {
    at: f64,
    from: Point,
}

#[derive(Clone)]
#[cfg_attr(test, derive(Deserialize, Serialize))]
enum Wait {
    Taken(f64),
    Refused(f64, Point),
    Down(f64),
}

#[derive(Default)]
#[cfg_attr(test, derive(Serialize), serde(rename_all = "camelCase"))]
pub(super) struct Decision {
    pub(super) hold: bool,
    pub(super) asking: bool,
    pub(super) id: u32,
    pub(super) from_km: Option<f64>,
    pub(super) take: bool,
    pub(super) anchor: Option<Anchor>,
    pub(super) budget: Option<crate::ways::Budget>,
}

fn metres([x, y]: Point, [lon, lat]: Point) -> f64 {
    let dx = (lon - x) * ((y + lat) / 2.).to_radians().cos();
    111_195.08 * dx.hypot(lat - y)
}

fn enter(acc: f64) -> f64 {
    acc.max(20.) + 12.
}

impl State {
    pub(super) fn cancel_flight(&mut self) {
        self.flight = None;
    }

    pub(super) fn next(&mut self, step: i32, version: i64, now: f64, event: Event) -> Decision {
        let mut out = Decision::default();
        match event {
            Event::Fix(f) => {
                if self.step != step || self.version != version {
                    *self = Self { step, version, ..Self::default() };
                }
                self.fix(f, now, &mut out);
            }
            Event::Idle { reset } => {
                if reset || self.version != version {
                    *self = Self::default();
                }
            }
            Event::Answer(a) => {
                if a.id == self.asked && self.flight.is_some() {
                    let (reply, anchor) = a.settle(step);
                    out.take = self.settle(reply, step, version, now);
                    if out.take {
                        out.anchor = anchor
                    }
                }
            }
        }
        out.id = self.asked;
        out.asking = self.flight.is_some();
        out
    }

    fn settle(&mut self, r: Reply, step: i32, version: i64, now: f64) -> bool {
        let Some(flight) = self.flight.take() else { return false };
        step == self.step && version == self.version && self.reply(r, flight.from, now)
    }
    fn accurate(&self, acc: f64) -> bool {
        acc > 0. && acc <= if self.under { 15. } else { 60. }
    }

    fn ready(&self, now: f64, p: Point) -> bool {
        match self.wait {
            None => true,
            Some(Wait::Taken(t)) => now - t >= 10_000.,
            Some(Wait::Down(t)) => now - t >= 30_000.,
            Some(Wait::Refused(t, from)) => now - t >= 20_000. || (now - t >= 5000. && metres(from, p) >= 30.),
        }
    }

    fn fix(&mut self, f: Fix, now: f64, out: &mut Decision) {
        self.under = f.under;
        let at_end = f.end_m <= 30.;
        if at_end || now - f.at > 20_000. {
            self.candidate = None;
            self.off_since = None;
            // Losing GPS ends confirmation, but the outstanding request can still fail.
            if at_end {
                self.flight = None;
            }
            return;
        }
        let ready = self.ready(now, f.p);
        if self.accurate(f.acc) {
            if f.d <= f.acc.max(15.) {
                self.last_on = Some((f.at, f.km));
                self.candidate = None;
                self.off_since = None;
                self.flight = None;
                return;
            }
            if f.fresh && f.d > enter(f.acc) {
                self.off_since.get_or_insert(now);
                if let Some(km) = self.confirm(&f) {
                    if ready && self.flight.is_none() {
                        self.asked = ticket();
                        self.flight = Some(Flight { at: now, from: f.p });
                        self.candidate = None;
                        out.from_km = Some(km);
                    }
                }
            }
        }
        out.hold = !f.off
            && match &self.flight {
                Some(a) => now - a.at < 10_000.,
                None => {
                    self.candidate.is_some()
                        && self.off_since.is_some_and(|t| now - t < 15_000.)
                        && (ready || matches!(self.wait, Some(Wait::Taken(_))))
                }
            };
    }

    fn confirm(&mut self, f: &Fix) -> Option<f64> {
        let coarse = f.acc > 30.;
        let gap = if coarse { 15_000. } else { 10_000. };
        if self.candidate.as_ref().is_some_and(|c| f.at - c.last > gap) {
            self.candidate = None;
        }
        let c = self.candidate.get_or_insert_with(|| Candidate {
            n: 0,
            first: f.at,
            p: f.p,
            d: f.d,
            last: f.at,
            far: 0,
            far_at: f.at,
            from_km: self
                .last_on
                .filter(|&(at, km)| (0.0..60_000.0).contains(&(f.at - at)) && km <= f.km)
                .map_or(f.km, |(_, km)| km),
        });
        if c.n > 0 && f.at <= c.last {
            return None;
        }
        c.n += 1;
        c.last = f.at;
        if f.d > f.tol {
            if c.far == 0 {
                c.far_at = f.at;
            }
            c.far += 1;
        } else {
            c.far = 0;
        }
        let far_ms = f.at - c.far_at;
        let ms = f.at - c.first;
        let sure = if coarse {
            c.far >= 3 && far_ms >= 5000.
                || c.n >= 5 && ms >= 8000. && metres(c.p, f.p) >= (0.6 * f.acc).max(25.) && f.d >= c.d - 5.
        } else {
            c.far >= 2 && far_ms >= 2000. || c.n >= 3 && ms >= 3000. && metres(c.p, f.p) >= 10.
        };
        sure.then_some(c.from_km)
    }

    fn reply(&mut self, r: Reply, from: Point, now: f64) -> bool {
        self.wait = Some(match r.result {
            ResultKind::Down => Wait::Down(now),
            ResultKind::Refused => Wait::Refused(now, from),
            ResultKind::Drop => return false,
            ResultKind::Way => {
                let (Some(at), Some(acc), Some(d)) = (r.at, r.acc, r.d) else { return false };
                if now - at >= 20_000. || !self.accurate(acc) || d > enter(acc) {
                    return false;
                }
                // Applying the answer advances the geometry version once in every app.
                self.version += 1;
                self.last_on = r.km.map(|km| (at, km));
                self.candidate = None;
                self.off_since = None;
                Wait::Taken(now)
            }
        });
        matches!(self.wait, Some(Wait::Taken(_)))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    #[derive(Default)]
    struct Walk {
        state: State,
        version: i64,
        /// The numbers of what was asked for. Here they are told and answered as 1, 2, 3.
        ids: Vec<u32>,
    }

    fn fix(at: i32, d: i32) -> Value {
        json!({"fix":{"at":at,"p":[7.,47.],"fresh":true,"acc":10,"d":d,"km":0.2,"tol":45,
            "under":false,"off":false,"endM":80}})
    }

    fn reply(at: i32, result: &str) -> Value {
        let mut a = json!({"id":1,"current":0,"at":at,"acc":10,"refused":result=="refused"});
        if result == "way" {
            a["line"] = json!([[47., 7.], [47.001, 7.]]);
            a["point"] = json!([47., 7.]);
            a["doneKm"] = json!(0.3);
        }
        json!({"answer":a})
    }

    impl Walk {
        fn send(&mut self, now: i32, mut event: Value) -> Value {
            if let Some(n) = event["answer"]["id"].as_u64() {
                event["answer"]["id"] = json!(self.ids[n as usize - 1]);
            }
            let out = self.state.next(0, self.version, f64::from(now), serde_json::from_value(event).unwrap());
            if out.asking && !self.ids.contains(&out.id) {
                self.ids.push(out.id);
            }
            let mut out = json!(out);
            out["id"] = json!(self.ids.iter().position(|id| out["id"] == *id).map(|n| n + 1));
            out
        }

        fn away(&mut self, at: i32) -> Value {
            self.send(at, fix(at, 80))
        }

        fn asking() -> Self {
            let mut w = Self::default();
            assert_eq!(w.away(0)["hold"], true);
            assert_eq!(w.away(2000)["fromKm"], 0.2);
            w
        }
    }

    #[test]
    fn losing_position_still_records_a_refusal_but_station_routing_invalidates_the_ticket() {
        let mut w = Walk::asking();
        assert_eq!(w.send(3000, json!({"idle":{"reset":false}}))["asking"], true);
        w.send(4000, json!({"answer":{"id":1,"refused":true}}));
        w.away(5000);
        assert_eq!(w.away(7000)["asking"], false);
        let mut w = Walk::asking();
        assert_eq!(w.send(3000, json!({"idle":{"reset":true}}))["asking"], false);
        w.away(4000);
        assert_eq!(w.away(6000)["id"], 2);
        let stale = w.send(6100, reply(6100, "way"));
        assert_eq!(stale["asking"], true);
        assert_eq!(stale["take"], false);
    }

    #[test]
    fn a_superseded_way_is_not_taken_but_a_failure_still_counts() {
        let superseded = |at, result| {
            let mut r = reply(at, result);
            r["answer"]["superseded"] = json!(true);
            r
        };
        assert_eq!(Walk::asking().send(4000, superseded(4000, "way"))["take"], false);
        let mut w = Walk::asking();
        w.send(4000, superseded(4000, "down"));
        w.away(8000);
        assert_eq!(w.away(10_000)["asking"], false);
        w.away(34_000);
        assert_eq!(w.away(36_000)["asking"], true);
    }

    #[test]
    fn projects_latest_position_onto_the_returned_line_after_the_walked_prefix() {
        let mut w = Walk::asking();
        let mut r = reply(3000, "way");
        r["answer"]["point"] = json!([47.0005, 7.0001]);
        let out = w.send(3000, r);
        assert_eq!(out["take"], true);
        let anchor = &out["anchor"];
        assert!((anchor["kmIn"].as_f64().unwrap() - 0.3556).abs() < 0.0001);
    }

    #[test]
    fn noise_and_duplicate_fixes_do_not_confirm() {
        let mut w = Walk::default();
        w.away(0);
        let mut on = fix(1000, 15);
        on["fix"]["km"] = json!(0.1);
        assert_eq!(w.send(1000, on)["hold"], false);
        for t in [2000, 2000, 5000] {
            let mut f = fix(t, 40);
            if t == 5000 {
                f["fix"]["p"] = json!([7., 47.0002]);
            }
            assert_eq!(w.send(t, f)["asking"], false);
        }
        let mut f = fix(6000, 40);
        f["fix"]["p"] = json!([7., 47.0002]);
        assert_eq!(w.send(6000, f)["fromKm"], 0.1);
    }

    #[test]
    fn failures_wait_from_the_reply_even_when_gps_deteriorates() {
        for (result, wait) in [("down", 30_000), ("refused", 20_000)] {
            for (now, at, acc) in [(3000, 3000, 70), (23_000, 2000, 10)] {
                let mut w = Walk::asking();
                let mut f = fix(at, 80);
                f["fix"]["acc"] = json!(acc);
                assert_eq!(w.send(now, f)["asking"], true);
                let mut r = reply(at, result);
                r["answer"]["acc"] = json!(acc);
                assert_eq!(w.send(now, r)["asking"], false);
                for t in [1000, 3000, wait - 3000, wait - 1, wait] {
                    assert_eq!(w.away(now + t)["asking"], t == wait, "{result} acc={acc} t={t}");
                }
            }
        }
    }

    #[test]
    fn a_cancelled_failure_cannot_delay_a_new_request() {
        let mut w = Walk::asking();
        w.send(2500, fix(2500, 0));
        w.send(3000, reply(3000, "down"));
        w.away(4000);
        assert_eq!(w.away(6000)["id"], 2);
        assert_eq!(w.send(6100, reply(6100, "down"))["asking"], true);
        w.version += 1;
        let mut r = reply(6500, "refused");
        r["answer"]["id"] = json!(2);
        assert_eq!(w.send(6500, r)["asking"], false);
        w.away(7000);
        assert_eq!(w.away(9000)["id"], 3);
    }

    #[test]
    fn offline_keeps_the_way_and_retries_at_thirty_seconds() {
        let mut w = Walk::asking();
        assert_eq!(w.send(2000, reply(2000, "down"))["take"], false);
        for t in [4000, 6000, 16000, 26000, 31999] {
            let a = w.away(t);
            assert_eq!(a["asking"], false);
            assert_eq!(a["hold"], false);
        }
        assert_eq!(w.away(32000)["asking"], true);
    }

    #[test]
    fn stale_version_and_earlier_flight_cannot_replace_a_walk() {
        let mut w = Walk::asking();
        w.version += 1;
        assert_eq!(w.send(2100, reply(2100, "way"))["take"], false);
        assert_eq!(w.away(3000)["asking"], false);
        assert_eq!(w.away(5000)["id"], 2);
        let late = w.send(5001, reply(5001, "way"));
        assert_eq!(late["take"], false);
        assert_eq!(late["asking"], true);
        assert_eq!(w.send(6000, fix(6000, 5))["asking"], false);
        let mut r = reply(6000, "way");
        r["answer"]["id"] = json!(2);
        assert_eq!(w.send(6000, r)["take"], false);
    }

    #[test]
    fn underground_and_coarse_accuracy() {
        let mut w = Walk::default();
        for t in [0, 2000, 5000, 8000] {
            let mut f = fix(t, 80);
            f["fix"]["under"] = json!(true);
            f["fix"]["acc"] = json!(16);
            assert_eq!(w.send(t, f)["hold"], false);
        }
        for t in [9000, 11000] {
            let mut f = fix(t, 80);
            f["fix"]["under"] = json!(true);
            f["fix"]["acc"] = json!(15);
            assert_eq!(w.send(t, f)["asking"], t == 11000);
        }
        let mut r = reply(12000, "way");
        r["answer"]["acc"] = json!(16);
        assert_eq!(w.send(12000, r)["take"], false);

        for (distance, moves, asks) in [(67, true, false), (68, false, false), (68, true, true)] {
            let mut w = Walk::default();
            for t in [0, 2000, 4000, 6000, 8000] {
                let mut f = fix(t, if t == 8000 { distance } else { 73 });
                f["fix"]["acc"] = json!(50);
                f["fix"]["tol"] = json!(85);
                if t == 8000 {
                    f["fix"]["p"] = json!([7., if moves { 47.0003 } else { 47.00025 }]);
                }
                assert_eq!(w.send(t, f)["asking"], asks && t == 8000);
            }
        }
    }

    #[test]
    fn gaps_end_confirmation_and_hold_expires_even_on_replayed_fixes() {
        let mut w = Walk::default();
        w.away(0);
        assert_eq!(w.away(10001)["asking"], false);
        assert_eq!(w.send(14999, fix(10001, 80))["hold"], true);
        assert_eq!(w.send(15000, fix(10001, 80))["hold"], false);
        let mut w = Walk::asking();
        assert_eq!(w.send(11999, fix(2000, 80))["hold"], true);
        assert_eq!(w.send(12000, fix(2000, 80))["hold"], false);
        assert_eq!(w.send(22000, reply(2000, "way"))["take"], false);
    }

    #[test]
    fn refusal_retries_after_moving_or_twenty_seconds() {
        for moved in [true, false] {
            let mut w = Walk::asking();
            w.send(2000, reply(2000, "refused"));
            for t in [3000, 6999, 7000, 15000, 21999, 22000] {
                let mut f = fix(t, 80);
                if moved {
                    f["fix"]["p"] = json!([7., 47.0003]);
                }
                let a = w.send(t, f);
                assert_eq!(a["asking"], t >= if moved { 7000 } else { 22000 });
            }
        }
    }

    #[test]
    fn the_last_thirty_metres_need_no_reroute() {
        let mut w = Walk::default();
        w.away(0);
        let mut f = fix(2000, 80);
        f["fix"]["endM"] = json!(30);
        let out = w.send(2000, f);
        assert_eq!(out["asking"], false);
        assert_eq!(out["hold"], false);
    }

    #[test]
    fn a_way_away_from_the_latest_fix_is_dropped_without_backoff() {
        let mut w = Walk::asking();
        let mut r = reply(3000, "way");
        r["answer"]["point"] = json!([47., 7.001]);
        assert_eq!(w.send(3000, r)["take"], false);
        w.away(4000);
        let mut f = fix(6000, 80);
        f["fix"]["off"] = json!(true);
        let out = w.send(6000, f);
        assert_eq!(out["asking"], true);
        assert_eq!(out["hold"], false);
    }

    #[test]
    fn taken_path_keeps_its_cooldown_and_new_anchor() {
        let mut w = Walk::asking();
        assert_eq!(w.send(2000, reply(2000, "way"))["take"], true);
        w.version += 1;
        for t in [4000, 6000, 11999, 12000] {
            let mut f = fix(t, 80);
            f["fix"]["km"] = json!(0.4);
            let a = w.send(t, f);
            assert_eq!(a["asking"], t == 12000);
            if t == 12000 {
                assert_eq!(a["fromKm"], 0.3);
            }
        }
    }
}
