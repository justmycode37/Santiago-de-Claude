//! What a journey says of itself, by the times known now: when to leave and arrive, what runs late or not at all, which stop
//! is left out, which platform is another one, and how tight each change is. Facts only: the words are the apps'.
//! The rules, and why they are so: docs/journeys.md, "What a journey says".

use crate::pb;
use pb::leg::Kind;

/// With less than this to spare a change is tight.
const TIGHT_S: i64 = 120;
/// A change that was planned so stands while it lacks less than this for the walk it was planned with: one can hurry.
const SHORT_OF_WALK_S: i64 = 60;
/// Late is worth a word in a list from so many minutes on; early always is.
const LATE_MIN: i32 = 2;

fn late_min(live: bool, at: Option<u32>, aimed: Option<u32>) -> Option<i32> {
    let (at, aimed) = at.zip(aimed).filter(|_| live)?;
    i32::try_from((i64::from(at) - i64::from(aimed) + 30).div_euclid(60)).ok()
}

/// The platform without its sectors and without a word before it: "Gleis 7AB" is "7".
fn platform_key(label: &str) -> String {
    const WORDS: [&str; 8] = ["GLEIS", "GL.", "KANTE", "QUAI", "VOIE", "BINARIO", "STEG", "PERRON"];
    let label = label.trim().to_uppercase();
    let label = WORDS.iter().find_map(|w| label.strip_prefix(w)).unwrap_or(&label).trim();
    let digits = label.len() - label.trim_start_matches(|c: char| c.is_ascii_digit()).len();
    if digits > 0 {
        return label[..digits].to_string();
    }
    label.chars().filter(char::is_ascii_alphanumeric).collect()
}

fn moved_from(c: &pb::StopCall) -> Option<String> {
    let was = c.planned_label.as_ref().filter(|p| !p.is_empty())?;
    let now = c.quay.as_ref().map_or("", |q| q.label.as_str());
    (platform_key(was) != platform_key(now)).then(|| was.clone())
}

/// `known`: the ride runs. Of one that does not, a stop has nothing to say.
fn stop(c: Option<&pb::StopCall>, board: bool, known: bool) -> pb::SaidStop {
    let Some(c) = c.filter(|_| known) else { return pb::SaidStop::default() };
    let (at, aimed) = if board { (c.dep, c.aimed_dep) } else { (c.arr, c.aimed_arr) };
    pb::SaidStop { left_out: c.skipped, late_min: late_min(c.live && !c.skipped, at, aimed), moved_from: moved_from(c) }
}

struct Ride<'a> {
    first: usize,
    last: usize,
    legs: Vec<&'a pb::RideLeg>,
}

/// The rides one boards: what one stays on board for belongs to the ride before.
fn rides(legs: &[pb::Leg]) -> Vec<Ride<'_>> {
    let mut out: Vec<Ride> = Vec::new();
    for (i, l) in legs.iter().enumerate() {
        let Some(Kind::Ride(r)) = &l.kind else { continue };
        match out.last_mut().filter(|p| r.stay_on_board && p.last + 1 == i) {
            Some(p) => {
                p.last = i;
                p.legs.push(r);
            }
            None => out.push(Ride { first: i, last: i, legs: vec![r] }),
        }
    }
    out
}

/// A change at the same platform comes with a walk of nothing.
fn is_empty(w: &pb::Walk) -> bool {
    w.kind() == pb::WalkKind::Transfer && w.distance_m == 0 && w.duration_s <= 0 && w.steps.is_empty()
}

/// Is it said as a walk: a few steps along the platform are none.
fn counts(w: &pb::Walk) -> bool {
    w.duration_s >= 30 || w.distance_m >= 10
}

/// From where one is at `arr` (`off`: the stop a ride brought one to) to the ride `after`. `stay_s`: how long one wants to be on the way.
fn change(
    arr: Option<u32>,
    off: Option<&pb::StopCall>,
    after: &Ride,
    walks: &[&pb::Walk],
    stay_s: i64,
) -> pb::SaidChange {
    let on = after.legs[0].from.as_ref();
    let asked = u32::try_from(stay_s).unwrap_or(0);
    let Some((arr, dep)) = arr.zip(on.and_then(|c| c.dep)) else {
        return pb::SaidChange { stay_s: asked, ..Default::default() };
    };
    let room = i64::from(dep) - i64::from(arr) - stay_s;
    let walk: i64 = walks.iter().map(|w| i64::from(w.duration_s)).sum();
    // (by way of a place one stays at, and walks on from, too late for the ride is too late)
    let place = off.is_none() || walks.iter().any(|w| matches!(w.kind(), pb::WalkKind::ToVia | pb::WalkKind::FromVia));
    let moved = [off, on].into_iter().flatten().any(|c| moved_from(c).is_some());
    let stands = !place && walks.iter().any(|w| !is_empty(w)) && !moved && room > 0 && walk - room < SHORT_OF_WALK_S;
    let spare = room - walk;
    let level = match spare {
        s if s < 0 && !stands => pb::ChangeLevel::Missed,
        s if s < TIGHT_S && !place => pb::ChangeLevel::Tight,
        _ => pb::ChangeLevel::Ok,
    };
    let secs = |s: i64| s.clamp(i32::MIN.into(), i32::MAX.into()) as i32;
    pb::SaidChange {
        level: level as i32,
        spare_s: Some(secs(spare)),
        tight_over_s: Some(secs(if place { room } else { room - TIGHT_S })),
        missed_over_s: (!stands).then(|| secs(room)),
        stay_s: asked,
    }
}

/// `dep`, `arr`: when the journey begins and ends. `stays`: the seconds one wants to stay on the way, each with the leg it is before or in.
pub fn say(legs: &[pb::Leg], dep: u32, arr: u32, stays: &[(usize, i64)]) -> pb::JourneySaid {
    let rides = rides(legs);
    let walk = |i: usize| match legs.get(i).map(|l| &l.kind) {
        Some(Some(Kind::Walk(w))) => Some(w),
        _ => None,
    };
    let said: Vec<pb::SaidRide> = rides
        .iter()
        .map(|r| {
            let cancelled = r.legs.iter().any(|l| l.cancelled);
            let mut board = stop(r.legs[0].from.as_ref(), true, !cancelled);
            board.left_out &= !r.legs[0].onboard;
            pb::SaidRide {
                first_leg: r.first as u32,
                last_leg: r.last as u32,
                cancelled,
                board: Some(board),
                alight: Some(stop(r.legs[r.legs.len() - 1].to.as_ref(), false, !cancelled)),
            }
        })
        .collect();
    let staying = |from: usize, to: usize| stays.iter().filter(|s| s.0 >= from && s.0 <= to).map(|s| s.1).sum::<i64>();
    let between = |from: usize, to: usize| (from..to).filter_map(walk).collect::<Vec<_>>();
    let changes = rides
        .windows(2)
        .map(|two| {
            let (from, to) = (two[0].last + 1, two[1].first);
            let off = two[0].legs[two[0].legs.len() - 1].to.as_ref();
            // (without the stop nothing is known, and the time is missing too)
            change(off.and_then(|c| c.arr), off, &two[1], &between(from, to), staying(from, to))
        })
        .collect();
    let first = walk(0).filter(|w| !rides.is_empty() && w.kind() == pb::WalkKind::ToVia);
    let set_out = walk(0).filter(|w| !rides.is_empty() && (counts(w) || first.is_some()));
    let end = rides.last().and_then(|r| r.legs[r.legs.len() - 1].to.as_ref()?.arr);
    // The walk at the end, and when it begins.
    let last = end.zip(legs.len().checked_sub(1).and_then(walk)).and_then(|(end, w)| {
        if w.kind() != pb::WalkKind::FromVia {
            return (counts(w) || w.door.is_some() || w.dep > end).then_some((w, w.dep));
        }
        // (from a place: after the stay there, not after the planner's own reserve too)
        let there = legs.len().checked_sub(2).and_then(walk).map_or(end, |to| to.arr);
        Some((w, there + staying(legs.len() - 1, legs.len()).max(0) as u32))
    });
    let runs = !said.iter().any(|r| r.cancelled) && rides.first().is_some_and(|r| !r.legs[0].onboard);
    let late = said.first().filter(|_| runs).and_then(|r| r.board.as_ref()?.late_min);
    pb::JourneySaid {
        leave: dep,
        be_there: set_out.map(|w| w.arr),
        arrive: match (last, end) {
            // (ride and walk then add up as one reads them: 11:32 and 3 min is 11:35)
            (Some((w, free)), _) => (free + w.duration_s.max(0) as u32 + 30) / 60 * 60,
            (None, Some(end)) => end,
            _ => arr,
        },
        free_at: last.map(|l| l.1),
        late_min: late.filter(|m| !(0..LATE_MIN).contains(m)),
        first: first
            .map(|w| change(Some(w.arr), None, &rides[0], &between(1, rides[0].first), staying(1, rides[0].first))),
        rides: said,
        changes,
    }
}

/// What an app keeps of a journey, and asks with while it is open (`Refresh`). The apps do the same; here it is for the tests.
pub fn hold(j: &pb::Journey) -> pb::HeldJourney {
    use pb::held_leg::Kind as Held;
    let leg = |k: &Kind| match k {
        Kind::Ride(r) => {
            let (from, to) = (r.from.clone().unwrap_or_default(), r.to.clone().unwrap_or_default());
            Held::Ride(pb::HeldRide {
                trip_id: r.trip_id.clone(),
                service_date: r.service_date.clone(),
                from_seq: from.seq,
                to_seq: to.seq,
                dep: from.dep,
                arr: to.arr,
                stay_on_board: r.stay_on_board,
                onboard: r.onboard,
            })
        }
        Kind::Walk(w) => Held::Walk(pb::HeldWalk {
            kind: w.kind,
            dep: w.dep,
            duration_s: w.duration_s,
            distance_m: w.distance_m,
            door: w.door.is_some(),
        }),
    };
    pb::HeldJourney {
        legs: j.legs.iter().map(|l| pb::HeldLeg { kind: l.kind.as_ref().map(leg) }).collect(),
        said: j.said.clone(),
    }
}

/// What a journey one holds says now that its trips run as in `trips`. None: one of them is not there.
pub fn held(j: &pb::HeldJourney, trips: &[pb::Trip]) -> Option<pb::JourneySaid> {
    use pb::held_leg::Kind as Held;
    let kind = |i: usize| j.legs.get(i).and_then(|l| l.kind.as_ref());
    let mut rides: Vec<Option<pb::RideLeg>> = Vec::with_capacity(j.legs.len());
    let mut before = 0;
    for l in &j.legs {
        let Some(Held::Ride(h)) = &l.kind else {
            rides.push(None);
            continue;
        };
        let trip = trips.iter().find(|t| t.trip_id == h.trip_id && t.service_date == h.service_date)?;
        if !h.stay_on_board {
            before = 0;
        }
        // (forecasts of two stops can cross: no stop is reached before the one before it)
        let mut calls = trip.calls.iter().filter(|c| (h.from_seq..=h.to_seq).contains(&c.seq)).cloned().map(|mut c| {
            for t in [&mut c.arr, &mut c.dep].into_iter().flatten().filter(|_| !c.skipped) {
                *t = before.max(*t);
                before = *t;
            }
            c
        });
        let from = calls.next().filter(|c| c.seq == h.from_seq)?;
        let to = calls.last().filter(|c| c.seq == h.to_seq)?;
        rides.push(Some(pb::RideLeg {
            from: Some(from),
            to: Some(to),
            stay_on_board: h.stay_on_board,
            onboard: h.onboard,
            cancelled: trip.cancelled,
            ..Default::default()
        }));
    }
    let on = |i: usize| {
        rides.get(i)?.as_ref().zip(match kind(i) {
            Some(Held::Ride(h)) => Some(h),
            _ => None,
        })
    };
    let moved = |now: Option<u32>, was: Option<u32>| now.zip(was).map_or(0, |(n, w)| i64::from(n) - i64::from(w));
    let mut legs: Vec<pb::Leg> = Vec::with_capacity(j.legs.len());
    for (i, l) in j.legs.iter().enumerate() {
        let kind = match l.kind.as_ref()? {
            Held::Ride(_) => Kind::Ride(rides[i].clone()?),
            Held::Walk(h) => {
                let by = match (i.checked_sub(1).and_then(on), on(i + 1)) {
                    // (after a ride, it begins so much after that gets there)
                    (Some((r, h)), _) => moved(r.to.as_ref()?.arr, h.arr),
                    // The first moves with its ride since the journey was planned (a delay known then is in it): never later for one that does not come.
                    (None, Some((r, h))) if i == 0 => {
                        let by = moved(r.from.as_ref()?.dep, h.dep);
                        if r.cancelled {
                            by.min(0)
                        } else {
                            by
                        }
                    }
                    _ => 0,
                };
                let dep = u32::try_from(i64::from(h.dep) + by).ok()?;
                Kind::Walk(pb::Walk {
                    kind: h.kind,
                    dep,
                    arr: dep.checked_add_signed(h.duration_s.max(0))?,
                    duration_s: h.duration_s,
                    distance_m: h.distance_m,
                    door: h.door.then(Default::default),
                    ..Default::default()
                })
            }
        };
        legs.push(pb::Leg { kind: Some(kind) });
    }
    let at = |i: usize| on(i).map(|(r, _)| r);
    let (first, last) = (legs.first()?, legs.last()?);
    let dep = match first.kind.as_ref()? {
        Kind::Walk(w) => w.dep,
        Kind::Ride(r) => r.from.as_ref()?.dep.or(on(0)?.1.dep).unwrap_or(0),
    };
    let arr = match last.kind.as_ref()? {
        Kind::Walk(w) => w.arr,
        Kind::Ride(r) => r.to.as_ref()?.arr.or(on(legs.len() - 1)?.1.arr).unwrap_or(0),
    };
    // The stays: before each ride boarded, and before a walk from a place at the end.
    let mut stays = Vec::new();
    if let Some(was) = &j.said {
        let boarded: Vec<usize> = (0..legs.len()).filter(|&i| at(i).is_some_and(|r| !r.stay_on_board)).collect();
        let asked = |c: &pb::SaidChange| i64::from(c.stay_s);
        stays.extend(boarded.first().copied().zip(was.first.as_ref().map(asked)));
        stays.extend(boarded.iter().skip(1).copied().zip(was.changes.iter().map(asked)));
        let two = legs.len().checked_sub(2).map(|i| (kind(i), kind(i + 1)));
        if let (Some((Some(Held::Walk(to)), Some(Held::Walk(_)))), Some(free)) = (two, was.free_at) {
            stays.push((legs.len() - 1, i64::from(free) - i64::from(to.dep) - i64::from(to.duration_s)));
        }
    }
    Some(say(&legs, dep, arr, &stays))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn call(arr: Option<u32>, dep: Option<u32>) -> pb::StopCall {
        let quay = Some(pb::Quay { label: "4".into(), ..Default::default() });
        pb::StopCall { quay, arr, dep, aimed_arr: arr, aimed_dep: dep, live: true, ..Default::default() }
    }
    fn ride(dep: u32, arr: u32) -> pb::RideLeg {
        pb::RideLeg { from: Some(call(None, Some(dep))), to: Some(call(Some(arr), None)), ..Default::default() }
    }
    fn on(r: pb::RideLeg) -> pb::Leg {
        pb::Leg { kind: Some(Kind::Ride(r)) }
    }
    fn foot(kind: pb::WalkKind, dep: u32, secs: u32) -> pb::Leg {
        let w = pb::Walk { dep, arr: dep + secs, duration_s: secs as i32, ..Default::default() };
        pb::Leg { kind: Some(Kind::Walk(pb::Walk { kind: kind as i32, ..w })) }
    }
    const T: u32 = 1_800_000_000;
    /// A ride, a walk of `walk` seconds and a ride that leaves `room` seconds after the first gets there.
    fn change_of(walk: u32, room: i64, edit: impl Fn(&mut pb::RideLeg, &mut pb::RideLeg)) -> pb::SaidChange {
        let (mut a, mut b) = (ride(T, T + 600), ride((i64::from(T) + 600 + room) as u32, T + 9000));
        edit(&mut a, &mut b);
        let legs = [on(a), foot(pb::WalkKind::Transfer, T + 600, walk), on(b)];
        say(&legs, T, T + 9000, &[]).changes.remove(0)
    }
    fn level(c: &pb::SaidChange) -> pb::ChangeLevel {
        pb::ChangeLevel::try_from(c.level).unwrap()
    }

    #[test]
    fn a_change_is_missed_only_when_nobody_can_make_it() {
        use pb::ChangeLevel::{Missed, Ok, Tight};
        let plain = |walk, room| change_of(walk, room, |_, _| {});
        for (walk, room, want) in [
            (180, 300, Ok),
            (180, 299, Tight),
            (180, 180, Tight),
            (180, 121, Tight),  // 59 s short
            (180, 120, Missed), // 60 s short
            (30, 0, Missed),    // no time at all
            (0, 10, Tight),
            (0, 0, Tight),
        ] {
            assert_eq!(level(&plain(walk, room)), want, "a walk of {walk} s in {room} s");
        }
        let c = plain(180, 150);
        assert_eq!((c.spare_s, c.tight_over_s, c.missed_over_s), (Some(-30), Some(30), None));
        assert_eq!(plain(0, 60).missed_over_s, Some(60), "at the same platform no walk was planned that could stand");
        assert_eq!(plain(180, 100).missed_over_s, Some(100));
    }

    #[test]
    fn another_platform_is_another_walk() {
        use pb::ChangeLevel::{Missed, Tight};
        let from = |was: &str, now: &str| {
            change_of(180, 150, |_, b| {
                let c = b.from.as_mut().unwrap();
                c.planned_label = Some(was.into());
                c.quay.as_mut().unwrap().label = now.into();
            })
        };
        assert_eq!(level(&from("4", "7")), Missed);
        assert_eq!(level(&from("4AB", "4CD")), Tight);
        assert_eq!(level(&from("", "7")), Tight, "none was planned");
        assert_eq!(platform_key("Gleis 7 AB"), "7");
        assert_eq!(platform_key("Kante b"), "B");
    }

    #[test]
    fn a_stay_is_not_time_for_the_change() {
        let legs = [
            on(ride(T, T + 600)),
            foot(pb::WalkKind::ToVia, T + 600, 300),
            foot(pb::WalkKind::FromVia, T + 2700, 300),
            on(ride(T + 3000, T + 9000)),
        ];
        let said = |stay| say(&legs, T, T + 9000, &[(2, stay)]).changes.remove(0);
        assert_eq!((level(&said(1800)), said(1800).spare_s), (pb::ChangeLevel::Ok, Some(0)));
        assert_eq!(level(&said(1801)), pb::ChangeLevel::Missed, "from a place there is no planned change to stand");
        assert_eq!(said(1800).stay_s, 1800);
        // the same place before the first ride
        let early = say(&legs[1..], T + 600, T + 9000, &[(1, 1900)]);
        assert_eq!((early.changes.len(), early.first.unwrap().spare_s), (0, Some(-100)));
        // ... and after the last: the planner's own reserve is not waited for
        let mut end = legs[..3].to_vec();
        end[2] = foot(pb::WalkKind::FromVia, T + 1530, 300);
        let s = say(&end, T, T + 1830, &[(2, 600)]);
        assert_eq!((s.free_at, s.arrive), (Some(T + 1500), T + 1800));
    }

    #[test]
    fn some_steps_along_the_platform_are_no_walk() {
        let mut few = foot(pb::WalkKind::Egress, T + 640, 8);
        let legs = |w: pb::Leg| [on(ride(T, T + 640)), w];
        let s = say(&legs(few.clone()), T, T + 648, &[]);
        assert_eq!((s.free_at, s.arrive), (None, T + 640));
        if let Some(Kind::Walk(w)) = &mut few.kind {
            w.door = Some(Default::default());
        }
        assert_eq!(say(&legs(few), T, T + 648, &[]).arrive, T + 660, "but to a door it is one");
    }

    #[test]
    fn an_open_journey_moves_with_its_trips() {
        // A walk, a ride of 1000 s, a walk to a place 100 s after it, a stay of 600 s, a walk on.
        let calls = |dep: u32, arr: u32| {
            let at = |seq, c| pb::StopCall { seq, ..c };
            vec![at(0, call(None, Some(dep))), at(1, call(Some(arr), None))]
        };
        let planned = pb::RideLeg {
            trip_id: "a".into(),
            from: calls(T + 200, 0).first().cloned(),
            to: calls(0, T + 1200).last().cloned(),
            ..Default::default()
        };
        let mut legs = vec![
            foot(pb::WalkKind::Access, T, 170),
            on(planned),
            foot(pb::WalkKind::ToVia, T + 1300, 300),
            foot(pb::WalkKind::FromVia, T + 2230, 240),
        ];
        let now = |legs: &[pb::Leg], stays: &[(usize, i64)], dep: u32, arr: u32, cancelled: bool| {
            let said = Some(say(legs, T, T + 9000, stays));
            let j = pb::Journey { legs: legs.to_vec(), said: said.clone(), ..Default::default() };
            let trip = |dep, arr, cancelled| {
                [pb::Trip { trip_id: "a".into(), calls: calls(dep, arr), cancelled, ..Default::default() }]
            };
            assert_eq!(held(&hold(&j), &trip(T + 200, T + 1200, false)), said, "nothing new");
            held(&hold(&j), &trip(dep, arr, cancelled)).unwrap()
        };
        let s = now(&legs, &[(3, 600)], T + 260, T + 1500, false);
        assert_eq!((s.leave, s.be_there, s.free_at), (T + 60, Some(T + 230), Some(T + 2500)));
        assert_eq!(s.arrive, T + 2760);
        assert_eq!(now(&legs, &[(3, 600)], T + 260, T + 1500, true).leave, T, "never later for one that does not come");
        assert_eq!(now(&legs, &[(3, 600)], T + 140, T + 1200, true).leave, T - 60);
        // A walk at the end keeps what it waits after the ride; forecasts that cross are put in order.
        legs.truncate(2);
        legs.push(foot(pb::WalkKind::Egress, T + 1260, 180));
        let s = now(&legs, &[], T + 1700, T + 1650, false);
        assert_eq!((s.free_at, s.arrive), (Some(T + 1760), T + 1920));
        assert_eq!(held(&pb::HeldJourney::default(), &[]), None);
    }

    #[test]
    fn staying_on_board_is_one_ride() {
        let (mut second, mut third) = (ride(T + 660, T + 1200), ride(T + 1500, T + 2000));
        (second.stay_on_board, second.cancelled) = (true, true);
        third.from.as_mut().unwrap().skipped = true;
        let legs = [on(ride(T, T + 600)), on(second), on(third)];
        let s = say(&legs, T, T + 2000, &[]);
        assert_eq!(
            s.rides.iter().map(|r| (r.first_leg, r.last_leg, r.cancelled)).collect::<Vec<_>>(),
            [(0, 1, true), (2, 2, false)]
        );
        assert!(s.rides[1].board.as_ref().unwrap().left_out);
        assert_eq!(s.changes.len(), 1);
    }

    #[test]
    fn times_and_delay() {
        let mut r = ride(T + 200, T + 900);
        r.from.as_mut().unwrap().aimed_dep = Some(T + 111); // 89 s late: 1 min
        let legs = |r: &pb::RideLeg| {
            [foot(pb::WalkKind::Access, T, 150), on(r.clone()), foot(pb::WalkKind::Egress, T + 900, 100)]
        };
        let s = say(&legs(&r), T, T + 1000, &[]);
        assert_eq!((s.leave, s.be_there, s.free_at), (T, Some(T + 150), Some(T + 900)));
        assert_eq!(s.arrive, T + 1020, "to the full minute after a walk");
        assert_eq!((s.late_min, s.rides[0].board.as_ref().unwrap().late_min), (None, Some(1)));
        r.from.as_mut().unwrap().aimed_dep = Some(T + 110);
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).late_min, Some(2));
        let mut off = legs(&r).to_vec();
        off.push(on(pb::RideLeg { cancelled: true, ..ride(T + 2000, T + 3000) }));
        assert_eq!(say(&off, T, T + 3000, &[]).late_min, None, "it cannot be made anyway");
        r.onboard = true;
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).late_min, None, "one is on it");
        r.onboard = false;
        r.from.as_mut().unwrap().aimed_dep = Some(T + 260);
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).late_min, Some(-1));
        r.from.as_mut().unwrap().live = false;
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).rides[0].board.as_ref().unwrap().late_min, None);
    }
}
