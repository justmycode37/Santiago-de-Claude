//! What of a journey is kept while nobody looks at it, also after the app has ended: how it was planned, and what was heard since. `open` shows it again.
use super::pb::{RideLeg, Trip};
use super::raw;
use super::record::{Heard, Record, HEARD, HELD, KNOWN, LEGS, PLAN, RIDES, SAID};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::Deserialize;

/// What of it (`Journey`) is kept. None: it is none to be kept.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Keep {
    journey: String,
    /// `heard`: with what was heard of it. `board`: from where the first ride is boarded, for the way there begins where somebody was. `brief`: for a line in a
    /// list, with no place and no way in it.
    heard: bool,
    #[serde(default)]
    board: bool,
    #[serde(default)]
    brief: bool,
}

/// `Journey`
const DEP: u32 = 2;
const DURATION: u32 = 4;
const ALERTS: u32 = 9;

impl Keep {
    pub(super) fn kept(self) -> Option<String> {
        let record = Record::read(&self.journey).ok()?;
        let has_ids = |r: &RideLeg| !r.trip_id.trim().is_empty() && !r.service_date.trim().is_empty();
        let all = &record.journey.legs;
        if all.is_empty() || !all.iter().all(|l| l.kind.as_ref().is_some_and(|_| l.ride().is_none_or(has_ids))) {
            return None;
        }
        let skip = if self.board { all.iter().position(|l| l.ride().is_some())? } else { 0 };
        let first = all[skip].ride().filter(|_| skip > 0);
        let times = first.map(|r| {
            let (planned, now) = (r.from.as_ref().and_then(|c| c.dep), record.now(r));
            (planned.unwrap_or(record.journey.dep), now.or(planned).unwrap_or(record.journey.dep))
        });
        let mut around = raw::without(&record.around, if self.brief { &[1, 4, 5, 6, 7, ALERTS, 10] } else { &[] });
        let mut plan =
            raw::without(&record.plan, if self.brief { &[1, 4, 5, 6, 7, LEGS, ALERTS, 10] } else { &[LEGS] });
        if let Some((dep, _)) = times {
            for m in [&mut around, &mut plan] {
                let alerts: Vec<_> = raw::of(m, ALERTS).filter_map(|a| rebased(a, &[3], skip)).collect();
                *m = raw::without(m, &[DEP, DURATION, ALERTS]);
                raw::put_number(m, DEP, dep.into());
                raw::put_number(m, DURATION, record.journey.arr.saturating_sub(dep).into());
                alerts.iter().for_each(|a| raw::put(m, ALERTS, a));
            }
        }
        for leg in raw::of(&record.plan, LEGS).skip(skip) {
            raw::put(&mut plan, LEGS, if self.brief { brief(leg) } else { leg.into() });
        }
        let mut known = if self.brief { vec![] } else { record.beside.clone() };
        raw::put(&mut known, PLAN, plan);
        for h in record.heard.iter().filter(|_| self.heard) {
            raw::put(&mut known, HEARD, Heard { words: self.part(h, &all[skip..]), ..h.clone() }.write());
        }
        if let Some(said) = &record.said {
            raw::put(&mut around, SAID, times.map_or_else(|| said.clone(), |(_, now)| said_from(said, now, skip)));
        }
        if let Some(held) = &record.held {
            let mut out = raw::without(held, &[1]);
            raw::of(held, 1).skip(skip).for_each(|l| raw::put(&mut out, 1, l));
            raw::put(&mut around, HELD, out);
        }
        raw::put(&mut around, KNOWN, known);
        Some(STANDARD.encode(around))
    }
    /// What of a trip says something of these legs: its calls from where they board to the one after they get off. Its way is the plan's too, unless it makes a stop
    /// that the plan has not.
    fn part(&self, h: &Heard, legs: &[super::pb::Leg]) -> Vec<u8> {
        let Trip { calls, path_at, straight_hops, .. } = &h.trip;
        let mut out = raw::without(&h.words, &[6, 7, 8, 9, 10, 15]);
        let on: Vec<_> = legs.iter().filter_map(|l| l.ride()).filter(|r| r.key() == h.trip.key()).collect();
        let at = |seq: Option<u32>| calls.iter().position(|c| Some(c.seq) == seq);
        let ends = on.iter().filter_map(|r| {
            at(r.from.as_ref().map(|c| c.seq)).zip(at(r.to.as_ref().map(|c| c.seq))).filter(|(a, b)| a <= b)
        });
        let Some((a, b)) = ends.reduce(|x, y| (x.0.min(y.0), x.1.max(y.1))) else {
            raw::of(&h.words, 6).for_each(|c| raw::put(&mut out, 6, c));
            return out;
        };
        let end = (b + 2).min(calls.len());
        raw::of(&h.words, 6).take(end).skip(a).for_each(|c| raw::put(&mut out, 6, c));
        let is_planned =
            |seq: u32| on.iter().any(|r| r.path_at.len() == r.calls().count() && r.calls().any(|c| c.seq == seq));
        if !self.brief && path_at.len() == calls.len() && calls[a..=b].iter().any(|c| !c.skipped && !is_planned(c.seq))
        {
            raw::put(&mut out, 8, &h.trip.path);
            raw::put_packed(&mut out, 9, &path_at[a..end].iter().map(|&k| k as usize).collect::<Vec<_>>());
            let hops: Vec<_> = straight_hops.iter().filter_map(|&k| (k as usize).checked_sub(a)).collect();
            raw::put_packed(&mut out, 10, &hops);
        }
        out
    }
}
/// A leg with its times and numbers alone.
fn brief(leg: &[u8]) -> Vec<u8> {
    if let Some(ride) = raw::of(leg, 1).last() {
        return raw::message(1, &raw::without(ride, &[9, 10, 11, 12]));
    }
    let walk = raw::of(leg, 2).last().unwrap_or_default();
    let mut out = raw::without(walk, &(1..=30).filter(|t| ![1, 4, 5, 6, 7].contains(t)).collect::<Vec<_>>());
    // (some steps along the platform have none)
    if raw::of(walk, 24).next().is_some() {
        raw::put(&mut out, 24, []);
    }
    raw::message(2, &out)
}
/// A message with so much less in these fields, which number the legs. None: it is of a leg that is gone.
fn rebased(message: &[u8], tags: &[u32], skip: usize) -> Option<Vec<u8>> {
    let mut out = raw::without(message, tags);
    for &tag in tags {
        if let Some(n) = raw::of(message, tag).last() {
            raw::put_number(&mut out, tag, raw::number(n).checked_sub(skip as u64)?);
        }
    }
    Some(out)
}
/// What is said (`JourneySaid`) from where the first ride is boarded at this time, without so many legs before it.
fn said_from(said: &[u8], dep: u32, skip: usize) -> Vec<u8> {
    let mut out = raw::without(said, &[1, 2, RIDES, 8]);
    raw::put_number(&mut out, 1, dep.into());
    raw::of(said, RIDES).filter_map(|r| rebased(r, &[1, 2], skip)).for_each(|r| raw::put(&mut out, RIDES, r));
    out
}
impl Record {
    /// When that ride leaves, by what was heard last.
    fn now(&self, r: &RideLeg) -> Option<u32> {
        let from = r.from.as_ref()?.seq;
        self.of_trip(&r.key())?.trip.calls.iter().find(|c| c.seq == from)?.dep
    }
}
#[cfg(test)]
mod tests {
    use super::super::laid_tests::{heard, kept, second, told, trip, words};
    use super::*;
    use crate::timeline::{pb::*, tests::ask};
    use prost::Message;
    use serde_json::{json, Value};

    fn keep(journey: &Value, how: Value) -> Value {
        let mut q = json!({"journey":journey,"heard":true});
        q.as_object_mut().unwrap().extend(how.as_object().unwrap().clone());
        ask(json!({ "keep": q }))
    }
    fn bytes(words: &Value) -> Vec<u8> {
        STANDARD.decode(words.as_str().unwrap()).unwrap()
    }
    fn open(words: &Value) -> Journey {
        let shown = ask(json!({"open":{"journey":words}}));
        let now = if shown["journey"].is_null() { words } else { &shown["journey"] };
        Journey::decode(&*bytes(now)).unwrap()
    }
    fn whole(said: &Said) -> (Journey, Value) {
        let j = trip();
        let mut q = told(&j);
        let late = heard(j.legs[1].ride().unwrap(), |t| {
            t.calls[0].dep = t.calls[0].dep.map(|t| t + 60);
            t.calls.insert(0, StopCall { seq: 900, ..Default::default() });
        });
        (q["said"], q["heard"]) = (json!(words(said)), json!([late, second(|_| ())]));
        let words = kept(q)["journey"].take();
        (j, words)
    }
    fn asked(words: &Value) -> Value {
        ask(json!({"ask":{"journeys":[words],"now":1000,"whole":true}}))["requests"].take()
    }

    #[test]
    fn what_is_kept_is_shown_and_asked_for_as_before() {
        let (_, all) = whole(&Said { leave: 1000, ..Default::default() });
        let less = keep(&all, json!({}));
        assert!(bytes(&less).len() < bytes(&all).len());
        assert_eq!((open(&less), asked(&less)), (open(&all), asked(&all)));
        assert_eq!(keep(&less, json!({})), less);
        let plan = keep(&all, json!({"heard":false}));
        assert_eq!(open(&plan).legs, trip().legs);
        assert!(keep(&json!(STANDARD.encode(Journey::default().encode_to_vec())), json!({})).is_null());
    }

    /// Nobody is to read there where somebody was.
    #[test]
    fn a_line_in_a_list_has_no_place_and_no_way() {
        let (j, all) = whole(&Said { leave: 1000, ..Default::default() });
        let brief = keep(&all, json!({"brief":true}));
        let now = open(&brief);
        assert_eq!(asked(&brief), asked(&all));
        for (a, b) in now.legs.iter().zip(&open(&all).legs) {
            match (&a.kind, &b.kind) {
                (Some(Kind::Ride(a)), Some(Kind::Ride(b))) => {
                    assert!(a.path.is_empty() && a.path_at.is_empty());
                    assert_eq!(a.calls().collect::<Vec<_>>(), b.calls().collect::<Vec<_>>());
                }
                (Some(Kind::Walk(a)), Some(Kind::Walk(b))) => {
                    assert!(a.from.is_none() && a.to.is_none() && a.geometry.is_empty());
                    assert_eq!(
                        (a.kind, a.dep, a.duration_s, a.distance_m),
                        (b.kind, b.dep, b.duration_s, b.distance_m)
                    );
                }
                _ => panic!("another leg"),
            }
        }
        assert_eq!(now.legs.len(), j.legs.len());
    }

    #[test]
    fn from_the_stop_it_begins_with_the_first_ride() {
        let ride = |first_leg| SaidRide { first_leg, ..Default::default() };
        let (j, all) = whole(&Said { leave: 900, rides: vec![ride(1), ride(3)], ..Default::default() });
        let (dep, less) =
            (j.legs[1].ride().unwrap().from.as_ref().unwrap().dep.unwrap(), keep(&all, json!({"board":true})));
        let now = open(&less);
        assert_eq!((now.legs.len(), now.dep), (j.legs.len() - 1, dep));
        assert!(now.legs[0].ride().is_some());
        let said = raw::of(&bytes(&less), SAID).last().unwrap().to_vec();
        let said = Said::decode(&*said).unwrap();
        assert_eq!((said.leave, said.rides), (dep + 60, vec![ride(0), ride(2)]), "as late as it is");
        assert_eq!(keep(&less, json!({"board":true})), less);
    }
}
