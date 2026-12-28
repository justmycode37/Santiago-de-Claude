//! Which of the journeys found are shown, in what order, and which one first: the same for every app (`Choose` in the schema). docs/journeys.md.

use crate::outside::{outside, Outside};
use crate::{pb, said, wire};

/// Less outside: what a second outside is worth in seconds of arriving later, and how much later than the quickest may be at all.
const WORTH: f64 = 2.0;
const LATER_S: i64 = 600;
/// ... how much longer outside a journey may be that beats another, and how the second search differs from the first.
const OUTSIDE_SLACK_MS: u32 = 30_000;
const CLOSER_WALK_MIN: f32 = 8.0;
const CLOSER_MARGIN_S: i32 = 120;
/// A change is worth arriving this much later.
const CHANGE_S: i64 = 180;

/// So many journeys may be on the list already (each is compared with each): dozens of pages.
const MOST_SHOWN: usize = 1000;

/// A journey found, with what is asked about it.
struct Found {
    journey: pb::Journey,
    offer: pb::Offer,
    rides: String,
    missed: bool,
    outside: Outside,
}

fn rides(j: &pb::Journey) -> impl Iterator<Item = &pb::RideLeg> {
    j.legs.iter().filter_map(|l| match &l.kind {
        Some(pb::leg::Kind::Ride(r)) => Some(r),
        _ => None,
    })
}
fn rides_of(j: &pb::Journey) -> String {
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
    fn new(mut journey: pb::Journey) -> Found {
        let (outside, rides_key) = (outside(&journey), rides_of(&journey));
        journey.outside = Some(pb::Outside { secs: outside.secs, waits: outside.waits.clone() });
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
            outside_ms: outside.cost_ms(),
        };
        Found { missed: said::missed(&journey), journey, offer, rides: rides_key, outside }
    }
    fn is_sound(&self) -> bool {
        !self.offer.cancelled && !self.missed
    }
}

/// The rides, short, for `Offer`.
fn rides_hash(rides: &str) -> String {
    if rides.is_empty() {
        return String::new();
    }
    format!(
        "{:x}",
        rides.bytes().fold(0xcbf2_9ce4_8422_2325u64, |h, b| (h ^ u64::from(b)).wrapping_mul(0x100_0000_01b3))
    )
}
/// The hash a link has in place of the rides (`ridesKey()` in apps/web/src/shared-journey.ts).
fn link_hash(rides: &str) -> String {
    if rides.is_empty() {
        return String::new();
    }
    let mut h = rides.encode_utf16().fold(0x811c_9dc5_u32, |h, c| (h ^ u32::from(c)).wrapping_mul(0x0100_0193));
    let mut out = Vec::new();
    loop {
        out.push(char::from_digit(h % 36, 36).unwrap_or('0'));
        h /= 36;
        if h == 0 {
            return out.iter().rev().collect();
        }
    }
}
fn same_rides(rides: &str, wanted: &str) -> bool {
    if wanted.contains('|') {
        rides == wanted
    } else {
        link_hash(rides) == wanted
    }
}
/// Rides all of `wanted`, in that order, whatever else.
fn makes_rides(rides: &str, wanted: &str) -> bool {
    if same_rides(rides, wanted) {
        return true;
    }
    let mut have = rides.split(' ');
    wanted.contains('|') && wanted.split(' ').all(|w| have.any(|r| r == w))
}

fn cheapest<'a>(js: impl Iterator<Item = &'a Found>, arrive_by: bool) -> Option<&'a Found> {
    js.min_by_key(|f| {
        (if arrive_by { -i64::from(f.offer.dep) } else { i64::from(f.offer.arr) })
            + i64::from(f.offer.transfers) * CHANGE_S
    })
}
fn find<'a>(js: &'a [Found], want: &pb::Wanted, arrive_by: bool) -> Option<&'a Found> {
    let by = |is: &dyn Fn(&str) -> bool| cheapest(js.iter().filter(|f| is(&f.rides)), arrive_by);
    by(&|r| same_rides(r, &want.rides))
        .or_else(|| by(&|r| makes_rides(r, &want.rides)))
        .or_else(|| want.core.as_deref().filter(|c| !c.is_empty()).and_then(|c| by(&|r| makes_rides(r, c))))
}

/// The quickest that runs, or the walk if it gets there no later and is not too long (or that journey's own walks are).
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

fn least_outside<'a>(js: &'a [Found], quickest: &'a Found, arrive_by: bool) -> &'a Found {
    let (q_dep, q_arr) = (i64::from(quickest.offer.dep), i64::from(quickest.offer.arr));
    let (mut best, mut best_cost) = (quickest, f64::INFINITY);
    for f in js.iter().filter(|f| f.is_sound()) {
        let (dep, arr) = (i64::from(f.offer.dep), i64::from(f.offer.arr));
        if if arrive_by { dep < q_dep - LATER_S } else { arr > q_arr + LATER_S } {
            continue;
        }
        let time = if arrive_by { -dep } else { arr + (q_dep - dep).max(0) };
        let cost = time as f64 + f.outside.risk + WORTH * (f.outside.cost + f.outside.risk_cost);
        if cost < best_cost - 1e-6 {
            (best, best_cost) = (f, cost);
        }
    }
    best
}

fn allowed(j: &pb::Journey, req: &pb::PlanRequest, c: &pb::Choose, max_s: f32) -> bool {
    if c.window_s > 0 {
        let Some(t) = req.time else { return false };
        let offset = if req.arrive_by { t.checked_sub(j.arr) } else { j.dep.checked_sub(t) };
        if offset.is_none_or(|s| s > c.window_s) {
            return false;
        }
    }
    !c.strict_walk
        || j.legs.iter().all(|l| match &l.kind {
            Some(pb::leg::Kind::Walk(w)) => w.duration_s as f32 <= max_s,
            _ => true,
        })
}

// The street router uses individual slopes. Compare the climbs of whole journeys too,
// giving more weight to a climb concentrated in a short walk.
fn hill_cost(j: &pb::Journey) -> f64 {
    j.legs
        .iter()
        .map(|l| match &l.kind {
            Some(pb::leg::Kind::Walk(w)) => {
                let up = f64::from(w.climb_m);
                let grade = up / f64::from(w.distance_m.max(1));
                up * (4.0 + 40.0 * grade.min(0.2))
            }
            _ => 0.0,
        })
        .sum()
}

fn recommend<'a>(found: &'a [Found], walk: Option<&'a Found>, c: &pb::Choose, arrive: bool) -> Option<&'a Found> {
    let time = |f: &Found| {
        if c.window_s > 0 {
            i64::from(f.journey.duration_s)
        } else if arrive {
            -i64::from(f.offer.dep)
        } else {
            i64::from(f.offer.arr)
        }
    };
    let candidates = || found.iter().chain(walk).filter(|f| f.is_sound());
    let fast = candidates().map(time).min()?;
    let score = |f: &Found| {
        let mut cost = 0.0;
        let mut count = 0;
        for (active, penalty) in [
            (c.less_walking, f64::from(f.journey.walk_s)),
            (c.flatter, hill_cost(&f.journey)),
            (c.fewer_changes, f64::from(f.offer.transfers) * 240.0),
            (c.less_outside, f.outside.cost + f.outside.risk_cost),
        ] {
            if active {
                cost += penalty;
                count += 1;
            }
        }
        time(f) as f64 + WORTH * cost / f64::from(count.max(1)) + if c.less_outside { f.outside.risk } else { 0.0 }
    };
    candidates().filter(|f| time(f) <= fast + LATER_S).min_by(|a, b| {
        score(a)
            .total_cmp(&score(b))
            .then_with(|| (a.offer.transfers, a.offer.dep).cmp(&(b.offer.transfers, b.offer.dep)))
    })
}

/// `b` is as good as `a` in all and better in something: `a` need not be shown.
fn beats(b: &pb::Offer, a: &pb::Offer, less_outside: bool) -> bool {
    !b.cancelled
        && (a.long_walk || !b.long_walk)
        && b.dep >= a.dep
        && b.arr <= a.arr
        && b.transfers <= a.transfers
        && (b.dep, b.arr, b.transfers) != (a.dep, a.arr, a.transfers)
        && (!less_outside || b.outside_ms <= a.outside_ms.saturating_add(OUTSIDE_SLACK_MS))
}
/// Those not beaten, and `keep` in any case, by departure.
fn list(all: Vec<pb::Offer>, keep: &[Option<&str>], less_outside: bool) -> Vec<pb::Offer> {
    let beaten: Vec<bool> = all.iter().map(|a| !a.cancelled && all.iter().any(|b| beats(b, a, less_outside))).collect();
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

/// What cannot be chosen from, in words.
pub fn refused(req: &pb::PlanRequest) -> Option<String> {
    let n = req.choose.as_ref()?.shown.as_ref()?.offers.len();
    (n > MOST_SHOWN).then(|| format!("{n} journeys shown already, at most {MOST_SHOWN}"))
}

/// Search again for closer stops, sheltered waits or fewer changes, keeping the same time bounds.
pub fn closer(req: &pb::PlanRequest) -> Option<pb::PlanRequest> {
    let first_page = req.page.is_none() && matches!(req.start, Some(pb::plan_request::Start::From(_)));
    let c = req
        .choose
        .as_ref()
        .filter(|c| (c.less_outside || c.less_walking || c.flatter || c.fewer_changes) && !c.as_sent && first_page)?;
    let own = wire::options(req.options.as_ref());
    let options = pb::PlanOptions {
        max_walk_min: Some(if c.less_outside || c.less_walking || c.flatter {
            own.max_walk_min.min(CLOSER_WALK_MIN)
        } else {
            own.max_walk_min
        }),
        transfer_margin_s: Some(own.transfer_margin_s.saturating_add(if c.less_outside { CLOSER_MARGIN_S } else { 0 })),
        max_transfers: if c.fewer_changes {
            Some(u32::from(own.max_transfers.unwrap_or(1).min(1)))
        } else {
            req.options.as_ref().and_then(|o| o.max_transfers)
        },
        ..req.options.clone().unwrap_or_default()
    };
    Some(pb::PlanRequest {
        options: Some(options),
        choose: Some(pb::Choose { window_s: c.window_s, strict_walk: c.strict_walk, ..Default::default() }),
        ..req.clone()
    })
}

/// `res` as the list to show, with what the second search found besides.
pub fn choose(req: &pb::PlanRequest, mut res: pb::PlanResponse, besides: Vec<pb::Journey>) -> pb::PlanResponse {
    let Some(ask) = &req.choose else { return res };
    let longest_walk_s = wire::options(req.options.as_ref()).max_walk_min * 60.0;
    let valid = |j: &pb::Journey| allowed(j, req, ask, longest_walk_s);
    let mut found: Vec<Found> = std::mem::take(&mut res.journeys).into_iter().filter(valid).map(Found::new).collect();
    for f in besides.into_iter().filter(valid).map(Found::new) {
        if !found.iter().any(|g| g.rides == f.rides) {
            found.push(f);
        }
    }
    found.retain(|f| !f.journey.legs.is_empty());
    // (one with a change that is missed is of use only when there is nothing else)
    if found.iter().any(Found::is_sound) {
        found.retain(|f| f.offer.cancelled || !f.missed);
    }

    let walk = res
        .walk_only
        .take()
        .map(|mut w| {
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
        })
        .filter(|f| valid(&f.journey));
    let id = |f: Option<&Found>| f.map(|f| f.offer.id.clone());
    let mut choice = if let (Some(pb::plan_request::Start::Onboard(ob)), Some(at)) = (&req.start, ask.after_seq) {
        on_board(&mut found, ob, at);
        let best = id(cheapest(found.iter(), req.arrive_by));
        found.retain(|f| Some(&f.offer.id) == best.as_ref());
        pb::Choice { ranked: true, offers: Vec::new(), best, wanted: None }
    } else if req.page.is_some() {
        next_page(&mut found, ask, req.arrive_by)
    } else {
        let first = quickest(&found, walk.as_ref(), req.arrive_by, longest_walk_s);
        let wanted = ask.wanted.as_ref().and_then(|w| {
            if w.rides.is_empty() {
                walk.as_ref()
            } else {
                find(&found, w, req.arrive_by)
            }
        });
        let is_walk = |f: &Found| walk.as_ref().is_some_and(|w| std::ptr::eq(w, f));
        let best = match (wanted, first) {
            (None, _)
                if (ask.wanted.is_none() || ask.window_s > 0)
                    && (ask.window_s > 0
                        || ask.less_walking
                        || ask.flatter
                        || ask.fewer_changes
                        || (ask.strict_walk && !ask.less_outside)) =>
            {
                // A disrupted journey can still explain why there is no usable service.
                // Keep it selectable only if there is no sound alternative within the limits.
                recommend(&found, walk.as_ref(), ask, req.arrive_by).or(first)
            }
            (None, Some(f)) if ask.less_outside && ask.wanted.is_none() && !is_walk(f) => {
                Some(least_outside(&found, f, req.arrive_by))
            }
            (wanted, first) => wanted.or(first),
        };
        pb::Choice { ranked: true, offers: Vec::new(), best: id(best), wanted: id(wanted) }
    };

    let shown = ask.shown.as_ref().filter(|_| req.page.is_some()).map_or(&[][..], |s| &s.offers[..]);
    let all = shown
        .iter()
        .filter(|o| o.rides.is_empty() || !found.iter().any(|f| f.offer.rides == o.rides))
        .cloned()
        .chain(found.iter().map(|f| f.offer.clone()))
        .collect();
    // The ordinary dominance rule knows neither walking time nor elevation.
    choice.offers = if ask.less_walking || ask.flatter {
        let mut offers: Vec<pb::Offer> = all;
        offers.sort_by_key(|o| o.dep);
        offers
    } else {
        list(all, &[choice.best.as_deref(), choice.wanted.as_deref()], ask.less_outside)
    };
    if ask.window_s > 0 {
        res.earlier = None;
        res.later = None;
        // Repeated fast services should not crowd out the best alternatives on a longer interval.
        let mut keep = Vec::new();
        let mut include = |cost: fn(&Found) -> f64| {
            if let Some(f) = found.iter().filter(|f| f.is_sound()).min_by(|a, b| {
                cost(a).total_cmp(&cost(b)).then_with(|| a.journey.duration_s.cmp(&b.journey.duration_s))
            }) {
                keep.push(&f.offer.id);
            }
        };
        include(|f| f64::from(f.journey.duration_s));
        if ask.less_walking {
            include(|f| f64::from(f.journey.walk_s));
        }
        if ask.flatter {
            include(|f| hill_cost(&f.journey));
        }
        if ask.fewer_changes {
            include(|f| f64::from(f.offer.transfers));
        }
        if ask.less_outside {
            include(|f| f.outside.cost);
        }
        choice.offers.sort_by_key(|o| {
            (Some(&o.id) != choice.best.as_ref(), o.cancelled, !keep.contains(&&o.id), o.arr.saturating_sub(o.dep))
        });
        choice.offers.truncate(12);
    }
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

/// Only those that go on in the vehicle you are in, past the call you are at.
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

/// The new journeys of a further page: leaves in `found` those not on the list yet, and says which are the best and the wanted one now.
fn next_page(found: &mut Vec<Found>, ask: &pb::Choose, arrive_by: bool) -> pb::Choice {
    let none = pb::Choice::default();
    let shown = ask.shown.as_ref().unwrap_or(&none);
    found.retain(|f| !shown.offers.iter().any(|o| o.id == f.offer.id));
    // The same rides once more: as they are now.
    let now = |id: &Option<String>| {
        let old = shown.offers.iter().find(|o| Some(&o.id) == id.as_ref() && !o.rides.is_empty());
        old.and_then(|o| found.iter().find(|f| f.offer.rides == o.rides))
            .map(|f| f.offer.id.clone())
            .or_else(|| id.clone())
    };
    let (mut best, mut wanted) = (now(&shown.best), now(&shown.wanted));
    if let (None, Some(f)) = (&wanted, ask.wanted.as_ref().and_then(|w| find(found, w, arrive_by))) {
        (best, wanted) = (Some(f.offer.id.clone()), Some(f.offer.id.clone()));
    }
    pb::Choice { ranked: true, offers: Vec::new(), best, wanted }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::outside::tests::{ride, ride_leg, walk_leg};

    const BY_DAY: &str = "2026-12-28";
    const LONG: Option<pb::AlertKind> = Some(pb::AlertKind::LongWalk);
    const MISSED: Option<pb::AlertKind> = Some(pb::AlertKind::MissedConnection);

    /// A walk of a minute, then `trips` one after another.
    fn j(trips: &str, dep: u32, arr: u32, alert: Option<pb::AlertKind>) -> pb::Journey {
        let n = trips.split(' ').count() as u32;
        let mut legs = vec![walk_leg(dep, 60, &[None], &[])];
        legs.extend(trips.split(' ').enumerate().map(|(i, t)| {
            let (i, long) = (i as u32, (arr - dep - 60) / n);
            let mut r = ride(
                "5555:0:1",
                dep + 60 + i * long,
                if i + 1 == n { arr } else { dep + 60 + (i + 1) * long },
                pb::Mode::Tram,
            );
            (r.trip_id, r.service_date) = (t.trim_end_matches('!').into(), BY_DAY.into());
            r.cancelled = t.ends_with('!');
            if let Some(c) = &mut r.from {
                c.seq = 1;
            }
            if let Some(c) = &mut r.to {
                c.seq = 9;
            }
            ride_leg(r)
        }));
        pb::Journey {
            id: format!("{dep}-{arr}-{trips}"),
            dep,
            arr,
            duration_s: (arr - dep) as i32,
            transfers: n - 1,
            legs,
            alerts: alert
                .filter(|_| alert != MISSED) // (that is what is said of its changes)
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
            legs: vec![walk_leg(dep, secs, &[None], &[])],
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
    /// The trips of the list in its order, of the best and of the wanted one.
    fn answer(
        req: &pb::PlanRequest,
        journeys: Vec<pb::Journey>,
        walk_only: Option<pb::Journey>,
    ) -> (Vec<String>, String, String, pb::PlanResponse) {
        let res = choose(req, pb::PlanResponse { journeys, walk_only, ..Default::default() }, Vec::new());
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
        assert!(res.journeys.iter().zip(&res.choice.unwrap().offers).all(|(j, o)| j.id == o.id && j.outside.is_some()));
    }

    #[test]
    fn disruption_only_results_still_have_a_first_row() {
        for (window_s, less_walking) in [(0, false), (0, true), (600, false), (600, true)] {
            let mut req = ask(pb::Choose { strict_walk: true, window_s, less_walking, ..Default::default() });
            req.time = Some(100);
            let cancelled = j("a!", 200, 1000, None);
            let missed = j("b c", 250, 1100, MISSED);
            check(&req, vec![cancelled.clone()], None, &["a!"], "a!");
            check(&req, vec![missed.clone()], None, &["b c"], "b c");
            let running = j("d", 300, 1200, None);
            let (_, best, _, _) = answer(&req, vec![cancelled.clone(), missed, running], None);
            assert_eq!(best, "d");
            check(&req, vec![cancelled], Some(walk(100, 600)), &["a!"], "walk");
            check(&req, vec![], None, &[], "");
        }
    }

    #[test]
    fn window_is_inclusive_and_compares_duration_in_both_directions() {
        let mut req = ask(pb::Choose { window_s: 3600, ..Default::default() });
        req.time = Some(1000);
        let js = vec![
            j("early", 999, 1200, None),
            j("first", 1000, 2000, None),
            j("last", 4600, 5100, None),
            j("late", 4601, 4800, None),
        ];
        check(&req, js, None, &["last", "first"], "last");
        req.arrive_by = true;
        req.time = Some(5600);
        let js = vec![
            j("early", 1000, 1999, None),
            j("first", 1500, 2000, None),
            j("last", 4600, 5600, None),
            j("late", 5400, 5601, None),
        ];
        check(&req, js, None, &["first", "last"], "first");
        let (_, best, _, res) = answer(&req, vec![], Some(walk(100, 400)));
        assert_eq!((best.as_str(), res.walk_only.unwrap().arr), ("walk", 5600));
        assert!(res.choice.unwrap().ranked);
    }

    #[test]
    fn preferences_keep_the_better_walk_and_honour_limits_in_both_searches() {
        let mut req = ask(pb::Choose {
            window_s: 3600,
            strict_walk: true,
            less_walking: true,
            flatter: true,
            ..Default::default()
        });
        req.time = Some(1000);
        req.options = Some(pb::PlanOptions { max_walk_min: Some(10.0), ..Default::default() });
        let trip = |name, dur: u32, secs, climb| {
            let mut t = j(name, 1000, 1000 + dur, None);
            t.walk_s = secs;
            if let Some(pb::leg::Kind::Walk(w)) = &mut t.legs[0].kind {
                w.duration_s = secs;
                w.distance_m = 300;
                w.climb_m = climb;
            }
            t
        };
        let fast = trip("fast", 1000, 500, 30);
        let easy = trip("easy", 1250, 120, 4);
        let late = trip("slow", 1601, 10, 0);
        let over = trip("over", 700, 601, 0);
        let r = choose(
            &req,
            pb::PlanResponse {
                journeys: vec![fast.clone(), late.clone(), over.clone()],
                walk_only: Some(walk(1000, 601)),
                earlier: Some("e:900".into()),
                later: Some("l:9000".into()),
                ..Default::default()
            },
            vec![easy.clone(), over],
        );
        assert_eq!(r.choice.unwrap().best, Some(easy.id.clone()));
        assert_eq!(r.journeys.len(), 3);
        assert!(r.walk_only.is_none() && r.earlier.is_none() && r.later.is_none());
        assert_eq!(answer(&req, vec![fast.clone(), late], None).1, "fast");
        let q = closer(&req).unwrap();
        assert_eq!(q.choose.unwrap().window_s, 3600);
        assert_eq!(q.options.unwrap().max_walk_min, Some(8.0));
        let mut steep = easy.clone();
        if let Some(pb::leg::Kind::Walk(w)) = &mut steep.legs[0].kind {
            w.distance_m = 30;
        }
        assert!(hill_cost(&steep) > hill_cost(&easy));
        req.choose = Some(pb::Choose { fewer_changes: true, window_s: 3600, ..Default::default() });
        assert_eq!(answer(&req, vec![j("a b", 1000, 2050, None), easy], None).1, "easy");
    }

    #[test]
    fn frequent_departures_leave_room_for_a_lower_walking_alternative() {
        let mut req = ask(pb::Choose { window_s: 7200, less_walking: true, ..Default::default() });
        req.time = Some(1000);
        let mut trips = (0..20)
            .map(|i| {
                let mut t = j(&format!("fast{i}"), 1000 + i * 300, 1800 + i * 300, None);
                t.walk_s = 100;
                t
            })
            .collect::<Vec<_>>();
        trips.push(j("closer", 8000, 9200, None));
        let (shown, best, _, _) = answer(&req, trips, None);
        assert_eq!((shown.len(), best.as_str()), (12, "fast0"));
        assert!(shown.iter().any(|id| id == "closer"));
    }

    #[test]
    fn the_list_has_no_journey_another_beats_and_the_quickest_is_first() {
        let req = ask(pb::Choose::default());
        // By departure; a change is worth three minutes; what is beaten in all goes, unless it is as good in one thing.
        check(
            &req,
            vec![j("c", 300, 2000, None), j("a b", 200, 1500, None), j("slow", 100, 2100, None)],
            None,
            &["a b", "c"],
            "a b",
        );
        check(&req, vec![j("a b", 200, 1500, None), j("c", 200, 1680, None)], None, &["a b", "c"], "a b");
        check(&req, vec![j("a b", 200, 1500, None), j("c", 200, 1679, None)], None, &["a b", "c"], "c");
        check(&req, vec![j("a", 200, 1500, None), j("b", 200, 1500, None)], None, &["a", "b"], "a");
        // One with a long walk does not beat one without.
        check(&req, vec![j("a", 300, 1000, LONG), j("b", 200, 1100, None)], None, &["b", "a"], "a");
        // Cancelled: shown, beats nothing, first only if there is nothing else. Missed: only if there is nothing else.
        check(
            &req,
            vec![j("a!", 300, 1000, None), j("b", 200, 1100, None), j("c", 250, 1000, MISSED)],
            None,
            &["b", "a!"],
            "b",
        );
        check(&req, vec![j("a!", 300, 1000, None), j("c", 250, 1000, MISSED)], None, &["c", "a!"], "c");
        let mut first = j("c", 250, 1000, MISSED);
        let said = first.said.as_mut().unwrap();
        said.first = said.changes.pop(); // (from a place on the way to the first ride)
        check(&req, vec![first, j("b", 200, 1100, None)], None, &["b"], "b");
        check(&req, vec![j("a!", 300, 1000, None)], Some(walk(0, 9000)), &["a!"], "walk");
        check(&req, vec![j("a!", 300, 1000, None)], None, &["a!"], "a!");
        check(&req, vec![], None, &[], "");
    }

    #[test]
    fn the_walk_is_first_when_it_is_no_slower_and_not_too_long() {
        let req = ask(pb::Choose::default());
        check(&req, vec![j("a", 0, 1000, None)], Some(walk(0, 1000)), &["a"], "walk");
        check(&req, vec![j("a", 0, 1000, None)], Some(walk(0, 1001)), &["a"], "a");
        check(&req, vec![j("a", 0, 1500, None)], Some(walk(0, 1201)), &["a"], "a");
        check(&req, vec![j("a", 0, 1500, LONG)], Some(walk(0, 1201)), &["a"], "walk");
        // Arriving by a time: it ends then, and the last to leave is best.
        let by = pb::PlanRequest { time: Some(5000), arrive_by: true, ..req };
        let on_foot = pb::Journey { said: Some(pb::JourneySaid::default()), ..walk(100, 1200) };
        let (_, best, _, res) = answer(&by, vec![j("a", 3000, 4500, None), j("b", 3500, 4900, None)], Some(on_foot));
        let w = res.walk_only.unwrap();
        let said = w.said.as_ref().unwrap();
        assert_eq!((said.leave, said.arrive), (w.dep, w.arr));
        assert_eq!((best.as_str(), w.dep, w.arr), ("walk", 3800, 5000));
        check(&by, vec![j("a", 3900, 4500, None), j("b", 3850, 4400, None)], Some(walk(100, 1200)), &["b", "a"], "a");
    }

    #[test]
    fn less_outside_looks_closer_and_weighs_the_time_outside() {
        let less = ask(pb::Choose { less_outside: true, ..Default::default() });
        let long_wait = |mut j: pb::Journey, by: u32| {
            if let Some(pb::leg::Kind::Walk(w)) = &mut j.legs[0].kind {
                w.arr += by;
            }
            if let Some(pb::leg::Kind::Ride(r)) = &mut j.legs[1].kind {
                r.from.as_mut().unwrap().dep = Some(j.dep + 60 + by);
            }
            j
        };
        let (quick, dry, late) =
            (long_wait(j("quick", 0, 1000, None), 600), j("dry", 0, 1500, None), j("late", 0, 1601, None));
        check(&less, vec![quick.clone(), dry.clone()], None, &["quick", "dry"], "dry");
        check(&less, vec![quick.clone(), late], None, &["quick", "late"], "quick");
        check(&ask(pb::Choose::default()), vec![quick.clone(), dry.clone()], None, &["quick"], "quick");
        // A journey asked for again is not replaced by a drier one.
        let mut again = less.clone();
        again.choose.as_mut().unwrap().wanted = Some(pb::Wanted { rides: "gone|2026-12-28|1|9".into(), core: None });
        check(&again, vec![quick.clone(), dry.clone()], None, &["quick", "dry"], "quick");

        let second = closer(&less).unwrap().options.unwrap();
        assert_eq!((second.max_walk_min, second.transfer_margin_s), (Some(8.0), Some(120)));
        let own = pb::PlanOptions {
            max_walk_min: Some(5.0),
            transfer_margin_s: Some(60),
            wheelchair: Some(true),
            ..Default::default()
        };
        let second = closer(&pb::PlanRequest { options: Some(own), ..less.clone() }).unwrap().options.unwrap();
        assert_eq!(
            (second.max_walk_min, second.transfer_margin_s, second.wheelchair),
            (Some(5.0), Some(180), Some(true))
        );
        assert!(
            closer(&ask(pb::Choose::default())).is_none()
                && closer(&ask(pb::Choose { less_outside: true, as_sent: true, ..Default::default() })).is_none()
        );
        assert!(
            closer(&pb::PlanRequest { page: Some("l:1".into()), ..less.clone() }).is_none()
                && closer(&pb::PlanRequest { choose: None, ..less.clone() }).is_none()
        );
        let res =
            choose(&less, pb::PlanResponse { journeys: vec![quick.clone()], ..Default::default() }, vec![quick, dry]);
        assert_eq!(res.journeys.len(), 2);
    }

    #[test]
    fn a_wanted_journey_is_found_by_its_rides() {
        let key = |trips: &str| trips.split(' ').map(|t| format!("{t}|{BY_DAY}|1|9")).collect::<Vec<_>>().join(" ");
        let all = || vec![j("a b c", 0, 2000, None), j("a c", 0, 1500, None), j("x", 0, 1000, None)];
        let get = |rides: String, core: Option<String>| {
            let (list, best, wanted, _) = answer(
                &ask(pb::Choose { wanted: Some(pb::Wanted { rides, core }), ..Default::default() }),
                all(),
                Some(walk(0, 3000)),
            );
            (list.join(","), best, wanted)
        };
        let found = |list: &str, w: &str| (list.to_string(), w.to_string(), w.to_string());
        assert_eq!(get(key("a c"), None), found("x,a c", "a c"));
        assert_eq!(get(link_hash(&key("a b c")), None), found("x,a b c", "a b c"));
        assert_eq!(get(key("a b"), None), found("x,a b c", "a b c"));
        assert_eq!(get(key("z a"), Some(key("c"))), found("x,a c", "a c"));
        assert_eq!(get(String::new(), None), found("x", "walk"));
        assert_eq!(get(key("z"), None), ("x".into(), "x".into(), String::new()));
        assert_eq!(link_hash("85:11:1|2026-12-01|3|7 abc|2026-12-01|0|4"), "1549ulj");
        assert_eq!(rides_hash("a|2026-11-30|1|2"), "708126cbe30f4e74"); // (as in apps/web/tests/test_engine_journeys.mts)
        assert_eq!((link_hash(""), same_rides("", "")), (String::new(), true));
    }

    #[test]
    fn a_further_page_goes_into_the_list() {
        let first = answer(&ask(pb::Choose::default()), vec![j("a", 100, 1000, None), j("b", 400, 1500, None)], None)
            .3
            .choice
            .unwrap();
        let page = |choose: pb::Choose| pb::PlanRequest { page: Some("l:1".into()), ..ask(choose) };
        let shown = |c: &pb::Choice| Some(pb::Choice { ..c.clone() });
        // `a` runs late now and is the same rides, `b` is as before, `d` beats it.
        let (list, best, _, res) = answer(
            &page(pb::Choose { shown: shown(&first), ..Default::default() }),
            vec![j("a", 100, 1100, None), j("b", 400, 1500, None), j("d", 450, 1400, None), j("e", 900, 2000, None)],
            Some(walk(0, 10)),
        );
        assert_eq!((list, best.as_str()), (vec!["a".into(), "d".into(), "e".into()], "a"));
        assert_eq!(
            res.journeys.iter().map(|j| j.id.as_str()).collect::<Vec<_>>(),
            ["100-1100-a", "450-1400-d", "900-2000-e"]
        );
        assert_eq!(res.choice.unwrap().best.as_deref(), Some("100-1100-a"));
        // The best stays, beaten or not; a wanted one not found yet may be on this page.
        let (list, best, _, _) = answer(
            &page(pb::Choose { shown: shown(&first), ..Default::default() }),
            vec![j("z", 150, 900, None)],
            None,
        );
        assert_eq!((list, best.as_str()), (vec!["a".into(), "z".into(), "b".into()], "a"));
        let wanted = Some(pb::Wanted { rides: format!("w|{BY_DAY}|1|9"), core: None });
        let (list, best, found, _) = answer(
            &page(pb::Choose { shown: shown(&first), wanted, ..Default::default() }),
            vec![j("w", 50, 1200, None)],
            None,
        );
        assert_eq!((list, best.as_str(), found.as_str()), (vec!["w".into(), "a".into(), "b".into()], "w", "w"));
        // Each is compared with each: not with any number of them.
        let many = |n| {
            page(pb::Choose {
                shown: Some(pb::Choice { offers: vec![pb::Offer::default(); n], ..Default::default() }),
                ..Default::default()
            })
        };
        assert_eq!(
            (
                refused(&many(MOST_SHOWN)),
                refused(&many(MOST_SHOWN + 1)).is_some(),
                refused(&pb::PlanRequest::default())
            ),
            (None, true, None)
        );
        // The walk stays the best.
        let walks = pb::Choice { best: Some("walk".into()), ..first };
        assert_eq!(answer(&page(pb::Choose { shown: Some(walks), ..Default::default() }), vec![], None).1, "walk");
    }

    #[test]
    fn on_board_only_what_goes_on_from_here() {
        let ob = pb::OnboardRef { trip_id: "a".into(), service_date: "20261228".into(), next_seq: None };
        let req = |after_seq| pb::PlanRequest {
            start: Some(pb::plan_request::Start::Onboard(ob.clone())),
            ..ask(pb::Choose { after_seq, ..Default::default() })
        };
        let on = |trips: &str, arr: u32, alert| {
            let mut j = j(trips, 0, arr, alert);
            j.legs.remove(0);
            j
        };
        let all = || {
            vec![
                on("b", 500, None),
                on("a c", 900, MISSED),
                on("a d!", 950, None),
                on("a e", 1000, None),
                on("a", 1100, None),
            ]
        };
        check(&req(Some(8)), all(), None, &["a"], "a");
        check(&req(Some(9)), all(), None, &[], "");
        // Without the call one is at: all of them, as from anywhere else.
        check(&req(None), all().split_off(2), None, &["a d!", "a e", "a"], "a");
    }
}
