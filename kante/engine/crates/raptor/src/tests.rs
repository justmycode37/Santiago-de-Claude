use crate::testutil::*;
use crate::*;
use kante_core::geo::{BBox, LatLon};
use kante_core::time::{self, Date, Secs, DAY};
use kante_core::timetable::{Guarantee, GuaranteeScope};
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
                panic!("invalid journey: {e}\n{j:#?}");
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
    let n = j.legs.len();
    // The seated ride the traveller is in: the flags of the call they got on at (none for a ride that begins in
    // the vehicle), and whether a trip it rides is not of the own feeds of that call's region.
    let mut got_on: Option<u8> = None;
    let mut foreign = false;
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
                    ensure!(to_pos > from_pos, "empty ride");
                }
                // a seated ride begins where a trip is boarded: not where it is stayed seated into
                if !stay_seated {
                    got_on = (!onboard).then_some(flags[from_pos as usize]);
                    foreign = false;
                }
                foreign |= got_on.is_some_and(|b| tt.trip_foreign_to(trip, inland_of(b)));
                // (the end of a trip the traveller stays seated past is not where they get off)
                if !matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: true, .. })) {
                    ensure!(flags[to_pos as usize] & FLAG_NO_DROPOFF == 0, "alighting where drop-off is not allowed");
                    ensure!(!got_on.is_some_and(|b| inland_ride(b, flags[to_pos as usize], foreign)), "a seated ride inside a region on another feed's trip");
                }
                ensure!(!skip_to || onboard, "alighting at a skipped stop / cancelled trip");
                ensure!(arr >= dep, "ride goes back in time");
                if !stay_seated {
                    n_rides += 1;
                }
                at = Some(stops[to_pos as usize]);
                last_arr = arr;
                prev_ride = Some((trip, date, to_pos));
                prev_was_ride = true;
            }
            Leg::Transfer { from, to, dep, arr, var_m, fix_s, guaranteed } => {
                ensure!(prev_was_ride && Some(from) == at, "transfer misplaced");
                ensure!(dep == last_arr, "transfer starts at {dep}, ride arrived {last_arr}");
                if guaranteed {
                    // A row of the feed names these stops and both vehicles; it needs its walk, no margin.
                    let a = prev_ride.ok_or("guaranteed change without a ride before")?.0;
                    let Some(Leg::Ride { trip: b, .. }) = j.legs.get(li + 1) else { return Err("guaranteed change without a ride after".into()) };
                    let rows: Vec<&Guarantee> = tt.guarantees_from(from).iter().filter(|g| g.to_stop == to && guar_side(tt, g.from_scope, g.from, a) && guar_side(tt, g.to_scope, g.to, *b)).collect();
                    ensure!(!rows.is_empty(), "no guaranteed connection {from} → {to} for these trips");
                    ensure!(rows.iter().any(|g| guar_walk(q, g) == Some(arr - dep)), "guaranteed change takes {} s", arr - dep);
                    if arr == dep {
                        ensure!(var_m == 0 && fix_s == 0, "guaranteed change without a walk has a footpath");
                    } else {
                        ensure!(q.footpaths.get(from, to) == Some((var_m, fix_s)), "no such footpath");
                    }
                    at = Some(to);
                    ready = arr;
                    prev_was_ride = false;
                    continue;
                }
                if from == to {
                    let want_fix = tt.stop_change_secs(from).saturating_sub(q.transfer_margin.max(0).min(u16::MAX as Secs) as u16);
                    ensure!(var_m == 0 && fix_s == want_fix && arr - dep == want_fix as Secs, "same-stop transfer mismatch");
                } else {
                    ensure!(q.footpaths.get(from, to) == Some((var_m, fix_s)), "no such footpath");
                    let w = walk_secs(var_m as f32, fix_s as f32, q.walk_speed).ceil() as Secs;
                    ensure!(arr - dep == w && w <= q.max_walk, "walk time");
                }
                at = Some(to);
                ready = arr + q.transfer_margin;
                prev_was_ride = false;
                ensure!(matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: false, .. })), "transfer not followed by a ride");
            }
            Leg::Egress { from, dep, arr } => {
                ensure!(li == n - 1 && prev_was_ride && Some(from) == at, "egress misplaced");
                let e = egr(from).ok_or("egress stop not in query")?;
                ensure!(dep == last_arr && arr - dep == e && arr == j.arr, "egress times");
            }
        }
    }
    ensure!(matches!(j.legs[n - 1], Leg::Egress { .. }), "no egress leg");
    ensure!(n_rides >= 1 && j.transfers as usize == n_rides - 1, "transfer count");
    ensure!(j.transfers <= q.max_transfers, "too many transfers");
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
    assert_eq!(js[0].legs[2], Leg::Transfer { from: x, to: x, dep: hm(8, 10), arr: hm(8, 10), var_m: 0, fix_s: 0, guaranteed: false });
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
    assert_eq!(js[0].legs[2], Leg::Transfer { from: x, to: y, dep: hm(8, 10), arr: hm(8, 10) + 220, var_m: 260, fix_s: 20, guaranteed: false });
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
    random_world_with(seed, conts, false)
}

/// [`random_world_full`] without guaranteed connections.
fn random_world_with(seed: u64, conts: bool, inland: bool) -> (World, Footpaths) {
    random_world_full(seed, conts, inland, false)
}

/// [`random_world_conts`]; if `inland`, half the stops lie inside one of two regions that keep their inland rides,
/// and half the patterns are of another feed. Every call there carries the region's number, of the own feed's
/// trips too (as the import numbers those stayed seated through with another feed's; where none is, the numbers
/// change nothing). Region 1 is the own feed's; region 2 another's, whose rides inside no trip here makes.
/// With `guar`, guaranteed connections of every kind between calls a few minutes apart (their own numbers too).
fn random_world_full(seed: u64, conts: bool, inland: bool, guar: bool) -> (World, Footpaths) {
    let mut rng = Rng(seed * 2654435761 + 1);
    // (its own numbers: the worlds without the rule are what they were)
    let mut rng_in = Rng(seed * 40503 + 77);
    // (declaration id, first departure, last arrival, line) of every trip.
    let mut runs: Vec<(usize, Secs, Secs, LineIdx)> = Vec::new();
    // (declaration id, stops, times, line) of every trip, for the guaranteed connections.
    let mut calls: Vec<(usize, Vec<StopIdx>, Vec<(Secs, Secs)>, LineIdx)> = Vec::new();
    let mut b = Builder::new();
    let n_stops = rng.range(8, 14) as usize;
    let stops: Vec<_> = (0..n_stops).map(|i| b.stop_at(&format!("S{i}"), rng.below(3000) as f32, rng.below(3000) as f32)).collect();
    let side: Vec<u8> = (0..n_stops).map(|_| if inland { [0, 0, 0, 0, 1, 1, 1, 2][rng_in.below(8) as usize] } else { 0 }).collect();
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
        let foreign = inland && rng_in.below(2) == 0;
        let flags: Vec<u8> = flags.iter().zip(&seq).map(|(&f, &s)| f | side[s as usize] << FLAG_INLAND_SHIFT).collect();
        let p = if foreign { b.pattern_flags(line, &seq, &flags) } else { b.own_pattern_flags(line, &seq, &flags) };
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
            calls.push((id, seq.clone(), times.clone(), line));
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
    if guar {
        let mut rg = Rng(seed * 7919 + 13);
        for _ in 0..rg.range(8, 24) {
            let a = &calls[rg.below(calls.len() as u64) as usize];
            let ja = rg.range(1, a.1.len() as i32 - 1) as usize;
            let (s, arr) = (a.1[ja], a.2[ja].0);
            // B: a call at the same stop or anywhere, leaving from a few minutes before to a few after
            let here = rg.below(2) == 0;
            let mut cands = Vec::new();
            for c in &calls {
                for jb in 0..c.1.len() - 1 {
                    if c.0 != a.0 && (!here || c.1[jb] == s) && (-300..=900).contains(&(c.2[jb].1 - arr)) {
                        cands.push((c.0, c.1[jb], c.3));
                    }
                }
            }
            if cands.is_empty() {
                continue;
            }
            let (bt, sb, bl) = cands[rg.below(cands.len() as u64) as usize];
            let (from, to) = match rg.below(6) {
                0 => (GSide::Trip(a.0), GSide::Trip(bt)),
                1 => (GSide::Line(a.3), GSide::Line(bl)),
                2 => (GSide::Stop, GSide::Stop),
                3 => (GSide::Stop, GSide::Trip(bt)),
                4 => (GSide::Trip(a.0), GSide::Stop),
                _ => (GSide::Line(a.3), GSide::Trip(bt)),
            };
            b.guarantee(s, sb, from, to);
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
fn oracle(tt: &Timetable, q: &Query, tau: Secs, seed_until: Secs) -> Vec<(usize, Secs)> {
    oracle_with(tt, q, tau, seed_until, true)
}

/// Whether one side of a guaranteed connection names trip `t`.
fn guar_side(tt: &Timetable, scope: GuaranteeScope, id: u32, t: TripIdx) -> bool {
    match scope {
        GuaranteeScope::Stop => true,
        GuaranteeScope::Line => tt.trip_line_idx(t) == id,
        GuaranteeScope::Trip => t == id,
    }
}

/// The walk a guaranteed connection takes: none between two named trips or at one stop, else the footpath's
/// (`None`: no footpath, or longer than the query walks).
fn guar_walk(q: &Query, g: &Guarantee) -> Option<Secs> {
    if g.from_stop == g.to_stop || (g.from_scope == GuaranteeScope::Trip && g.to_scope == GuaranteeScope::Trip) {
        return Some(0);
    }
    let (v, f) = q.footpaths.get(g.from_stop, g.to_stop)?;
    let w = walk_secs(v as f32, f as f32, q.walk_speed).ceil() as Secs;
    (w <= q.max_walk).then_some(w)
}

/// The vehicles (trip, date, position) a guaranteed connection boards for a traveller at its stop at `t` who
/// arrived at `arr`: trip B on the date whose scheduled departure there is nearest `arr`; for a line or any
/// vehicle, the earliest trip of each pattern at each of its calls there.
fn guar_boards(tt: &Timetable, q: &Query, g: &Guarantee, t: Secs, arr: Secs) -> Vec<(TripIdx, Date, usize)> {
    let to = g.to_stop;
    let call = |b: TripIdx, date: Date, j: usize| -> Option<Secs> {
        let p = tt.trips[b as usize].pattern;
        let (stops, flags) = (tt.pattern_stops(p), tt.pattern_flags(p));
        if stops[j] != to || j + 1 >= stops.len() || flags[j] & FLAG_NO_PICKUP != 0 || q.modes & tt.trip_line(b).mode.bit() == 0 {
            return None;
        }
        let (_, dep, skip) = live_times(tt, q, b, date, j);
        (!skip && dep >= t).then_some(dep)
    };
    let mut out = Vec::new();
    if g.to_scope == GuaranteeScope::Trip {
        let b = g.to;
        let stops = tt.pattern_stops(tt.trips[b as usize].pattern);
        let Some(j0) = stops.iter().position(|&s| s == to) else { return out };
        let mut best: Option<(i64, Date)> = None;
        for d in -3..=3 {
            let date = q.date + d;
            if !tt.trip_active(b, date) {
                continue;
            }
            let shift = (time::service_day_start_unix(date) - time::service_day_start_unix(q.date)) as Secs;
            let gap = (tt.dep(b, j0) as i64 + shift as i64 - arr as i64).abs();
            if best.is_none_or(|(g, _)| gap < g) {
                best = Some((gap, date));
            }
        }
        if let Some((_, date)) = best {
            if let Some(j) = (j0..stops.len()).find(|&j| call(b, date, j).is_some()) {
                out.push((b, date, j));
            }
        }
        return out;
    }
    for (p, pat) in tt.patterns.iter().enumerate() {
        if g.to_scope == GuaranteeScope::Line && pat.line != g.to {
            continue;
        }
        let stops = tt.pattern_stops(p as PatternIdx);
        for j in 0..stops.len() {
            let mut best: Option<(Secs, Date, TripIdx)> = None;
            for d in -1..=1 {
                let date = q.date + d;
                for b in pat.trips_off..pat.trips_off + pat.n_trips {
                    if !tt.trip_active(b, date) {
                        continue;
                    }
                    if let Some(dep) = call(b, date, j) {
                        if best.is_none_or(|x| (dep, date) < (x.0, x.1)) {
                            best = Some((dep, date, b));
                        }
                    }
                }
            }
            if let Some((_, date, b)) = best {
                out.push((b, date, j));
            }
        }
    }
    out
}

/// The oracle's ride of trip `t` (date `date`) boarded at position `i` in round `k`: arrivals into `ride_k`, and the
/// guaranteed connections it may make into `trig` (row, arrival).
#[allow(clippy::too_many_arguments)]
fn oracle_ride(tt: &Timetable, q: &Query, rule: bool, t: TripIdx, date: Date, i: usize, k: usize, ready0: &[Secs], ride_k: &mut [Secs], trig: &mut Vec<(usize, Secs)>) {
    let p = tt.trips[t as usize].pattern;
    let (stops, flags) = (tt.pattern_stops(p), tt.pattern_flags(p));
    // The inland number the traveller gets on with: no getting off at a call with the same one if the trip is not
    // of that region's own feeds.
    let c = if rule { inland_of(flags[i]) } else { 0 };
    let foreign = tt.trip_foreign_to(t, c);
    for j in i + 1..stops.len() {
        let (arr, dep, skip) = live_times(tt, q, t, date, j);
        if flags[j] & FLAG_NO_DROPOFF == 0 && !skip && !inland_refuses(c, foreign, flags[j]) {
            let r = &mut ride_k[stops[j] as usize];
            *r = (*r).min(arr);
            let lo = tt.guarantees.partition_point(|g| g.from_stop < stops[j]);
            for (n, g) in tt.guarantees_from(stops[j]).iter().enumerate() {
                if g.from_scope != GuaranteeScope::Stop && guar_side(tt, g.from_scope, g.from, t) {
                    trig.push((lo + n, arr));
                }
            }
        }
        // Passing an access stop where one could have walked to and boarded this trip: the rest is the shorter
        // journey's (if who boards here may get off wherever this traveller may).
        let x = if rule { inland_of(flags[j]) } else { 0 };
        if k >= 2 && j + 1 < stops.len() && flags[j] & FLAG_NO_PICKUP == 0 && !skip && dep >= ready0[stops[j] as usize] && (x == 0 || x == c) {
            break;
        }
    }
}

/// [`oracle`]; without `rule`, as if no region kept its inland rides.
fn oracle_with(tt: &Timetable, q: &Query, tau: Secs, seed_until: Secs, rule: bool) -> Vec<(usize, Secs)> {
    let n = tt.stops.len();
    let k_max = (q.max_transfers as usize + 1).min(MAX_RIDES);
    let mut acc = vec![INF; n];
    for &(s, a) in q.access {
        acc[s as usize] = acc[s as usize].min(a);
    }
    let mut ready = vec![vec![INF; n]; k_max + 1];
    let mut ride = vec![vec![INF; n]; k_max + 1];
    for s in 0..n {
        if acc[s] != INF {
            ready[0][s] = tau + acc[s];
        }
    }
    // Vehicles boarded by guaranteed connections, by round.
    let mut gboard: Vec<Vec<(TripIdx, Date, usize)>> = vec![Vec::new(); k_max + 2];
    let mut front = Vec::new();
    let mut best = INF;
    for k in 1..=k_max {
        let mut trig: Vec<(usize, Secs)> = Vec::new();
        let ready0 = ready[0].clone();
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
                    let ok = if k == 1 {
                        acc[s] != INF && dep >= tau + acc[s] && dep <= seed_until.saturating_add(acc[s])
                    } else {
                        // Dominated labels (not better than every lower round) are not
                        // expanded; from an access stop only trips leaving before
                        // one could have walked there are boarded in later rounds.
                        let r = ready[k - 1][s];
                        r != INF && (0..k - 1).all(|j| ready[j][s] > r) && dep >= r && dep < ready[0][s]
                    };
                    if ok {
                        oracle_ride(tt, q, rule, t, date, i, k, &ready0, &mut ride[k], &mut trig);
                    }
                }
            }
        }
        for (t, date, i) in std::mem::take(&mut gboard[k]) {
            oracle_ride(tt, q, rule, t, date, i, k, &ready0, &mut ride[k], &mut trig);
        }
        for s in 0..n {
            let a = ride[k][s];
            if a == INF {
                continue;
            }
            ready[k][s] = ready[k][s].min(a + q.transfer_margin);
            for (to, v, f) in q.footpaths.from(s as StopIdx) {
                let w = walk_secs(v as f32, f as f32, q.walk_speed).ceil() as Secs;
                if w <= q.max_walk && to as usize != s {
                    let r = &mut ready[k][to as usize];
                    *r = (*r).min(a + w + q.transfer_margin);
                }
            }
            // Guaranteed connections that name no vehicle as A: from the earliest arrival.
            let lo = tt.guarantees.partition_point(|g| g.from_stop < s as StopIdx);
            for (m, g) in tt.guarantees_from(s as StopIdx).iter().enumerate() {
                if g.from_scope != GuaranteeScope::Stop {
                    continue;
                }
                if g.to_scope == GuaranteeScope::Stop {
                    if let Some(w) = guar_walk(q, g) {
                        let r = &mut ready[k][g.to_stop as usize];
                        *r = (*r).min(a + w);
                    }
                } else {
                    trig.push((lo + m, a));
                }
            }
        }
        if k < k_max {
            // (a trip boarded at several stops makes the same connections once)
            trig.sort_unstable();
            trig.dedup();
            for (gi, arr) in trig {
                let g = tt.guarantees[gi];
                if let Some(w) = guar_walk(q, &g) {
                    let boards = guar_boards(tt, q, &g, arr + w, arr);
                    gboard[k + 1].extend(boards);
                }
            }
            gboard[k + 1].sort_unstable();
            gboard[k + 1].dedup();
        }
        let arr = q.egress.iter().filter(|e| ride[k][e.0 as usize] != INF).map(|e| ride[k][e.0 as usize] + e.1).min().unwrap_or(INF);
        if arr < best {
            best = arr;
            front.push((k, arr));
        }
    }
    front
}

/// Expected result of a range query: Pareto set of (dep, rides, arr) over all seeds.
fn oracle_range(tt: &Timetable, q: &Query) -> Vec<(Secs, usize, Secs)> {
    let mut taus = Vec::new();
    for &(s, a) in q.access {
        for sp in tt.stop_patterns(s) {
            let (p, pos) = (sp.pattern, sp.pos);
            let pat = &tt.patterns[p as usize];
            for t in pat.trips_off..pat.trips_off + pat.n_trips {
                for d in -1..=1 {
                    if tt.trip_active(t, q.date + d) {
                        let (_, dep, _) = live_times(tt, q, t, q.date + d, pos as usize);
                        if dep - a >= q.from && dep - a <= q.from + q.window {
                            taus.push(dep - a);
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

/// Random delays (times stay in order along a trip), cancellations and skipped stops, on a week of dates.
fn random_delays(rng: &mut Rng, tt: &Timetable) -> TestLive {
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
    live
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
        let live = random_delays(&mut rng, tt);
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
                    let l = live.map.entry((date, t)).or_default();
                    // Runs take at least 2 min: catching up by 2 min a stop keeps times in order.
                    let mut d = rng.range(-EARLY_SLACK / 60, 10) * 60;
                    for _ in 0..n {
                        l.arr_delay.push(d);
                        l.dep_delay.push(d + rng.range(0, 1) * 60);
                        d = (d + rng.range(-2, 4) * 60).max(-EARLY_SLACK);
                    }
                    l.observed_pos = -1;
                    if rng.below(3) == 0 {
                        l.skipped = (0..n).map(|_| rng.below(4) == 0).collect();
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

/// A stop standing for a whole station (`Timetable::stop_change_secs`) enforces
/// a minimum arrival-to-departure change time at the same stop, with the
/// traveller's margin counting against it rather than being added on top.
#[test]
fn station_level_same_stop_change_time() {
    let mut b = Builder::new();
    let (a, x, z) = (b.stop("A"), b.stop("X"), b.stop("Z"));
    let l = b.line("ICE", Mode::Rail);
    let p1 = b.pattern(l, &[a, x]);
    let p2 = b.pattern(l, &[x, z]);
    b.trip(p1, &[hm(8, 0), hm(8, 10)]);
    let too_tight = b.trip(p2, &[hm(8, 14), hm(8, 44)]); // 4 min after arrival
    let exact_min = b.trip(p2, &[hm(8, 15), hm(8, 45)]); // 5 min after arrival
    let later = b.trip(p2, &[hm(8, 20), hm(8, 50)]); // 10 min after arrival
    b.stop_change_secs(x, 300); // 5 min minimum change at X
    let w = World::new(b);
    let (acc, egr) = ([(a, 0)], [(z, 0)]);

    // With 60 s margin < 300 s stop_change_secs: 08:14 is missed, 08:15 is caught
    // (margin counts against the 300 s minimum -> fix_s = 240 s, arr = dep + 240 s).
    let mut q = query(hm(7, 50), &acc, &egr, &w.none);
    q.transfer_margin = 60;
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!(rides(&js[0])[1].0, w.t(exact_min));
    assert_eq!(js[0].legs[2], Leg::Transfer { from: x, to: x, dep: hm(8, 10), arr: hm(8, 10) + 240, var_m: 0, fix_s: 240, guaranteed: false });

    // Target pruning agrees with unpruned search.
    w.rt.set_target_bounds(false);
    assert_eq!(w.plan(&q), js);
    w.rt.set_target_bounds(true);

    // Margin = 0 s -> full 300 s change time still required.
    q.transfer_margin = 0;
    let js0 = w.plan(&q);
    assert_eq!(rides(&js0[0])[1].0, w.t(exact_min));
    assert_eq!(js0[0].legs[2], Leg::Transfer { from: x, to: x, dep: hm(8, 10), arr: hm(8, 10) + 300, var_m: 0, fix_s: 300, guaranteed: false });

    // Margin = 420 s (7 min) > 300 s -> margin dominates (not added to 300 s!), so 08:20 is caught and fix_s = 0.
    q.transfer_margin = 420;
    let js7 = w.plan(&q);
    assert_eq!(rides(&js7[0])[1].0, w.t(later));
    assert_eq!(js7[0].legs[2], Leg::Transfer { from: x, to: x, dep: hm(8, 10), arr: hm(8, 10), var_m: 0, fix_s: 0, guaranteed: false });
    assert_ne!(rides(&js7[0])[1].0, w.t(too_tight));
}

// ───────────────────────── rides inside a region (`Region::inland`) ─────────────────────────

/// A call inside region 1 of a trip of another region's feed.
const IN: u8 = 1 << FLAG_INLAND_SHIFT;

/// A coach of another feed: G (abroad), Z and L (inside), M (abroad). And the region's own train from Z to L.
fn coach_world() -> (World, [StopIdx; 4], usize, usize) {
    let mut b = Builder::new();
    let (g, z, l, m) = (b.stop("G"), b.stop("Z"), b.stop("L"), b.stop("M"));
    let coach = b.line("N401", Mode::Bus);
    let own = b.line("IC", Mode::Rail);
    let pc = b.pattern_flags(coach, &[g, z, l, m], &[0, IN, IN, 0]);
    let po = b.pattern(own, &[z, l]);
    let c = b.trip(pc, &[hm(8, 0), hm(8, 30), hm(9, 0), hm(9, 30)]);
    let t = b.trip(po, &[hm(10, 0), hm(10, 40)]);
    (World::new(b), [g, z, l, m], c, t)
}

#[test]
fn inland_no_ride_inside_on_another_feeds_trip() {
    let (w, [g, z, l, m], c, t) = coach_world();
    let (c, t) = (w.t(c), w.t(t));
    let plan = |from: StopIdx, to: StopIdx| w.plan(&query(hm(7, 0), &[(from, 0)], &[(to, 0)], &w.none));
    // Inside to inside: not the coach at 08:30 (it would be there at 09:00), the region's own train.
    let js = plan(z, l);
    assert_eq!(js.len(), 1);
    assert_eq!((rides(&js[0]), js[0].arr), (vec![(t, 0, 1)], hm(10, 40)));
    // From abroad to inside, from inside to abroad, and through: the coach.
    assert_eq!(rides(&plan(g, z)[0]), vec![(c, 0, 1)]);
    assert_eq!(rides(&plan(g, l)[0]), vec![(c, 0, 2)]);
    assert_eq!(rides(&plan(z, m)[0]), vec![(c, 1, 3)]);
    assert_eq!(rides(&plan(l, m)[0]), vec![(c, 2, 3)]);
    assert_eq!(rides(&plan(g, m)[0]), vec![(c, 0, 3)]);
    // The timetable says the same of a ride, for whoever picks the calls of one without the router.
    let p = w.tt().trips[c as usize].pattern;
    let offered: Vec<_> = (0..4).flat_map(|i| (i + 1..4).map(move |j| (i, j))).filter(|&(i, j)| w.tt().ride_offered(p, i, j)).collect();
    assert_eq!(offered, vec![(0, 1), (0, 2), (0, 3), (1, 3), (2, 3)]);
    assert!(w.tt().ride_offered(w.tt().trips[t as usize].pattern, 0, 1));
}

#[test]
fn inland_arrive_by_range_and_no_other_way() {
    let (w, [g, z, l, _], c, t) = coach_world();
    let (c, t) = (w.t(c), w.t(t));
    let (at_g, at_z, to_l) = ([(g, 0)], [(z, 0)], [(l, 0)]);
    // Arrive by 09:00: the coach is there then, for the traveller from abroad alone.
    let mut q = query(hm(7, 0), &at_z, &to_l, &w.none);
    q.max_arr = Some(hm(9, 0));
    assert!(w.plan(&q).is_empty());
    q.max_arr = Some(hm(10, 40));
    assert_eq!(rides(&w.plan(&q)[0]), vec![(t, 0, 1)]);
    let mut q = query(hm(7, 0), &at_g, &to_l, &w.none);
    q.max_arr = Some(hm(9, 0));
    assert_eq!(rides(&w.plan(&q)[0]), vec![(c, 0, 2)]);
    // A range: every departure in four hours from Z is the train's; from G the coach's.
    let mut q = query(hm(7, 0), &at_z, &to_l, &w.none);
    q.window = hm(4, 0);
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| (j.dep, rides(j))).collect::<Vec<_>>(), vec![(hm(10, 0), vec![(t, 0, 1)])]);
    let mut q = query(hm(7, 0), &at_g, &to_l, &w.none);
    q.window = hm(2, 0);
    assert_eq!(w.plan(&q).iter().map(|j| (j.dep, rides(j))).collect::<Vec<_>>(), vec![(hm(8, 0), vec![(c, 0, 2)])]);
    // Without the train there is no journey: the coach is not one, on no day.
    let mut b = Builder::new();
    let (g, z, l) = (b.stop("G"), b.stop("Z"), b.stop("L"));
    let coach = b.line("456", Mode::Bus);
    let pc = b.pattern_flags(coach, &[g, z, l], &[0, IN, IN]);
    b.trips_every(pc, hm(6, 0), 3600, 12, &[0, 1800, 3600]);
    let w = World::new(b);
    let mut q = query(hm(7, 0), &at_z, &to_l, &w.none);
    assert!(w.plan(&q).is_empty());
    q.window = hm(6, 0);
    assert!(w.plan(&q).is_empty());
    assert_eq!(w.plan(&query(hm(7, 0), &[(g, 0)], &[(l, 0)], &w.none)).len(), 1);
}

/// The trap of a scan that keeps one vehicle: the traveller who comes by G (abroad) sits in the later coach and
/// may get off at L; at Z an earlier coach is caught, by a traveller who may not. Both are in the scan.
#[test]
fn inland_scan_keeps_the_traveller_from_abroad() {
    let mut b = Builder::new();
    let (o, g, z, l, m) = (b.stop("O"), b.stop("G"), b.stop("Z"), b.stop("L"), b.stop("M"));
    let own = b.line("S1", Mode::Rail);
    let coach = b.line("N76", Mode::Bus);
    let to_g = b.pattern(own, &[o, g]);
    let to_z = b.pattern(own, &[o, z]);
    let pc = b.pattern_flags(coach, &[g, z, l, m], &[0, IN, IN, 0]);
    let fg = b.trip(to_g, &[hm(7, 50), hm(8, 30)]);
    let fz = b.trip(to_z, &[hm(7, 50), hm(8, 5)]);
    let c1 = b.trip(pc, &[hm(8, 0), hm(8, 20), hm(8, 50), hm(9, 10)]);
    let c2 = b.trip(pc, &[hm(9, 0), hm(9, 20), hm(9, 50), hm(10, 10)]);
    let w = World::new(b);
    let (at_o, to_l, to_m) = ([(o, 0)], [(l, 0)], [(m, 0)]);
    // To L: by G and the later coach (the earlier one left G at 08:00). Not the earlier coach from Z, and not
    // nothing because the scan changed to it.
    let js = w.plan(&query(hm(7, 40), &at_o, &to_l, &w.none));
    assert_eq!(js.len(), 1);
    assert_eq!((rides(&js[0]), js[0].arr), (vec![(w.t(fg), 0, 1), (w.t(c2), 0, 2)], hm(9, 50)));
    // To M, abroad: the earlier coach from Z, an hour before the one from G.
    let js = w.plan(&query(hm(7, 40), &at_o, &to_m, &w.none));
    assert_eq!(js.len(), 1);
    assert_eq!((rides(&js[0]), js[0].arr), (vec![(w.t(fz), 0, 1), (w.t(c1), 1, 3)], hm(9, 10)));
    // The same in a range, and with a latest arrival.
    let mut q = query(hm(7, 40), &at_o, &to_l, &w.none);
    q.window = hm(1, 0);
    assert_eq!(w.plan(&q).iter().map(|j| (rides(j), j.arr)).collect::<Vec<_>>(), vec![(vec![(w.t(fg), 0, 1), (w.t(c2), 0, 2)], hm(9, 50))]);
    q.max_arr = Some(hm(9, 49));
    assert!(w.plan(&q).is_empty());
}

/// A trip that leaves the region and comes back: who got on inside and is still aboard abroad is not who gets on
/// there. The same vehicle is boarded again, by the traveller who may get off inside.
#[test]
fn inland_the_same_vehicle_boarded_inside_and_abroad() {
    let mut b = Builder::new();
    let (o, z, g, l) = (b.stop("O"), b.stop("Z"), b.stop("G"), b.stop("L"));
    let own = b.line("S1", Mode::Rail);
    let coach = b.line("N508", Mode::Bus);
    let to_z = b.pattern(own, &[o, z]);
    let to_g = b.pattern(own, &[o, g]);
    let pc = b.pattern_flags(coach, &[z, g, l], &[IN, 0, IN]);
    let fz = b.trip(to_z, &[hm(7, 50), hm(8, 5)]);
    let fg = b.trip(to_g, &[hm(7, 50), hm(8, 25)]);
    let c = b.trip(pc, &[hm(8, 20), hm(8, 40), hm(9, 0)]);
    let w = World::new(b);
    let js = w.plan(&query(hm(7, 40), &[(o, 0)], &[(l, 0)], &w.none));
    assert_eq!(js.len(), 1);
    assert_eq!((rides(&js[0]), js[0].arr), (vec![(w.t(fg), 0, 1), (w.t(c), 1, 2)], hm(9, 0)));
    // From Z itself: to G, abroad. Not to L in one ride, though the way there leaves the region. (Off at G and on
    // again there is two rides, each across the border: the next day's coach, as this one does not wait.)
    let (at_z, to_g, to_l) = ([(z, 0)], [(g, 0)], [(l, 0)]);
    assert_eq!(rides(&w.plan(&query(hm(8, 10), &at_z, &to_g, &w.none))[0]), vec![(w.t(c), 0, 1)]);
    let mut q = query(hm(8, 10), &at_z, &to_l, &w.none);
    assert_eq!(w.plan(&q).iter().map(|j| (rides(j), j.arr)).collect::<Vec<_>>(), vec![(vec![(w.t(c), 0, 1), (w.t(c), 1, 2)], DAY + hm(9, 0))]);
    q.max_transfers = 0;
    assert!(w.plan(&q).is_empty());
    let _ = fz;
}

/// A seated ride is the stretch from boarding a vehicle to getting off it, across every trip the traveller stays
/// seated through; one that boards and gets off inside a region is offered only if every trip it rides is of the
/// region's own feeds. Another feed's train from G by Z0 to Z goes on from Z to L (inside) and M (abroad) under
/// another trip id.
#[test]
fn inland_a_seated_ride_is_judged_whole() {
    let mut b = Builder::new();
    let (g, z0, z, l, m, y) = (b.stop("G"), b.stop("Z0"), b.stop("Z"), b.stop("L"), b.stop("M"), b.stop("Y"));
    let other = b.line("ICE", Mode::Rail);
    let own = b.line("IC", Mode::Rail);
    let p1 = b.pattern_flags(other, &[g, z0, z], &[0, IN, IN]);
    let p2 = b.pattern_flags(other, &[z, l, m], &[IN, IN, 0]);
    let a = b.trip(p1, &[hm(8, 0), hm(8, 15), hm(8, 30)]);
    let a2 = b.trip(p2, &[hm(8, 32), hm(9, 0), hm(9, 30)]);
    b.continuation(a, a2, NONE);
    // The region's own train from Y (abroad) to Z; from there to L the join left it to the other feed (a piece).
    let ph = b.own_pattern_flags(own, &[y, z], &[0, IN]);
    let h = b.trip(ph, &[hm(12, 0), hm(12, 30)]);
    let h2 = b.trip(p2, &[hm(12, 32), hm(13, 0), hm(13, 30)]);
    b.continuation(h, h2, NONE);
    let w = World::new(b);
    let (a, a2, h, h2) = (w.t(a), w.t(a2), w.t(h), w.t(h2));
    let plan = |from: StopIdx, to: StopIdx| w.plan(&query(hm(7, 0), &[(from, 0)], &[(to, 0)], &w.none));
    // Boarded abroad: off inside, in the second trip as in the first.
    assert_eq!(rides(&plan(g, l)[0]), vec![(a, 0, 2), (a2, 0, 1)]);
    // Boarded at Z0, seated into a trip that ends abroad, off at M: the ride ends abroad.
    assert_eq!(rides(&plan(z0, m)[0]), vec![(a, 1, 2), (a2, 0, 2)]);
    // Boarded at Z0 and off inside, at the end of the first trip or seated on: refused. So from Z.
    assert!(plan(z0, z).is_empty());
    assert!(plan(z0, l).is_empty());
    assert!(plan(z, l).is_empty());
    assert_eq!(rides(&plan(z, m)[0]), vec![(a2, 0, 2)]);
    // Boarded abroad on the region's own train: seated on in the other feed's trip, off inside.
    assert_eq!(rides(&plan(y, l)[0]), vec![(h, 0, 1), (h2, 0, 1)]);
    // Two travellers in one train, one from abroad and one from Z0, stay seated into the same trip: the one from
    // Z0 was there first (the later departure of a range) and must not have ridden it for both.
    let (acc, egr) = ([(g, 0), (z0, 0)], [(l, 0)]);
    let mut q = query(hm(7, 0), &acc, &egr, &w.none);
    q.window = hm(2, 0);
    let js = w.plan(&q);
    assert_eq!(js.iter().map(|j| (j.dep, rides(j))).collect::<Vec<_>>(), vec![(hm(8, 0), vec![(a, 0, 2), (a2, 0, 1)])]);
    q.window = 0;
    assert_eq!(rides(&w.plan(&q)[0]), vec![(a, 0, 2), (a2, 0, 1)]);
    // And the traveller from Z0 to M with one from G: both in the same trips, each offered.
    let (acc, egr) = ([(g, 0), (z0, 0)], [(m, 0)]);
    let mut q = query(hm(8, 10), &acc, &egr, &w.none);
    assert_eq!(rides(&w.plan(&q)[0]), vec![(a, 1, 2), (a2, 0, 2)]);
    q.from = hm(7, 0);
    q.window = hm(2, 0);
    assert_eq!(w.plan(&q).iter().map(|j| (j.dep, rides(j))).collect::<Vec<_>>(), vec![(hm(8, 15), vec![(a, 1, 2), (a2, 0, 2)])]);
}

/// The rule across the border at Basel, with the trips numbered as the import numbers them (the Swiss feed's
/// trips stayed seated through with DELFI's too). DELFI's train from Freiburg (abroad) by Basel Bad Bf to Basel
/// SBB (both inside) goes on as the Swiss feed's trip to Zürich; the Swiss feed's train from Zürich to Basel SBB
/// goes on as DELFI's trip by Basel Bad Bf to Freiburg.
#[test]
fn inland_seated_across_the_border() {
    let mut b = Builder::new();
    let (fr, bb, bs, zh) = (b.stop("Freiburg"), b.stop("Basel Bad Bf"), b.stop("Basel SBB"), b.stop("Zürich HB"));
    let delfi = b.line("RE", Mode::Rail);
    let own = b.line("IR", Mode::Rail);
    let pd = b.pattern_flags(delfi, &[fr, bb, bs], &[0, IN, IN]);
    let ps = b.own_pattern_flags(own, &[bs, zh], &[IN, IN]);
    let ps2 = b.own_pattern_flags(own, &[zh, bs], &[IN, IN]);
    let pd2 = b.pattern_flags(delfi, &[bs, bb, fr], &[IN, IN, 0]);
    let d = b.trip(pd, &[hm(8, 0), hm(8, 40), hm(8, 50)]);
    let s = b.trip(ps, &[hm(8, 55), hm(9, 50)]);
    b.continuation(d, s, NONE);
    let s2 = b.trip(ps2, &[hm(10, 0), hm(10, 55)]);
    let d2 = b.trip(pd2, &[hm(11, 0), hm(11, 10), hm(11, 50)]);
    b.continuation(s2, d2, NONE);
    let w = World::new(b);
    let (d, s, s2, d2) = (w.t(d), w.t(s), w.t(s2), w.t(d2));
    let plan = |from: StopIdx, to: StopIdx| w.plan(&query(hm(7, 0), &[(from, 0)], &[(to, 0)], &w.none));
    // (one seated ride: off at Freiburg and on again is two, each across the border, and offered)
    let one = |from: StopIdx, to: StopIdx| {
        let (acc, egr) = ([(from, 0)], [(to, 0)]);
        let mut q = query(hm(7, 0), &acc, &egr, &w.none);
        q.max_transfers = 0;
        w.plan(&q).iter().map(rides).collect::<Vec<_>>()
    };
    // Basel Bad Bf on the DELFI trip, seated into the Swiss trip at Basel SBB, off at Zürich: refused. Off at
    // Basel SBB too.
    assert!(one(bb, zh).is_empty(), "{:?}", one(bb, zh));
    assert!(one(bb, bs).is_empty());
    assert_eq!(rides(&plan(bb, zh)[0]), vec![(d2, 1, 2), (d, 0, 2), (s, 0, 1)]);
    // Zürich on the Swiss trip, seated into the DELFI trip, off inside at Basel Bad Bf: refused.
    assert!(one(zh, bb).is_empty(), "{:?}", one(zh, bb));
    assert_eq!(rides(&plan(zh, bb)[0]), vec![(s2, 0, 1), (d2, 0, 2), (d, 0, 1)]);
    // Boarded abroad on the DELFI trip, off inside: offered, at Zürich and at Basel SBB.
    assert_eq!(rides(&plan(fr, zh)[0]), vec![(d, 0, 2), (s, 0, 1)]);
    assert_eq!(rides(&plan(fr, bs)[0]), vec![(d, 0, 2)]);
    // Boarded inside, off abroad: offered, whatever the trips.
    assert_eq!(rides(&plan(zh, fr)[0]), vec![(s2, 0, 1), (d2, 0, 2)]);
    assert_eq!(rides(&plan(bs, fr)[0]), vec![(d2, 0, 2)]);
    assert_eq!(rides(&plan(bb, fr)[0]), vec![(d2, 1, 2)]);
    // A ride on the Swiss trips alone, inside: offered.
    assert_eq!(rides(&plan(bs, zh)[0]), vec![(s, 0, 1)]);
    assert_eq!(rides(&plan(zh, bs)[0]), vec![(s2, 0, 1)]);
    // The timetable says the same of a ride on one trip: the Swiss feed's are offered inside, DELFI's not.
    assert!(w.tt().ride_offered(w.tt().trips[s as usize].pattern, 0, 1));
    assert!(!w.tt().ride_offered(w.tt().trips[d as usize].pattern, 1, 2));
}

/// A traveller found in the vehicle: nobody knows where they got on, and the ride they sit in is not judged. The
/// rides after it are.
#[test]
fn inland_onboard() {
    let (w, [_, z, l, _], c, t) = coach_world();
    let (c, t) = (w.t(c), w.t(t));
    let egr = [(l, 0)];
    let mut q = query(hm(8, 40), &[], &egr, &w.none);
    q.onboard = Some(Onboard { trip: c, date: QD, next_pos: 2 });
    let js = w.plan(&q);
    assert_eq!(js.len(), 1);
    assert_eq!((rides(&js[0]), js[0].arr), (vec![(c, 2, 2)], hm(9, 0)));
    // In the train, off at Z, on with the coach there: that ride is one inside.
    let mut b = Builder::new();
    let (y, z2, l2) = (b.stop("Y"), b.stop("Z"), b.stop("L"));
    let own = b.line("IC", Mode::Rail);
    let coach = b.line("N401", Mode::Bus);
    let po = b.pattern(own, &[y, z2]);
    let pc = b.pattern_flags(coach, &[z2, l2], &[IN, IN]);
    let h = b.trip(po, &[hm(8, 0), hm(8, 20)]);
    b.trip(pc, &[hm(8, 30), hm(9, 0)]);
    let w2 = World::new(b);
    let egr = [(l2, 0)];
    let mut q = query(hm(8, 10), &[], &egr, &w2.none);
    q.onboard = Some(Onboard { trip: w2.t(h), date: QD, next_pos: 1 });
    assert!(w2.plan(&q).is_empty());
    let _ = (z, t);
}

/// The router against the exhaustive search, in worlds where half the patterns are another feed's and half the
/// stops inside a region: one departure, and ranges. And with live data, never better than it and always valid.
#[test]
fn random_inland_matches_brute_force() {
    let (mut found, mut bites, mut marked) = (0, 0, 0);
    for seed in 1..=80 {
        let (w, fp) = random_world_with(seed + 900, false, true);
        marked += w.tt().patterns.iter().filter(|p| p.marks & PATTERN_INLAND != 0).count();
        let mut rng = Rng(seed * 733 + 11);
        for n in 0..24 {
            let mut case = random_case(&mut rng, w.tt().stops.len());
            if n % 2 == 1 {
                case.window = rng.range(1, 16) * 900;
            }
            let q = case.q(&fp);
            let js = w.plan(&q);
            if q.window == 0 {
                let mut got: Vec<_> = js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect();
                got.sort();
                let want = oracle(w.tt(), &q, q.from, INF - 100_000);
                assert_eq!(got, want, "seed {seed} from {} date {}", q.from, q.date);
                bites += (want != oracle_with(w.tt(), &q, q.from, INF - 100_000, false)) as usize;
            } else {
                let mut got: Vec<_> = js.iter().map(|j| (j.dep, j.transfers as usize + 1, j.arr)).collect();
                got.sort();
                assert_eq!(got, oracle_range(w.tt(), &q), "seed {seed} from {} window {} date {}", q.from, q.window, q.date);
            }
            found += js.len();
        }
        // Live data (trips overtake: the scan is a heuristic there, as without the rule).
        let live = random_delays(&mut rng, w.tt());
        for _ in 0..6 {
            let case = random_case(&mut rng, w.tt().stops.len());
            let mut q = case.q(&fp);
            q.live = Some(&live);
            let js = w.plan(&q);
            let want = oracle(w.tt(), &q, q.from, INF - 100_000);
            for j in &js {
                let best = want.iter().filter(|o| o.0 <= j.transfers as usize + 1).map(|o| o.1).min();
                assert!(best.is_some_and(|b| b <= j.arr), "seed {seed}: journey better than exhaustive search");
            }
            q.window = 3600;
            w.plan(&q);
        }
    }
    println!("inland: {found} journeys, {marked} marked patterns, the rule changes {bites} of the single-departure answers");
    assert!(found > 2000 && bites >= 40, "too little to mean anything: {found} journeys, {bites} answers changed by the rule");
}

/// The same with trips that continue as others: every journey is valid (`check_journey` holds each seated ride,
/// from the call it boards at across every trip it rides, against the call it gets off at).
#[test]
fn random_inland_with_continuations_is_valid() {
    let mut found = 0;
    for seed in 1..=40 {
        let (w, fp) = random_world_with(seed + 1300, true, true);
        let mut rng = Rng(seed * 419 + 7);
        for n in 0..20 {
            let mut case = random_case(&mut rng, w.tt().stops.len());
            if n % 2 == 1 {
                case.window = rng.range(1, 12) * 900;
            }
            found += w.plan(&case.q(&fp)).len();
        }
    }
    assert!(found > 800, "too few journeys to mean anything: {found}");
}

/// A pattern's earliest vehicle does not stand for a later one that goes on as another trip where it does not:
/// from A (or from O, a ride before) to C, seated in the 08:10, which goes on from B as the 08:42. The 08:00 ends
/// at B.
#[test]
#[ignore = "fails here and on main (review of 9580fb3d, 2): where it is fixed is not decided"]
fn a_later_vehicle_goes_on_where_the_earlier_does_not() {
    let mut b = Builder::new();
    let (o, a, x, c) = (b.stop("O"), b.stop("A"), b.stop("B"), b.stop("C"));
    let l = b.line("S1", Mode::Rail);
    let feeder = b.line("S2", Mode::Rail);
    let pf = b.pattern(feeder, &[o, a]);
    let p = b.pattern(l, &[a, x]);
    let pq = b.pattern(l, &[x, c]);
    let f = b.trip(pf, &[hm(7, 30), hm(7, 50)]);
    b.trip(p, &[hm(8, 0), hm(8, 30)]);
    let t2 = b.trip(p, &[hm(8, 10), hm(8, 40)]);
    let t3 = b.trip(pq, &[hm(8, 42), hm(9, 0)]);
    b.continuation(t2, t3, NONE);
    let w = World::new(b);
    let (f, t2, t3) = (w.t(f), w.t(t2), w.t(t3));
    // From A without a change: seated from the 08:10 into the 08:42 (a seed of the first round).
    let (at_a, at_o, to_c) = ([(a, 0)], [(o, 0)], [(c, 0)]);
    let mut qa = query(hm(7, 55), &at_a, &to_c, &w.none);
    qa.max_transfers = 0;
    let js = w.plan(&qa);
    assert_eq!(js.iter().map(|j| (rides(j), j.arr)).collect::<Vec<_>>(), vec![(vec![(t2, 0, 1), (t3, 0, 1)], hm(9, 0))]);
    // From O with one change: the same, boarded in the second round's scan.
    let mut qo = query(hm(7, 25), &at_o, &to_c, &w.none);
    qo.max_transfers = 1;
    let js = w.plan(&qo);
    assert_eq!(js.iter().map(|j| (rides(j), j.arr)).collect::<Vec<_>>(), vec![(vec![(f, 0, 1), (t2, 0, 1), (t3, 0, 1)], hm(9, 0))]);
}

/// Skipped calls alone (no delays: no vehicle overtakes another) leave the scan exact: a vehicle that leaves out a
/// call does not stand for a later one that makes it, in plain patterns or in patterns with inland calls.
#[test]
fn random_skips_match_brute_force() {
    let (mut total, mut skipped) = (0, 0);
    let mut misses = Vec::new();
    for seed in 1..=60 {
        for inland in [false, true] {
            let (w, fp) = random_world_with(seed + 2100, false, inland);
            let tt = w.tt();
            let mut rng = Rng(seed * 577 + 3);
            let mut live = TestLive::default();
            for t in 0..tt.trips.len() as TripIdx {
                let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
                for date in D0 + 1..D0 + 8 {
                    for _ in 0..2 {
                        if rng.below(4) == 0 {
                            live.skip(date, t, n, rng.below(n as u64) as usize);
                            skipped += 1;
                        }
                    }
                }
            }
            for _ in 0..20 {
                let case = random_case(&mut rng, tt.stops.len());
                let mut q = case.q(&fp);
                q.live = Some(&live);
                let mut got: Vec<_> = w.plan(&q).iter().map(|j| (j.transfers as usize + 1, j.arr)).collect();
                got.sort();
                let want = oracle(tt, &q, q.from, INF - 100_000);
                total += 1;
                if got != want {
                    misses.push((seed, inland, got, want));
                }
            }
        }
    }
    assert!(skipped > 1000, "too few skipped calls: {skipped}");
    assert!(misses.is_empty(), "{} of {total} queries differ from the exhaustive search, e.g. {:?}", misses.len(), &misses[..misses.len().min(3)]);
}

// ───────────────────────── guaranteed connections ─────────────────────────

fn guaranteed(j: &Journey) -> Vec<(StopIdx, StopIdx, Secs, Secs)> {
    j.legs
        .iter()
        .filter_map(|l| match *l {
            Leg::Transfer { from, to, dep, arr, guaranteed: true, .. } => Some((from, to, dep, arr)),
            _ => None,
        })
        .collect()
}

/// The feeder that makes the connection leaves after another of its pattern that does not: the scan lets the
/// earlier one stand for it, the row names the later one.
#[test]
fn guarantee_a_later_feeder_is_the_only_way() {
    let mut b = Builder::new();
    let (a, s, z) = (b.stop("A"), b.stop("S"), b.stop("Z"));
    let (l1, l2) = (b.line("1", Mode::Bus), b.line("2", Mode::Bus));
    let (p1, p2) = (b.pattern(l1, &[a, s]), b.pattern(l2, &[s, z]));
    b.trip(p1, &[hm(8, 0), hm(8, 19)]);
    let a2 = b.trip(p1, &[hm(8, 1), hm(8, 20)]);
    let bt = b.trip(p2, &[hm(8, 20), hm(8, 40)]);
    b.trip(p2, &[hm(9, 0), hm(9, 20)]);
    b.guarantee(s, s, GSide::Trip(a2), GSide::Trip(bt));
    let w = World::new(b);
    for window in [0, 600] {
        let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
        let mut q = query(hm(7, 59), &acc_, &egr_, &w.none);
        q.window = window;
        for bounds in [true, false] {
            w.rt.set_target_bounds(bounds);
            let js = w.plan(&q);
            assert_eq!(js.len(), 1, "window {window}");
            assert_eq!(rides(&js[0]), vec![(w.t(a2), 0, 1), (w.t(bt), 0, 1)]);
            assert_eq!(js[0].legs[2], Leg::Transfer { from: s, to: s, dep: hm(8, 20), arr: hm(8, 20), var_m: 0, fix_s: 0, guaranteed: true });
            assert_eq!((js[0].dep, js[0].arr, js[0].transfers), (hm(8, 1), hm(8, 40), 1));
        }
        w.rt.set_target_bounds(true);
    }
}

/// B is boarded from A's ride; then another vehicle reaches the stop earlier, too late for B with the margin.
/// The journey is still read back through A.
#[test]
fn guarantee_survives_an_earlier_arrival_at_the_stop() {
    let mut b = Builder::new();
    let (a, x, s, z) = (b.stop("A"), b.stop("X"), b.stop("S"), b.stop("Z"));
    let (l1, l2, l3) = (b.line("1", Mode::Bus), b.line("2", Mode::Bus), b.line("3", Mode::Bus));
    let (p1, px, p2) = (b.pattern(l1, &[a, s]), b.pattern(l3, &[x, s]), b.pattern(l2, &[s, z]));
    let a2 = b.trip(p1, &[hm(8, 1), hm(8, 20)]);
    b.trip(px, &[hm(8, 1), hm(8, 19)]);
    let bt = b.trip(p2, &[hm(8, 20), hm(8, 40)]);
    b.trip(p2, &[hm(9, 0), hm(9, 20)]);
    b.guarantee(s, s, GSide::Trip(a2), GSide::Trip(bt));
    let w = World::new(b);
    for acc_ in [[(a, 60), (x, 60)], [(x, 60), (a, 60)]] {
        let egr_ = [(z, 0)];
        let js = w.plan(&query(hm(8, 0), &acc_, &egr_, &w.none));
        assert_eq!(js.len(), 1);
        assert_eq!(rides(&js[0]), vec![(w.t(a2), 0, 1), (w.t(bt), 0, 1)]);
        assert_eq!(guaranteed(&js[0]), vec![(s, s, hm(8, 20), hm(8, 20))]);
        assert_eq!(js[0].arr, hm(8, 40));
    }
}

/// Live times decide: B leaving before A arrives is not made; B leaving late enough is.
#[test]
fn guarantee_live_b_before_a_is_refused() {
    let mut b = Builder::new();
    let (a, s, z) = (b.stop("A"), b.stop("S"), b.stop("Z"));
    let (l1, l2) = (b.line("1", Mode::Bus), b.line("2", Mode::Bus));
    let (p1, p2) = (b.pattern(l1, &[a, s]), b.pattern(l2, &[s, z]));
    let a2 = b.trip(p1, &[hm(8, 1), hm(8, 20)]);
    let bt = b.trip(p2, &[hm(8, 20), hm(8, 40)]);
    let b2 = b.trip(p2, &[hm(9, 0), hm(9, 20)]);
    b.guarantee(s, s, GSide::Trip(a2), GSide::Trip(bt));
    let w = World::new(b);
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let mut q = query(hm(8, 0), &acc_, &egr_, &w.none);
    let mut live = TestLive::default();
    live.delay(QD, w.t(a2), 2, 1, 180);
    q.live = Some(&live);
    let js = w.plan(&q);
    assert_eq!(rides0(&js), vec![(w.t(a2), 0, 1), (w.t(b2), 0, 1)]);
    assert!(guaranteed(&js[0]).is_empty());
    // B late by as much: it leaves as A arrives, and the connection holds (the margin would not).
    let mut both = TestLive::default();
    both.delay(QD, w.t(a2), 2, 1, 180).delay(QD, w.t(bt), 2, 0, 180);
    q.live = Some(&both);
    let js = w.plan(&q);
    assert_eq!(rides0(&js), vec![(w.t(a2), 0, 1), (w.t(bt), 0, 1)]);
    assert_eq!(guaranteed(&js[0]), vec![(s, s, hm(8, 23), hm(8, 23))]);
    assert_eq!(js[0].arr, hm(8, 43));
}

/// A row from one line to another holds for every pattern (branch) of the second, each with its earliest trip;
/// not for a third line at the stop.
#[test]
fn guarantee_line_to_line_serves_every_branch() {
    let mut b = Builder::new();
    let (a, s, z1, z2) = (b.stop("A"), b.stop("S"), b.stop("Z1"), b.stop("Z2"));
    let (r1, r2, r3) = (b.line("1", Mode::Bus), b.line("2", Mode::Bus), b.line("3", Mode::Bus));
    let pa = b.pattern(r1, &[a, s]);
    let (pb1, pb2, pc) = (b.pattern(r2, &[s, z1]), b.pattern(r2, &[s, z2]), b.pattern(r3, &[s, z2]));
    let ta = b.trip(pa, &[hm(8, 0), hm(8, 20)]);
    let tb1 = b.trip(pb1, &[hm(8, 20), hm(8, 40)]);
    b.trip(pb1, &[hm(8, 25), hm(8, 45)]);
    let tb2 = b.trip(pb2, &[hm(8, 21), hm(8, 45)]);
    b.trip(pb2, &[hm(9, 0), hm(9, 20)]);
    b.trip(pc, &[hm(8, 20), hm(8, 30)]);
    b.guarantee(s, s, GSide::Line(r1), GSide::Line(r2));
    let w = World::new(b);
    for (z, bt, arr) in [(z1, tb1, hm(8, 40)), (z2, tb2, hm(8, 45))] {
        let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
        let js = w.plan(&query(hm(7, 59), &acc_, &egr_, &w.none));
        assert_eq!(js.len(), 1);
        assert_eq!(rides(&js[0]), vec![(w.t(ta), 0, 1), (w.t(bt), 0, 1)]);
        assert_eq!(js[0].arr, arr);
        assert_eq!(guaranteed(&js[0]).len(), 1);
    }
}

/// Over midnight, between two stops with no footpath: trip B of the next service date, or the same date's B
/// that runs past 24:00, whichever leaves nearest the arrival.
#[test]
fn guarantee_over_midnight() {
    for past_24 in [false, true] {
        let mut b = Builder::new();
        let (a, s1, s2, z) = (b.stop("A"), b.stop("S1"), b.stop("S2"), b.stop("Z"));
        let (la, lb) = (b.line("1", Mode::Rail), b.line("2", Mode::Bus));
        let (pa, pb) = (b.pattern(la, &[a, s1]), b.pattern(lb, &[s2, z]));
        let ta = b.trip(pa, &[hm(23, 40), hm(23, 59)]);
        let tb = if past_24 { b.trip(pb, &[hm(24, 5), hm(24, 30)]) } else { b.trip(pb, &[hm(0, 5), hm(0, 30)]) };
        b.guarantee(s1, s2, GSide::Trip(ta), GSide::Trip(tb));
        let w = World::new(b);
        let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
        let mut q = query(hm(23, 30), &acc_, &egr_, &w.none);
        q.transfer_margin = 600;
        let js = w.plan(&q);
        assert_eq!(js.len(), 1, "past 24:00: {past_24}");
        assert_eq!(rides(&js[0]), vec![(w.t(ta), 0, 1), (w.t(tb), 0, 1)]);
        let date = js[0].legs.iter().filter_map(|l| if let Leg::Ride { trip, date, .. } = *l { (trip == w.t(tb)).then_some(date) } else { None }).next();
        assert_eq!(date, Some(if past_24 { QD } else { QD + 1 }));
        assert_eq!(guaranteed(&js[0]), vec![(s1, s2, hm(23, 59), hm(23, 59))]);
        assert_eq!(js[0].arr, DAY + hm(0, 30));
    }
}

/// A row from stop to stop: no margin and no change time at the stop, the walk to another stop stays.
#[test]
fn guarantee_stop_to_stop_keeps_the_walk() {
    let mut b = Builder::new();
    let (a, s, s2, z, z2) = (b.stop("A"), b.stop("S"), b.stop("S2"), b.stop("Z"), b.stop("Z2"));
    let l = b.line("1", Mode::Bus);
    let (pa, pb, pc) = (b.pattern(l, &[a, s]), b.pattern(l, &[s, z]), b.pattern(l, &[s2, z2]));
    let ta = b.trip(pa, &[hm(8, 0), hm(8, 20)]);
    let tb = b.trip(pb, &[hm(8, 20), hm(8, 40)]);
    let tc = b.trip(pc, &[hm(8, 22), hm(8, 50)]);
    b.trip(pc, &[hm(9, 0), hm(9, 30)]);
    b.trip(pb, &[hm(9, 0), hm(9, 20)]);
    b.stop_change_secs(s, 300);
    b.guarantee(s, s, GSide::Stop, GSide::Stop);
    b.guarantee(s, s2, GSide::Stop, GSide::Stop);
    let w = World::new(b);
    let fp = footpaths(w.tt().stops.len(), &[(s, s2, 130, 0), (s2, s, 130, 0)]);
    let (acc_, egr_) = ([(a, 0)], [(z, 0)]);
    let js = w.plan(&query(hm(7, 59), &acc_, &egr_, &fp));
    assert_eq!(rides0(&js), vec![(w.t(ta), 0, 1), (w.t(tb), 0, 1)]);
    assert_eq!(js[0].legs[2], Leg::Transfer { from: s, to: s, dep: hm(8, 20), arr: hm(8, 20), var_m: 0, fix_s: 0, guaranteed: true });
    let egr_ = [(z2, 0)];
    let js = w.plan(&query(hm(7, 59), &acc_, &egr_, &fp));
    assert_eq!(rides0(&js), vec![(w.t(ta), 0, 1), (w.t(tc), 0, 1)]);
    assert_eq!(js[0].legs[2], Leg::Transfer { from: s, to: s2, dep: hm(8, 20), arr: hm(8, 20) + 100, var_m: 130, fix_s: 0, guaranteed: true });
    // too far to walk in the time: the next one
    let mut q = query(hm(7, 59), &acc_, &egr_, &fp);
    q.walk_speed = 0.5;
    assert_eq!(rides0(&w.plan(&q))[1].0, w.t(tc) + 1);
}

/// Random worlds with guaranteed connections of every kind: the same Pareto set as the exhaustive search, one
/// departure and ranges, with the target pruning on and off.
#[test]
fn random_guarantees_match_brute_force() {
    let (mut found, mut kept) = (0, 0);
    for seed in 1..=60 {
        for inland in [false, true] {
            let (w, fp) = random_world_full(seed + 3100, false, inland, true);
            let mut rng = Rng(seed * 733 + 1);
            for n in 0..16 {
                let mut case = random_case(&mut rng, w.tt().stops.len());
                if n % 2 == 1 {
                    case.window = rng.range(1, 12) * 900;
                }
                let q = case.q(&fp);
                let js = w.plan(&q);
                w.rt.set_target_bounds(false);
                let off = w.plan(&q);
                w.rt.set_target_bounds(true);
                assert_eq!(js, off, "seed {seed} inland {inland}: pruning changes the answer");
                if q.window == 0 {
                    let mut got: Vec<_> = js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect();
                    got.sort();
                    assert_eq!(got, oracle(w.tt(), &q, q.from, INF - 100_000), "seed {seed} inland {inland} from {} date {}", q.from, q.date);
                } else {
                    let mut got: Vec<_> = js.iter().map(|j| (j.dep, j.transfers as usize + 1, j.arr)).collect();
                    got.sort();
                    assert_eq!(got, oracle_range(w.tt(), &q), "seed {seed} inland {inland} from {} window {} date {}", q.from, q.window, q.date);
                }
                found += js.len();
                kept += js.iter().filter(|j| !guaranteed(j).is_empty()).count();
            }
        }
    }
    println!("guarantees: {kept} of {found} journeys use one");
    assert!(found > 1000, "too few journeys to mean anything: {found}");
    assert!(kept > 50, "too few journeys with a guaranteed connection to mean anything: {kept}");
}

/// With random delays, cancellations and skipped stops every journey with guaranteed connections is feasible
/// (B leaves at or after A arrives, live), and never better than the exhaustive search.
#[test]
fn random_live_guarantees_are_feasible() {
    let mut kept = 0;
    for seed in 1..=40 {
        let (w, fp) = random_world_full(seed + 3500, false, false, true);
        let tt = w.tt();
        let mut rng = Rng(seed * 151 + 5);
        let live = random_delays(&mut rng, tt);
        for _ in 0..15 {
            let case = random_case(&mut rng, tt.stops.len());
            let mut q = case.q(&fp);
            q.live = Some(&live);
            let js = w.plan(&q);
            let want = oracle(tt, &q, q.from, INF - 100_000);
            for j in &js {
                let best = want.iter().filter(|o| o.0 <= j.transfers as usize + 1).map(|o| o.1).min();
                assert!(best.is_some_and(|b| b <= j.arr), "seed {seed}: journey better than exhaustive search");
                kept += !guaranteed(j).is_empty() as usize;
            }
            q.window = 3600;
            w.plan(&q);
        }
    }
    assert!(kept > 10, "too few journeys with a guaranteed connection: {kept}");
}
