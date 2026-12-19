use crate::testutil::*;
use crate::*;
use kante_core::geo::{BBox, LatLon};
use kante_core::time::{self, Date, Secs, DAY};
use kante_core::*;
use std::sync::Arc;

/// Query date: three days into the test calendar.
const QD: Date = D0 + 3;

struct World {
    rt: Router,
    trips: Vec<TripIdx>,
    none: Footpaths,
}

impl World {
    fn new(b: Builder) -> Self {
        let built = b.build();
        let none = footpaths(built.tt.stops.len(), &[]);
        World { rt: Router::new(Arc::new(built.tt)), trips: built.trips, none }
    }
    fn tt(&self) -> &Timetable {
        self.rt.timetable()
    }
    fn t(&self, id: usize) -> TripIdx {
        self.trips[id]
    }
    /// Plan and validate every journey.
    fn plan(&self, q: &Query) -> Vec<Journey> {
        let js = self.rt.plan(q);
        for j in &js {
            if let Err(e) = check_journey(self.tt(), q, j) {
                panic!("invalid journey: {e}\nvia {:?}\n{j:#?}", q.via);
            }
        }
        for w in js.windows(2) {
            assert!(w[0].dep <= w[1].dep, "not sorted by departure");
        }
        js
    }
}

fn query<'a>(from: Secs, access: &'a [(StopIdx, Secs)], egress: &'a [(StopIdx, Secs)], fp: &'a Footpaths) -> Query<'a> {
    Query::new(QD, from, access, egress, fp)
}

/// Rides of a journey as (trip, from_pos, to_pos).
fn rides(j: &Journey) -> Vec<(TripIdx, u16, u16)> {
    j.legs
        .iter()
        .filter_map(|l| match *l {
            Leg::Ride { trip, from_pos, to_pos, .. } => Some((trip, from_pos, to_pos)),
            _ => None,
        })
        .collect()
}

fn live_times(tt: &Timetable, q: &Query, trip: TripIdx, date: Date, pos: usize) -> (Secs, Secs, bool) {
    let shift = (time::service_day_start_unix(date) - time::service_day_start_unix(q.date)) as Secs;
    let l = q.live.and_then(|l| l.trip(date, trip));
    (
        tt.arr(trip, pos) + shift + l.map_or(0, |l| l.arr_delay_at(pos)),
        tt.dep(trip, pos) + shift + l.map_or(0, |l| l.dep_delay_at(pos)),
        l.is_some_and(|l| l.is_skipped(pos)),
    )
}

/// Independent feasibility check of one journey against the contract.
fn check_journey(tt: &Timetable, q: &Query, j: &Journey) -> Result<(), String> {
    macro_rules! ensure {
        ($c:expr, $($m:tt)*) => { if !$c { return Err(format!($($m)*)); } };
    }
    let acc = |s: StopIdx| q.access.iter().filter(|a| a.0 == s).map(|a| a.1).min();
    let egr = |s: StopIdx| q.egress.iter().filter(|a| a.0 == s).map(|a| a.1).min();
    ensure!(j.legs.len() >= 2, "too few legs");
    let mut at: Option<StopIdx> = None;
    let mut ready = Secs::MIN; // earliest boarding time at `at`
    let mut last_arr = Secs::MIN;
    let mut prev_ride: Option<(TripIdx, Date, u16)> = None;
    let mut prev_was_ride = false;
    let mut n_rides = 0;
    // the vias gone through so far, and the end of the last one's stay
    let (mut vi, mut stay_until) = (0, Secs::MIN);
    // at a via's place: which, since when, whether walked to from one of its own stops, and whether already gone
    // through before (where the journey can be read so)
    let mut at_place: Option<(usize, Secs, bool, bool)> = None;
    let walk_of = |l: &[(StopIdx, Secs)], s: StopIdx| l.iter().filter(|a| a.0 == s).map(|a| a.1).min();
    let n = j.legs.len();
    for (li, leg) in j.legs.iter().enumerate() {
        match *leg {
            Leg::Access { to, dep, arr } => {
                ensure!(li == 0 && q.onboard.is_none(), "access leg misplaced");
                let a = acc(to).ok_or("access stop not in query")?;
                // (a stop whose departures count earlier: the leg leaves that much before the walk has to)
                let late = q.access.iter().position(|&(s, _)| s == to).and_then(|i| q.access_late.get(i)).copied().unwrap_or(0);
                ensure!(arr - dep == a + late, "access duration");
                ensure!(dep == j.dep && dep + late >= q.from, "access departure {dep} vs journey {} / from {}", j.dep, q.from);
                ensure!(q.window == 0 || dep + late <= q.from + q.window, "departure outside window");
                at = Some(to);
                ready = arr;
                prev_was_ride = false;
                // walked to a via (counted when the first ride leaves after its stay)
                let first_dep = j.legs.iter().find_map(|l| if let Leg::Ride { dep, .. } = *l { Some(dep) } else { None }).unwrap_or(Secs::MIN);
                let mut until = arr;
                while let Some(v) = q.via.get(vi).filter(|v| v.stops.contains(&to) && first_dep >= until + v.stay) {
                    vi += 1;
                    until += v.stay;
                    stay_until = until;
                }
            }
            Leg::Ride { trip, date, from_pos, to_pos, dep, arr, stay_seated, onboard } => {
                let p = tt.trips[trip as usize].pattern;
                let (stops, flags) = (tt.pattern_stops(p), tt.pattern_flags(p));
                ensure!(tt.trip_active(trip, date), "trip not running on its date");
                ensure!(q.modes & tt.trip_line(trip).mode.bit() != 0 || onboard, "mode not allowed");
                ensure!(from_pos <= to_pos && (to_pos as usize) < stops.len(), "positions");
                let (_, ldep, skip_from) = live_times(tt, q, trip, date, from_pos as usize);
                let (larr, _, skip_to) = live_times(tt, q, trip, date, to_pos as usize);
                if onboard {
                    let ob = q.onboard.ok_or("onboard ride without onboard query")?;
                    ensure!(li == 0 && ob.trip == trip && ob.date == date && ob.next_pos == from_pos, "onboard ride mismatch");
                    ensure!(dep == q.from && j.dep == q.from, "onboard departure");
                    ensure!(arr == larr.max(q.from), "onboard arrival");
                } else if stay_seated {
                    let (pt, pd, ppos) = prev_ride.filter(|_| prev_was_ride).ok_or("stay_seated without previous ride")?;
                    let pn = tt.pattern_stops(tt.trips[pt as usize].pattern).len();
                    ensure!(ppos as usize == pn - 1 && from_pos == 0, "continuation must join last stop to first");
                    ensure!(
                        tt.continuations_from(pt).iter().any(|c| c.to == trip && (c.service == NONE || tt.service_active(c.service, pd))),
                        "no such continuation"
                    );
                    ensure!(dep == ldep && arr == larr, "ride times");
                    ensure!(to_pos > from_pos, "empty continuation ride");
                } else {
                    ensure!(!prev_was_ride, "two rides without transfer");
                    ensure!(Some(stops[from_pos as usize]) == at, "ride starts at another stop");
                    ensure!(flags[from_pos as usize] & FLAG_NO_PICKUP == 0, "boarding where pickup is not allowed");
                    ensure!(!skip_from, "boarding at a skipped stop / cancelled trip");
                    ensure!(dep == ldep && arr == larr, "ride times {dep}-{arr} vs {ldep}-{larr}");
                    ensure!(dep >= ready, "boards at {dep} before ready {ready}");
                    ensure!(dep >= stay_until, "boards at {dep} before the stay at the via ends at {stay_until}");
                    ensure!(to_pos > from_pos, "empty ride");
                }
                // (staying seated into a continuation is not alighting)
                let gets_off = !matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: true, .. }));
                ensure!(!gets_off || flags[to_pos as usize] & FLAG_NO_DROPOFF == 0, "alighting where drop-off is not allowed");
                ensure!(!skip_to || onboard, "alighting at a skipped stop / cancelled trip");
                ensure!(arr >= dep, "ride goes back in time");
                if !stay_seated {
                    n_rides += 1;
                }
                // a via without stay passed (seated or getting off; not where the vehicle skips the stop), one with a
                // stay got off at
                let live = q.live.and_then(|l| l.trip(date, trip));
                // (not where the journey walks to the via's place from here)
                let to_place = |vi: usize| matches!(j.legs.get(li + 1), Some(Leg::ToVia { via, .. }) if *via as usize == vi);
                // (seated through a continuation's first stop)
                for i in from_pos as usize + !(onboard || stay_seated) as usize..=to_pos as usize {
                    let s = stops[i];
                    if live.is_some_and(|l| l.is_stop_skipped(i)) {
                        continue;
                    }
                    while q.via.get(vi).is_some_and(|v| v.stay == 0 && v.stops.contains(&s)) && !(i == to_pos as usize && to_place(vi)) {
                        vi += 1;
                    }
                }
                // (where the journey goes on after the stay; a stop of several vias in a row is all of them, one
                // stay after the other)
                let on = j.legs[li + 1..].iter().find_map(|l| match *l {
                    Leg::Ride { dep, stay_seated: false, .. } | Leg::Egress { dep, .. } | Leg::ToVia { dep, .. } => Some(dep),
                    _ => None,
                });
                let mut until = arr;
                while let Some(v) = q.via.get(vi).filter(|v| gets_off && !to_place(vi) && v.stops.contains(&stops[to_pos as usize]) && on.is_some_and(|d| d >= until + v.stay)) {
                    vi += 1;
                    until += v.stay;
                    stay_until = until;
                }
                at = Some(stops[to_pos as usize]);
                last_arr = arr;
                prev_ride = Some((trip, date, to_pos));
                prev_was_ride = true;
            }
            Leg::Transfer { from, to, dep, arr, var_m, fix_s, stay } => {
                ensure!(prev_was_ride && Some(from) == at, "transfer misplaced");
                // (after the stay at a via got off at: which one that is can be read more than one way)
                let stays: Secs = q.via.iter().map(|v| v.stay).sum();
                ensure!(dep >= last_arr && dep - last_arr <= stay && stay <= stays, "transfer starts at {dep}, ride arrived {last_arr}, stay {stay}");
                if from == to {
                    ensure!(var_m == 0 && fix_s == 0 && arr == dep, "same-stop transfer must be empty");
                } else {
                    ensure!(q.footpaths.get(from, to) == Some((var_m, fix_s)), "no such footpath");
                    let w = walk_secs(var_m as f32, fix_s as f32, q.walk_speed).ceil() as Secs;
                    ensure!(arr - dep == w && w <= q.max_walk, "walk time");
                }
                at = Some(to);
                // (and after the stay at a via walked to)
                ready = arr + q.transfer_margin + stay - (dep - last_arr);
                prev_was_ride = false;
                // walked to a via (counted when the next ride leaves after its stay)
                let next_dep = if let Some(Leg::Ride { dep, .. }) = j.legs.get(li + 1) { *dep } else { Secs::MIN };
                let mut until = arr;
                while let Some(v) = q.via.get(vi).filter(|v| v.stops.contains(&to) && next_dep >= until + v.stay) {
                    vi += 1;
                    until += v.stay;
                    stay_until = until;
                }
                ensure!(matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: false, .. })), "transfer not followed by a ride");
            }
            Leg::ToVia { via, from, dep, arr } => {
                let v = q.via.get(via as usize).filter(|_| via as usize <= vi && (via as usize) < MAX_VIA).ok_or("to a via out of order")?;
                let own = from != NONE && v.stops.contains(&from);
                if from == NONE {
                    // straight from the origin
                    ensure!(li == 0 && via == 0 && q.onboard.is_none() && dep == j.dep && dep >= q.from, "walk from the origin to a via misplaced");
                    ensure!(q.window == 0 || dep <= q.from + q.window, "departure outside window");
                    ensure!(v.from_origin == Some(arr - dep), "walk from the origin to a via");
                } else {
                    // (after the stays at the vias got off at there)
                    ensure!(prev_was_ride && Some(from) == at && dep == last_arr.max(stay_until), "walk to a via misplaced");
                    ensure!(walk_of(v.arrive, from) == Some(arr - dep), "walk to a via");
                }
                at_place = Some((via as usize, arr, own, (via as usize) < vi));
                prev_was_ride = false;
            }
            Leg::FromVia { via, to, dep, arr } => {
                let (pv, since, own, counted) = at_place.take().filter(|p| p.0 == via as usize).ok_or("from a via not walked to")?;
                let v = &q.via[pv];
                ensure!(dep >= since + v.stay, "leaves the via at {dep} before its stay from {since} is over");
                vi += !counted as usize;
                if to == NONE {
                    ensure!(li == n - 1 && arr == j.arr && vi == q.via.len().min(MAX_VIA), "walk from a via to the destination misplaced");
                    ensure!(v.to_dest == Some(arr - dep), "walk from a via to the destination");
                } else {
                    ensure!(!(own && v.stops.contains(&to)), "from one of the via's stops to another through its place");
                    ensure!(walk_of(v.leave, to) == Some(arr - dep), "walk from a via");
                    ensure!(matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: false, .. })), "walk from a via not followed by a ride");
                    at = Some(to);
                    ready = arr + if n_rides > 0 { q.transfer_margin } else { 0 };
                    // walked to the vias after it that have the stop (counted when the ride leaves after their stays)
                    let next_dep = if let Some(Leg::Ride { dep, .. }) = j.legs.get(li + 1) { *dep } else { Secs::MIN };
                    let mut until = arr;
                    while let Some(v) = q.via.get(vi).filter(|v| v.stops.contains(&to) && next_dep >= until + v.stay) {
                        vi += 1;
                        until += v.stay;
                        stay_until = until;
                    }
                }
                prev_was_ride = false;
            }
            Leg::Egress { from, dep, arr } => {
                ensure!(li == n - 1 && prev_was_ride && Some(from) == at, "egress misplaced");
                let e = egr(from).ok_or("egress stop not in query")?;
                // (after the stay at the last via: which one that is can be read more than one way)
                let after = if q.via.is_empty() { dep == last_arr } else { dep >= last_arr.max(stay_until) };
                ensure!(after && arr - dep == e && arr == j.arr, "egress times");
            }
        }
    }
    ensure!(matches!(j.legs[n - 1], Leg::Egress { .. } | Leg::FromVia { to: NONE, .. }), "no egress leg");
    ensure!(n_rides >= 1 && j.transfers as usize == n_rides - 1, "transfer count");
    ensure!(j.transfers <= q.max_transfers, "too many transfers");
    ensure!(vi == q.via.len().min(MAX_VIA), "goes through {vi} of the vias");
    Ok(())
}

// ───────────────────────── basic scenarios ─────────────────────────

#[test]
fn direct_trip() {
    let mut b = Builder::new();
    let (a, m, z) = (b.stop("A"), b.stop("M"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p = b.pattern(l, &[a, m, z]);
    let t0 = b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]);
    let t1 = b.trip(p, &[hm(8, 30), hm(8, 40), hm(8, 50)]);
    let w = World::new(b);
    let js = w.plan(&query(hm(8, 5), &[(a, 120)], &[(z, 60)], &w.none));
    assert_eq!(js.len(), 1);
    assert_eq!(rides(&js[0]), vec![(w.t(t1), 0, 2)]);
    assert_eq!((js[0].dep, js[0].arr, js[0].transfers), (hm(8, 28), hm(8, 51), 0));
    assert_eq!(js[0].legs[0], Leg::Access { to: a, dep: hm(8, 28), arr: hm(8, 30) });
    assert_eq!(js[0].legs[2], Leg::Egress { from: z, dep: hm(8, 50), arr: hm(8, 51) });
    // Exactly catchable.
    let js = w.plan(&query(hm(7, 58), &[(a, 120)], &[(z, 60)], &w.none));
    assert_eq!(rides(&js[0]), vec![(w.t(t0), 0, 2)]);
    // Nothing after the last trip today; tomorrow's first trip is found.
    let js = w.plan(&query(hm(9, 0), &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!(js.len(), 1);
    assert!(matches!(js[0].legs[1], Leg::Ride { date, dep, .. } if date == QD + 1 && dep == DAY + hm(8, 0)));
    // Unknown stops and empty inputs do not panic.
    assert!(w.plan(&query(0, &[(999, 0)], &[(z, 0)], &w.none)).is_empty());
    assert!(w.plan(&query(0, &[], &[(z, 0)], &w.none)).is_empty());
    assert!(w.plan(&query(0, &[(a, 0)], &[], &w.none)).is_empty());
    // Outside the calendar there is no service.
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(8, 0), &acc_, &egr_, &w.none);
    q.date = D0 + 400;
    assert!(w.plan(&q).is_empty());
}

#[test]
fn change_needs_margin() {
    let mut b = Builder::new();
    let (a, x, z) = (b.stop("A"), b.stop("X"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p1 = b.pattern(l, &[a, x]);
    let p2 = b.pattern(l, &[x, z]);
    let t1 = b.trip(p1, &[hm(8, 0), hm(8, 10)]);
    let c_early = b.trip(p2, &[hm(8, 11), hm(8, 30)]);
    let c_ok = b.trip(p2, &[hm(8, 12), hm(8, 31)]);
    let w = World::new(b);
    // 120 s margin at the same stop: the 08:11 is missed, the 08:12 is caught.
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let q = query(hm(7, 50), &acc_, &egr_, &w.none);
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!(rides(&js[0]), vec![(w.t(t1), 0, 1), (w.t(c_ok), 0, 1)]);
    assert_eq!(js[0].legs[2], Leg::Transfer { from: x, to: x, dep: hm(8, 10), arr: hm(8, 10), var_m: 0, fix_s: 0, stay: 0 });
    assert_eq!(js[0].transfers, 1);
    // With a 60 s margin the 08:11 works.
    let mut q2 = q;
    q2.transfer_margin = 60;
    assert_eq!(rides0(&w.plan(&q2))[1], (w.t(c_early), 0, 1));
    // No transfers allowed: no journey.
    let mut q3 = q;
    q3.max_transfers = 0;
    assert!(w.plan(&q3).is_empty());
}

#[test]
fn a_journey_of_many_rides() {
    // Two town buses to the station, three trains and three valley buses: eight rides, and the only way there
    // tonight. With seven rides at most the planner answered with tomorrow's direct bus.
    let mut b = Builder::new();
    let stops: Vec<StopIdx> = (0..=MAX_RIDES).map(|i| b.stop(&format!("S{i}"))).collect();
    let l = b.line("1", Mode::Bus);
    let chain: Vec<usize> = (0..MAX_RIDES)
        .map(|i| {
            let p = b.pattern(l, &[stops[i], stops[i + 1]]);
            b.trip(p, &[hm(18, 10 * i as i32), hm(18, 10 * i as i32 + 5)])
        })
        .collect();
    let (first, last) = (stops[0], stops[MAX_RIDES]);
    let direct = b.pattern(l, &[first, last]);
    let tomorrow = b.trip(direct, &[hm(30, 0), hm(31, 0)]);
    let w = World::new(b);
    let (acc_, egr_) = ([(first, 0)], [(last, 0)]);
    let mut q = query(hm(17, 50), &acc_, &egr_, &w.none);
    q.max_transfers = u8::MAX;
    let js = w.plan(&q);
    assert_eq!(js.len(), 2, "tonight with every ride there is, and tomorrow's direct bus");
    assert_eq!(rides(&js[0]), chain.iter().map(|&t| (w.t(t), 0, 1)).collect::<Vec<_>>());
    assert_eq!((js[0].transfers as usize, js[0].arr), (MAX_RIDES - 1, hm(18, 10 * (MAX_RIDES as i32 - 1) + 5)));
    assert_eq!(rides(&js[1]), vec![(w.t(tomorrow), 0, 1)]);
    // eight rides, as that journey has: found with seven changes, not with six
    let eighth = stops[8];
    let egr8 = [(eighth, 0)];
    let mut q8 = query(hm(17, 50), &acc_, &egr8, &w.none);
    q8.max_transfers = 7;
    assert_eq!(w.plan(&q8)[0].transfers, 7);
    q8.max_transfers = 6;
    assert!(w.plan(&q8).is_empty());
    // a traveller who asks for fewer changes gets the direct bus
    q.max_transfers = 5;
    assert_eq!(rides0(&w.plan(&q)), vec![(w.t(tomorrow), 0, 1)]);
}

#[test]
fn a_stop_the_traveller_would_rather_not_walk_to() {
    // From the near stop N a bus every hour, 40 minutes to Z; from the far stop F (a 25 minute walk) a train, 10
    // minutes to Z. F's departures count 30 minutes earlier (`access_late`).
    let mut b = Builder::new();
    let (n, f, z) = (b.stop("N"), b.stop("F"), b.stop("Z"));
    let (bus, rail) = (b.line("1", Mode::Bus), b.line("S", Mode::Rail));
    let (pb, pr) = (b.pattern(bus, &[n, z]), b.pattern(rail, &[f, z]));
    let bus8 = b.trip(pb, &[hm(8, 10), hm(8, 50)]);
    let bus9 = b.trip(pb, &[hm(9, 10), hm(9, 50)]);
    // caught only by leaving at once: it counts as leaving at 07:30, before the question, and is still caught
    let early = b.trip(pr, &[hm(8, 25), hm(8, 35)]);
    // arrives when the 09:10 bus does, for leaving ten minutes after it: not worth the walk
    let no_gain = b.trip(pr, &[hm(9, 40), hm(9, 50)]);
    let w = World::new(b);
    let (acc_, egr_, late) = ([(n, 300), (f, 1500)], [(z, 0)], [0, 1800]);
    let mut q = query(hm(8, 0), &acc_, &egr_, &w.none);
    q.window = 2 * 3600;
    q.access_late = &late;
    let js = w.plan(&q);
    // the train at 08:25 (leave at 08:00, reported as 07:30) gets there a quarter of an hour before the first bus;
    // the one at 09:40 is beaten by the 09:10 bus: it leaves at 09:15, counted as 08:45, and the bus leaves at 09:05
    let got: Vec<(TripIdx, Secs, Secs)> = js.iter().map(|j| (rides(j)[0].0, j.dep, j.arr)).collect();
    assert_eq!(got, vec![(w.t(early), hm(7, 30), hm(8, 35)), (w.t(bus8), hm(8, 5), hm(8, 50)), (w.t(bus9), hm(9, 5), hm(9, 50))]);
    assert_eq!(js[0].legs[0], Leg::Access { to: f, dep: hm(7, 30), arr: hm(8, 25) });
    // without it, the later train is an answer too
    q.access_late = &[];
    assert!(w.plan(&q).iter().any(|j| rides(j)[0].0 == w.t(no_gain)));
}

#[test]
fn a_late_stop_does_not_put_the_traveller_at_the_others_before_they_leave() {
    // G is at the door and its departures count half an hour earlier; X is a quarter of an hour's walk. The bus from
    // G at 08:00 reaches X at 08:05, for the train at 08:10: nobody leaving at 08:00 walks to X by then. (The
    // iteration of G's bus runs as of 07:30; the traveller is not at X at 07:45 for that.)
    let mut b = Builder::new();
    let (g, x, z) = (b.stop("G"), b.stop("X"), b.stop("Z"));
    let (bus, rail) = (b.line("1", Mode::Bus), b.line("S", Mode::Rail));
    let (pb, pr) = (b.pattern(bus, &[g, x]), b.pattern(rail, &[x, z]));
    let feeder = b.trip(pb, &[hm(8, 0), hm(8, 5)]);
    let first = b.trip(pr, &[hm(8, 10), hm(8, 30)]);
    let second = b.trip(pr, &[hm(9, 10), hm(9, 30)]);
    let w = World::new(b);
    let (acc_, egr_, late) = ([(g, 0), (x, 900)], [(z, 0)], [1800, 0]);
    let mut q = query(hm(8, 0), &acc_, &egr_, &w.none);
    q.window = 3600;
    q.transfer_margin = 0;
    q.access_late = &late;
    let got: Vec<(Vec<(TripIdx, u16, u16)>, Secs, Secs)> = w.plan(&q).iter().map(|j| (rides(j), j.dep, j.arr)).collect();
    assert_eq!(got, vec![(vec![(w.t(feeder), 0, 1), (w.t(first), 0, 1)], hm(7, 30), hm(8, 30)), (vec![(w.t(second), 0, 1)], hm(8, 55), hm(9, 30))]);
}

#[test]
fn a_journey_through_a_late_stop_stays_when_walking_there_is_past_the_window() {
    // The bus from the near stop N reaches the far station L (a 25 minute walk, `access_late`) at 11:35 for the
    // train at 12:30. Walking to L for that train means leaving at 12:05, after the window (08:00 to 12:00): that
    // journey is not in the answer, and the one by bus must not be dropped for it.
    let mut b = Builder::new();
    let (n, l, z) = (b.stop("N"), b.stop("L"), b.stop("Z"));
    let (bus, rail) = (b.line("1", Mode::Bus), b.line("S", Mode::Rail));
    let (pb, pr) = (b.pattern(bus, &[n, l]), b.pattern(rail, &[l, z]));
    let feeder = b.trip(pb, &[hm(11, 20), hm(11, 35)]);
    let train = b.trip(pr, &[hm(12, 30), hm(12, 50)]);
    let w = World::new(b);
    let (acc_, egr_, late) = ([(n, 300), (l, 1500)], [(z, 0)], [0, 1800]);
    let mut q = query(hm(8, 0), &acc_, &egr_, &w.none);
    q.window = 4 * 3600;
    q.access_late = &late;
    let by_bus = vec![(vec![(w.t(feeder), 0, 1), (w.t(train), 0, 1)], hm(11, 15), hm(12, 50))];
    let got = |q: &Query| w.plan(q).iter().map(|j| (rides(j), j.dep, j.arr)).collect::<Vec<_>>();
    assert_eq!(got(&q), by_bus);
    // (the last hour alone, as a search in chunks asks it)
    q.from = hm(11, 0) + 1;
    q.window = 3599;
    assert_eq!(got(&q), by_bus);
    // with the walk inside the window, the journey on foot to the train (counted as leaving at 11:35) is in the
    // answer and beats the one by bus, as any journey leaving later with fewer rides does
    q.from = hm(8, 0);
    q.window = 5 * 3600;
    assert_eq!(got(&q), vec![(vec![(w.t(train), 0, 1)], hm(11, 35), hm(12, 50))]);
}

#[test]
fn footpath_change_and_walking_speed() {
    let mut b = Builder::new();
    let (a, x, y, z) = (b.stop("A"), b.stop("X"), b.stop("Y"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p1 = b.pattern(l, &[a, x]);
    let p2 = b.pattern(l, &[y, z]);
    b.trip(p1, &[hm(8, 0), hm(8, 10)]);
    let c1 = b.trip(p2, &[hm(8, 15), hm(8, 30)]);
    let c2 = b.trip(p2, &[hm(8, 25), hm(8, 40)]);
    let w = World::new(b);
    // 260 m plus a 20 s crossing: 220 s at 1.3 m/s, 150 s at 2 m/s, 345 s at 0.8 m/s.
    let fp = footpaths(w.tt().stops.len(), &[(x, y, 260, 20)]);
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(7, 50), &acc_, &egr_, &fp);
    q.transfer_margin = 60;
    // 1.3 m/s: at Y 08:13:40 + 60 s margin → the 08:15 is caught.
    let js = w.plan(&q);
    assert_eq!(rides(&js[0])[1].0, w.t(c1));
    assert_eq!(js[0].legs[2], Leg::Transfer { from: x, to: y, dep: hm(8, 10), arr: hm(8, 10) + 220, var_m: 260, fix_s: 20, stay: 0 });
    // 0.8 m/s: 345 s walk → only the 08:25.
    q.walk_speed = 0.8;
    let js = w.plan(&q);
    assert_eq!(rides(&js[0])[1].0, w.t(c2));
    // …and with a 5 minute walking limit the footpath is not usable at all.
    q.max_walk = 300;
    assert!(w.plan(&q).is_empty());
    // Fast walker again, without any footpaths: no connection.
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(7, 50), &acc_, &egr_, &w.none);
    q.walk_speed = 2.0;
    assert!(w.plan(&q).is_empty());
    // Footpaths with the wrong shape are ignored instead of panicking.
    let empty = Footpaths::default();
    assert!(w.plan(&query(hm(7, 50), &[(a, 0)], &[(z, 0)], &empty)).is_empty());
}

#[test]
fn footpaths_are_not_chained() {
    let mut b = Builder::new();
    let (a, x, y, y2, z) = (b.stop("A"), b.stop("X"), b.stop("Y"), b.stop("Y2"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p1 = b.pattern(l, &[a, x]);
    let p2 = b.pattern(l, &[y2, z]);
    b.trip(p1, &[hm(8, 0), hm(8, 10)]);
    b.trip(p2, &[hm(9, 0), hm(9, 30)]);
    let w = World::new(b);
    let fp = footpaths(w.tt().stops.len(), &[(x, y, 100, 0), (y, y2, 100, 0)]);
    assert!(w.plan(&query(hm(7, 50), &[(a, 0)], &[(z, 0)], &fp)).is_empty());
    // A self-entry in the footpaths does not replace the same-stop rule.
    let fp = footpaths(w.tt().stops.len(), &[(x, x, 500, 0), (x, y2, 100, 0)]);
    assert_eq!(w.plan(&query(hm(7, 50), &[(a, 0)], &[(z, 0)], &fp)).len(), 1);
}

#[test]
fn overnight_trip_of_previous_service_day() {
    let mut b = Builder::new();
    let (a, z) = (b.stop("A"), b.stop("Z"));
    let l = b.line("N1", Mode::Bus);
    let p = b.pattern(l, &[a, z]);
    // Runs only on the service date before the query date, at 24:40 → 25:10.
    let only_prev = b.service(&[2]);
    let night = b.trip_on(p, only_prev, &[(hm(24, 40), hm(24, 40)), (hm(25, 10), hm(25, 10))]);
    let day = b.trip(p, &[hm(6, 0), hm(6, 30)]);
    let w = World::new(b);
    let js = w.plan(&query(hm(0, 30), &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!(js.len(), 1);
    assert_eq!(js[0].legs[1], Leg::Ride { trip: w.t(night), date: QD - 1, from_pos: 0, to_pos: 1, dep: hm(0, 40), arr: hm(1, 10), stay_seated: false, onboard: false });
    // After it has left, the first daytime trip.
    let js = w.plan(&query(hm(0, 45), &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!(rides(&js[0]), vec![(w.t(day), 0, 1)]);
    // A range over midnight sees both.
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(0, 0), &acc_, &egr_, &w.none);
    q.window = hm(7, 0);
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| j.dep).collect::<Vec<_>>(), vec![hm(0, 40), hm(6, 0)]);
    // Late in the evening of the day before: the same trip as a >24 h time.
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(23, 50), &acc_, &egr_, &w.none);
    q.date = QD - 1;
    let js = w.plan(&q);
    assert!(matches!(js[0].legs[1], Leg::Ride { date, dep, .. } if date == QD - 1 && dep == hm(24, 40)));
}

#[test]
fn round_the_clock_pattern() {
    // Trips from 05:00 to 29:30: yesterday's late trips run between today's early ones.
    let mut b = Builder::new();
    let (a, m, z) = (b.stop("A"), b.stop("M"), b.stop("Z"));
    let l = b.line("24h", Mode::Bus);
    let p = b.pattern(l, &[a, m, z]);
    let ids = b.trips_every(p, hm(5, 0), 3600, 25, &[0, 600, 1200]); // 05:00, 06:00, … 29:00
    let half = b.trip(p, &[hm(29, 30), hm(29, 40), hm(29, 50)]);
    let w = World::new(b);
    let (acc, egr) = ([(m, 0)], [(z, 0)]);
    // 05:20 at M: yesterday's 29:30 trip passes at 05:40, before today's 06:10.
    let js = w.plan(&query(hm(5, 20), &acc, &egr, &w.none));
    assert!(matches!(js[0].legs[1], Leg::Ride { trip, date, dep, .. } if trip == w.t(half) && date == QD - 1 && dep == hm(5, 40)));
    // 05:05 at M: today's 05:00 trip passes at 05:10 (yesterday's 29:00 at the same minute is as good).
    let js = w.plan(&query(hm(5, 5), &acc, &egr, &w.none));
    assert_eq!(js[0].arr, hm(5, 20));
    // Every departure of the first hours, in order, from both service dates.
    let mut q = query(hm(3, 0), &acc, &egr, &w.none);
    q.window = hm(3, 30);
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| j.dep).collect::<Vec<_>>(), vec![hm(3, 10), hm(4, 10), hm(5, 10), hm(5, 40), hm(6, 10)]);
    assert_eq!(rides(&js[1])[0].0, w.t(ids[23]));
    // Board the same pattern after a feeder: the earlier of the two dates' trips is taken.
    let ev = w.rt.departures(&[m], QD, hm(5, 0), 4, None);
    assert_eq!(ev.iter().map(|e| (e.dep, e.date)).collect::<Vec<_>>(), vec![(hm(5, 10), QD), (hm(5, 10), QD - 1), (hm(5, 40), QD - 1), (hm(6, 10), QD)]);
}

#[test]
fn pickup_and_dropoff_flags() {
    let mut b = Builder::new();
    let (a, m, z) = (b.stop("A"), b.stop("M"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    // Fast line: no boarding at M, no alighting at M either way round.
    let fast = b.pattern_flags(l, &[a, m, z], &[0, FLAG_NO_PICKUP | FLAG_NO_DROPOFF, 0]);
    let slow = b.pattern(l, &[a, m, z]);
    let f = b.trip(fast, &[hm(8, 0), hm(8, 5), hm(8, 10)]);
    let s = b.trip(slow, &[hm(8, 20), hm(8, 30), hm(8, 40)]);
    let w = World::new(b);
    // From M the fast trip (08:05) cannot be boarded.
    let js = w.plan(&query(hm(7, 0), &[(m, 0)], &[(z, 0)], &w.none));
    assert_eq!(rides(&js[0]), vec![(w.t(s), 1, 2)]);
    // To M the fast trip cannot be left.
    let js = w.plan(&query(hm(7, 0), &[(a, 0)], &[(m, 0)], &w.none));
    assert_eq!(rides(&js[0]), vec![(w.t(s), 0, 1)]);
    // End to end the fast trip is fine.
    let js = w.plan(&query(hm(7, 0), &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!(rides(&js[0]), vec![(w.t(f), 0, 2)]);
}

#[test]
fn in_seat_continuation() {
    let mut b = Builder::new();
    let (a, x, y, z) = (b.stop("A"), b.stop("X"), b.stop("Y"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let p1 = b.pattern(l, &[a, x]);
    let p2 = b.pattern(l, &[x, y, z]);
    let t1 = b.trip(p1, &[hm(8, 0), hm(8, 30)]);
    // Leaves X one minute after t1 arrives: impossible as a change (2 min margin).
    let t2 = b.trip(p2, &[hm(8, 31), hm(8, 45), hm(9, 0)]);
    let later = b.trip(p2, &[hm(9, 31), hm(9, 45), hm(10, 0)]);
    b.continuation(t1, t2, NONE);
    // A continuation that only applies on another day must not be used.
    let other_day = b.service(&[0]);
    let t3 = b.trip(p1, &[hm(8, 50), hm(9, 30)]);
    b.continuation(t3, later, other_day);
    let w = World::new(b);
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let q = query(hm(7, 0), &acc_, &egr_, &w.none);
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!(js[0].transfers, 0);
    assert_eq!(
        js[0].legs[1..3],
        [
            Leg::Ride { trip: w.t(t1), date: QD, from_pos: 0, to_pos: 1, dep: hm(8, 0), arr: hm(8, 30), stay_seated: false, onboard: false },
            Leg::Ride { trip: w.t(t2), date: QD, from_pos: 0, to_pos: 2, dep: hm(8, 31), arr: hm(9, 0), stay_seated: true, onboard: false },
        ]
    );
    // Even with no transfers allowed.
    let mut q0 = q;
    q0.max_transfers = 0;
    assert_eq!(w.plan(&q0).len(), 1);
    // After t1 has gone, t3 does not continue today → the change at X misses the 09:31.
    let js = w.plan(&query(hm(8, 10), &[(a, 0)], &[(z, 0)], &w.none));
    assert!(js.iter().all(|j| j.legs.iter().all(|l| !matches!(l, Leg::Ride { stay_seated: true, .. }))));
    assert!(js.is_empty() || js[0].arr > hm(10, 0));
    // Intermediate stop on the continuation, and a range query.
    let (acc_, egr_) = ([(a, 0)], [(y, 30)]);
    let mut q = query(hm(7, 0), &acc_, &egr_, &w.none);
    q.window = hm(2, 0);
    let js = w.plan(&q);
    assert_eq!(js[0].arr, hm(8, 45) + 30);
    // Cancelled continuation trip: cannot stay seated.
    let mut live = TestLive::default();
    live.cancel(QD, w.t(t2));
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(7, 0), &acc_, &egr_, &w.none);
    q.live = Some(&live);
    let js = w.plan(&q);
    assert_eq!(rides(&js[0]), vec![(w.t(t1), 0, 1), (w.t(later), 0, 2)]);
}

#[test]
fn live_delay_breaks_and_makes_connections() {
    let mut b = Builder::new();
    let (a, x, z) = (b.stop("A"), b.stop("X"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let p1 = b.pattern(l, &[a, x]);
    let p2 = b.pattern(l, &[x, z]);
    let feeder = b.trip(p1, &[hm(8, 0), hm(8, 10)]);
    let c1 = b.trip(p2, &[hm(8, 9), hm(8, 30)]); // leaves before the feeder arrives
    let c2 = b.trip(p2, &[hm(8, 15), hm(8, 36)]);
    let c3 = b.trip(p2, &[hm(8, 45), hm(9, 6)]);
    let w = World::new(b);
    let (acc, egr) = ([(a, 0)], [(z, 0)]);
    let q = query(hm(7, 50), &acc, &egr, &w.none);
    assert_eq!(rides0(&w.plan(&q))[1].0, w.t(c2));

    // Feeder 6 min late: c2 is missed, c3 it is.
    let mut live = TestLive::default();
    live.delay(QD, w.t(feeder), 2, 0, 360);
    let mut ql = q;
    ql.live = Some(&live);
    let js = w.plan(&ql);
    assert_eq!(rides(&js[0])[1].0, w.t(c3));
    assert!(matches!(js[0].legs[1], Leg::Ride { dep, arr, .. } if dep == hm(8, 6) && arr == hm(8, 16)));
    assert_eq!(js[0].dep, hm(8, 6));

    // c1 5 min late: now it is catchable and the best option.
    let mut live = TestLive::default();
    live.delay(QD, w.t(c1), 2, 0, 300);
    ql.live = Some(&live);
    let js = w.plan(&ql);
    assert_eq!(rides(&js[0])[1].0, w.t(c1));
    assert_eq!(js[0].arr, hm(8, 35));

    // The delay belongs to one service date only.
    let mut live = TestLive::default();
    live.delay(QD + 1, w.t(feeder), 2, 0, 360);
    ql.live = Some(&live);
    assert_eq!(rides0(&w.plan(&ql))[1].0, w.t(c2));
}

/// Rides of the first journey.
fn rides0(js: &[Journey]) -> Vec<(TripIdx, u16, u16)> {
    rides(&js[0])
}

#[test]
fn cancelled_and_skipped() {
    let mut b = Builder::new();
    let (a, m, z) = (b.stop("A"), b.stop("M"), b.stop("Z"));
    let l = b.line("1", Mode::Tram);
    let p = b.pattern(l, &[a, m, z]);
    let t0 = b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]);
    let t1 = b.trip(p, &[hm(8, 30), hm(8, 40), hm(8, 50)]);
    let w = World::new(b);
    let (acc, egr) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(7, 50), &acc, &egr, &w.none);

    let mut live = TestLive::default();
    live.cancel(QD, w.t(t0));
    q.live = Some(&live);
    assert_eq!(rides0(&w.plan(&q)), vec![(w.t(t1), 0, 2)]);

    // t0 does not call at Z today: cannot alight there → next trip.
    let mut live = TestLive::default();
    live.skip(QD, w.t(t0), 3, 2);
    q.live = Some(&live);
    assert_eq!(rides0(&w.plan(&q)), vec![(w.t(t1), 0, 2)]);
    // …but it still serves M.
    let egr_m = [(m, 0)];
    let mut qm = query(hm(7, 50), &acc, &egr_m, &w.none);
    qm.live = Some(&live);
    assert_eq!(rides0(&w.plan(&qm)), vec![(w.t(t0), 0, 1)]);

    // t0 does not call at M today: cannot board there.
    let mut live = TestLive::default();
    live.skip(QD, w.t(t0), 3, 1);
    let acc_m = [(m, 0)];
    let mut qs = query(hm(7, 50), &acc_m, &egr, &w.none);
    qs.live = Some(&live);
    assert_eq!(rides0(&w.plan(&qs)), vec![(w.t(t1), 1, 2)]);
    // Range query: the skipped call is not a departure either.
    qs.window = hm(1, 0);
    let js = w.plan(&qs);
    assert_eq!(js.len(), 1);
    assert_eq!(rides(&js[0]), vec![(w.t(t1), 1, 2)]);
}

#[test]
fn delayed_trip_overtaken_inside_pattern() {
    let mut b = Builder::new();
    let (a, z) = (b.stop("A"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p = b.pattern(l, &[a, z]);
    let ids = b.trips_every(p, hm(8, 0), 600, 6, &[0, 900]);
    let w = World::new(b);
    let (acc, egr) = ([(a, 0)], [(z, 0)]);
    // The 08:00 runs 25 min late (leaves 08:25), i.e. after the 08:10 and 08:20.
    let mut live = TestLive::default();
    live.delay(QD, w.t(ids[0]), 2, 0, 1500);
    let mut q = query(hm(8, 5), &acc, &egr, &w.none);
    q.live = Some(&live);
    // At 08:05 the scheduled-earlier trip has not left, but the 08:10 leaves first.
    let js = w.plan(&q);
    assert_eq!(rides(&js[0]), vec![(w.t(ids[1]), 0, 1)]);
    // At 08:22 the late 08:00 (08:25) is the next to leave — a binary search on
    // scheduled times alone would miss it.
    q.from = hm(8, 22);
    let js = w.plan(&q);
    assert_eq!(rides(&js[0]), vec![(w.t(ids[0]), 0, 1)]);
    assert_eq!((js[0].dep, js[0].arr), (hm(8, 25), hm(8, 40)));
    // Range: every departure once, in live order.
    q.from = hm(8, 0);
    q.window = hm(0, 31);
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| j.dep).collect::<Vec<_>>(), vec![hm(8, 10), hm(8, 20), hm(8, 25), hm(8, 30)]);
    assert_eq!(rides(&js[2]), vec![(w.t(ids[0]), 0, 1)]);

    // The same inside a later round: feeder arrives 08:21.
    let mut b = Builder::new();
    let (o, a, z) = (b.stop("O"), b.stop("A"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let pf = b.pattern(l, &[o, a]);
    let p = b.pattern(l, &[a, z]);
    b.trip(pf, &[hm(8, 0), hm(8, 21)]);
    let ids = b.trips_every(p, hm(8, 0), 600, 6, &[0, 900]);
    let w = World::new(b);
    let mut live = TestLive::default();
    live.delay(QD, w.t(ids[0]), 2, 0, 1500);
    let (acc, egr) = ([(o, 0)], [(z, 0)]);
    let mut q = query(hm(7, 55), &acc, &egr, &w.none);
    q.live = Some(&live);
    let js = w.plan(&q);
    assert_eq!(rides(&js[0])[1], (w.t(ids[0]), 0, 1));
    assert_eq!(js[0].arr, hm(8, 40));
}

#[test]
fn onboard_start() {
    let mut b = Builder::new();
    let (a, m, x, z, y) = (b.stop("A"), b.stop("M"), b.stop("X"), b.stop("Z"), b.stop("Y"));
    let l = b.line("IC", Mode::Rail);
    let p = b.pattern(l, &[a, m, x, z]);
    let p2 = b.pattern(l, &[x, y]);
    let ic = b.trip(p, &[hm(8, 0), hm(8, 20), hm(8, 40), hm(9, 0)]);
    let c1 = b.trip(p2, &[hm(8, 41), hm(9, 0)]);
    let c2 = b.trip(p2, &[hm(8, 50), hm(9, 9)]);
    let w = World::new(b);
    let ob = Some(Onboard { trip: w.t(ic), date: QD, next_pos: 1 });

    // Destination on the same trip; access is ignored.
    let egr = [(z, 45)];
    let acc_y = [(y, 0)];
    let mut q = query(hm(8, 12), &acc_y, &egr, &w.none);
    q.onboard = ob;
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!(js[0].legs.len(), 2);
    assert_eq!(js[0].legs[0], Leg::Ride { trip: w.t(ic), date: QD, from_pos: 1, to_pos: 3, dep: hm(8, 12), arr: hm(9, 0), stay_seated: false, onboard: true });
    assert_eq!((js[0].dep, js[0].arr, js[0].transfers), (hm(8, 12), hm(9, 0) + 45, 0));

    // Destination is the very next stop.
    let egr = [(m, 0)];
    let mut q = query(hm(8, 12), &[], &egr, &w.none);
    q.onboard = ob;
    let js = w.plan(&q);
    assert_eq!(rides(&js[0]), vec![(w.t(ic), 1, 1)]);
    assert_eq!(js[0].arr, hm(8, 20));

    // A stop already passed is not reachable on board.
    let egr = [(a, 0)];
    let mut q = query(hm(8, 12), &[], &egr, &w.none);
    q.onboard = ob;
    assert!(w.plan(&q).is_empty());

    // Change at X: 08:41 is too tight (2 min), 08:50 works.
    let egr = [(y, 0)];
    let mut q = query(hm(8, 12), &[], &egr, &w.none);
    q.onboard = ob;
    let js = w.plan(&q);
    assert_eq!(rides(&js[0]), vec![(w.t(ic), 1, 2), (w.t(c2), 0, 1)]);
    assert_eq!(js[0].transfers, 1);
    assert!(matches!(js[0].legs[1], Leg::Transfer { from, to, .. } if from == x && to == x));
    // No change allowed → unreachable.
    q.max_transfers = 0;
    assert!(w.plan(&q).is_empty());

    // The IC runs 9 min late from M on: c2 is missed too, tomorrow's 08:50 is not it — c2 is
    // gone, so the connection is the next day's first.
    let mut live = TestLive::default();
    live.delay(QD, w.t(ic), 4, 1, 540);
    let mut q = query(hm(8, 12), &[], &egr, &w.none);
    q.onboard = ob;
    q.live = Some(&live);
    let js = w.plan(&q);
    assert!(matches!(js[0].legs[0], Leg::Ride { arr, onboard: true, .. } if arr == hm(8, 49)));
    assert!(matches!(js[0].legs[2], Leg::Ride { trip, date, .. } if trip == w.t(c1) && date == QD + 1));

    // Trip of the previous service date (after midnight), query relative to today.
    let (acc_, egr_) = ([], [(z, 0)]);
    let mut q = query(hm(8, 12) - DAY, &acc_, &egr_, &w.none);
    q.date = QD + 1;
    q.onboard = ob;
    let js = w.plan(&q);
    assert_eq!(js[0].arr, hm(9, 0) - DAY);
    assert!(matches!(js[0].legs[0], Leg::Ride { date, .. } if date == QD));

    // Stale position: `from` later than the timetable says → times never run backwards.
    let (acc_, egr_) = ([], [(m, 0)]);
    let mut q = query(hm(8, 30), &acc_, &egr_, &w.none);
    q.onboard = ob;
    let js = w.plan(&q);
    assert_eq!((js[0].dep, js[0].arr), (hm(8, 30), hm(8, 30)));

    // Nonsense input.
    let (acc_, egr_) = ([], [(z, 0)]);
    let mut q = query(hm(8, 12), &acc_, &egr_, &w.none);
    q.onboard = Some(Onboard { trip: w.t(ic), date: QD, next_pos: 9 });
    assert!(w.plan(&q).is_empty());
    q.onboard = Some(Onboard { trip: 999, date: QD, next_pos: 0 });
    assert!(w.plan(&q).is_empty());
}

#[test]
fn onboard_with_continuation() {
    let mut b = Builder::new();
    let (a, x, z) = (b.stop("A"), b.stop("X"), b.stop("Z"));
    let l = b.line("S1", Mode::Rail);
    let p1 = b.pattern(l, &[a, x]);
    let p2 = b.pattern(l, &[x, z]);
    let t1 = b.trip(p1, &[hm(8, 0), hm(8, 30)]);
    let t2 = b.trip(p2, &[hm(8, 31), hm(9, 0)]);
    b.continuation(t1, t2, NONE);
    let w = World::new(b);
    let (acc_, egr_) = ([], [(z, 0)]);
    let mut q = query(hm(8, 5), &acc_, &egr_, &w.none);
    q.onboard = Some(Onboard { trip: w.t(t1), date: QD, next_pos: 1 });
    q.max_transfers = 0;
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!(
        js[0].legs[..2],
        [
            Leg::Ride { trip: w.t(t1), date: QD, from_pos: 1, to_pos: 1, dep: hm(8, 5), arr: hm(8, 30), stay_seated: false, onboard: true },
            Leg::Ride { trip: w.t(t2), date: QD, from_pos: 0, to_pos: 1, dep: hm(8, 31), arr: hm(9, 0), stay_seated: true, onboard: false },
        ]
    );
}

#[test]
fn mode_mask() {
    let mut b = Builder::new();
    let (a, z) = (b.stop("A"), b.stop("Z"));
    let rail = b.line("S1", Mode::Rail);
    let bus = b.line("10", Mode::Bus);
    let pr = b.pattern(rail, &[a, z]);
    let pb = b.pattern(bus, &[a, z]);
    let tr = b.trip(pr, &[hm(8, 0), hm(8, 10)]);
    let tb = b.trip(pb, &[hm(8, 5), hm(8, 40)]);
    let w = World::new(b);
    let (acc, egr) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(7, 50), &acc, &egr, &w.none);
    assert_eq!(rides0(&w.plan(&q)), vec![(w.t(tr), 0, 1)]);
    q.modes = Mode::Bus.bit() | Mode::Tram.bit();
    assert_eq!(rides0(&w.plan(&q)), vec![(w.t(tb), 0, 1)]);
    q.window = 3600;
    assert_eq!(w.plan(&q).len(), 1);
    q.modes = Mode::Boat.bit();
    assert!(w.plan(&q).is_empty());
}

#[test]
fn range_query_latest_departure() {
    let mut b = Builder::new();
    let (a, x, z) = (b.stop("A"), b.stop("X"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p1 = b.pattern(l, &[a, x]);
    let p2 = b.pattern(l, &[x, z]);
    // Feeder every 10 min (10 min ride), onward train every 30 min.
    let f = b.trips_every(p1, hm(8, 0), 600, 13, &[0, 600]);
    let c = b.trips_every(p2, hm(8, 30), 1800, 4, &[0, 1200]);
    let w = World::new(b);
    let (acc, egr) = ([(a, 180)], [(z, 0)]);
    let mut q = query(hm(7, 50), &acc, &egr, &w.none);
    q.window = hm(2, 0);
    let js = w.plan(&q);
    // One journey per onward train, each with the last feeder that makes it
    // (arrive X ≤ train − 2 min): 08:10→08:30, 08:40→09:00, 09:10→09:30, 09:40→10:00.
    let got: Vec<_> = js.iter().map(|j| (j.dep, j.arr, rides(j)[0].0, rides(j)[1].0)).collect();
    assert_eq!(
        got,
        vec![
            (hm(8, 7), hm(8, 50), w.t(f[1]), w.t(c[0])),
            (hm(8, 37), hm(9, 20), w.t(f[4]), w.t(c[1])),
            (hm(9, 7), hm(9, 50), w.t(f[7]), w.t(c[2])),
            (hm(9, 37), hm(10, 20), w.t(f[10]), w.t(c[3])),
            // Last feeder inside the window: nothing onward until tomorrow's 08:30.
            (hm(9, 47), DAY + hm(8, 50), w.t(f[11]), w.t(c[0])),
        ]
    );
    // The window bounds the departure from the origin; inside a shorter
    // window an earlier feeder is the latest one for the same train.
    q.window = hm(0, 46); // until 08:36
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), vec![(hm(8, 7), hm(8, 50)), (hm(8, 27), hm(9, 20))]);
    q.window = hm(0, 16); // until 08:06: the 08:07 is out
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), vec![(hm(7, 57), hm(8, 50))]);
    // window = 0: one earliest-arrival search; the feeder is the first one, not the latest.
    q.window = 0;
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!((js[0].dep, js[0].arr, rides(&js[0])[0].0), (hm(7, 57), hm(8, 50), w.t(f[0])));
}

#[test]
fn pareto_direct_vs_faster_with_change() {
    let mut b = Builder::new();
    let (a, x, z) = (b.stop("A"), b.stop("X"), b.stop("Z"));
    let bus = b.line("B", Mode::Bus);
    let rail = b.line("R", Mode::Rail);
    let direct = b.pattern(bus, &[a, z]);
    let p1 = b.pattern(rail, &[a, x]);
    let p2 = b.pattern(rail, &[x, z]);
    let d = b.trips_every(direct, hm(8, 0), 3600, 3, &[0, 3600]); // slow direct, hourly
    let r1 = b.trips_every(p1, hm(8, 5), 3600, 3, &[0, 900]);
    let r2 = b.trips_every(p2, hm(8, 25), 3600, 3, &[0, 900]); // arrives 08:40
    let w = World::new(b);
    let (acc, egr) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(7, 55), &acc, &egr, &w.none);
    let js = w.plan(&q);
    assert_eq!(js.len(), 2);
    assert_eq!((js[0].dep, js[0].arr, js[0].transfers), (hm(8, 0), hm(9, 0), 0));
    assert_eq!(rides(&js[0]), vec![(w.t(d[0]), 0, 1)]);
    assert_eq!((js[1].dep, js[1].arr, js[1].transfers), (hm(8, 5), hm(8, 40), 1));
    assert_eq!(rides(&js[1]), vec![(w.t(r1[0]), 0, 1), (w.t(r2[0]), 0, 1)]);
    // Range over two hours: the direct bus is only Pareto-optimal where no
    // later departure arrives earlier with as few rides — here 08:05 via X
    // beats the 08:00 bus on arrival, but the bus has fewer rides, so both stay.
    q.window = hm(2, 0);
    let js = w.plan(&q);
    let got: Vec<_> = js.iter().map(|j| (j.dep, j.arr, j.transfers)).collect();
    assert_eq!(
        got,
        vec![
            (hm(8, 0), hm(9, 0), 0),
            (hm(8, 5), hm(8, 40), 1),
            (hm(9, 0), hm(10, 0), 0),
            (hm(9, 5), hm(9, 40), 1),
        ]
    );
    q.max_transfers = 0;
    assert_eq!(w.plan(&q).len(), 2);
}

#[test]
fn latest_arrival_bound() {
    let mut b = Builder::new();
    let (a, m, z) = (b.stop("A"), b.stop("M"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p = b.pattern(l, &[a, m, z]);
    let t0 = b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]);
    b.trip(p, &[hm(8, 30), hm(8, 40), hm(8, 50)]);
    let w = World::new(b);
    let (acc, egr) = ([(a, 120)], [(z, 60)]);
    // Earliest arrival 08:51 after the egress walk: a bound exactly there still admits it.
    let mut q = query(hm(8, 5), &acc, &egr, &w.none);
    q.max_arr = Some(hm(8, 51));
    assert_eq!(w.plan(&q).iter().map(|j| j.arr).collect::<Vec<_>>(), vec![hm(8, 51)]);
    q.max_arr = Some(hm(8, 51) - 1);
    assert!(w.plan(&q).is_empty());
    // In a range only the journeys arriving in time remain.
    let mut q = query(hm(7, 50), &acc, &egr, &w.none);
    q.window = hm(1, 0);
    assert_eq!(w.plan(&q).len(), 2);
    q.max_arr = Some(hm(8, 50));
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!((rides(&js[0]), js[0].arr), (vec![(w.t(t0), 0, 2)], hm(8, 21)));
    // Saturating: the largest bound is the same as none.
    q.max_arr = Some(Secs::MAX);
    assert_eq!(w.plan(&q).len(), 2);
    q.max_arr = Some(Secs::MIN);
    assert!(w.plan(&q).is_empty());
}

#[test]
fn latest_arrival_bound_over_rounds() {
    let mut b = Builder::new();
    let (a, x, z) = (b.stop("A"), b.stop("X"), b.stop("Z"));
    let bus = b.line("B", Mode::Bus);
    let rail = b.line("R", Mode::Rail);
    let direct = b.pattern(bus, &[a, z]);
    let p1 = b.pattern(rail, &[a, x]);
    let p2 = b.pattern(rail, &[x, z]);
    b.trips_every(direct, hm(8, 0), 3600, 3, &[0, 3600]); // arrives on the hour
    b.trips_every(p1, hm(8, 5), 3600, 3, &[0, 900]);
    b.trips_every(p2, hm(8, 25), 3600, 3, &[0, 900]); // arrives xx:40
    let w = World::new(b);
    let (acc, egr) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(7, 55), &acc, &egr, &w.none);
    let key = |js: Vec<Journey>| js.iter().map(|j| (j.dep, j.arr, j.transfers)).collect::<Vec<_>>();
    // The one-ride option arrives after the bound; the two-ride one exactly at it.
    q.max_arr = Some(hm(8, 40));
    assert_eq!(key(w.plan(&q)), vec![(hm(8, 5), hm(8, 40), 1)]);
    q.max_transfers = 0;
    assert!(w.plan(&q).is_empty());
    q.max_arr = Some(hm(9, 0));
    assert_eq!(key(w.plan(&q)), vec![(hm(8, 0), hm(9, 0), 0)]);
    q.max_transfers = 5;
    assert_eq!(key(w.plan(&q)), vec![(hm(8, 0), hm(9, 0), 0), (hm(8, 5), hm(8, 40), 1)]);
    // Range: the later hour is cut between its two options.
    q.window = hm(2, 0);
    q.max_arr = Some(hm(9, 40));
    assert_eq!(key(w.plan(&q)), vec![(hm(8, 0), hm(9, 0), 0), (hm(8, 5), hm(8, 40), 1), (hm(9, 5), hm(9, 40), 1)]);
}

#[test]
fn latest_arrival_bound_onboard() {
    let mut b = Builder::new();
    let (a, m, x, z, y) = (b.stop("A"), b.stop("M"), b.stop("X"), b.stop("Z"), b.stop("Y"));
    let l = b.line("IC", Mode::Rail);
    let p = b.pattern(l, &[a, m, x, z]);
    let p2 = b.pattern(l, &[x, y]);
    let ic = b.trip(p, &[hm(8, 0), hm(8, 20), hm(8, 40), hm(9, 0)]);
    b.trip(p2, &[hm(8, 50), hm(9, 9)]);
    let w = World::new(b);
    // Round 0 (still seated) and round 1 (after a change).
    for (dest, arr) in [(z, hm(9, 0) + 45), (y, hm(9, 9))] {
        let egr = [(dest, if dest == z { 45 } else { 0 })];
        let mut q = query(hm(8, 12), &[], &egr, &w.none);
        q.onboard = Some(Onboard { trip: w.t(ic), date: QD, next_pos: 1 });
        q.max_arr = Some(arr);
        assert_eq!(w.plan(&q).iter().map(|j| j.arr).collect::<Vec<_>>(), vec![arr]);
        q.max_arr = Some(arr - 1);
        assert!(w.plan(&q).is_empty());
    }
}

#[test]
fn several_access_and_egress_stops() {
    let mut b = Builder::new();
    let (a1, a2, z1, z2) = (b.stop("A1"), b.stop("A2"), b.stop("Z1"), b.stop("Z2"));
    let l = b.line("1", Mode::Bus);
    let p = b.pattern(l, &[a1, a2, z1, z2]);
    let t = b.trips_every(p, hm(8, 0), 1200, 4, &[0, 300, 900, 1200]);
    let w = World::new(b);
    // Reaching A2 takes 2 min longer than A1 but the bus needs 5 min → board at A2, leave later.
    // Z1 + 10 min walk beats Z2 + 1 min.
    let (acc, egr) = ([(a1, 60), (a2, 180), (a2, 500)], [(z1, 600), (z2, 60)]);
    let mut q = query(hm(7, 0), &acc, &egr, &w.none);
    q.window = hm(1, 30);
    let js = w.plan(&q);
    assert_eq!(js.len(), 2);
    assert_eq!(rides(&js[0]), vec![(w.t(t[0]), 1, 3)]);
    assert_eq!((js[0].dep, js[0].arr), (hm(8, 2), hm(8, 21)));
    assert_eq!(js[1].dep, hm(8, 22));
}

#[test]
fn no_detour_to_catch_a_trip_that_passes_the_origin() {
    let mut b = Builder::new();
    let (h, o, z) = (b.stop("H"), b.stop("O"), b.stop("Z"));
    let l = b.line("10", Mode::Bus);
    let l17 = b.line("17", Mode::Bus);
    let p = b.pattern(l, &[h, o, z]);
    let back = b.pattern(l17, &[o, h]);
    // Line 10 comes from H through the origin stop O; line 17 runs O → H.
    b.trips_every(p, hm(8, 3), 600, 3, &[0, 120, 1200]); // at O 08:05, 08:15, 08:25
    b.trip(back, &[hm(8, 17), hm(8, 18)]);
    let w = World::new(b);
    let (acc, egr) = ([(o, 0)], [(z, 0)]);
    let mut q = query(hm(8, 0), &acc, &egr, &w.none);
    q.transfer_margin = 60;
    q.window = hm(0, 20);
    // Riding the 17 back to H to board the 10 that leaves O at 08:25 is not a
    // journey of this window: it is the 08:25 departure with a pointless detour.
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| (j.dep, j.transfers)).collect::<Vec<_>>(), vec![(hm(8, 5), 0), (hm(8, 15), 0)]);
    q.window = hm(0, 25);
    assert_eq!(w.plan(&q).len(), 3);
}

// ───────────────────────── departures, vehicles, ids, footpaths ─────────────────────────

#[test]
fn night_trips_on_clock_change_days() {
    let ymd = |y, m, d| time::date_from_ymd(y, m, d).unwrap();
    let world = |first: Date| {
        let mut b = Builder::new();
        b.starting(first);
        let a = b.stop_at("A", 0.0, 0.0);
        let z = b.stop_at("Z", 10_000.0, 0.0);
        let l = b.line("N", Mode::Bus);
        let p = b.pattern(l, &[a, z]);
        // Only on the third date of the calendar, after midnight (local time = timetable time − 24 h).
        let third = b.service(&[2]);
        let t = b.trip_on(p, third, &[(hm(24, 30), hm(24, 30)), (hm(24, 50), hm(24, 50))]);
        (World::new(b), a, z, t)
    };

    // Spring forward: the 24:30 of 27 March 2027 leaves at 00:30 CET = 01:30 CEST on the 28th,
    // which is 01:30 in the 28th's own timetable time (the night is 23 h long).
    let sat = ymd(2027, 3, 27);
    let (w, a, z, t) = world(sat - 2);
    let sun = sat + 1;
    assert_eq!(time::to_unix(sat, hm(24, 30)), time::to_unix(sun, hm(1, 30)));
    let ev = w.rt.departures(&[a], sun, hm(0, 15), 3, None);
    assert_eq!(ev.iter().map(|e| (e.trip, e.date, e.dep)).collect::<Vec<_>>(), vec![(w.t(t), sat, hm(1, 30))]);
    let js = w.plan(&Query::new(sun, hm(1, 0), &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!(js.len(), 1);
    assert!(matches!(js[0].legs[1], Leg::Ride { date, dep, arr, .. } if date == sat && dep == hm(1, 30) && arr == hm(1, 50)));
    assert_eq!((js[0].dep, js[0].arr), (hm(1, 30), hm(1, 50)));
    // Gone by 01:35.
    assert!(w.rt.departures(&[a], sun, hm(1, 35), 3, None).is_empty());
    let all = BBox { min: LatLon::from_xy(-1000.0, -1000.0), max: LatLon::from_xy(11_000.0, 1000.0) };
    assert_eq!(w.rt.vehicles(&all, sun, hm(1, 40), None), vec![VehicleSeg { trip: w.t(t), date: sat, pos: 0, dwell: false, dep: hm(1, 30), arr: hm(1, 50) }]);
    // Asked on the 27th itself, it is still 24:30.
    assert_eq!(w.rt.departures(&[a], sat, hm(24, 0), 3, None).iter().map(|e| e.dep).collect::<Vec<_>>(), vec![hm(24, 30)]);

    // Fall back: the 24:30 of 30 October 2027 is 23:30 of the day before in the 31st's timetable time (25 h night).
    let sat = ymd(2027, 10, 30);
    let (w, a, z, t) = world(sat - 2);
    let sun = sat + 1;
    assert_eq!(time::to_unix(sat, hm(24, 30)), time::to_unix(sun, hm(23, 30) - DAY));
    let ev = w.rt.departures(&[a], sun, hm(22, 0) - DAY, 3, None);
    assert_eq!(ev.iter().map(|e| (e.trip, e.date, e.dep)).collect::<Vec<_>>(), vec![(w.t(t), sat, hm(23, 30) - DAY)]);
    let js = w.plan(&Query::new(sun, hm(22, 0) - DAY, &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!(js.len(), 1);
    assert_eq!((js[0].dep, js[0].arr), (hm(23, 30) - DAY, hm(23, 50) - DAY));
    // Already gone at 00:00 on the 31st (the fixed 24 h shift had it leave at 00:30).
    assert!(w.rt.departures(&[a], sun, hm(0, 0), 3, None).is_empty());
}

#[test]
fn in_seat_continuation_over_the_spring_night() {
    let sat = time::date_from_ymd(2027, 3, 27).unwrap();
    let mut b = Builder::new();
    b.starting(sat - 2);
    let (a, x, z) = (b.stop("A"), b.stop("X"), b.stop("Z"));
    let l = b.line("N", Mode::Rail);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, z]));
    let (on_sat, on_sun) = (b.service(&[2]), b.service(&[3]));
    // Reaches X at 24:30 on the 27th = 01:30 on the 28th.
    let t1 = b.trip_on(p1, on_sat, &[(hm(23, 30), hm(23, 30)), (hm(24, 30), hm(24, 30))]);
    // Both listed as continuations: the 00:35 left before t1 arrived (a fixed 24 h shift saw it 5 min after), the 01:31 is the real one
    // (one minute after: only staying seated catches it, a change needs 2 min).
    let early = b.trip_on(p2, on_sun, &[(hm(0, 35), hm(0, 35)), (hm(1, 0), hm(1, 0))]);
    let real = b.trip_on(p2, on_sun, &[(hm(1, 31), hm(1, 31)), (hm(2, 0), hm(2, 0))]);
    b.continuation(t1, early, NONE);
    b.continuation(t1, real, NONE);
    let w = World::new(b);
    let js = w.plan(&Query::new(sat, hm(23, 0), &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!(js.len(), 1);
    assert_eq!(js[0].transfers, 0);
    assert_eq!(
        js[0].legs[2],
        Leg::Ride { trip: w.t(real), date: sat + 1, from_pos: 0, to_pos: 1, dep: hm(24, 31), arr: hm(25, 0), stay_seated: true, onboard: false }
    );
}

// ───────────────────────── via ─────────────────────────

#[test]
fn via_forces_the_route_through_a_stop() {
    let mut b = Builder::new();
    let (a, v, z) = (b.stop("A"), b.stop("V"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (direct, to_v, from_v) = (b.pattern(l, &[a, z]), b.pattern(l, &[a, v]), b.pattern(l, &[v, z]));
    let fast = b.trip(direct, &[hm(8, 0), hm(8, 30)]);
    let t1 = b.trip(to_v, &[hm(8, 0), hm(8, 20)]);
    let t2 = b.trip(from_v, &[hm(8, 30), hm(9, 0)]);
    let w = World::new(b);
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(7, 50), &acc_, &egr_, &w.none);
    assert_eq!(rides0(&w.plan(&q)), vec![(w.t(fast), 0, 1)]);
    let vs = [v];
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    q.via = &via;
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!(rides0(&js), vec![(w.t(t1), 0, 1), (w.t(t2), 0, 1)]);
    assert_eq!((js[0].dep, js[0].arr, js[0].transfers), (hm(8, 0), hm(9, 0), 1));
    assert_eq!(js[0].legs[2], Leg::Transfer { from: v, to: v, dep: hm(8, 20), arr: hm(8, 20), var_m: 0, fix_s: 0, stay: 0 });
    // no change allowed: no way through V
    q.max_transfers = 0;
    assert!(w.plan(&q).is_empty());
    // a via nothing reaches
    let nowhere = [Via { stops: &[], stay: 0, ..Default::default() }];
    assert!(w.plan(&Query { via: &nowhere, ..query(hm(7, 50), &acc_, &egr_, &w.none) }).is_empty());
}

#[test]
fn via_stay_waits_at_least_the_stay() {
    let mut b = Builder::new();
    let (a, v, v2, z) = (b.stop("A"), b.stop("V"), b.stop("V2"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (to_v, from_v, from_v2) = (b.pattern(l, &[a, v]), b.pattern(l, &[v, z]), b.pattern(l, &[v2, z]));
    let t1 = b.trip(to_v, &[hm(8, 0), hm(8, 20)]);
    let at_v = b.trips_every(from_v, hm(8, 21), 600, 5, &[0, 1800]);
    let at_v2 = [b.trip(from_v2, &[hm(8, 27), hm(8, 57)]), b.trip(from_v2, &[hm(8, 47), hm(9, 17)])];
    let w = World::new(b);
    // 300 m: 231 s at 1.3 m/s
    let fp = footpaths(w.tt().stops.len(), &[(v, v2, 300, 0), (v2, v, 300, 0)]);
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0)], [v]);
    let plan = |stay: Secs| {
        let via = [Via { stops: &vs, stay, ..Default::default() }];
        w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &fp) })
    };
    // a short stay: the walk and margin are longer, and the 08:27 from V2 is caught as without one
    let js = plan(60);
    assert_eq!(rides0(&js), vec![(w.t(t1), 0, 1), (w.t(at_v2[0]), 0, 1)]);
    // (the walk after the stay)
    assert_eq!(js[0].legs[2], Leg::Transfer { from: v, to: v2, dep: hm(8, 21), arr: hm(8, 21) + 231, var_m: 300, fix_s: 0, stay: 60 });
    assert_eq!(js[0].arr, hm(8, 57));
    // a quarter of an hour: the first train at V after 08:35
    let js = plan(900);
    assert_eq!(rides0(&js), vec![(w.t(t1), 0, 1), (w.t(at_v[2]), 0, 1)]);
    assert_eq!(js[0].legs[2], Leg::Transfer { from: v, to: v, dep: hm(8, 35), arr: hm(8, 35), var_m: 0, fix_s: 0, stay: 900 });
    assert_eq!(js[0].arr, hm(9, 11));
}

#[test]
fn via_without_stay_stays_seated() {
    let mut b = Builder::new();
    let (a, v, x, y, z) = (b.stop("A"), b.stop("V"), b.stop("X"), b.stop("Y"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let through = b.pattern(l, &[a, v, z]);
    let t = b.trip(through, &[hm(8, 0), hm(8, 10), hm(8, 30)]);
    // A → X, on as the trip X → Y → Z one minute later
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, y, z]));
    let t1 = b.trip(p1, &[hm(9, 0), hm(9, 30)]);
    let t2 = b.trip(p2, &[hm(9, 31), hm(9, 45), hm(10, 0)]);
    let later = b.trip(p2, &[hm(10, 31), hm(10, 45), hm(11, 0)]);
    b.continuation(t1, t2, NONE);
    let w = World::new(b);
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    // seated through V
    let vs = [v];
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    let js = w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
    assert_eq!(js.len(), 1);
    assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(t), 0, 2)], 0, hm(8, 30)));
    // seated through X, the end of t1, on in t2; also with no change allowed
    let xs = [x];
    let via = [Via { stops: &xs, stay: 0, ..Default::default() }];
    for max_transfers in [5, 0] {
        let js = w.plan(&Query { via: &via, max_transfers, ..query(hm(8, 50), &acc_, &egr_, &w.none) });
        assert_eq!(js.len(), 1);
        assert_eq!(js[0].transfers, 0);
        assert_eq!(
            js[0].legs[1..3],
            [
                Leg::Ride { trip: w.t(t1), date: QD, from_pos: 0, to_pos: 1, dep: hm(9, 0), arr: hm(9, 30), stay_seated: false, onboard: false },
                Leg::Ride { trip: w.t(t2), date: QD, from_pos: 0, to_pos: 2, dep: hm(9, 31), arr: hm(10, 0), stay_seated: true, onboard: false },
            ]
        );
    }
    // through Y, which t2 passes
    let ys = [y];
    let via = [Via { stops: &ys, stay: 0, ..Default::default() }];
    let js = w.plan(&Query { via: &via, ..query(hm(8, 50), &acc_, &egr_, &w.none) });
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(t2), 0, 2)], hm(10, 0)));
    // a stay at X: off t1 and on the next hour's train
    let via = [Via { stops: &xs, stay: 60, ..Default::default() }];
    let js = w.plan(&Query { via: &via, ..query(hm(8, 50), &acc_, &egr_, &w.none) });
    assert_eq!((rides0(&js), js[0].transfers), (vec![(w.t(t1), 0, 1), (w.t(later), 0, 2)], 1));
    // on board: the ride the traveller is on goes on seated through V
    let ob = Onboard { trip: w.t(t), date: QD, next_pos: 1 };
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    let js = w.plan(&Query { via: &via, onboard: Some(ob), ..query(hm(8, 5), &[], &egr_, &w.none) });
    assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(t), 1, 2)], 0, hm(8, 30)));
}

#[test]
fn via_without_stay_changes_with_margin() {
    let mut b = Builder::new();
    let (a, v, y, z) = (b.stop("A"), b.stop("V"), b.stop("Y"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (on_to_y, v_z) = (b.pattern(l, &[a, v, y]), b.pattern(l, &[v, z]));
    let t = b.trip(on_to_y, &[hm(8, 0), hm(8, 20), hm(8, 40)]);
    // one minute after: too short a change (2 min margin); three after: caught
    b.trip(v_z, &[hm(8, 21), hm(8, 50)]);
    let caught = b.trip(v_z, &[hm(8, 23), hm(8, 55)]);
    let w = World::new(b);
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0)], [v]);
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    let js = w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
    assert_eq!(js.len(), 1);
    assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(t), 0, 1), (w.t(caught), 0, 1)], 1, hm(8, 55)));
}

#[test]
fn via_range_and_arrive_by() {
    let mut b = Builder::new();
    let (a, v, z) = (b.stop("A"), b.stop("V"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (direct, to_v, from_v) = (b.pattern(l, &[a, z]), b.pattern(l, &[a, v]), b.pattern(l, &[v, z]));
    b.trips_every(direct, hm(8, 0), 600, 12, &[0, 900]);
    b.trips_every(to_v, hm(8, 0), 1800, 4, &[0, 1200]);
    b.trips_every(from_v, hm(8, 25), 1800, 4, &[0, 1800]);
    let w = World::new(b);
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0)], [v]);
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    let mut q = Query { via: &via, window: hm(2, 0), ..query(hm(7, 50), &acc_, &egr_, &w.none) };
    let js = w.plan(&q);
    // one journey per train to V, each on the next from V
    assert_eq!(js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), [(hm(8, 0), hm(8, 55)), (hm(8, 30), hm(9, 25)), (hm(9, 0), hm(9, 55)), (hm(9, 30), hm(10, 25))]);
    // arriving by 09:30: the first two
    q.max_arr = Some(hm(9, 30));
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| j.arr).collect::<Vec<_>>(), [hm(8, 55), hm(9, 25)]);
}

#[test]
fn two_vias_in_order() {
    let mut b = Builder::new();
    let (a, v1, v2, z) = (b.stop("A"), b.stop("V1"), b.stop("V2"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let main = b.pattern(l, &[a, v1, v2, z]);
    let t = b.trip(main, &[hm(8, 0), hm(8, 10), hm(8, 20), hm(8, 30)]);
    // back from V2 to V1, and on from V1 to Z
    let (back, on) = (b.pattern(l, &[v2, v1]), b.pattern(l, &[v1, z]));
    let tb = b.trip(back, &[hm(8, 40), hm(8, 50)]);
    let to = b.trip(on, &[hm(9, 0), hm(9, 10)]);
    let w = World::new(b);
    let (acc_, egr_, s1, s2) = ([(a, 0)], [(z, 0)], [v1], [v2]);
    let plan = |via: &[Via]| w.plan(&Query { via, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
    // in the order of the line: seated through both
    let js = plan(&[Via { stops: &s1, stay: 0, ..Default::default() }, Via { stops: &s2, stay: 0, ..Default::default() }]);
    assert_eq!((rides0(&js), js[0].transfers), (vec![(w.t(t), 0, 3)], 0));
    // the other way round: to V2, back to V1, on to Z
    let js = plan(&[Via { stops: &s2, stay: 0, ..Default::default() }, Via { stops: &s1, stay: 300, ..Default::default() }]);
    assert_eq!((rides0(&js), js[0].transfers), (vec![(w.t(t), 0, 2), (w.t(tb), 0, 1), (w.t(to), 0, 1)], 2));
    // a fourth via is left out (MAX_VIA)
    let js = plan(&[Via { stops: &s1, stay: 0, ..Default::default() }, Via { stops: &s2, stay: 0, ..Default::default() }, Via { stops: &s1, stay: 0, ..Default::default() }, Via { stops: &[], stay: 0, ..Default::default() }]);
    assert_eq!(rides0(&js), vec![(w.t(t), 0, 2), (w.t(tb), 0, 1), (w.t(to), 0, 1)]);
}

#[test]
fn via_seated_through_a_train_that_is_overtaken_there() {
    let mut b = Builder::new();
    let (a, v, z) = (b.stop("A"), b.stop("V"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    // T: A 07:58 → V 08:29 → Z 09:00; F: A 08:00 → V 08:28, ends there; on from V an hour later
    let (slow, fast, vz) = (b.pattern(l, &[a, v, z]), b.pattern(l, &[a, v]), b.pattern(l, &[v, z]));
    let t = b.trip(slow, &[hm(7, 58), hm(8, 29), hm(9, 0)]);
    b.trip(fast, &[hm(8, 0), hm(8, 28)]);
    b.trip(vz, &[hm(9, 29), hm(10, 0)]);
    let w = World::new(b);
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0)], [v]);
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    let q = Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) };
    // F reaches V first, T is still the way through it (also in a range, and with no change allowed)
    let js = w.plan(&q);
    assert_eq!((rides0(&js), js[0].arr, js[0].transfers), (vec![(w.t(t), 0, 2)], hm(9, 0), 0));
    assert!(w.plan(&Query { window: hm(1, 0), ..q }).iter().any(|j| rides(j) == [(w.t(t), 0, 2)]));
    assert_eq!(rides0(&w.plan(&Query { max_transfers: 0, ..q })), vec![(w.t(t), 0, 2)]);
    // arriving by 09:00, not by 08:59
    assert_eq!(w.plan(&Query { max_arr: Some(hm(9, 0)), ..q }).len(), 1);
    assert!(w.plan(&Query { max_arr: Some(hm(8, 59)), ..q }).is_empty());
}

#[test]
fn via_walked_to_from_the_start() {
    let mut b = Builder::new();
    let (a, v, z) = (b.stop("A"), b.stop("V"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (az, vz) = (b.pattern(l, &[a, z]), b.pattern(l, &[v, z]));
    b.trip(az, &[hm(8, 0), hm(8, 20)]);
    let from_v = b.trips_every(vz, hm(8, 0), 600, 4, &[0, 900]);
    let w = World::new(b);
    // the start two minutes from V
    let (acc_, egr_, vs) = ([(a, 0), (v, 120)], [(z, 0)], [v]);
    let plan = |stay| {
        let via = [Via { stops: &vs, stay, ..Default::default() }];
        w.plan(&Query { via: &via, ..query(hm(8, 0), &acc_, &egr_, &w.none) })
    };
    // a quarter of an hour at V: the train at 08:20
    let js = plan(900);
    assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(from_v[2]), 0, 1)], 0, hm(8, 35)));
    assert_eq!(js[0].legs[0], Leg::Access { to: v, dep: hm(8, 3), arr: hm(8, 5) });
    // without a stay: the first train after the walk
    assert_eq!(rides0(&plan(0)), vec![(w.t(from_v[1]), 0, 1)]);
}

#[test]
fn via_with_the_destination_a_walk_away() {
    let mut b = Builder::new();
    let (a, v, z) = (b.stop("A"), b.stop("V"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (av, vz) = (b.pattern(l, &[a, v]), b.pattern(l, &[v, z]));
    let t = b.trip(av, &[hm(8, 0), hm(8, 20)]);
    b.trip(vz, &[hm(8, 45), hm(8, 50)]);
    let w = World::new(b);
    // the destination three minutes from V
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0), (v, 180)], [v]);
    let via = [Via { stops: &vs, stay: 600, ..Default::default() }];
    let js = w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(t), 0, 1)], hm(8, 33)));
    assert_eq!(js[0].legs[2], Leg::Egress { from: v, dep: hm(8, 30), arr: hm(8, 33) });
}

#[test]
fn via_stay_shorter_than_the_change() {
    let mut b = Builder::new();
    let (a, v, v2, z) = (b.stop("A"), b.stop("V"), b.stop("V2"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (av, v2z) = (b.pattern(l, &[a, v]), b.pattern(l, &[v2, z]));
    b.trip(av, &[hm(8, 0), hm(8, 20)]);
    let on = [b.trip(v2z, &[hm(8, 26), hm(8, 40)]), b.trip(v2z, &[hm(8, 28), hm(8, 42)])];
    let w = World::new(b);
    // 300 m: 231 s, and the 2 min margin: 08:25:51 at V2
    let fp = footpaths(w.tt().stops.len(), &[(v, v2, 300, 0), (v2, v, 300, 0)]);
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0)], [v]);
    let q = query(hm(7, 50), &acc_, &egr_, &fp);
    assert_eq!(rides(&w.plan(&q)[0])[1].0, w.t(on[0]));
    // a minute's stay comes before the change
    let via = [Via { stops: &vs, stay: 60, ..Default::default() }];
    let js = w.plan(&Query { via: &via, ..q });
    assert_eq!((rides(&js[0])[1].0, js[0].arr), (w.t(on[1]), hm(8, 42)));
    assert_eq!(js[0].legs[2], Leg::Transfer { from: v, to: v2, dep: hm(8, 21), arr: hm(8, 21) + 231, var_m: 300, fix_s: 0, stay: 60 });
}

#[test]
fn second_via_passed_seated() {
    let mut b = Builder::new();
    let (a, v1, v2, z) = (b.stop("A"), b.stop("V1"), b.stop("V2"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    // straight through both, but V1 wants getting off: off there, and on seated through V2
    let through = b.pattern(l, &[a, v1, v2, z]);
    let t1 = b.trip(through, &[hm(8, 0), hm(8, 10), hm(8, 20), hm(8, 30)]);
    let on = b.pattern(l, &[v1, v2, z]);
    let t2 = b.trip(on, &[hm(8, 25), hm(8, 35), hm(8, 45)]);
    let w = World::new(b);
    let (acc_, egr_, s1, s2) = ([(a, 0)], [(z, 0)], [v1], [v2]);
    let via = [Via { stops: &s1, stay: 300, ..Default::default() }, Via { stops: &s2, stay: 0, ..Default::default() }];
    let q = Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) };
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(t2), 0, 2)], 1, hm(8, 45)));
    // the change at V1 is needed
    assert!(w.plan(&Query { max_transfers: 0, ..q }).is_empty());
}

#[test]
fn via_place_walked_to_and_from() {
    let mut b = Builder::new();
    let (a, x, y, z, st, t) = (b.stop("A"), b.stop("X"), b.stop("Y"), b.stop("Z"), b.stop("S"), b.stop("T"));
    let l = b.line("1", Mode::Bus);
    let (ax, yz, az) = (b.pattern(l, &[a, x]), b.pattern(l, &[y, z]), b.pattern(l, &[a, z]));
    let to_x = b.trip(ax, &[hm(8, 0), hm(8, 10)]);
    let from_y = [b.trip(yz, &[hm(8, 50), hm(9, 0)]), b.trip(yz, &[hm(9, 20), hm(9, 30)])];
    b.trip(az, &[hm(8, 0), hm(8, 20)]);
    let w = World::new(b);
    // a point 20 min from X, 10 from S, 16:40 from Y and 4 from T: farther than any change walk (15 min)
    let (arrive, leave) = ([(x, 1200), (st, 600)], [(y, 1000), (t, 240)]);
    let place = |stay| Via { stops: &[], stay, arrive: &arrive, leave: &leave, ..Default::default() };
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    // off at X, on foot to the place and on to Y: the 08:50 (16:40 and the 2 min margin after 08:30)
    let via = [place(0)];
    let js = w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(to_x), 0, 1), (w.t(from_y[0]), 0, 1)], hm(9, 0)));
    // (from the place as late as catches the bus)
    assert_eq!(js[0].legs[2..4], [Leg::ToVia { via: 0, from: x, dep: hm(8, 10), arr: hm(8, 30) }, Leg::FromVia { via: 0, to: y, dep: hm(8, 48) - 1000, arr: hm(8, 48) }]);
    // the start 15 min from the place: straight there, and on to Y; no ride to X
    let via = [Via { from_origin: Some(900), ..place(0) }];
    let js = w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
    assert_eq!(js.len(), 1);
    assert_eq!(js[0].legs[..2], [Leg::ToVia { via: 0, from: NONE, dep: hm(8, 50) - 1900, arr: hm(8, 50) - 1000 }, Leg::FromVia { via: 0, to: y, dep: hm(8, 50) - 1000, arr: hm(8, 50) }]);
    assert_eq!((rides0(&js), js[0].dep), (vec![(w.t(from_y[0]), 0, 1)], hm(8, 50) - 1900));
    // the destination 6 min from the place: on foot from it after a 10 min stay, sooner than the 09:20 from Y
    let egr_t = [(z, 0), (t, 120)];
    let via = [Via { to_dest: Some(360), ..place(600) }];
    let js = w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_t, &w.none) });
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(to_x), 0, 1)], hm(8, 46)));
    assert_eq!(js[0].legs[2..], [Leg::ToVia { via: 0, from: x, dep: hm(8, 10), arr: hm(8, 30) }, Leg::FromVia { via: 0, to: NONE, dep: hm(8, 40), arr: hm(8, 46) }]);
    // also in a range, and on board the bus to X
    assert!(w.plan(&Query { via: &via, window: hm(1, 0), ..query(hm(7, 30), &acc_, &egr_t, &w.none) }).iter().any(|j| j.arr == hm(8, 46)));
    let ob = Onboard { trip: w.t(to_x), date: QD, next_pos: 1 };
    let js = w.plan(&Query { via: &via, onboard: Some(ob), ..query(hm(8, 5), &[], &egr_t, &w.none) });
    assert_eq!(js[0].arr, hm(8, 46));
}

#[test]
fn via_station_walked_on_from_but_not_between_its_own_stops() {
    let mut b = Builder::new();
    let (a, v1, v2, y, z) = (b.stop("A"), b.stop("V1"), b.stop("V2"), b.stop("Y"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let (av, vz, yz) = (b.pattern(l, &[a, v1]), b.pattern(l, &[v2, z]), b.pattern(l, &[y, z]));
    let t1 = b.trip(av, &[hm(8, 0), hm(8, 10)]);
    b.trip(vz, &[hm(8, 20), hm(8, 40)]);
    let on = b.trip(yz, &[hm(8, 30), hm(8, 50)]);
    let w = World::new(b);
    // V1 and V2 with no change walk between them; Y ten minutes from the station
    let (vs, arrive, leave) = ([v1, v2], [(v1, 0), (v2, 0)], [(v1, 0), (v2, 0), (y, 600)]);
    let via = [Via { stops: &vs, stay: 0, arrive: &arrive, leave: &leave, ..Default::default() }];
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let js = w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(on), 0, 1)], hm(8, 50)));
    assert_eq!(js[0].legs[2..4], [Leg::ToVia { via: 0, from: v1, dep: hm(8, 10), arr: hm(8, 10) }, Leg::FromVia { via: 0, to: y, dep: hm(8, 18), arr: hm(8, 28) }]);
}

#[test]
fn via_place_with_no_walk_to_the_destination() {
    let mut b = Builder::new();
    let (a, x, y, z) = (b.stop("A"), b.stop("X"), b.stop("Y"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let ax = b.pattern(l, &[a, x]);
    b.trip(ax, &[hm(23, 10), hm(23, 20)]);
    let w = World::new(b);
    // the place reached before the query date's midnight (the day before's 23:10), and nothing on from it to Z: no
    // journey, not one arriving at `INF` less the minutes before midnight
    let (arrive, leave) = ([(x, 600)], [(y, 60)]);
    let via = [Via { stops: &[], stay: 0, arrive: &arrive, leave: &leave, ..Default::default() }];
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    for window in [0, hm(2, 0)] {
        assert!(w.plan(&Query { via: &via, window, ..query(hm(23, 0) - DAY, &acc_, &egr_, &w.none) }).is_empty());
    }
}

#[test]
fn via_place_then_a_via_station_at_the_stop_walked_to() {
    let mut b = Builder::new();
    let (a, x, y, z) = (b.stop("A"), b.stop("X"), b.stop("Y"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let (ax, yz) = (b.pattern(l, &[a, x]), b.pattern(l, &[y, z]));
    let to_x = b.trip(ax, &[hm(8, 0), hm(8, 10)]);
    let from_y = [b.trip(yz, &[hm(8, 30), hm(8, 50)]), b.trip(yz, &[hm(8, 40), hm(9, 0)])];
    let w = World::new(b);
    // a point 5 min from X and from Y, stayed at 5 min, then the station Y, stayed at 5 min: at Y 08:25, the 2 min
    // margin and the stay, the 08:40 (not the 08:30)
    let (arrive, leave, ys) = ([(x, 300)], [(y, 300)], [y]);
    let via = [Via { stops: &[], stay: 300, arrive: &arrive, leave: &leave, ..Default::default() }, Via { stops: &ys, stay: 300, ..Default::default() }];
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let q = Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) };
    let js = w.plan(&q);
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(to_x), 0, 1), (w.t(from_y[1]), 0, 1)], hm(9, 0)));
    // (from the place as late as leaves the stay at Y before the bus)
    assert_eq!(js[0].legs[3], Leg::FromVia { via: 0, to: y, dep: hm(8, 28), arr: hm(8, 33) });
    // also in a range, and on board the bus to X
    assert!(w.plan(&Query { window: hm(1, 0), ..q }).iter().any(|j| j.arr == hm(9, 0)));
    let ob = Onboard { trip: w.t(to_x), date: QD, next_pos: 1 };
    assert_eq!(w.plan(&Query { via: &via, onboard: Some(ob), ..query(hm(8, 5), &[], &egr_, &w.none) })[0].arr, hm(9, 0));
    // the place walked to straight from the start (10 min): at Y at 08:25 after its stay, on the 08:30 after Y's
    let via = [Via { from_origin: Some(600), ..via[0] }, via[1]];
    let js = w.plan(&Query { via: &via, ..q });
    assert_eq!((rides0(&js), js[0].dep, js[0].arr), (vec![(w.t(from_y[0]), 0, 1)], hm(8, 5), hm(8, 50)));
    assert_eq!(js[0].legs[..2], [Leg::ToVia { via: 0, from: NONE, dep: hm(8, 5), arr: hm(8, 15) }, Leg::FromVia { via: 0, to: y, dep: hm(8, 20), arr: hm(8, 25) }]);
    assert!(w.plan(&Query { via: &via, window: hm(1, 0), ..q }).iter().any(|j| (j.dep, j.arr) == (hm(8, 5), hm(8, 50))));
}

#[test]
fn via_place_walked_to_and_from_the_ends_straight() {
    let mut b = Builder::new();
    let (a, s, x, y, z) = (b.stop("A"), b.stop("S"), b.stop("X"), b.stop("Y"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let (ax, yz) = (b.pattern(l, &[a, x]), b.pattern(l, &[y, z]));
    let to_x = b.trip(ax, &[hm(8, 0), hm(8, 10)]);
    let from_y = b.trip(yz, &[hm(8, 12), hm(8, 30)]);
    let w = World::new(b);
    // the place 5 min from the start and from the destination, each 15 min from S, the stop nearest to both: walked
    // to and from straight, not by S (half an hour)
    let (arrive, leave) = ([(s, 900), (x, 300)], [(s, 900), (y, 300)]);
    let place = Via { stops: &[], stay: 0, arrive: &arrive, leave: &leave, ..Default::default() };
    // from the start: on to Y in time for the 08:12, also in a range and arriving by 08:30
    let via = [Via { from_origin: Some(300), ..place }];
    let (acc_, egr_) = ([(s, 900)], [(z, 0)]);
    let q = Query { via: &via, ..query(hm(8, 0), &acc_, &egr_, &w.none) };
    for q in [q, Query { window: hm(1, 0), ..q }, Query { window: hm(1, 0), max_arr: Some(hm(8, 30)), ..q }] {
        let js = w.plan(&q);
        assert_eq!((rides0(&js), js[0].dep, js[0].arr), (vec![(w.t(from_y), 0, 1)], hm(8, 2), hm(8, 30)));
        assert_eq!(js[0].legs[0], Leg::ToVia { via: 0, from: NONE, dep: hm(8, 2), arr: hm(8, 7) });
    }
    // to the destination: there at 08:20, also arriving by then
    let via = [Via { to_dest: Some(300), ..place }];
    let (acc_, egr_) = ([(a, 0)], [(s, 900)]);
    let q = Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &w.none) };
    for q in [q, Query { window: hm(1, 0), max_arr: Some(hm(8, 20)), ..q }] {
        let js = w.plan(&q);
        assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(to_x), 0, 1)], hm(8, 20)));
        assert_eq!(js[0].legs[3], Leg::FromVia { via: 0, to: NONE, dep: hm(8, 15), arr: hm(8, 20) });
    }
}

#[test]
fn via_got_off_at_rather_than_ridden_past_and_back() {
    let mut b = Builder::new();
    let (a, v, t, z) = (b.stop("A"), b.stop("V"), b.stop("T"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let (up, down) = (b.pattern(l, &[a, v, t]), b.pattern(l, &[t, v, z]));
    let t1 = b.trip(up, &[hm(8, 0), hm(8, 10), hm(8, 20)]);
    let t2 = b.trip(down, &[hm(8, 30), hm(8, 40), hm(9, 0)]);
    let w = World::new(b);
    // up to the end of the line and back through V, or off at V for the same bus back: the same journey
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0)], [v]);
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    for window in [0, hm(1, 0)] {
        let js = w.plan(&Query { via: &via, window, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
        assert_eq!(js.len(), 1);
        assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(t2), 1, 2)], hm(9, 0)));
    }
}

#[test]
fn via_passed_seated_by_the_vehicle_that_stops_there() {
    let mut b = Builder::new();
    let (o, a, u, bb, v, z) = (b.stop("O"), b.stop("A"), b.stop("U"), b.stop("B"), b.stop("V"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (oa, ob, p) = (b.pattern(l, &[o, a]), b.pattern(l, &[o, bb]), b.pattern(l, &[a, u, bb, v, z]));
    b.trip(oa, &[hm(7, 30), hm(7, 50)]);
    b.trip(ob, &[hm(7, 30), hm(7, 55)]);
    // through the via (U or V, no stay) at U on the later one, at V on the earlier one, which skips U today
    let early = b.trip(p, &[hm(7, 40), hm(7, 45), hm(8, 0), hm(8, 10), hm(8, 30)]);
    let late = b.trip(p, &[hm(7, 55), hm(8, 0), hm(8, 20), hm(8, 25), hm(8, 45)]);
    let w = World::new(b);
    let mut live = TestLive::default();
    live.skip(QD, w.t(early), 5, 1);
    // the later one skips V, with a stale time there before the earlier one's
    live.delay(QD, w.t(late), 5, 5, 0).skip(QD, w.t(late), 5, 3);
    let l = live.map.get_mut(&(QD, w.t(late))).unwrap();
    l.set_arr_delay(3, -1200);
    l.set_dep_delay(3, -1200);
    let (acc_, egr_, vs) = ([(o, 0)], [(z, 0)], [u, v]);
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    let js = w.plan(&Query { via: &via, live: Some(&live), ..query(hm(7, 20), &acc_, &egr_, &w.none) });
    assert_eq!((rides0(&js)[1], js[0].arr), ((w.t(early), 2, 4), hm(8, 30)));
}

#[test]
fn via_walked_to_between_two_rides() {
    let mut b = Builder::new();
    let (a, x, v, z) = (b.stop("A"), b.stop("X"), b.stop("V"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let (ax, vz) = (b.pattern(l, &[a, x]), b.pattern(l, &[v, z]));
    let t = b.trip(ax, &[hm(8, 0), hm(8, 20)]);
    let from_v = b.trips_every(vz, hm(8, 25), 600, 6, &[0, 900]);
    let w = World::new(b);
    // 100 m: 77 s, and the 2 min margin: 08:23:17 at V
    let fp = footpaths(w.tt().stops.len(), &[(x, v, 100, 0), (v, x, 100, 0)]);
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0)], [v]);
    let plan = |stay: Secs| {
        let via = [Via { stops: &vs, stay, ..Default::default() }];
        w.plan(&Query { via: &via, ..query(hm(7, 50), &acc_, &egr_, &fp) })
    };
    // off at X, on foot to V, on from V as without the via
    let js = plan(0);
    assert_eq!((rides0(&js), js[0].arr), (vec![(w.t(t), 0, 1), (w.t(from_v[0]), 0, 1)], hm(8, 40)));
    assert_eq!(js[0].legs[2], Leg::Transfer { from: x, to: v, dep: hm(8, 20), arr: hm(8, 20) + 77, var_m: 100, fix_s: 0, stay: 0 });
    // the stay after the walk and the change: not before 08:28:17
    let js = plan(300);
    assert_eq!(rides0(&js)[1].0, w.t(from_v[1]));
    assert_eq!(js[0].legs[2], Leg::Transfer { from: x, to: v, dep: hm(8, 20), arr: hm(8, 20) + 77, var_m: 100, fix_s: 0, stay: 300 });
    // also in a range
    let via = [Via { stops: &vs, stay: 300, ..Default::default() }];
    let js = w.plan(&Query { via: &via, window: hm(1, 0), ..query(hm(7, 50), &acc_, &egr_, &fp) });
    assert_eq!(js.iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), [(hm(8, 0), hm(8, 50))]);
}

#[test]
fn via_at_the_first_stop_of_a_continuation() {
    let mut b = Builder::new();
    let (a, y, z, d) = (b.stop("A"), b.stop("Y"), b.stop("Z"), b.stop("D"));
    let l = b.line("1", Mode::Rail);
    // A → Y, on as the trip Z → D: seated through Z
    let (ay, zd) = (b.pattern(l, &[a, y]), b.pattern(l, &[z, d]));
    let t1 = b.trip(ay, &[hm(8, 0), hm(8, 20)]);
    let t2 = b.trip(zd, &[hm(8, 25), hm(8, 40)]);
    b.continuation(t1, t2, NONE);
    let w = World::new(b);
    let (acc_, egr_, zs) = ([(a, 0)], [(d, 0)], [z]);
    let via = [Via { stops: &zs, stay: 0, ..Default::default() }];
    for max_transfers in [5, 0] {
        let js = w.plan(&Query { via: &via, max_transfers, ..query(hm(7, 50), &acc_, &egr_, &w.none) });
        assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(t1), 0, 1), (w.t(t2), 0, 1)], 0, hm(8, 40)));
    }
}

#[test]
fn via_on_a_vehicle_left_for_an_earlier_one_that_continues() {
    let mut b = Builder::new();
    let (o, a, x, v, y, d) = (b.stop("O"), b.stop("A"), b.stop("X"), b.stop("V"), b.stop("Y"), b.stop("D"));
    let l = b.line("1", Mode::Rail);
    let (oa, ox, p, yd) = (b.pattern(l, &[o, a]), b.pattern(l, &[o, x]), b.pattern(l, &[a, x, v, y]), b.pattern(l, &[y, d]));
    let f1 = b.trip(oa, &[hm(7, 50), hm(8, 0)]);
    b.trip(ox, &[hm(7, 50), hm(8, 0)]);
    // at X the scan of A → X → V → Y gives up T1 for the earlier T0; T1 goes on as T2, seated through V
    b.trip(p, &[hm(7, 50), hm(8, 5), hm(8, 10), hm(8, 15)]);
    let t1 = b.trip(p, &[hm(8, 5), hm(8, 20), hm(8, 25), hm(8, 30)]);
    let t2 = b.trip(yd, &[hm(8, 35), hm(8, 45)]);
    b.continuation(t1, t2, NONE);
    let w = World::new(b);
    let (acc_, egr_, vs) = ([(o, 0)], [(d, 0)], [v]);
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    let js = w.plan(&Query { via: &via, ..query(hm(7, 40), &acc_, &egr_, &w.none) });
    assert_eq!((rides0(&js), js[0].transfers, js[0].arr), (vec![(w.t(f1), 0, 1), (w.t(t1), 0, 3), (w.t(t2), 0, 1)], 1, hm(8, 45)));
}

#[test]
fn via_not_passed_where_the_vehicle_skips_it() {
    let mut b = Builder::new();
    let (a, v, z) = (b.stop("A"), b.stop("V"), b.stop("Z"));
    let l = b.line("1", Mode::Rail);
    let p = b.pattern(l, &[a, v, z]);
    let t = b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]);
    let later = b.trip(p, &[hm(9, 0), hm(9, 10), hm(9, 20)]);
    let w = World::new(b);
    let mut live = TestLive::default();
    live.skip(QD, w.t(t), 3, 1).index(w.tt());
    let (acc_, egr_, vs) = ([(a, 0)], [(z, 0)], [v]);
    let via = [Via { stops: &vs, stay: 0, ..Default::default() }];
    let q = Query { via: &via, live: Some(&live), ..query(hm(7, 50), &acc_, &egr_, &w.none) };
    // the 08:00 leaves V out: through V only on the 09:00 (without the via, the 08:00)
    assert_eq!(rides0(&w.plan(&q)), vec![(w.t(later), 0, 2)]);
    assert_eq!(rides0(&w.plan(&Query { via: &[], ..q })), vec![(w.t(t), 0, 2)]);
    // on board the 08:00 before V: no way through it
    let ob = Onboard { trip: w.t(t), date: QD, next_pos: 1 };
    let q = Query { onboard: Some(ob), from: hm(8, 5), ..q };
    assert!(w.plan(&q).is_empty());
    assert_eq!(w.plan(&Query { via: &[], ..q }).len(), 1);
}

#[test]
fn departure_board() {
    let mut b = Builder::new();
    let (a, a2, z) = (b.stop("A"), b.stop("A2"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p = b.pattern(l, &[a, z]);
    let p2 = b.pattern_flags(l, &[z, a2, a], &[0, FLAG_NO_PICKUP, 0]);
    let p3 = b.pattern(l, &[a2, z]);
    let t = b.trips_every(p, hm(8, 0), 600, 4, &[0, 600]);
    b.trip(p2, &[hm(8, 1), hm(8, 2), hm(8, 3)]); // no pickup at A2, terminates at A
    let other = b.trip(p3, &[hm(8, 15), hm(8, 30)]);
    let prev_only = b.service(&[2]);
    let night = b.trip_on(p, prev_only, &[(hm(31, 55), hm(31, 55)), (hm(32, 30), hm(32, 30))]);
    let w = World::new(b);
    let ev = w.rt.departures(&[a, a2, a], QD, hm(7, 50), 4, None);
    let got: Vec<_> = ev.iter().map(|e| (e.trip, e.stop, e.dep, e.date)).collect();
    assert_eq!(
        got,
        vec![(w.t(night), a, hm(7, 55), QD - 1), (w.t(t[0]), a, hm(8, 0), QD), (w.t(t[1]), a, hm(8, 10), QD), (w.t(other), a2, hm(8, 15), QD)]
    );
    assert!(ev.iter().all(|e| e.pos == 0 && e.live_dep == e.dep && !e.cancelled));
    // Runs on into the next service date.
    let ev = w.rt.departures(&[a], QD, hm(8, 25), 5, None);
    assert_eq!(ev.iter().map(|e| (e.dep, e.date)).collect::<Vec<_>>(), vec![(hm(8, 30), QD), (DAY + hm(8, 0), QD + 1), (DAY + hm(8, 10), QD + 1), (DAY + hm(8, 20), QD + 1), (DAY + hm(8, 30), QD + 1)]);
    assert!(w.rt.departures(&[a], QD, hm(8, 0), 0, None).is_empty());
    assert!(w.rt.departures(&[z], QD, hm(8, 0), 3, None).iter().all(|e| e.stop == z));

    // Live: the 08:00 is 12 min late (after the 08:10), the 08:20 is cancelled.
    let mut live = TestLive::default();
    live.delay(QD, w.t(t[0]), 2, 0, 720);
    live.cancel(QD, w.t(t[2]));
    let ev = w.rt.departures(&[a], QD, hm(8, 5), 4, Some(&live));
    let got: Vec<_> = ev.iter().map(|e| (e.trip, e.dep, e.live_dep, e.cancelled)).collect();
    assert_eq!(
        got,
        vec![
            (w.t(t[1]), hm(8, 10), hm(8, 10), false),
            (w.t(t[0]), hm(8, 0), hm(8, 12), false),
            (w.t(t[2]), hm(8, 20), hm(8, 20), true),
            (w.t(t[3]), hm(8, 30), hm(8, 30), false),
        ]
    );
}

#[test]
fn vehicles_under_way() {
    let mut b = Builder::new();
    let a = b.stop_at("A", 0.0, 0.0);
    let m = b.stop_at("M", 10_000.0, 0.0);
    let z = b.stop_at("Z", 20_000.0, 0.0);
    let l = b.line("1", Mode::Rail);
    let p = b.pattern(l, &[a, m, z]);
    let t0 = b.trip_on(p, 0, &[(hm(8, 0), hm(8, 0)), (hm(8, 10), hm(8, 14)), (hm(8, 30), hm(8, 30))]);
    let t1 = b.trip_on(p, 0, &[(hm(8, 20), hm(8, 20)), (hm(8, 30), hm(8, 34)), (hm(8, 50), hm(8, 50))]);
    let prev_only = b.service(&[2]);
    let night = b.trip_on(p, prev_only, &[(hm(32, 0), hm(32, 0)), (hm(32, 10), hm(32, 14)), (hm(32, 40), hm(32, 40))]);
    let w = World::new(b);
    let all = BBox { min: LatLon::from_xy(-1000.0, -1000.0), max: LatLon::from_xy(21_000.0, 1000.0) };
    let seg = |trip, date, pos, dwell, dep, arr| VehicleSeg { trip, date, pos, dwell, dep, arr };
    let sorted = |mut v: Vec<VehicleSeg>| {
        v.sort_by_key(|s| s.trip);
        v
    };
    // 08:05: t0 between A and M, yesterday's late-night trip too (32:05 = 08:05).
    assert_eq!(
        sorted(w.rt.vehicles(&all, QD, hm(8, 5), None)),
        sorted(vec![seg(w.t(t0), QD, 0, false, hm(8, 0), hm(8, 10)), seg(w.t(night), QD - 1, 0, false, hm(8, 0), hm(8, 10))])
    );
    // 08:12: both dwelling at M.
    let v = w.rt.vehicles(&all, QD, hm(8, 12), None);
    assert!(v.len() == 2 && v.iter().all(|s| s.dwell && s.pos == 1 && s.dep == hm(8, 14)));
    // 08:25: t0 M→Z, t1 A→M.
    assert_eq!(
        sorted(w.rt.vehicles(&all, QD, hm(8, 25), None)).iter().map(|s| (s.trip, s.pos, s.dwell)).collect::<Vec<_>>(),
        sorted(vec![seg(w.t(t0), QD, 1, false, 0, 0), seg(w.t(t1), QD, 0, false, 0, 0), seg(w.t(night), QD - 1, 1, false, 0, 0)]).iter().map(|s| (s.trip, s.pos, s.dwell)).collect::<Vec<_>>()
    );
    // A box in the middle of the second segment that contains no stop: only vehicles on that segment.
    let mid = BBox { min: LatLon::from_xy(14_000.0, -50.0), max: LatLon::from_xy(15_000.0, 50.0) };
    let v = w.rt.vehicles(&mid, QD, hm(8, 25), None);
    assert_eq!(sorted(v).iter().map(|s| s.trip).collect::<Vec<_>>(), sorted(vec![seg(w.t(t0), QD, 0, false, 0, 0), seg(w.t(night), QD, 0, false, 0, 0)]).iter().map(|s| s.trip).collect::<Vec<_>>());
    // A box beside the line: nothing. Dwelling counts only with the stop inside.
    let off = BBox { min: LatLon::from_xy(14_000.0, 500.0), max: LatLon::from_xy(15_000.0, 900.0) };
    assert!(w.rt.vehicles(&off, QD, hm(8, 25), None).is_empty());
    assert!(w.rt.vehicles(&mid, QD, hm(8, 12), None).is_empty());
    // Finished / not started.
    assert!(w.rt.vehicles(&all, QD, hm(7, 0), None).is_empty());
    assert!(w.rt.vehicles(&all, QD, hm(9, 30), None).is_empty());
    // Live: t0 20 min late → at 08:25 it is A→M (dep 08:20); cancelled t1 disappears.
    let mut live = TestLive::default();
    live.delay(QD, w.t(t0), 3, 0, 1200);
    live.cancel(QD, w.t(t1));
    let v = sorted(w.rt.vehicles(&all, QD, hm(8, 25), Some(&live)));
    assert_eq!(v, sorted(vec![seg(w.t(t0), QD, 0, false, hm(8, 20), hm(8, 30)), seg(w.t(night), QD - 1, 1, false, hm(8, 14), hm(8, 40))]));
    // Late past its scheduled end.
    let v = w.rt.vehicles(&all, QD, hm(8, 45), Some(&live));
    assert_eq!(v, vec![seg(w.t(t0), QD, 1, false, hm(8, 34), hm(8, 50))]);
}

#[test]
fn id_lookup() {
    let mut b = Builder::new();
    let (a, z) = (b.stop("A"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p = b.pattern(l, &[a, z]);
    let ids = b.trips_every(p, hm(8, 0), 600, 7, &[0, 600]);
    let w = World::new(b);
    for (i, &id) in ids.iter().enumerate() {
        assert_eq!(w.rt.find_trip(&format!("trip{i}")), Some(w.t(id)));
    }
    assert_eq!(w.rt.find_trip("trip7"), None);
    assert_eq!(w.rt.find_trip(""), None);
    // The builder gives trips 2k and 2k+1 the same journey id.
    let mut got = w.rt.find_sjyid("ch:1:sjyid:1").to_vec();
    got.sort();
    assert_eq!(got, vec![w.t(ids[2]), w.t(ids[3])]);
    assert_eq!(w.rt.find_sjyid("ch:1:sjyid:3"), &[w.t(ids[6])]);
    assert!(w.rt.find_sjyid("ch:1:sjyid:9").is_empty());
    assert!(w.rt.find_sjyid("").is_empty());
}

#[test]
fn crowfly() {
    let mut b = Builder::new();
    let s: Vec<_> = [(0.0, 0.0), (100.0, 0.0), (0.0, 290.0), (310.0, 0.0), (5000.0, 5000.0), (-299.0, 0.0)].iter().enumerate().map(|(i, &(x, y))| b.stop_at(&format!("S{i}"), x, y)).collect();
    let tt = b.build().tt;
    let fp = crowfly_footpaths(&tt, 300.0, 1.5);
    assert_eq!(fp.off.len(), tt.stops.len() + 1);
    let to = |i: usize| fp.from(s[i]).map(|(t, _, _)| t).collect::<Vec<_>>();
    assert_eq!(to(0), vec![s[1], s[2], s[5]]);
    assert_eq!(to(1), vec![s[0], s[3]]);
    assert!(to(4).is_empty());
    let (v, f) = fp.get(s[0], s[1]).unwrap();
    assert!((v as i32 - 150).abs() <= 2 && f == 0, "{v}");
    assert_eq!(fp.get(s[1], s[0]), Some((v, f)));
    // Brute force comparison on a random cloud.
    let mut b = Builder::new();
    let mut rng = Rng(7);
    for i in 0..400 {
        b.stop_at(&format!("R{i}"), rng.below(4000) as f32, rng.below(4000) as f32);
    }
    let tt = b.build().tt;
    let fp = crowfly_footpaths(&tt, 250.0, 1.0);
    for i in 0..400u32 {
        let expect: Vec<u32> = (0..400u32).filter(|&j| j != i && tt.stops[i as usize].pos.dist_m(&tt.stops[j as usize].pos) < 250.0).collect();
        assert_eq!(fp.from(i).map(|(t, _, _)| t).collect::<Vec<_>>(), expect);
    }
}

// ───────────────────────── randomised comparison with a brute-force search ─────────────────────────

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: u64) -> u64 {
        self.next() % n
    }
    fn range(&mut self, lo: i32, hi: i32) -> i32 {
        lo + self.below((hi - lo + 1) as u64) as i32
    }
}

fn random_world(seed: u64) -> (World, Footpaths) {
    random_world_conts(seed, false)
}

/// [`random_world`], with some in-seat continuations if `conts`.
fn random_world_conts(seed: u64, conts: bool) -> (World, Footpaths) {
    let mut rng = Rng(seed * 2654435761 + 1);
    // (declaration id, first departure, last arrival, line) of every trip.
    let mut runs: Vec<(usize, Secs, Secs, LineIdx)> = Vec::new();
    let mut b = Builder::new();
    let n_stops = rng.range(8, 14) as usize;
    let stops: Vec<_> = (0..n_stops).map(|i| b.stop_at(&format!("S{i}"), rng.below(3000) as f32, rng.below(3000) as f32)).collect();
    let lines = [b.line("bus", Mode::Bus), b.line("rail", Mode::Rail), b.line("tram", Mode::Tram)];
    let alt = [b.service(&[0, 1, 2, 4, 5, 6, 7]), b.service(&[3, 4, 5]), b.service(&[2, 3])];
    for _ in 0..rng.range(6, 14) {
        let len = rng.range(2, 6) as usize;
        let mut seq = Vec::new();
        while seq.len() < len {
            let s = stops[rng.below(n_stops as u64) as usize];
            if !seq.contains(&s) {
                seq.push(s);
            }
        }
        let flags: Vec<u8> = (0..len)
            .map(|_| match rng.below(12) {
                0 => FLAG_NO_PICKUP,
                1 => FLAG_NO_DROPOFF,
                _ => 0,
            })
            .collect();
        let line = lines[rng.below(3) as usize];
        let p = b.pattern_flags(line, &seq, &flags);
        // Same running and dwell times for all trips of a pattern → no overtaking.
        let mut offs = vec![(0, 0)];
        for i in 1..len {
            let arr = offs[i - 1].1 + rng.range(2, 12) * 60;
            offs.push((arr, arr + rng.range(0, 2) * 30));
        }
        let mut t = rng.range(4 * 60, 9 * 60) * 60;
        let headway = rng.range(4, 50) * 60;
        // Some patterns run round the clock (trips of two service dates interleave).
        let until = if rng.below(4) == 0 { rng.range(28, 34) } else { rng.range(20, 27) } * 3600;
        while t < until {
            let service = if rng.below(4) == 0 { alt[rng.below(3) as usize] } else { 0 };
            let times: Vec<_> = offs.iter().map(|&(a, d)| (t + a, t + d)).collect();
            let id = b.trip_on(p, service, &times);
            runs.push((id, times[0].1, times[len - 1].0, line));
            t += headway;
        }
    }
    if conts {
        for _ in 0..rng.range(4, 12) {
            let a = runs[rng.below(runs.len() as u64) as usize];
            let next: Vec<_> = runs.iter().filter(|r| r.0 != a.0 && r.3 == a.3 && (0..=3 * 3600).contains(&(r.1 - a.2))).collect();
            if !next.is_empty() {
                b.continuation(a.0, next[rng.below(next.len() as u64) as usize].0, NONE);
            }
        }
    }
    let built = b.build();
    let fp = crowfly_footpaths(&built.tt, 500.0, 1.3);
    let none = footpaths(built.tt.stops.len(), &[]);
    (World { rt: Router::new(Arc::new(built.tt)), trips: built.trips, none }, fp)
}

const INF: Secs = Secs::MAX;

/// Brute-force round-based search with the engine's documented semantics for
/// one origin departure `tau`: Pareto front as (rides, arrival).
/// `seed_until`: latest origin departure whose first ride may be used.
/// With vias, labels per layer (vias gone through): getting off at a stop of
/// the next via reaches it in the next layer after the stay, passing one with
/// stay 0 rides on in the next layer (unless it skips the stop), walking to
/// one (from the origin or after a ride) boards there in the next layer after
/// the stay; the destination is reached from the last layer. A via's place is
/// reached from the stops of its `arrive` list (from the origin straight),
/// and left for those of its `leave` list (for the destination straight; on
/// through the vias after it that have the stop), not from one of its own
/// stops to another.
fn oracle(tt: &Timetable, q: &Query, tau: Secs, seed_until: Secs) -> Vec<(usize, Secs)> {
    let n = tt.stops.len();
    let k_max = (q.max_transfers as usize + 1).min(MAX_RIDES);
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    let nl = vias.len() + 1;
    let of = |l: usize, s: StopIdx| vias.get(l).is_some_and(|v| v.stops.contains(&s));
    let mut acc = vec![INF; n];
    for &(s, a) in q.access {
        acc[s as usize] = acc[s as usize].min(a);
    }
    let mut ready = vec![vec![vec![INF; n]; nl]; k_max + 1];
    let mut ride = vec![vec![vec![INF; n]; nl]; k_max + 1];
    // the place of the via before a layer reached (from a stop not its own, from one of its own) after k rides
    let mut place = vec![vec![[INF; 2]; nl]; k_max + 1];
    let pick = |v: [Secs; 2], own: bool| if own { v[0] } else { v[0].min(v[1]) };
    let (w0, to_dest) = via_walks(q);
    // boarding at the first via's `leave` stops, its place walked to from the origin (and through the vias after it
    // that have the stop)
    let mut vseed = vec![vec![INF; n]; nl];
    if nl > 1 && w0 != INF {
        for &(t, w) in vias[0].leave {
            let (mut l, mut r) = (1, tau + w0 + vias[0].stay + w);
            loop {
                vseed[l][t as usize] = vseed[l][t as usize].min(r);
                if !of(l, t) {
                    break;
                }
                r += vias[l].stay;
                l += 1;
            }
        }
    }
    for s in 0..n {
        if acc[s] != INF {
            let (mut l, mut t) = (0, tau + acc[s]);
            loop {
                ready[0][l][s] = t;
                if !of(l, s as StopIdx) {
                    break;
                }
                t += vias[l].stay;
                l += 1;
            }
        }
    }
    let mut front = Vec::new();
    let mut best = INF;
    for k in 1..=k_max {
        for d in -1..=1 {
            let date = q.date + d;
            for t in 0..tt.trips.len() as TripIdx {
                if !tt.trip_active(t, date) || q.modes & tt.trip_line(t).mode.bit() == 0 {
                    continue;
                }
                let p = tt.trips[t as usize].pattern;
                let (stops, flags) = (tt.pattern_stops(p), tt.pattern_flags(p));
                for i in 0..stops.len() - 1 {
                    let s = stops[i] as usize;
                    let (_, dep, skip) = live_times(tt, q, t, date, i);
                    if flags[i] & FLAG_NO_PICKUP != 0 || skip {
                        continue;
                    }
                    for l in 0..nl {
                        let r0 = ready[0][l][s];
                        let seeded = |r: Secs| r != INF && dep >= r && dep <= seed_until.saturating_add(r - tau);
                        let ok = if k == 1 {
                            // (not before a via without stay at its own stop: the next layer boards there as early)
                            (seeded(r0) || seeded(vseed[l][s])) && !(of(l, s as StopIdx) && vias[l].stay == 0)
                        } else {
                            // Dominated labels (not better than every lower round) are not
                            // expanded; from an access stop only trips leaving before
                            // one could have walked there are boarded in later rounds.
                            let r = ready[k - 1][l][s];
                            r != INF && (0..k - 1).all(|j| ready[j][l][s] > r) && dep >= r && dep < r0
                        };
                        if !ok {
                            continue;
                        }
                        let mut lay = l;
                        for j in i + 1..stops.len() {
                            let sj = stops[j];
                            let (arr, dep, skip) = live_times(tt, q, t, date, j);
                            if flags[j] & FLAG_NO_DROPOFF == 0 && !skip {
                                let (mut m, mut a) = (lay, arr);
                                loop {
                                    let r = &mut ride[k][m][sj as usize];
                                    *r = (*r).min(a);
                                    if !of(m, sj) {
                                        break;
                                    }
                                    a += vias[m].stay;
                                    m += 1;
                                }
                            }
                            // Passing an access stop where one could have walked to
                            // and boarded this trip: the rest is the shorter journey's.
                            if k >= 2 && lay == 0 && j + 1 < stops.len() && flags[j] & FLAG_NO_PICKUP == 0 && !skip && dep >= ready[0][0][sj as usize] {
                                break;
                            }
                            while !skip && of(lay, sj) && vias[lay].stay == 0 {
                                lay += 1;
                            }
                        }
                    }
                }
            }
        }
        for l in 0..nl {
            for s in 0..n {
                let a = ride[k][l][s];
                if a == INF {
                    continue;
                }
                ready[k][l][s] = ready[k][l][s].min(a + q.transfer_margin);
                for (to, v, f) in q.footpaths.from(s as StopIdx) {
                    let w = walk_secs(v as f32, f as f32, q.walk_speed).ceil() as Secs;
                    if w <= q.max_walk && to as usize != s {
                        let (mut m, mut t) = (l, a + w + q.transfer_margin);
                        loop {
                            let r = &mut ready[k][m][to as usize];
                            *r = (*r).min(t);
                            if !of(m, to) {
                                break;
                            }
                            t += vias[m].stay;
                            m += 1;
                        }
                    }
                }
            }
        }
        // the vias' places: walked to, and on from them
        for l in 0..nl - 1 {
            let v = &vias[l];
            for &(s, w) in v.arrive {
                let a = ride[k][l][s as usize];
                if a != INF {
                    let p = &mut place[k][l + 1][of(l, s) as usize];
                    *p = (*p).min(a + w);
                }
            }
            for &(t, w) in v.leave {
                let b = pick(place[k][l + 1], of(l, t));
                if b != INF {
                    // (and through the vias after it that have the stop)
                    let (mut m, mut r) = (l + 1, b + v.stay + w + q.transfer_margin);
                    loop {
                        ready[k][m][t as usize] = ready[k][m][t as usize].min(r);
                        if !of(m, t) {
                            break;
                        }
                        r += vias[m].stay;
                        m += 1;
                    }
                }
            }
        }
        let last = &ride[k][nl - 1];
        let mut arr = q.egress.iter().filter(|e| last[e.0 as usize] != INF).map(|e| last[e.0 as usize] + e.1).min().unwrap_or(INF);
        if nl > 1 {
            let p = place[k][nl - 1][0].min(place[k][nl - 1][1]);
            if p != INF && to_dest != INF {
                arr = arr.min(p + vias[nl - 2].stay + to_dest);
            }
        }
        if arr < best {
            best = arr;
            front.push((k, arr));
        }
    }
    front
}

/// Seconds from the origin straight to the first via's place, and from the last via's place straight to the
/// destination (`INF`: not walked so).
fn via_walks(q: &Query) -> (Secs, Secs) {
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    let w = |x: Option<Secs>| x.filter(|&x| x >= 0).unwrap_or(INF);
    (vias.first().map_or(INF, |v| w(v.from_origin)), vias.last().map_or(INF, |v| w(v.to_dest)))
}

/// Expected result of a range query: Pareto set of (dep, rides, arr) over all seeds.
fn oracle_range(tt: &Timetable, q: &Query) -> Vec<(Secs, usize, Secs)> {
    let mut taus = Vec::new();
    // the first via's `leave` stops, walked to from the origin through its place
    let mut starts: Vec<(StopIdx, Secs)> = q.access.to_vec();
    if let Some(v) = q.via.first() {
        let w0 = via_walks(q).0;
        for &(t, w) in v.leave {
            if w0 != INF {
                starts.push((t, w0 + v.stay + w));
            }
        }
    }
    for (i, &(s, a)) in starts.iter().enumerate() {
        // (and after the stays at the vias the stop is one of: from the first on, or the second after its place)
        let mut ways = vec![a];
        for v in q.via.iter().take(MAX_VIA).skip((i >= q.access.len()) as usize).take_while(|v| v.stops.contains(&s)) {
            ways.push(ways[ways.len() - 1] + v.stay);
        }
        for &(p, pos) in tt.stop_patterns(s) {
            let pat = &tt.patterns[p as usize];
            for t in pat.trips_off..pat.trips_off + pat.n_trips {
                for d in -1..=1 {
                    if tt.trip_active(t, q.date + d) {
                        let (_, dep, _) = live_times(tt, q, t, q.date + d, pos as usize);
                        for &a in &ways {
                            if dep - a >= q.from && dep - a <= q.from + q.window {
                                taus.push(dep - a);
                            }
                        }
                    }
                }
            }
        }
    }
    taus.sort();
    taus.dedup();
    let mut all = Vec::new();
    for &tau in &taus {
        for (k, arr) in oracle(tt, q, tau, q.from + q.window) {
            all.push((tau, k, arr));
        }
    }
    let dominated = |a: &(Secs, usize, Secs)| all.iter().any(|b| b != a && b.0 >= a.0 && b.1 <= a.1 && b.2 <= a.2);
    let mut out: Vec<_> = all.iter().filter(|a| !dominated(a)).copied().collect();
    out.sort();
    out.dedup();
    out
}

#[derive(Clone)]
struct Case {
    acc: Vec<(StopIdx, Secs)>,
    egr: Vec<(StopIdx, Secs)>,
    date: Date,
    from: Secs,
    window: Secs,
    max_transfers: u8,
    margin: Secs,
    speed: f32,
    max_walk: Secs,
    modes: u16,
}

impl Case {
    fn q<'a>(&'a self, fp: &'a Footpaths) -> Query<'a> {
        let mut q = Query::new(self.date, self.from, &self.acc, &self.egr, fp);
        q.window = self.window;
        q.max_transfers = self.max_transfers;
        q.transfer_margin = self.margin;
        q.walk_speed = self.speed;
        q.max_walk = self.max_walk;
        q.modes = self.modes;
        q
    }
}

fn random_case(rng: &mut Rng, n_stops: usize) -> Case {
    let (mut acc, mut egr) = (Vec::new(), Vec::new());
    for _ in 0..rng.range(1, 3) {
        acc.push((rng.below(n_stops as u64) as StopIdx, rng.range(0, 8) * 45));
    }
    let n_egr = rng.range(1, 3) as usize;
    while egr.len() < n_egr {
        let s = rng.below(n_stops as u64) as StopIdx;
        if acc.iter().all(|a| a.0 != s) {
            egr.push((s, rng.range(0, 8) * 45));
        }
    }
    let from = match rng.below(4) {
        0 => rng.range(0, 3 * 3600),          // after midnight: yesterday's late trips
        1 => rng.range(22 * 3600, 25 * 3600), // late: runs into tomorrow
        _ => rng.range(5 * 3600, 21 * 3600),
    };
    Case {
        acc,
        egr,
        // Mostly mid-calendar; sometimes at or just beyond its edges, where a
        // neighbouring service date has no trips at all.
        date: if rng.below(5) == 0 { D0 + [-1, 0, N_DAYS as i32 - 1, N_DAYS as i32][rng.below(4) as usize] } else { D0 + rng.range(2, 6) },
        from,
        window: 0,
        max_transfers: rng.range(0, 4) as u8,
        margin: rng.range(0, 4) * 60,
        speed: [0.8, 1.3, 1.8][rng.below(3) as usize],
        max_walk: [200, 600, 900][rng.below(3) as usize],
        modes: if rng.below(5) == 0 { Mode::Bus.bit() | Mode::Rail.bit() } else { ALL_MODES },
    }
}

#[test]
fn random_earliest_arrival_matches_brute_force() {
    let mut found = 0;
    for seed in 1..=60 {
        let (w, fp) = random_world(seed);
        let mut rng = Rng(seed * 977 + 5);
        for _ in 0..25 {
            let case = random_case(&mut rng, w.tt().stops.len());
            let q = case.q(&fp);
            let js = w.plan(&q);
            let mut got: Vec<_> = js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect();
            got.sort();
            let want = oracle(w.tt(), &q, q.from, INF - 100_000);
            assert_eq!(got, want, "seed {seed} from {} date {}", q.from, q.date);
            found += js.len();
        }
    }
    assert!(found > 1000, "too few journeys to mean anything: {found}");
}

#[test]
fn random_range_matches_brute_force() {
    let mut found = 0;
    for seed in 1..=40 {
        let (w, fp) = random_world(seed + 100);
        let mut rng = Rng(seed * 31 + 3);
        for _ in 0..12 {
            let mut case = random_case(&mut rng, w.tt().stops.len());
            case.window = rng.range(1, 16) * 900;
            let q = case.q(&fp);
            let js = w.plan(&q);
            let got: Vec<_> = {
                let mut v: Vec<_> = js.iter().map(|j| (j.dep, j.transfers as usize + 1, j.arr)).collect();
                v.sort();
                v
            };
            let want = oracle_range(w.tt(), &q);
            assert_eq!(got, want, "seed {seed} from {} window {} date {}", q.from, q.window, q.date);
            found += js.len();
        }
    }
    assert!(found > 2000, "too few journeys to mean anything: {found}");
}

#[test]
fn random_via_matches_brute_force() {
    let mut found = 0;
    for seed in 1..=30 {
        let (w, fp) = random_world(seed + 300);
        let n = w.tt().stops.len() as u64;
        let mut rng = Rng(seed * 61 + 7);
        for _ in 0..20 {
            let mut case = random_case(&mut rng, n as usize);
            if rng.below(2) == 0 {
                case.window = rng.range(1, 16) * 900;
            }
            // one to three vias of one or two stops each (one of them often an end of the journey), or none; half of them
            // places too, walked to from and on to up to three stops each (their own ones among them, at no time)
            let nv = rng.range(1, 3) as usize;
            let stops: Vec<Vec<StopIdx>> = (0..nv).map(|_| (0..rng.range(0, 2)).map(|_| rng.below(n) as StopIdx).collect()).collect();
            let walks = |rng: &mut Rng, own: &[StopIdx]| -> Vec<(StopIdx, Secs)> {
                let mut v: Vec<(StopIdx, Secs)> = (0..rng.range(1, 3)).map(|_| (rng.below(n) as StopIdx, rng.range(0, 20) * 45)).collect();
                v.extend(own.iter().map(|&s| (s, 0)));
                // (each stop once, as `Via` asks)
                v.sort_by_key(|&(s, w)| (s, -w));
                v.dedup_by_key(|x| x.0);
                v
            };
            let places: Vec<Option<[Vec<(StopIdx, Secs)>; 2]>> = stops.iter().map(|s| (s.is_empty() || rng.below(2) == 0).then(|| [walks(&mut rng, s), walks(&mut rng, s)])).collect();
            // the first walked to straight from the origin, the destination straight from the last (or not)
            let (from_origin, to_dest) = ((rng.below(2) == 0).then(|| rng.range(0, 20) * 90), (rng.below(2) == 0).then(|| rng.range(0, 20) * 90));
            let via: Vec<Via> = stops
                .iter()
                .zip(&places)
                .map(|(s, p)| {
                    let (arrive, leave) = p.as_ref().map_or((&[][..], &[][..]), |p| (&p[0][..], &p[1][..]));
                    Via { stops: s, stay: [0, 0, 60, 300, 900][rng.below(5) as usize], arrive, leave, from_origin, to_dest }
                })
                .collect();
            // sometimes no stop near an end that is walked from or to the via straight: the walk is the only way
            if from_origin.is_some() && rng.below(3) == 0 {
                case.acc.clear();
            }
            if to_dest.is_some() && rng.below(3) == 0 {
                case.egr.clear();
            }
            let q = Query { via: &via, ..case.q(&fp) };
            let js = w.plan(&q);
            if q.window == 0 {
                let mut got: Vec<_> = js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect();
                got.sort();
                assert_eq!(got, oracle(w.tt(), &q, q.from, INF - 100_000), "seed {seed} from {} date {} via {via:?}", q.from, q.date);
            } else {
                let mut got: Vec<_> = js.iter().map(|j| (j.dep, j.transfers as usize + 1, j.arr)).collect();
                got.sort();
                assert_eq!(got, oracle_range(w.tt(), &q), "seed {seed} from {} window {} date {} via {via:?}", q.from, q.window, q.date);
            }
            found += js.len();
        }
    }
    assert!(found > 600, "too few journeys to mean anything: {found}");
}

/// With random delays, cancellations and skipped stops every journey must
/// still be feasible, and (delays can make trips overtake, which the pattern
/// scan handles heuristically) never better than the exhaustive search.
#[test]
fn random_live_journeys_are_feasible() {
    let mut exact = 0;
    let mut total = 0;
    for seed in 1..=40 {
        let (w, fp) = random_world(seed + 500);
        let tt = w.tt();
        let mut rng = Rng(seed * 131 + 9);
        let mut live = TestLive::default();
        for t in 0..tt.trips.len() as TripIdx {
            let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
            for date in D0 + 1..D0 + 8 {
                match rng.below(10) {
                    0 => {
                        live.delay(date, t, n, rng.below(n as u64) as usize, rng.range(1, 30) * 60);
                    }
                    1 => {
                        live.delay(date, t, n, 0, rng.range(-2, 5) * 30);
                    }
                    2 => {
                        live.cancel(date, t);
                    }
                    3 => {
                        live.skip(date, t, n, rng.below(n as u64) as usize);
                    }
                    _ => {}
                }
            }
        }
        for _ in 0..15 {
            let case = random_case(&mut rng, tt.stops.len());
            let mut q = case.q(&fp);
            q.live = Some(&live);
            let js = w.plan(&q);
            let want = oracle(tt, &q, q.from, INF - 100_000);
            let mut got: Vec<_> = js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect();
            got.sort();
            for &(k, arr) in &got {
                let best = want.iter().filter(|o| o.0 <= k).map(|o| o.1).min();
                assert!(best.is_some_and(|b| b <= arr), "seed {seed}: journey better than exhaustive search");
            }
            total += 1;
            exact += (got == want) as usize;
            // Range queries: validity only (checked inside `plan`).
            q.window = 3600;
            w.plan(&q);
        }
    }
    // Overtaking makes the scan heuristic; it should still be optimal almost always.
    println!("live: {exact} of {total} queries match the exhaustive search");
    assert!(exact * 100 >= total * 90, "only {exact} of {total} live queries optimal");
}

#[test]
fn scratch_is_clean_between_queries_and_threads() {
    let (w, fp) = random_world(4242);
    let n = w.tt().stops.len();
    let mut rng = Rng(99);
    let mut cases = Vec::new();
    for _ in 0..40 {
        let mut c = random_case(&mut rng, n);
        c.window = if rng.below(2) == 0 { 0 } else { 5400 };
        cases.push(c);
    }
    let run = |c: &Case| w.rt.plan(&c.q(&fp));
    // Reference: each query on a fresh thread (fresh scratch).
    let reference: Vec<_> = cases.iter().map(|c| std::thread::scope(|s| s.spawn(|| run(c)).join().unwrap())).collect();
    // Same thread, interleaved order.
    for i in (0..cases.len()).rev().chain(0..cases.len()) {
        assert_eq!(run(&cases[i]), reference[i]);
    }
    // Many threads at once.
    std::thread::scope(|s| {
        for t in 0..8 {
            let (cases, reference, run) = (&cases, &reference, &run);
            s.spawn(move || {
                for r in 0..5 {
                    for i in 0..cases.len() {
                        let i = (i * 7 + t + r) % cases.len();
                        assert_eq!(run(&cases[i]), reference[i]);
                    }
                }
            });
        }
    });
    // A router for another timetable on the same thread re-sizes the scratch.
    let (w2, fp2) = random_world(4243);
    let (acc, egr) = ([(0, 0)], [(3, 0)]);
    w2.plan(&Query::new(QD, hm(8, 0), &acc, &egr, &fp2));
    assert_eq!(run(&cases[0]), reference[0]);
}

/// The bound is on the arrival at the destination, with each egress stop's own walk.
#[test]
fn latest_arrival_bound_two_egress_stops() {
    let mut b = Builder::new();
    let (a, m, z) = (b.stop("A"), b.stop("M"), b.stop("Z"));
    let l = b.line("1", Mode::Bus);
    let p = b.pattern(l, &[a, m, z]);
    b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]);
    let w = World::new(b);
    // From M it is a 15 min walk (there at 08:25), from Z one minute (08:21).
    let (acc, egr) = ([(a, 0)], [(m, 900), (z, 60)]);
    let mut q = query(hm(7, 55), &acc, &egr, &w.none);
    let arrs = |q: &Query| w.plan(q).iter().map(|j| j.arr).collect::<Vec<_>>();
    assert_eq!(arrs(&q), vec![hm(8, 21)]);
    q.max_arr = Some(hm(8, 21));
    assert_eq!(arrs(&q), vec![hm(8, 21)]);
    // M is reached well before the bound, but the walk from it ends after it.
    q.max_arr = Some(hm(8, 21) - 1);
    assert!(arrs(&q).is_empty());
}

/// A latest-arrival bound only removes journeys: the answer has the
/// departures, arrivals and changes of the unbounded one without the journeys
/// that arrive late. (Which of two options that tie on all three is named
/// can differ: labels the bound suppresses change the order patterns are
/// scanned in. An earliest-arrival search fixes no departure, so there the
/// tie is on arrival and changes only.)
#[test]
fn random_bound_equals_filtered_plan() {
    let mut cut = 0;
    for seed in 1..=40 {
        let (w, fp) = random_world(seed + 900);
        let tt = w.tt();
        let mut rng = Rng(seed * 53 + 7);
        let mut live = TestLive::default();
        if seed % 2 == 0 {
            for t in 0..tt.trips.len() as TripIdx {
                let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
                for date in D0 + 1..D0 + 8 {
                    match rng.below(12) {
                        0 => {
                            live.delay(date, t, n, rng.below(n as u64) as usize, rng.range(1, 30) * 60);
                        }
                        1 => {
                            live.cancel(date, t);
                        }
                        _ => {}
                    }
                }
            }
        }
        for _ in 0..15 {
            let mut case = random_case(&mut rng, tt.stops.len());
            case.window = [0, 1800, 3 * 3600, 6 * 3600][rng.below(4) as usize];
            let mut q = case.q(&fp);
            if seed % 2 == 0 {
                q.live = Some(&live);
            }
            let all = w.plan(&q);
            let mut bounds: Vec<Secs> = all.iter().flat_map(|j| [j.arr, j.arr - 1]).collect();
            bounds.push(q.from + rng.range(0, 4 * 3600));
            for _ in 0..3 {
                let m = bounds[rng.below(bounds.len() as u64) as usize];
                let want: Vec<_> = all.iter().filter(|j| j.arr <= m).cloned().collect();
                q.max_arr = Some(m);
                let fixed_dep = q.window > 0;
                let key = |js: &[Journey]| js.iter().map(|j| (if fixed_dep { j.dep } else { 0 }, j.arr, j.transfers)).collect::<Vec<_>>();
                assert_eq!(key(&w.plan(&q)), key(&want), "seed {seed} from {} window {} bound {m}", q.from, q.window);
                cut += (want.len() < all.len()) as usize;
            }
            q.max_arr = None;
        }
    }
    assert!(cut > 300, "too few bounds that cut anything: {cut}");
}

// ───────────────────────── per-pattern delay bounds = global look-back ─────────────────────────

/// Random live data on `dates`: delays that differ by position, early
/// running, cancellations, skipped stops, and a few trips ~3 h late.
fn random_live(rng: &mut Rng, tt: &Timetable, dates: &[Date]) -> TestLive {
    let mut live = TestLive::default();
    for t in 0..tt.trips.len() as TripIdx {
        let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
        for &date in dates {
            match rng.below(14) {
                0 => {
                    live.delay(date, t, n, rng.below(n as u64) as usize, rng.range(1, 14) * 60);
                }
                1 => {
                    // Early, within what the router assumes.
                    live.delay(date, t, n, 0, -rng.range(1, EARLY_SLACK / 30) * 30);
                }
                2 => {
                    live.cancel(date, t);
                }
                3 => {
                    live.skip(date, t, n, rng.below(n as u64) as usize);
                }
                4 | 5 => {
                    // Different at every position, sometimes catching up.
                    let l = live.map.entry((date, t)).or_insert_with(|| TripLive::with_stops(n));
                    l.resize_stops(n);
                    // Runs take at least 2 min: catching up by 2 min a stop keeps times in order.
                    let mut d = rng.range(-EARLY_SLACK / 60, 10) * 60;
                    for i in 0..n {
                        l.set_arr_delay(i, d);
                        l.set_dep_delay(i, d + rng.range(0, 1) * 60);
                        d = (d + rng.range(-2, 4) * 60).max(-EARLY_SLACK);
                    }
                    l.observed_pos = -1;
                    if rng.below(3) == 0 {
                        for i in 0..n {
                            if rng.below(4) == 0 {
                                l.set_skipped(i, true);
                            }
                        }
                    }
                }
                _ => {}
            }
        }
    }
    // The outliers that dictate `max_delay`, as on the real feed (2 h 55 min).
    for _ in 0..rng.range(1, 3) {
        let t = rng.below(tt.trips.len() as u64) as TripIdx;
        let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
        let date = dates[rng.below(dates.len() as u64) as usize];
        live.delay(date, t, n, rng.below(n as u64) as usize, 10_478 - rng.range(0, 60) * 60);
    }
    live.index(tt);
    live
}

/// The router with per-date, per-pattern and per-stop delay bounds returns
/// exactly what it returns when it looks back by the global `max_delay`
/// everywhere (`GlobalOnly`, the `LiveView` defaults).
#[test]
fn live_bounds_match_global_lookback() {
    const SEEDS: u64 = 200;
    let (mut queries, mut journeys, mut live_rides, mut identical) = (0, 0, 0, 0);
    for seed in 1..=SEEDS {
        let (w, fp) = random_world_conts(seed + 900, true);
        let tt = w.tt();
        let mut rng = Rng(seed * 7919 + 1);
        // Live data on a few dates only: queries see dates with and without it.
        let first = D0 + rng.range(1, 5);
        let dates: Vec<Date> = (first..first + rng.range(1, 3)).collect();
        let live = random_live(&mut rng, tt, &dates);
        let global = GlobalOnly(&live);
        assert!(live.max_delay() > 6000);
        for _ in 0..30 {
            let mut case = random_case(&mut rng, tt.stops.len());
            case.window = [0, 0, 1800, 7200][rng.below(4) as usize];
            let mut q = case.q(&fp);
            if rng.below(6) == 0 {
                let t = rng.below(tt.trips.len() as u64) as TripIdx;
                let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
                let date = q.date + rng.range(-1, 1);
                if tt.trip_active(t, date) {
                    q.onboard = Some(Onboard { trip: t, date, next_pos: rng.below(n as u64) as u16 });
                }
            }
            q.live = Some(&live);
            let got = w.rt.plan(&q);
            q.live = Some(&global);
            let want = w.rt.plan(&q);
            // An earliest-arrival search (window 0) rides the first trip of
            // every line in one pass: of two options that tie on arrival and
            // changes it keeps whichever is found first, so its departure
            // depends on the scan order like the legs do. A range search has
            // one departure per pass, the later one first.
            let fixed_dep = q.window > 0 || q.onboard.is_some();
            let key = |js: &[Journey]| js.iter().map(|j| (if fixed_dep { j.dep } else { 0 }, j.arr, j.transfers)).collect::<Vec<_>>();
            assert_eq!(key(&got), key(&want), "seed {seed} date {} from {} window {} onboard {:?}", q.date, q.from, q.window, q.onboard.map(|o| (o.trip, o.date)));
            // Leg for leg too, except where two vehicles reach a stop at the
            // same time: which one a label keeps depends on the order patterns
            // are scanned in, which depends on the stop windows.
            identical += (got == want) as usize;
            queries += 1;
            journeys += got.len();
            for j in &got {
                live_rides += j.legs.iter().filter(|l| matches!(l, Leg::Ride { trip, date, .. } if live.map.contains_key(&(*date, *trip)))).count();
            }
            // Departure boards: same events in the same order.
            let stops: Vec<StopIdx> = (0..rng.range(1, 3)).map(|_| rng.below(tt.stops.len() as u64) as StopIdx).collect();
            let limit = rng.range(1, 12) as usize;
            assert_eq!(w.rt.departures(&stops, q.date, q.from, limit, Some(&live)), w.rt.departures(&stops, q.date, q.from, limit, Some(&global)), "seed {seed}: departures");
        }
    }
    println!("{queries} queries, {journeys} journeys, {live_rides} rides on trips with live data; {identical} queries identical leg for leg");
    assert!(journeys > 1500 && live_rides > 300, "too little to mean anything: {journeys} journeys, {live_rides} live rides");
}

/// A stop that a pattern calls at twice gets the larger of the two delays,
/// and only the dates with most live trips get per-pattern and per-stop bounds.
#[test]
fn delay_index_repeated_stops_and_many_dates() {
    let mut b = Builder::new();
    let (a, x, c, d) = (b.stop("A"), b.stop("X"), b.stop("C"), b.stop("D"));
    let line = b.line("loop", Mode::Bus);
    let lp = b.pattern(line, &[a, x, c, x, d]);
    let ts = b.trips_every(lp, hm(8, 0), 3600, 3, &[0, 300, 600, 900, 1200]);
    let back = b.pattern(line, &[d, a]);
    let bs = b.trips_every(back, hm(8, 0), 3600, 3, &[0, 300]);
    let w = World::new(b);
    let tt = w.tt();
    let pat = |id: usize| tt.trips[w.t(id) as usize].pattern;
    let mut live = TestLive::default();
    // Late only from the second call at X on; another trip a minute late throughout.
    live.delay(QD, w.t(ts[0]), 5, 3, 700);
    live.delay(QD, w.t(ts[1]), 5, 0, 60);
    // One live trip on each of ten more dates: more dates than are indexed in full.
    let sparse: Vec<Date> = (1..=10).map(|i| QD + i).collect();
    for &date in &sparse {
        live.delay(date, w.t(ts[2]), 5, 0, 30);
    }
    live.index(tt);
    let bd = live.delay_bounds(QD);
    assert_eq!((bd.stop(a), bd.stop(x), bd.stop(c), bd.stop(d)), (Some(60), Some(700), Some(60), Some(700)));
    assert_eq!((bd.pattern(pat(ts[0])), bd.pattern(pat(bs[0]))), (Some(700), None));
    let full = sparse.iter().filter(|&&date| !live.delay_bounds(date).pattern.is_empty()).count();
    assert_eq!(full, kante_core::DelayIndex::MAX_DATES - 1);
    for &date in &sparse {
        let bd = live.delay_bounds(date);
        // Without the per-pattern bounds every pattern looks back by the date's maximum.
        let want = if bd.pattern.is_empty() { Some(30) } else { None };
        assert_eq!((bd.max, bd.pattern(pat(ts[0])), bd.pattern(pat(bs[0]))), (30, Some(30), want), "date {date}");
    }
}

/// A train almost 3 h late is still caught, and lines without live data
/// around it are planned as without live data.
#[test]
fn very_late_train_is_still_caught() {
    let mut b = Builder::new();
    let (a, x, c) = (b.stop("A"), b.stop("X"), b.stop("C"));
    let rail = b.line("IC", Mode::Rail);
    let bus = b.line("bus", Mode::Bus);
    let ic = b.pattern(rail, &[a, x]);
    let ics = b.trips_every(ic, hm(6, 0), 3600, 16, &[0, 1800]);
    let feeder = b.pattern(bus, &[x, c]);
    b.trips_every(feeder, hm(6, 10), 1200, 50, &[0, 600]);
    let w = World::new(b);
    let mut live = TestLive::default();
    // The 06:00 runs 2 h 54 min late: it leaves A at 08:54, after the 08:00, before the 09:00.
    live.delay(QD, w.t(ics[0]), 2, 0, 10_478);
    live.index(w.tt());
    let (acc, egr) = ([(a, 0)], [(c, 0)]);
    let mut q = query(hm(8, 30), &acc, &egr, &w.none);
    q.live = Some(&live);
    let js = w.plan(&q);
    assert_eq!(rides(&js[0])[0], (w.t(ics[0]), 0, 1));
    assert_eq!(js[0].legs.iter().find_map(|l| if let Leg::Ride { dep, .. } = l { Some(*dep) } else { None }), Some(hm(6, 0) + 10_478));
    let global = GlobalOnly(&live);
    q.live = Some(&global);
    assert_eq!(w.plan(&q), js);
    // Next week nothing is live: the same as without live data.
    let mut q = Query::new(QD + 7, hm(8, 30), &acc, &egr, &w.none);
    let plain = w.plan(&q);
    q.live = Some(&live);
    assert_eq!(w.plan(&q), plain);
    assert_eq!(rides(&plain[0])[0], (w.t(ics[3]), 0, 1));
}

/// Plain plans' speed with few and many access stops (the plain range loop must stay main's), and a digest of
/// sampled plain journeys to compare with main's. Run alone, release:
/// `cargo test --release -p kante-raptor --lib plain_hot_bench -- --ignored --nocapture`.
#[test]
#[ignore]
fn plain_hot_bench() {
    for origins in [8, 120] {
        let mut b = Builder::new();
        let hub = b.stop("hub");
        let z = b.stop("end");
        let l = b.line("R", Mode::Bus);
        let p = b.pattern(l, &[hub, z]);
        b.trips_every(p, hm(8, 10), 1800, 6, &[0, 900]);
        let mut access = Vec::new();
        for i in 0..origins {
            let a = b.stop(&format!("A{i}"));
            let pa = b.pattern(l, &[a, hub]);
            access.push((a, (i * 37) % 700));
            b.trips_every(pa, hm(8, 0) + (i * 60) % 600, 600, 9, &[0, 1200 + i % 10]);
        }
        let w = World::new(b);
        let egr = [(z, 0)];
        let q = Query { window: 3600, ..query(hm(8, 0), &access, &egr, &w.none) };
        assert!(!w.rt.plan(&q).is_empty());
        let mut duration = Vec::new();
        let mut total = 0;
        let count = if origins == 8 { 1500 } else { 100 };
        for _ in 0..9 {
            let start = std::time::Instant::now();
            for _ in 0..count {
                total += std::hint::black_box(w.rt.plan(std::hint::black_box(&q))).len();
            }
            duration.push(start.elapsed().as_nanos() / count);
        }
        duration.sort();
        println!("bench: origins={origins} n={total} median {} ns/plan series {duration:?}", duration[4]);
    }
    let mut digest: u64 = 0;
    let mut total = 0;
    for seed in 1..=25 {
        let (w, fp) = random_world(seed + 120);
        let mut rng = Rng(seed * 47 + 1);
        for _ in 0..100 {
            let mut case = random_case(&mut rng, w.tt().stops.len());
            case.window = rng.range(0, 16) * 900;
            for j in w.rt.plan(&case.q(&fp)) {
                total += 1;
                for x in [j.dep as u64, j.arr as u64, j.transfers as u64] {
                    digest = digest.wrapping_mul(1000003) ^ x;
                }
                for (t, a, b) in rides(&j) {
                    digest = digest.wrapping_mul(1000003) ^ ((t as u64) << 32 | (a as u64) << 16 | b as u64);
                }
            }
        }
    }
    println!("plain sample {total} digest {digest}");
}
