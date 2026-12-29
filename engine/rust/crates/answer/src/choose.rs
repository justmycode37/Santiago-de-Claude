//! Which of the journeys found are shown, in what order, and which one first (`Choose` in the schema).

use crate::plan::restore::Wanted;
use crate::{pb, said, wire};

/// A change is worth arriving this much later.
const CHANGE_S: i64 = 180;
/// So many journeys may be on the list already (each is compared with each).
const MOST_SHOWN: usize = 1000;

struct Found {
    journey: pb::Journey,
    offer: pb::Offer,
    rides: String,
    missed: bool,
}

fn rides(j: &pb::Journey) -> impl Iterator<Item = &pb::RideLeg> {
    j.legs.iter().filter_map(|l| match &l.kind {
        Some(pb::leg::Kind::Ride(r)) => Some(r),
        _ => None,
    })
}
pub(crate) fn rides_of(j: &pb::Journey) -> String {
    let seq = |c: &Option<pb::StopCall>| c.as_ref().map_or(0, |c| c.seq);
    rides(j)
        .map(|r| format!("{}|{}|{}|{}", r.trip_id, r.service_date, seq(&r.from), seq(&r.to)))
        .collect::<Vec<_>>()
        .join(" ")
}
fn has_alert(j: &pb::Journey, kind: pb::AlertKind) -> bool {
    j.alerts.iter().any(|a| a.kind() == kind)
}

impl Found {
    fn new(journey: pb::Journey) -> Found {
        let rides_key = rides_of(&journey);
        let long_walk = journey.alerts.iter().any(|a| {
            a.kind() == pb::AlertKind::LongWalk
                && a.leg
                    .and_then(|l| journey.legs.get(l as usize))
                    .is_some_and(|l| matches!(l.kind, Some(pb::leg::Kind::Walk(_))))
        });
        let offer = pb::Offer {
            id: journey.id.clone(),
            rides: rides_hash(&rides_key),
            dep: journey.dep,
            arr: journey.arr,
            transfers: journey.transfers,
            cancelled: rides(&journey).any(|r| r.cancelled),
            long_walk,
            outside_ms: 0,
        };
        Found { missed: said::missed(&journey), journey, offer, rides: rides_key }
    }
    fn is_sound(&self) -> bool {
        !self.offer.cancelled && !self.missed
    }
}

fn rides_hash(rides: &str) -> String {
    if rides.is_empty() {
        return String::new();
    }
    format!(
        "{:x}",
        rides.bytes().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ u64::from(b)).wrapping_mul(0x100_0000_01b3))
    )
}

fn cheapest<'a>(js: impl Iterator<Item = &'a Found>, arrive_by: bool) -> Option<&'a Found> {
    js.min_by_key(|f| {
        (if arrive_by { -i64::from(f.offer.dep) } else { i64::from(f.offer.arr) })
            + i64::from(f.offer.transfers) * CHANGE_S
    })
}
fn find<'a>(js: &'a [Found], want: &Wanted, arrive_by: bool) -> Option<&'a Found> {
    let rides = want.all.as_ref()?;
    cheapest(js.iter().filter(|f| f.rides == *rides), arrive_by)
}

fn quickest<'a>(js: &'a [Found], walk: Option<&'a Found>, arrive_by: bool, longest_walk_s: f32) -> Option<&'a Found> {
    let Some(best) = cheapest(js.iter().filter(|f| !f.offer.cancelled), arrive_by) else {
        return walk.or_else(|| cheapest(js.iter(), arrive_by));
    };
    let walks = |w: &&Found| {
        (if arrive_by { w.offer.dep >= best.offer.dep } else { w.offer.arr <= best.offer.arr })
            && (w.journey.duration_s as f32 <= longest_walk_s || best.offer.long_walk)
    };
    Some(walk.filter(walks).unwrap_or(best))
}

fn beats(b: &pb::Offer, a: &pb::Offer) -> bool {
    !b.cancelled
        && (a.long_walk || !b.long_walk)
        && b.dep >= a.dep
        && b.arr <= a.arr
        && b.transfers <= a.transfers
        && (b.dep, b.arr, b.transfers) != (a.dep, a.arr, a.transfers)
}

fn list(all: Vec<pb::Offer>, keep: &[Option<&str>]) -> Vec<pb::Offer> {
    let beaten: Vec<bool> = all.iter().map(|a| !a.cancelled && all.iter().any(|b| beats(b, a))).collect();
    let (mut shown, mut kept) = (Vec::new(), Vec::new());
    for (o, beaten) in all.into_iter().zip(beaten) {
        if !beaten {
            shown.push(o);
        } else if keep.contains(&Some(o.id.as_str())) {
            kept.push(o);
        }
    }
    shown.append(&mut kept);
    shown.sort_by_key(|o| o.dep);
    shown
}

pub fn refused(req: &pb::PlanRequest) -> Option<String> {
    let n = req.choose.as_ref()?.shown.as_ref()?.offers.len();
    (n > MOST_SHOWN).then(|| format!("{n} journeys shown already, at most {MOST_SHOWN}"))
}

pub fn choose(req: &pb::PlanRequest, mut res: pb::PlanResponse, wanted: Option<&Wanted>) -> pb::PlanResponse {
    let Some(ask) = &req.choose else { return res };
    let mut found: Vec<Found> = std::mem::take(&mut res.journeys).into_iter().map(Found::new).collect();
    found.retain(|f| !f.journey.legs.is_empty());
    if found.iter().any(Found::is_sound) {
        let is_wanted = |f: &Found| wanted.is_some_and(|w| w.all.as_ref() == Some(&f.rides));
        found.retain(|f| f.offer.cancelled || !f.missed || is_wanted(f));
    }

    let walk = res.walk_only.take().map(|mut w| {
        if let (true, Some(by), [pb::Leg { kind: Some(pb::leg::Kind::Walk(leg)) }]) =
            (req.arrive_by, req.time, &mut w.legs[..])
        {
            (w.dep, w.arr) = (by.saturating_sub(w.duration_s.max(0) as u32), by);
            (leg.dep, leg.arr) = (w.dep, w.arr);
            if let Some(said) = &mut w.said {
                (said.leave, said.arrive) = (w.dep, w.arr);
            }
        }
        Found::new(w)
    });

    let longest_walk_s = wire::options(req.options.as_ref()).max_walk_min * 60.0;
    let id = |f: Option<&Found>| f.map(|f| f.offer.id.clone());
    let mut choice = if let (Some(pb::plan_request::Start::Onboard(ob)), Some(at)) = (&req.start, ask.after_seq) {
        on_board(&mut found, ob, at);
        let best = id(cheapest(found.iter(), req.arrive_by));
        found.retain(|f| Some(&f.offer.id) == best.as_ref());
        pb::Choice { best, ..Default::default() }
    } else if req.page.is_some() {
        next_page(&mut found, ask, wanted, req.arrive_by)
    } else {
        let first = quickest(&found, walk.as_ref(), req.arrive_by, longest_walk_s);
        let on_foot = ask.wanted.as_ref().is_some_and(|w| w.rides.is_empty());
        let is = if on_foot { walk.as_ref() } else { wanted.and_then(|w| find(&found, w, req.arrive_by)) };
        pb::Choice { best: id(is.or(first)), wanted: id(is), ..Default::default() }
    };
    choice.changes = wanted.map(|w| w.changes.clone()).unwrap_or_default();

    let shown = ask.shown.as_ref().filter(|_| req.page.is_some()).map_or(&[][..], |s| &s.offers[..]);
    let all = shown
        .iter()
        .filter(|o| o.rides.is_empty() || !found.iter().any(|f| f.offer.rides == o.rides))
        .cloned()
        .chain(found.iter().map(|f| f.offer.clone()))
        .collect();
    choice.offers = list(all, &[choice.best.as_deref(), choice.wanted.as_deref()]);
    let mut new: Vec<Option<Found>> = found.into_iter().map(Some).collect();
    res.journeys = choice
        .offers
        .iter()
        .filter_map(|o| new.iter_mut().find(|f| f.as_ref().is_some_and(|f| f.offer.id == o.id))?.take())
        .map(|f| f.journey)
        .collect();
    res.walk_only = walk.map(|w| w.journey);
    res.choice = Some(choice);
    res
}

fn on_board(found: &mut Vec<Found>, ob: &pb::OnboardRef, after_seq: u32) {
    let date = |d: &str| d.replace('-', "");
    found.retain(|f| {
        let stays = match f.journey.legs.first().and_then(|l| l.kind.as_ref()) {
            Some(pb::leg::Kind::Ride(r)) => {
                r.trip_id == ob.trip_id
                    && date(&r.service_date) == date(&ob.service_date)
                    && r.to.as_ref().is_some_and(|c| c.seq > after_seq)
            }
            _ => false,
        };
        stays && f.is_sound() && !has_alert(&f.journey, pb::AlertKind::Cancelled)
    });
}

fn next_page(found: &mut Vec<Found>, ask: &pb::Choose, asked: Option<&Wanted>, arrive_by: bool) -> pb::Choice {
    let none = pb::Choice::default();
    let shown = ask.shown.as_ref().unwrap_or(&none);
    found.retain(|f| !shown.offers.iter().any(|o| o.id == f.offer.id));
    let now = |id: &Option<String>| {
        let old = shown.offers.iter().find(|o| Some(&o.id) == id.as_ref() && !o.rides.is_empty());
        old.and_then(|o| found.iter().find(|f| f.offer.rides == o.rides))
            .map(|f| f.offer.id.clone())
            .or_else(|| id.clone())
    };
    let (mut best, mut wanted) = (now(&shown.best), now(&shown.wanted));
    if let (None, Some(f)) = (&wanted, asked.and_then(|w| find(found, w, arrive_by))) {
        (best, wanted) = (Some(f.offer.id.clone()), Some(f.offer.id.clone()));
    }
    pb::Choice { best, wanted, ..Default::default() }
}

#[cfg(test)]
mod tests {
    use super::*;

    const BY_DAY: &str = "2026-12-28";
    const LONG: Option<pb::AlertKind> = Some(pb::AlertKind::LongWalk);
    const MISSED: Option<pb::AlertKind> = Some(pb::AlertKind::MissedConnection);

    fn walk_leg(dep: u32, dur: u32) -> pb::Leg {
        pb::Leg {
            kind: Some(pb::leg::Kind::Walk(pb::Walk {
                dep,
                arr: dep + dur,
                duration_s: dur as i32,
                ..Default::default()
            })),
        }
    }

    fn j(trips: &str, dep: u32, arr: u32, alert: Option<pb::AlertKind>) -> pb::Journey {
        let n = trips.split(' ').count() as u32;
        let mut legs = vec![walk_leg(dep, 60)];
        legs.extend(trips.split(' ').enumerate().map(|(i, t)| {
            let (i, long) = (i as u32, (arr - dep - 60) / n);
            let d = dep + 60 + i * long;
            let a = if i + 1 == n { arr } else { dep + 60 + (i + 1) * long };
            pb::Leg {
                kind: Some(pb::leg::Kind::Ride(pb::RideLeg {
                    trip_id: t.trim_end_matches('!').into(),
                    service_date: BY_DAY.into(),
                    cancelled: t.ends_with('!'),
                    from: Some(pb::StopCall { seq: 1, dep: Some(d), ..Default::default() }),
                    to: Some(pb::StopCall { seq: 9, arr: Some(a), ..Default::default() }),
                    ..Default::default()
                })),
            }
        }));
        pb::Journey {
            id: format!("{dep}-{arr}-{trips}"),
            dep,
            arr,
            duration_s: (arr - dep) as i32,
            transfers: n - 1,
            legs,
            alerts: alert
                .filter(|_| alert != MISSED)
                .into_iter()
                .map(|kind| pb::JourneyAlert { kind: kind as i32, leg: Some(0), ..Default::default() })
                .collect(),
            said: (alert == MISSED).then(|| pb::JourneySaid {
                changes: vec![pb::SaidChange { level: pb::ChangeLevel::Missed as i32, ..Default::default() }],
                ..Default::default()
            }),
            ..Default::default()
        }
    }
    fn walk(dep: u32, secs: u32) -> pb::Journey {
        pb::Journey {
            id: "walk".into(),
            dep,
            arr: dep + secs,
            duration_s: secs as i32,
            legs: vec![walk_leg(dep, secs)],
            ..Default::default()
        }
    }
    fn ask(choose: pb::Choose) -> pb::PlanRequest {
        pb::PlanRequest {
            start: Some(pb::plan_request::Start::From(pb::PlaceRef::default())),
            choose: Some(choose),
            ..Default::default()
        }
    }
    fn wanted(w: &pb::Wanted) -> Wanted {
        Wanted { all: Some(w.rides.clone()).filter(|r| !r.is_empty()), ..Default::default() }
    }
    fn answer(
        req: &pb::PlanRequest,
        journeys: Vec<pb::Journey>,
        walk_only: Option<pb::Journey>,
    ) -> (Vec<String>, String, String, pb::PlanResponse) {
        let wanted = req.choose.as_ref().and_then(|c| c.wanted.as_ref()).map(wanted);
        let res = choose(req, pb::PlanResponse { journeys, walk_only, ..Default::default() }, wanted.as_ref());
        let c = res.choice.clone().unwrap();
        let name = |id: &str| id.rsplit('-').next().unwrap_or("").to_string();
        (
            c.offers.iter().map(|o| name(&o.id)).collect(),
            name(&c.best.unwrap_or_default()),
            name(&c.wanted.unwrap_or_default()),
            res,
        )
    }
    fn check(
        req: &pb::PlanRequest,
        journeys: Vec<pb::Journey>,
        walk_only: Option<pb::Journey>,
        list: &[&str],
        best: &str,
    ) {
        let (got, got_best, _, res) = answer(req, journeys, walk_only);
        assert_eq!((got.iter().map(String::as_str).collect::<Vec<_>>(), got_best.as_str()), (list.to_vec(), best));
        assert_eq!(res.journeys.len(), list.len());
        assert!(res.journeys.iter().zip(&res.choice.unwrap().offers).all(|(j, o)| j.id == o.id));
    }

    #[test]
    fn choose_ranks_walks_wanted_pages_and_onboard() {
        let req = ask(pb::Choose::default());
        check(
            &req,
            vec![j("c", 300, 2000, None), j("a b", 200, 1500, None), j("slow", 100, 2100, None)],
            None,
            &["a b", "c"],
            "a b",
        );
        check(&req, vec![j("a b", 200, 1500, None), j("c", 200, 1679, None)], None, &["a b", "c"], "c");
        check(&req, vec![j("a", 300, 1000, LONG), j("b", 200, 1100, None)], None, &["b", "a"], "a");
        check(
            &req,
            vec![j("a!", 300, 1000, None), j("b", 200, 1100, None), j("c", 250, 1000, MISSED)],
            None,
            &["b", "a!"],
            "b",
        );
        check(&req, vec![j("a", 0, 1000, None)], Some(walk(0, 1000)), &["a"], "walk");
        check(&req, vec![j("a", 0, 1500, None)], Some(walk(0, 1201)), &["a"], "a");
        let by = pb::PlanRequest { time: Some(5000), arrive_by: true, ..req.clone() };
        let on_foot = pb::Journey { said: Some(pb::JourneySaid::default()), ..walk(100, 1200) };
        let (_, best, _, res) = answer(&by, vec![j("a", 3000, 4500, None), j("b", 3500, 4900, None)], Some(on_foot));
        let w = res.walk_only.unwrap();
        assert_eq!((best.as_str(), w.dep, w.arr), ("walk", 3800, 5000));

        let key = |trips: &str| trips.split(' ').map(|t| format!("{t}|{BY_DAY}|1|9")).collect::<Vec<_>>().join(" ");
        let (list, best, found, _) = answer(
            &ask(pb::Choose { wanted: Some(pb::Wanted { rides: key("a c") }), ..Default::default() }),
            vec![j("a b c", 0, 2000, None), j("a c", 0, 1500, None), j("x", 0, 1000, None)],
            Some(walk(0, 3000)),
        );
        assert_eq!((list.join(",").as_str(), best.as_str(), found.as_str()), ("x,a c", "a c", "a c"));
        assert_eq!(rides_hash("a|2026-11-30|1|2"), "708126cbe30f4e74");

        let first = answer(&req, vec![j("a", 100, 1000, None), j("b", 400, 1500, None)], None).3.choice.unwrap();
        let page = |c: pb::Choose| pb::PlanRequest { page: Some("l:1".into()), ..ask(c) };
        let (list, best, _, _) = answer(
            &page(pb::Choose { shown: Some(first), ..Default::default() }),
            vec![j("a", 100, 1100, None), j("d", 450, 1400, None)],
            None,
        );
        assert_eq!((list, best.as_str()), (vec!["a".into(), "d".into()], "a"));
        assert!(refused(&page(pb::Choose {
            shown: Some(pb::Choice { offers: vec![pb::Offer::default(); MOST_SHOWN + 1], ..Default::default() }),
            ..Default::default()
        }))
        .is_some());

        let ob = pb::OnboardRef { trip_id: "a".into(), service_date: "20261228".into(), next_seq: None };
        let mut a = j("a", 0, 1100, None);
        a.legs.remove(0);
        let mut b = j("b", 0, 500, None);
        b.legs.remove(0);
        check(
            &pb::PlanRequest {
                start: Some(pb::plan_request::Start::Onboard(ob)),
                ..ask(pb::Choose { after_seq: Some(8), ..Default::default() })
            },
            vec![b, a],
            None,
            &["a"],
            "a",
        );
    }
}
