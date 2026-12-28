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

/// From one ride to the next. `stay_s`: how long one wants to be on the way.
fn change(before: &Ride, after: &Ride, walks: &[&pb::Walk], stay_s: i64) -> pb::SaidChange {
    let (off, on) = (before.legs[before.legs.len() - 1].to.as_ref(), after.legs[0].from.as_ref());
    let Some((arr, dep)) = off.and_then(|c| c.arr).zip(on.and_then(|c| c.dep)) else {
        return pb::SaidChange::default();
    };
    let room = i64::from(dep) - i64::from(arr) - stay_s;
    let walk: i64 = walks.iter().map(|w| i64::from(w.duration_s)).sum();
    // (by way of a place one stays at, and walks on from, too late for the ride is too late)
    let place = walks.iter().any(|w| matches!(w.kind(), pb::WalkKind::ToVia | pb::WalkKind::FromVia));
    let moved = [off, on].into_iter().flatten().any(|c| moved_from(c).is_some());
    let stands = !place && !walks.is_empty() && !moved && room > 0 && walk - room < SHORT_OF_WALK_S;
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
        tight_over_s: secs(if place { room } else { room - TIGHT_S }),
        missed_over_s: (!stands).then(|| secs(room)),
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
    let changes = rides
        .windows(2)
        .map(|two| {
            let between = two[0].last + 1..two[1].first;
            let stay = stays.iter().filter(|s| s.0 > two[0].last && s.0 <= two[1].first).map(|s| s.1).sum();
            change(&two[0], &two[1], &between.filter_map(walk).collect::<Vec<_>>(), stay)
        })
        .collect();
    let (first, last) = (walk(0), legs.len().checked_sub(1).and_then(walk));
    let late = said.first().and_then(|r| r.board.as_ref()?.late_min).filter(|m| !(0..LATE_MIN).contains(m));
    pb::JourneySaid {
        leave: dep,
        be_there: first.filter(|_| !rides.is_empty()).map(|w| w.arr),
        // (ride and walk then add up as one reads them: 11:32 and 3 min is 11:35)
        arrive: if last.is_some() && !rides.is_empty() { (arr + 30) / 60 * 60 } else { arr },
        free_at: last.filter(|_| !rides.is_empty()).map(|w| w.dep),
        late_min: late,
        rides: said,
        changes,
    }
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
        assert_eq!((c.spare_s, c.tight_over_s, c.missed_over_s), (Some(-30), 30, None));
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
        r.from.as_mut().unwrap().aimed_dep = Some(T + 260);
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).late_min, Some(-1));
        r.from.as_mut().unwrap().live = false;
        assert_eq!(say(&legs(&r), T, T + 1000, &[]).rides[0].board.as_ref().unwrap().late_min, None);
    }
}
