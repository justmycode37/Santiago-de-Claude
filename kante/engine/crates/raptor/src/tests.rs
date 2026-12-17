use crate::*;
use kante_core::geo::{BBox, LatLon};
use kante_core::time::{self, Date, Secs, DAY};
use kante_core::*;
use rustc_hash::FxHashMap;
use std::sync::atomic::Ordering;
use std::sync::Arc;

const D0: Date = 20_000;
const N_DAYS: u32 = 16;
const QD: Date = D0 + 3;
const INF: Secs = Secs::MAX;
const fn hm(h: i32, m: i32) -> Secs { h * 3600 + m * 60 }

struct PTrip { id: usize, service: ServiceIdx, times: Vec<Secs> }

struct PPat(LineIdx, Vec<StopIdx>, Vec<u8>, Vec<PTrip>);

#[derive(Default)]
struct Builder {
    tt: Timetable,
    pats: Vec<PPat>,
    n_trips: usize,
    conts: Vec<(usize, usize, ServiceIdx)>,
}

struct Built { tt: Timetable, trips: Vec<TripIdx> }

impl Builder {
    fn new() -> Self {
        let mut b = Builder::default();
        (b.tt.start_date, b.tt.n_days, b.tt.service_words) = (D0, N_DAYS, 1);
        b.tt.strings.push(String::new());
        b.tt.agencies.push(Agency { gtfs_id: "a".into(), name: "A".into() });
        b.tt.service_bits.push((1u64 << N_DAYS) - 1);
        b
    }
    fn starting(&mut self, date: Date) { self.tt.start_date = date; }
    fn service(&mut self, days: &[u32]) -> ServiceIdx {
        self.tt.service_bits.push(days.iter().fold(0, |m, d| m | (1u64 << d)));
        self.tt.service_bits.len() as ServiceIdx - 1
    }
    fn stop_at(&mut self, name: &str, x: f32, y: f32) -> StopIdx {
        let (s, pos) = (self.tt.stops.len() as StopIdx, LatLon::from_xy(x, y));
        self.tt.stations.push(Station { gtfs_id: name.into(), name: name.into(), pos, didok: 0, stops: vec![s], weight: 1, modes: 0 });
        self.tt.stops.push(Stop {
            gtfs_id: name.into(), sloid: String::new(), station: s, pos, label: String::new(), sectors: String::new(),
            precision: Precision::Edge, compass: -1, access: QuayAccess::Unknown, modes: 0,
        });
        s
    }
    fn stop(&mut self, name: &str) -> StopIdx {
        let x = self.tt.stops.len() as f32 * 10_000.0;
        self.stop_at(name, x, 0.0)
    }
    fn stops<const N: usize>(&mut self, names: [&str; N]) -> [StopIdx; N] { names.map(|n| self.stop(n)) }
    fn line(&mut self, name: &str, mode: Mode) -> LineIdx {
        self.tt.lines.push(Line { gtfs_route_id: name.into(), name: name.into(), category: String::new(), mode, route_type: 0, agency: 0 });
        self.tt.lines.len() as LineIdx - 1
    }
    fn pattern(&mut self, line: LineIdx, stops: &[StopIdx]) -> usize { self.pattern_flags(line, stops, &vec![0; stops.len()]) }
    fn route(&mut self, name: &str, mode: Mode, stops: &[StopIdx]) -> usize {
        let l = self.line(name, mode);
        self.pattern(l, stops)
    }
    fn pattern_flags(&mut self, line: LineIdx, stops: &[StopIdx], flags: &[u8]) -> usize {
        assert_eq!(stops.len(), flags.len());
        self.pats.push(PPat(line, stops.to_vec(), flags.to_vec(), Vec::new()));
        self.pats.len() - 1
    }
    fn trip_on(&mut self, pat: usize, service: ServiceIdx, times: &[(Secs, Secs)]) -> usize {
        assert_eq!(times.len(), self.pats[pat].1.len());
        let id = self.n_trips;
        self.n_trips += 1;
        self.pats[pat].3.push(PTrip { id, service, times: times.iter().flat_map(|&(a, d)| [a, d]).collect() });
        id
    }
    fn trip(&mut self, pat: usize, times: &[Secs]) -> usize {
        let t: Vec<_> = times.iter().map(|&t| (t, t)).collect();
        self.trip_on(pat, 0, &t)
    }
    fn trips_every(&mut self, pat: usize, first: Secs, headway: Secs, count: usize, offsets: &[Secs]) -> Vec<usize> {
        (0..count).map(|i| self.trip(pat, &offsets.iter().map(|o| first + i as Secs * headway + o).collect::<Vec<_>>())).collect()
    }
    fn continuation(&mut self, from: usize, to: usize, service: ServiceIdx) { self.conts.push((from, to, service)); }
    fn build(mut self) -> Built {
        let (mut map, mut by_stop) = (vec![0; self.n_trips], vec![Vec::new(); self.tt.stops.len()]);
        for (p, PPat(line, stops, flags, mut trips)) in std::mem::take(&mut self.pats).into_iter().enumerate() {
            trips.sort_by_key(|t| t.times[1]);
            let tt = &mut self.tt;
            tt.patterns.push(Pattern { line, stops_off: tt.pattern_stops.len() as u32, n_stops: stops.len() as u16, trips_off: tt.trips.len() as u32, n_trips: trips.len() as u32 });
            for (i, &s) in stops.iter().enumerate() {
                by_stop[s as usize].push((p as PatternIdx, i as u16));
                tt.stops[s as usize].modes |= tt.lines[line as usize].mode.bit();
            }
            tt.pattern_stops.extend(&stops);
            tt.pattern_flags.extend(&flags);
            for t in trips {
                map[t.id] = tt.trips.len() as TripIdx;
                tt.strings.push(format!("trip{}", t.id));
                tt.strings.push(format!("ch:1:sjyid:{}", t.id / 2));
                let n = tt.strings.len() as u32;
                tt.trips.push(Trip { pattern: p as PatternIdx, service: t.service, headsign: 0, short_name: 0, gtfs_id: n - 2, sjyid: n - 1, flags: 0, headway_s: 0, pad: 0 });
                tt.times.extend(&t.times);
            }
        }
        let tt = &mut self.tt;
        let all = std::mem::take(&mut tt.times).to_vec();
        tt.set_times(&all);
        tt.stop_pattern_off.push(0);
        for l in by_stop {
            tt.stop_patterns.extend(l);
            tt.stop_pattern_off.push(tt.stop_patterns.len() as u32);
        }
        for &(a, b, service) in &self.conts {
            tt.continuations.push(Continuation { from: map[a], to: map[b], service });
        }
        tt.continuations.sort_by_key(|c| c.from);
        Built { tt: self.tt, trips: map }
    }
}

fn footpaths(n_stops: usize, list: &[(StopIdx, StopIdx, u16, u16)]) -> Footpaths {
    let mut l = list.to_vec();
    l.sort();
    let mut fp = Footpaths { off: vec![0; n_stops + 1].into(), ..Default::default() };
    for &(from, to, var_m, fix_s) in &l {
        fp.off[from as usize + 1] += 1;
        fp.edges.push(FootpathEdge { to, var_m, fix_s });
    }
    for i in 0..n_stops { fp.off[i + 1] += fp.off[i]; }
    fp
}

#[derive(Default)]
struct TestLive {
    map: FxHashMap<(Date, TripIdx), TripLive>,
    bounds: Option<DelayIndex>,
}

impl TestLive {
    fn delay(&mut self, date: Date, trip: TripIdx, n_stops: usize, from_pos: usize, secs: i32) -> &mut Self {
        let l = self.map.entry((date, trip)).or_insert_with(|| TripLive::with_stops(n_stops));
        l.resize_stops(n_stops);
        for i in 0..n_stops {
            let d = if i >= from_pos { secs } else { 0 };
            l.set_arr_delay(i, d);
            l.set_dep_delay(i, d);
        }
        l.observed_pos = -1;
        self
    }
    fn cancel(&mut self, date: Date, trip: TripIdx) -> &mut Self {
        self.map.entry((date, trip)).or_default().cancelled = true;
        self
    }
    fn index(&mut self, tt: &Timetable) -> &mut Self {
        self.bounds = Some(DelayIndex::build(Some(tt), self.map.iter().map(|(&(d, t), l)| (d, t, l))));
        self
    }
    fn skip(&mut self, date: Date, trip: TripIdx, n_stops: usize, pos: usize) -> &mut Self {
        self.map.entry((date, trip)).or_insert_with(|| TripLive::with_stops(n_stops)).set_skipped(pos, true);
        self
    }
}

impl LiveView for TestLive {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> { self.map.get(&(date, trip)) }
    fn max_delay(&self) -> Secs { self.map.values().flat_map(|l| l.dep_delays()).max().unwrap_or(0).max(0) }
    fn for_each_trip(&self, f: &mut dyn FnMut(Date, TripIdx, &TripLive)) -> bool {
        for (&(d, t), l) in &self.map { f(d, t, l); }
        true
    }
    fn delay_bounds(&self, date: Date) -> DelayBounds<'_> {
        self.bounds.as_ref().map_or(DelayBounds { max: self.max_delay(), pattern: &[], stop: &[] }, |b| b.get(date))
    }
}

struct GlobalOnly<'a>(&'a TestLive);
impl LiveView for GlobalOnly<'_> {
    fn trip(&self, date: Date, trip: TripIdx) -> Option<&TripLive> { self.0.trip(date, trip) }
    fn max_delay(&self) -> Secs { self.0.max_delay() }
}

struct Rng(u64);
impl Rng {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: u64) -> u64 { self.next() % n }
    fn range(&mut self, lo: i32, hi: i32) -> i32 { lo + self.below((hi - lo + 1) as u64) as i32 }
}

struct World { rt: Router, trips: Vec<TripIdx>, none: Footpaths }

impl World {
    fn new(b: Builder) -> Self {
        let built = b.build();
        let none = footpaths(built.tt.stops.len(), &[]);
        World { rt: Router::new(Arc::new(built.tt)), trips: built.trips, none }
    }
    fn tt(&self) -> &Timetable { self.rt.timetable() }
    fn t(&self, id: usize) -> TripIdx { self.trips[id] }
    fn plan(&self, q: &Query) -> Vec<Journey> {
        let js = self.rt.plan(q);
        for j in &js {
            if let Err(e) = check_journey(self.tt(), q, j) { panic!("invalid journey: {e}\n{j:#?}"); }
        }
        assert!(js.windows(2).all(|w| w[0].dep <= w[1].dep), "not sorted by departure");
        js
    }
    fn plan_q<'a>(&'a self, from: Secs, acc: &'a [(StopIdx, Secs)], egr: &'a [(StopIdx, Secs)], f: impl FnOnce(&mut Query<'a>)) -> Vec<Journey> {
        let mut q = Query::new(QD, from, acc, egr, &self.none);
        f(&mut q);
        self.plan(&q)
    }
}

fn rides(j: &Journey) -> Vec<(TripIdx, u16, u16)> {
    j.legs.iter().filter_map(|l| match *l { Leg::Ride { trip, from_pos, to_pos, .. } => Some((trip, from_pos, to_pos)), _ => None }).collect()
}
fn rides0(js: &[Journey]) -> Vec<(TripIdx, u16, u16)> { rides(&js[0]) }
fn plan_key(q: &Query, js: &[Journey]) -> Vec<(Secs, Secs, u8)> {
    let plain = q.window == 0 && q.onboard.is_none();
    js.iter().map(|j| (if plain { 0 } else { j.dep }, j.arr, j.transfers)).collect()
}
fn live_times(tt: &Timetable, q: &Query, trip: TripIdx, date: Date, pos: usize) -> (Secs, Secs, bool) {
    let shift = (time::service_day_start_unix(date) - time::service_day_start_unix(q.date)) as Secs;
    let l = q.live.and_then(|l| l.trip(date, trip));
    (tt.arr(trip, pos) + shift + l.map_or(0, |l| l.arr_delay_at(pos)), tt.dep(trip, pos) + shift + l.map_or(0, |l| l.dep_delay_at(pos)), l.is_some_and(|l| l.is_skipped(pos)))
}

fn check_journey(tt: &Timetable, q: &Query, j: &Journey) -> Result<(), String> {
    macro_rules! ensure { ($c:expr, $($m:tt)*) => { if !$c { return Err(format!($($m)*)); } }; }
    let acc = |s: StopIdx| q.access.iter().filter(|a| a.0 == s).map(|a| a.1).min();
    let egr = |s: StopIdx| q.egress.iter().filter(|a| a.0 == s).map(|a| a.1).min();
    ensure!(j.legs.len() >= 2, "too few legs");
    let (mut at, mut ready, mut last_arr, mut prev_ride, mut prev_was_ride, mut n_rides) = (None, Secs::MIN, Secs::MIN, None, false, 0usize);
    let n = j.legs.len();
    for (li, &leg) in j.legs.iter().enumerate() {
        match leg {
            Leg::Access { to, dep, arr } => {
                ensure!(li == 0 && q.onboard.is_none(), "access leg misplaced");
                let a = acc(to).ok_or("access stop not in query")?;
                let late = q.access.iter().position(|&(s, _)| s == to).and_then(|i| q.access_late.get(i)).copied().unwrap_or(0);
                ensure!(arr - dep == a + late && dep == j.dep && dep + late >= q.from && (q.window == 0 || dep + late <= q.from + q.window), "access times");
                (at, ready, prev_was_ride) = (Some(to), arr, false);
            }
            Leg::Ride { trip, date, from_pos, to_pos, dep, arr, stay_seated, onboard } => {
                let p = tt.trips[trip as usize].pattern;
                let (stops, flags) = (tt.pattern_stops(p), tt.pattern_flags(p));
                ensure!(tt.trip_active(trip, date) && (q.modes & tt.trip_line(trip).mode.bit() != 0 || onboard) && from_pos <= to_pos && (to_pos as usize) < stops.len(), "ride meta");
                let ((_, ldep, skip_from), (larr, _, skip_to)) = (live_times(tt, q, trip, date, from_pos as usize), live_times(tt, q, trip, date, to_pos as usize));
                if onboard {
                    let ob = q.onboard.ok_or("onboard ride without onboard query")?;
                    ensure!(li == 0 && ob.trip == trip && ob.date == date && ob.next_pos == from_pos && dep == q.from && j.dep == q.from && arr == larr.max(q.from), "onboard");
                } else if stay_seated {
                    let (pt, pd, ppos) = prev_ride.filter(|_| prev_was_ride).ok_or("stay_seated without previous ride")?;
                    let pn = tt.pattern_stops(tt.trips[pt as usize].pattern).len();
                    ensure!(ppos as usize == pn - 1 && from_pos == 0 && dep == ldep && arr == larr && to_pos > from_pos, "continuation");
                    ensure!(tt.continuations_from(pt).iter().any(|c| c.to == trip && (c.service == NONE || tt.service_active(c.service, pd))), "no such continuation");
                } else {
                    ensure!(
                        !prev_was_ride && Some(stops[from_pos as usize]) == at && flags[from_pos as usize] & FLAG_NO_PICKUP == 0
                            && !skip_from && dep == ldep && arr == larr && dep >= ready && to_pos > from_pos,
                        "ride"
                    );
                }
                ensure!(flags[to_pos as usize] & FLAG_NO_DROPOFF == 0 && (!skip_to || onboard) && arr >= dep, "alight");
                n_rides += !stay_seated as usize;
                (at, last_arr, prev_ride, prev_was_ride) = (Some(stops[to_pos as usize]), arr, Some((trip, date, to_pos)), true);
            }
            Leg::Transfer { from, to, dep, arr, var_m, fix_s } => {
                ensure!(prev_was_ride && Some(from) == at && dep == last_arr, "transfer");
                if from == to {
                    ensure!(var_m == 0 && fix_s == 0 && arr == dep, "same-stop transfer");
                } else {
                    ensure!(q.footpaths.get(from, to) == Some((var_m, fix_s)), "no footpath");
                    let w = walk_secs(var_m as f32, fix_s as f32, q.walk_speed).ceil() as Secs;
                    ensure!(arr - dep == w && w <= q.max_walk, "walk time");
                }
                (at, ready, prev_was_ride) = (Some(to), arr + q.transfer_margin, false);
                ensure!(matches!(j.legs.get(li + 1), Some(Leg::Ride { stay_seated: false, .. })), "transfer->ride");
            }
            Leg::Egress { from, dep, arr } => {
                let e = egr(from).ok_or("egress stop not in query")?;
                ensure!(li == n - 1 && prev_was_ride && Some(from) == at && dep == last_arr && arr - dep == e && arr == j.arr, "egress");
            }
        }
    }
    ensure!(matches!(j.legs[n - 1], Leg::Egress { .. }) && n_rides >= 1 && j.transfers as usize == n_rides - 1 && j.transfers <= q.max_transfers, "summary");
    Ok(())
}

// ───────────────────────── low-level & scenario tests ─────────────────────────

#[test]
fn day_offsets_follow_the_clock_changes() {
    let d = |y, m, d| time::date_from_ymd(y, m, d).unwrap();
    let at = |date, day: i32| day_offsets(date)[(day + MAX_DAY as i32) as usize];
    assert_eq!((at(d(2027, 3, 27), 1), at(d(2027, 3, 28), -1), at(d(2027, 3, 26), 2)), (DAY - 3600, -(DAY - 3600), 2 * DAY - 3600));
    assert_eq!((at(d(2027, 10, 30), 1), at(d(2027, 10, 31), -1)), (DAY + 3600, -(DAY + 3600)));
    let june = d(2027, 6, 15);
    assert_eq!((-3..=3).map(|k| at(june, k)).collect::<Vec<_>>(), (-3..=3).map(|k| k * DAY).collect::<Vec<_>>());
}

#[test]
fn ceil_walk_secs_matches_libm_ceilf() {
    for speed in [0.06_f32, 0.5, 0.8, 1.0, 1.3, 1.4, 1.6, 2.0, 2.5] {
        for var_m in [0u16, 1, 2, 3, 7, 13, 100, 399, 400, 1300, 5000, 32767, 65535] {
            for fix_s in [0u16, 1, 3, 18, 50, 120, 65535] {
                assert_eq!(plan::ceil_walk_secs(var_m, fix_s, speed), walk_secs(var_m as f32, fix_s as f32, speed).ceil() as Secs);
            }
        }
    }
}

#[test]
fn direct_trip() {
    let mut b = Builder::new();
    let [a, m, z] = b.stops(["A", "M", "Z"]);
    let p = b.route("1", Mode::Bus, &[a, m, z]);
    let (t0, t1) = (b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]), b.trip(p, &[hm(8, 30), hm(8, 40), hm(8, 50)]));
    let w = World::new(b);
    let js = w.plan_q(hm(8, 5), &[(a, 120)], &[(z, 60)], |_| {});
    assert_eq!((js.len(), rides(&js[0]), js[0].dep, js[0].arr, js[0].transfers), (1, vec![(w.t(t1), 0, 2)], hm(8, 28), hm(8, 51), 0));
    assert_eq!((js[0].legs[0], js[0].legs[2]), (Leg::Access { to: a, dep: hm(8, 28), arr: hm(8, 30) }, Leg::Egress { from: z, dep: hm(8, 50), arr: hm(8, 51) }));
    assert_eq!(rides0(&w.plan_q(hm(7, 58), &[(a, 120)], &[(z, 60)], |_| {})), vec![(w.t(t0), 0, 2)]);
    let js = w.plan_q(hm(9, 0), &[(a, 0)], &[(z, 0)], |_| {});
    assert!(js.len() == 1 && matches!(js[0].legs[1], Leg::Ride { date, dep, .. } if date == QD + 1 && dep == DAY + hm(8, 0)));
    for (acc, egr) in [(&[(999, 0)][..], &[(z, 0)][..]), (&[], &[(z, 0)]), (&[(a, 0)], &[])] {
        assert!(w.plan_q(0, acc, egr, |_| {}).is_empty());
    }
    assert!(w.plan_q(hm(8, 0), &[(a, 0)], &[(z, 0)], |q| q.date = D0 + 400).is_empty());
}

#[test]
fn change_needs_margin() {
    let mut b = Builder::new();
    let [a, x, z] = b.stops(["A", "X", "Z"]);
    let l = b.line("1", Mode::Bus);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, z]));
    let (t1, c_early, c_ok) = (b.trip(p1, &[hm(8, 0), hm(8, 10)]), b.trip(p2, &[hm(8, 11), hm(8, 30)]), b.trip(p2, &[hm(8, 12), hm(8, 31)]));
    let w = World::new(b);
    let js = w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |_| {});
    assert_eq!(
        (js.len(), js[0].transfers, js[0].legs[2], rides(&js[0])),
        (1, 1, Leg::Transfer { from: x, to: x, dep: hm(8, 10), arr: hm(8, 10), var_m: 0, fix_s: 0 }, vec![(w.t(t1), 0, 1), (w.t(c_ok), 0, 1)])
    );
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| q.transfer_margin = 60))[1], (w.t(c_early), 0, 1));
    assert!(w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| q.max_transfers = 0).is_empty());
}

#[test]
fn a_journey_of_many_rides() {
    let mut b = Builder::new();
    let stops: Vec<StopIdx> = (0..=MAX_RIDES).map(|i| b.stop(&format!("S{i}"))).collect();
    let l = b.line("1", Mode::Bus);
    let chain: Vec<usize> = (0..MAX_RIDES)
        .map(|i| {
            let p = b.pattern(l, &[stops[i], stops[i + 1]]);
            b.trip(p, &[hm(18, 10 * i as i32), hm(18, 10 * i as i32 + 5)])
        })
        .collect();
    let direct = b.pattern(l, &[stops[0], stops[MAX_RIDES]]);
    let tomorrow = b.trip(direct, &[hm(30, 0), hm(31, 0)]);
    let w = World::new(b);
    let js = w.plan_q(hm(17, 50), &[(stops[0], 0)], &[(stops[MAX_RIDES], 0)], |q| q.max_transfers = u8::MAX);
    assert_eq!(
        (js.len(), rides(&js[0]), js[0].transfers as usize, js[0].arr, rides(&js[1])),
        (2, chain.iter().map(|&t| (w.t(t), 0, 1)).collect(), MAX_RIDES - 1, hm(18, 10 * (MAX_RIDES as i32 - 1) + 5), vec![(w.t(tomorrow), 0, 1)])
    );
    assert_eq!(w.plan_q(hm(17, 50), &[(stops[0], 0)], &[(stops[8], 0)], |q| q.max_transfers = 7)[0].transfers, 7);
    assert!(w.plan_q(hm(17, 50), &[(stops[0], 0)], &[(stops[8], 0)], |q| q.max_transfers = 6).is_empty());
    assert_eq!(rides0(&w.plan_q(hm(17, 50), &[(stops[0], 0)], &[(stops[MAX_RIDES], 0)], |q| q.max_transfers = 5)), vec![(w.t(tomorrow), 0, 1)]);
}

#[test]
fn a_stop_the_traveller_would_rather_not_walk_to() {
    let mut b = Builder::new();
    let [n, f, z] = b.stops(["N", "F", "Z"]);
    let (pb, pr) = (b.route("1", Mode::Bus, &[n, z]), b.route("S", Mode::Rail, &[f, z]));
    let (bus8, bus9) = (b.trip(pb, &[hm(8, 10), hm(8, 50)]), b.trip(pb, &[hm(9, 10), hm(9, 50)]));
    let (early, no_gain) = (b.trip(pr, &[hm(8, 25), hm(8, 35)]), b.trip(pr, &[hm(9, 40), hm(9, 50)]));
    let w = World::new(b);
    let late = [0, 1800];
    let js = w.plan_q(hm(8, 0), &[(n, 300), (f, 1500)], &[(z, 0)], |q| {
        q.window = 2 * 3600;
        q.access_late = &late;
    });
    assert_eq!(js.iter().map(|j| (rides(j)[0].0, j.dep, j.arr)).collect::<Vec<_>>(), vec![(w.t(early), hm(7, 30), hm(8, 35)), (w.t(bus8), hm(8, 5), hm(8, 50)), (w.t(bus9), hm(9, 5), hm(9, 50))]);
    assert_eq!(js[0].legs[0], Leg::Access { to: f, dep: hm(7, 30), arr: hm(8, 25) });
    assert!(w.plan_q(hm(8, 0), &[(n, 300), (f, 1500)], &[(z, 0)], |q| q.window = 2 * 3600).iter().any(|j| rides(j)[0].0 == w.t(no_gain)));
}

#[test]
fn a_late_stop_does_not_put_the_traveller_at_the_others_before_they_leave() {
    let mut b = Builder::new();
    let [g, x, z] = b.stops(["G", "X", "Z"]);
    let (pb, pr) = (b.route("1", Mode::Bus, &[g, x]), b.route("S", Mode::Rail, &[x, z]));
    let (feeder, first, second) = (b.trip(pb, &[hm(8, 0), hm(8, 5)]), b.trip(pr, &[hm(8, 10), hm(8, 30)]), b.trip(pr, &[hm(9, 10), hm(9, 30)]));
    let w = World::new(b);
    let late = [1800, 0];
    let got: Vec<_> = w
        .plan_q(hm(8, 0), &[(g, 0), (x, 900)], &[(z, 0)], |q| {
            q.window = 3600;
            q.transfer_margin = 0;
            q.access_late = &late;
        })
        .iter().map(|j| (rides(j), j.dep, j.arr)).collect();
    assert_eq!(got, vec![(vec![(w.t(feeder), 0, 1), (w.t(first), 0, 1)], hm(7, 30), hm(8, 30)), (vec![(w.t(second), 0, 1)], hm(8, 55), hm(9, 30))]);
}

#[test]
fn a_journey_through_a_late_stop_stays_when_walking_there_is_past_the_window() {
    let mut b = Builder::new();
    let [n, l, z] = b.stops(["N", "L", "Z"]);
    let (pb, pr) = (b.route("1", Mode::Bus, &[n, l]), b.route("S", Mode::Rail, &[l, z]));
    let (feeder, train) = (b.trip(pb, &[hm(11, 20), hm(11, 35)]), b.trip(pr, &[hm(12, 30), hm(12, 50)]));
    let w = World::new(b);
    let late = [0, 1800];
    let by_bus = vec![(vec![(w.t(feeder), 0, 1), (w.t(train), 0, 1)], hm(11, 15), hm(12, 50))];
    let run = |from, win| {
        w.plan_q(from, &[(n, 300), (l, 1500)], &[(z, 0)], |q| {
            q.window = win;
            q.access_late = &late;
        })
        .iter().map(|j| (rides(j), j.dep, j.arr)).collect::<Vec<_>>()
    };
    assert_eq!(run(hm(8, 0), 4 * 3600), by_bus);
    assert_eq!(run(hm(11, 0) + 1, 3599), by_bus);
    assert_eq!(run(hm(8, 0), 5 * 3600), vec![(vec![(w.t(train), 0, 1)], hm(11, 35), hm(12, 50))]);
}

#[test]
fn footpath_change_and_walking_speed() {
    let mut b = Builder::new();
    let [a, x, y, z] = b.stops(["A", "X", "Y", "Z"]);
    let l = b.line("1", Mode::Bus);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[y, z]));
    b.trip(p1, &[hm(8, 0), hm(8, 10)]);
    let (c1, c2) = (b.trip(p2, &[hm(8, 15), hm(8, 30)]), b.trip(p2, &[hm(8, 25), hm(8, 40)]));
    let w = World::new(b);
    let fp = footpaths(w.tt().stops.len(), &[(x, y, 260, 20)]);
    let (acc, egr) = ([(a, 0)], [(z, 0)]);
    let mut q = Query::new(QD, hm(7, 50), &acc, &egr, &fp);
    q.transfer_margin = 60;
    let js = w.plan(&q);
    assert_eq!((rides(&js[0])[1].0, js[0].legs[2]), (w.t(c1), Leg::Transfer { from: x, to: y, dep: hm(8, 10), arr: hm(8, 10) + 220, var_m: 260, fix_s: 20 }));
    q.walk_speed = 0.8;
    assert_eq!(rides0(&w.plan(&q))[1].0, w.t(c2));
    q.max_walk = 300;
    assert!(w.plan(&q).is_empty());
    assert!(w.plan_q(hm(7, 50), &acc, &egr, |q| q.walk_speed = 2.0).is_empty());
    assert!(w.plan(&Query::new(QD, hm(7, 50), &acc, &egr, &Footpaths::default())).is_empty());
}

#[test]
fn footpaths_are_not_chained() {
    let mut b = Builder::new();
    let [a, x, y, y2, z] = b.stops(["A", "X", "Y", "Y2", "Z"]);
    let l = b.line("1", Mode::Bus);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[y2, z]));
    b.trip(p1, &[hm(8, 0), hm(8, 10)]);
    b.trip(p2, &[hm(9, 0), hm(9, 30)]);
    let w = World::new(b);
    let fp1 = footpaths(w.tt().stops.len(), &[(x, y, 100, 0), (y, y2, 100, 0)]);
    let fp2 = footpaths(w.tt().stops.len(), &[(x, x, 500, 0), (x, y2, 100, 0)]);
    assert!(w.plan(&Query::new(QD, hm(7, 50), &[(a, 0)], &[(z, 0)], &fp1)).is_empty());
    assert_eq!(w.plan(&Query::new(QD, hm(7, 50), &[(a, 0)], &[(z, 0)], &fp2)).len(), 1);
}

#[test]
fn overnight_trip_of_previous_service_day() {
    let mut b = Builder::new();
    let [a, z] = b.stops(["A", "Z"]);
    let p = b.route("N1", Mode::Bus, &[a, z]);
    let only_prev = b.service(&[2]);
    let night = b.trip_on(p, only_prev, &[(hm(24, 40), hm(24, 40)), (hm(25, 10), hm(25, 10))]);
    let day = b.trip(p, &[hm(6, 0), hm(6, 30)]);
    let w = World::new(b);
    let js = w.plan_q(hm(0, 30), &[(a, 0)], &[(z, 0)], |_| {});
    assert_eq!((js.len(), js[0].legs[1]), (1, Leg::Ride { trip: w.t(night), date: QD - 1, from_pos: 0, to_pos: 1, dep: hm(0, 40), arr: hm(1, 10), stay_seated: false, onboard: false }));
    assert_eq!(rides0(&w.plan_q(hm(0, 45), &[(a, 0)], &[(z, 0)], |_| {})), vec![(w.t(day), 0, 1)]);
    assert_eq!(w.plan_q(hm(0, 0), &[(a, 0)], &[(z, 0)], |q| q.window = hm(7, 0)).iter().map(|j| j.dep).collect::<Vec<_>>(), vec![hm(0, 40), hm(6, 0)]);
    assert!(matches!(w.plan_q(hm(23, 50), &[(a, 0)], &[(z, 0)], |q| q.date = QD - 1)[0].legs[1], Leg::Ride { date, dep, .. } if date == QD - 1 && dep == hm(24, 40)));
}

#[test]
fn round_the_clock_pattern() {
    let mut b = Builder::new();
    let [a, m, z] = b.stops(["A", "M", "Z"]);
    let p = b.route("24h", Mode::Bus, &[a, m, z]);
    let ids = b.trips_every(p, hm(5, 0), 3600, 25, &[0, 600, 1200]);
    let half = b.trip(p, &[hm(29, 30), hm(29, 40), hm(29, 50)]);
    let w = World::new(b);
    assert!(matches!(w.plan_q(hm(5, 20), &[(m, 0)], &[(z, 0)], |_| {})[0].legs[1], Leg::Ride { trip, date, dep, .. } if trip == w.t(half) && date == QD - 1 && dep == hm(5, 40)));
    assert_eq!(w.plan_q(hm(5, 5), &[(m, 0)], &[(z, 0)], |_| {})[0].arr, hm(5, 20));
    let js = w.plan_q(hm(3, 0), &[(m, 0)], &[(z, 0)], |q| q.window = hm(3, 30));
    assert_eq!((js.iter().map(|j| j.dep).collect::<Vec<_>>(), rides(&js[1])[0].0), (vec![hm(3, 10), hm(4, 10), hm(5, 10), hm(5, 40), hm(6, 10)], w.t(ids[23])));
    assert_eq!(w.rt.departures(&[m], QD, hm(5, 0), 4, None).iter().map(|e| (e.dep, e.date)).collect::<Vec<_>>(), vec![(hm(5, 10), QD), (hm(5, 10), QD - 1), (hm(5, 40), QD - 1), (hm(6, 10), QD)]);
}

#[test]
fn pickup_and_dropoff_flags() {
    let mut b = Builder::new();
    let [a, m, z] = b.stops(["A", "M", "Z"]);
    let l = b.line("1", Mode::Bus);
    let (fast, slow) = (b.pattern_flags(l, &[a, m, z], &[0, FLAG_NO_PICKUP | FLAG_NO_DROPOFF, 0]), b.pattern(l, &[a, m, z]));
    let (f, s) = (b.trip(fast, &[hm(8, 0), hm(8, 5), hm(8, 10)]), b.trip(slow, &[hm(8, 20), hm(8, 30), hm(8, 40)]));
    let w = World::new(b);
    assert_eq!(rides0(&w.plan_q(hm(7, 0), &[(m, 0)], &[(z, 0)], |_| {})), vec![(w.t(s), 1, 2)]);
    assert_eq!(rides0(&w.plan_q(hm(7, 0), &[(a, 0)], &[(m, 0)], |_| {})), vec![(w.t(s), 0, 1)]);
    assert_eq!(rides0(&w.plan_q(hm(7, 0), &[(a, 0)], &[(z, 0)], |_| {})), vec![(w.t(f), 0, 2)]);
}

#[test]
fn in_seat_continuation() {
    let mut b = Builder::new();
    let [a, x, y, z] = b.stops(["A", "X", "Y", "Z"]);
    let l = b.line("1", Mode::Rail);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, y, z]));
    let (t1, t2, later) = (b.trip(p1, &[hm(8, 0), hm(8, 30)]), b.trip(p2, &[hm(8, 31), hm(8, 45), hm(9, 0)]), b.trip(p2, &[hm(9, 31), hm(9, 45), hm(10, 0)]));
    b.continuation(t1, t2, NONE);
    let other_day = b.service(&[0]);
    let t3 = b.trip(p1, &[hm(8, 50), hm(9, 30)]);
    b.continuation(t3, later, other_day);
    let w = World::new(b);
    let js = w.plan_q(hm(7, 0), &[(a, 0)], &[(z, 0)], |_| {});
    assert_eq!((js.len(), js[0].transfers), (1, 0));
    assert_eq!(
        js[0].legs[1..3],
        [
            Leg::Ride { trip: w.t(t1), date: QD, from_pos: 0, to_pos: 1, dep: hm(8, 0), arr: hm(8, 30), stay_seated: false, onboard: false },
            Leg::Ride { trip: w.t(t2), date: QD, from_pos: 0, to_pos: 2, dep: hm(8, 31), arr: hm(9, 0), stay_seated: true, onboard: false },
        ]
    );
    assert_eq!(w.plan_q(hm(7, 0), &[(a, 0)], &[(z, 0)], |q| q.max_transfers = 0).len(), 1);
    let js = w.plan_q(hm(8, 10), &[(a, 0)], &[(z, 0)], |_| {});
    assert!(js.iter().all(|j| j.legs.iter().all(|l| !matches!(l, Leg::Ride { stay_seated: true, .. }))) && (js.is_empty() || js[0].arr > hm(10, 0)));
    assert_eq!(w.plan_q(hm(7, 0), &[(a, 0)], &[(y, 30)], |q| q.window = hm(2, 0))[0].arr, hm(8, 45) + 30);
    let mut live = TestLive::default();
    live.cancel(QD, w.t(t2));
    assert_eq!(rides0(&w.plan_q(hm(7, 0), &[(a, 0)], &[(z, 0)], |q| q.live = Some(&live))), vec![(w.t(t1), 0, 1), (w.t(later), 0, 2)]);
}

#[test]
fn live_delay_breaks_and_makes_connections() {
    let mut b = Builder::new();
    let [a, x, z] = b.stops(["A", "X", "Z"]);
    let l = b.line("1", Mode::Rail);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, z]));
    let (feeder, c1, c2, c3) = (b.trip(p1, &[hm(8, 0), hm(8, 10)]), b.trip(p2, &[hm(8, 9), hm(8, 30)]), b.trip(p2, &[hm(8, 15), hm(8, 36)]), b.trip(p2, &[hm(8, 45), hm(9, 6)]));
    let w = World::new(b);
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |_| {}))[1].0, w.t(c2));
    let mut live = TestLive::default();
    live.delay(QD, w.t(feeder), 2, 0, 360);
    let js = w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| q.live = Some(&live));
    assert_eq!((rides(&js[0])[1].0, js[0].dep), (w.t(c3), hm(8, 6)));
    assert!(matches!(js[0].legs[1], Leg::Ride { dep, arr, .. } if dep == hm(8, 6) && arr == hm(8, 16)));
    let mut live = TestLive::default();
    live.delay(QD, w.t(c1), 2, 0, 300);
    let js = w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| q.live = Some(&live));
    assert_eq!((rides(&js[0])[1].0, js[0].arr), (w.t(c1), hm(8, 35)));
    let mut live = TestLive::default();
    live.delay(QD + 1, w.t(feeder), 2, 0, 360);
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| q.live = Some(&live)))[1].0, w.t(c2));
}

#[test]
fn cancelled_and_skipped() {
    let mut b = Builder::new();
    let [a, m, z] = b.stops(["A", "M", "Z"]);
    let p = b.route("1", Mode::Tram, &[a, m, z]);
    let (t0, t1) = (b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]), b.trip(p, &[hm(8, 30), hm(8, 40), hm(8, 50)]));
    let w = World::new(b);
    let mut live = TestLive::default();
    live.cancel(QD, w.t(t0));
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| q.live = Some(&live))), vec![(w.t(t1), 0, 2)]);
    let mut live = TestLive::default();
    live.skip(QD, w.t(t0), 3, 2);
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| q.live = Some(&live))), vec![(w.t(t1), 0, 2)]);
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(a, 0)], &[(m, 0)], |q| q.live = Some(&live))), vec![(w.t(t0), 0, 1)]);
    let mut live = TestLive::default();
    live.skip(QD, w.t(t0), 3, 1);
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(m, 0)], &[(z, 0)], |q| q.live = Some(&live))), vec![(w.t(t1), 1, 2)]);
    let js = w.plan_q(hm(7, 50), &[(m, 0)], &[(z, 0)], |q| {
        q.live = Some(&live);
        q.window = hm(1, 0);
    });
    assert_eq!((js.len(), rides(&js[0])), (1, vec![(w.t(t1), 1, 2)]));
}

#[test]
fn delayed_trip_overtaken_inside_pattern() {
    let mut b = Builder::new();
    let [a, z] = b.stops(["A", "Z"]);
    let p = b.route("1", Mode::Bus, &[a, z]);
    let ids = b.trips_every(p, hm(8, 0), 600, 6, &[0, 900]);
    let w = World::new(b);
    let mut live = TestLive::default();
    live.delay(QD, w.t(ids[0]), 2, 0, 1500);
    assert_eq!(rides0(&w.plan_q(hm(8, 5), &[(a, 0)], &[(z, 0)], |q| q.live = Some(&live))), vec![(w.t(ids[1]), 0, 1)]);
    let js = w.plan_q(hm(8, 22), &[(a, 0)], &[(z, 0)], |q| q.live = Some(&live));
    assert_eq!((rides(&js[0]), js[0].dep, js[0].arr), (vec![(w.t(ids[0]), 0, 1)], hm(8, 25), hm(8, 40)));
    let js = w.plan_q(hm(8, 0), &[(a, 0)], &[(z, 0)], |q| {
        q.live = Some(&live);
        q.window = hm(0, 31);
    });
    assert_eq!((js.iter().map(|j| j.dep).collect::<Vec<_>>(), rides(&js[2])), (vec![hm(8, 10), hm(8, 20), hm(8, 25), hm(8, 30)], vec![(w.t(ids[0]), 0, 1)]));
    let mut b = Builder::new();
    let [o, a, z] = b.stops(["O", "A", "Z"]);
    let l = b.line("1", Mode::Bus);
    let (pf, p) = (b.pattern(l, &[o, a]), b.pattern(l, &[a, z]));
    b.trip(pf, &[hm(8, 0), hm(8, 21)]);
    let ids = b.trips_every(p, hm(8, 0), 600, 6, &[0, 900]);
    let w = World::new(b);
    let mut live = TestLive::default();
    live.delay(QD, w.t(ids[0]), 2, 0, 1500);
    let js = w.plan_q(hm(7, 55), &[(o, 0)], &[(z, 0)], |q| q.live = Some(&live));
    assert_eq!((rides(&js[0])[1], js[0].arr), ((w.t(ids[0]), 0, 1), hm(8, 40)));
}

#[test]
fn onboard_start() {
    let mut b = Builder::new();
    let [a, m, x, z, y] = b.stops(["A", "M", "X", "Z", "Y"]);
    let l = b.line("IC", Mode::Rail);
    let (p, p2) = (b.pattern(l, &[a, m, x, z]), b.pattern(l, &[x, y]));
    let (ic, c1, c2) = (b.trip(p, &[hm(8, 0), hm(8, 20), hm(8, 40), hm(9, 0)]), b.trip(p2, &[hm(8, 41), hm(9, 0)]), b.trip(p2, &[hm(8, 50), hm(9, 9)]));
    let w = World::new(b);
    let ob = Some(Onboard { trip: w.t(ic), date: QD, next_pos: 1 });
    let js = w.plan_q(hm(8, 12), &[(y, 0)], &[(z, 45)], |q| q.onboard = ob);
    assert_eq!((js.len(), js[0].legs.len(), js[0].dep, js[0].arr, js[0].transfers), (1, 2, hm(8, 12), hm(9, 0) + 45, 0));
    assert_eq!(js[0].legs[0], Leg::Ride { trip: w.t(ic), date: QD, from_pos: 1, to_pos: 3, dep: hm(8, 12), arr: hm(9, 0), stay_seated: false, onboard: true });
    let js = w.plan_q(hm(8, 12), &[], &[(m, 0)], |q| q.onboard = ob);
    assert_eq!((rides(&js[0]), js[0].arr), (vec![(w.t(ic), 1, 1)], hm(8, 20)));
    assert!(w.plan_q(hm(8, 12), &[], &[(a, 0)], |q| q.onboard = ob).is_empty());
    let js = w.plan_q(hm(8, 12), &[], &[(y, 0)], |q| q.onboard = ob);
    assert_eq!((rides(&js[0]), js[0].transfers), (vec![(w.t(ic), 1, 2), (w.t(c2), 0, 1)], 1));
    assert!(matches!(js[0].legs[1], Leg::Transfer { from, to, .. } if from == x && to == x));
    assert!(w.plan_q(hm(8, 12), &[], &[(y, 0)], |q| {
        q.onboard = ob;
        q.max_transfers = 0;
    }).is_empty());
    let mut live = TestLive::default();
    live.delay(QD, w.t(ic), 4, 1, 540);
    let js = w.plan_q(hm(8, 12), &[], &[(y, 0)], |q| {
        q.onboard = ob;
        q.live = Some(&live);
    });
    assert!(matches!(js[0].legs[0], Leg::Ride { arr, onboard: true, .. } if arr == hm(8, 49)));
    assert!(matches!(js[0].legs[2], Leg::Ride { trip, date, .. } if trip == w.t(c1) && date == QD + 1));
    let js = w.plan_q(hm(8, 12) - DAY, &[], &[(z, 0)], |q| {
        q.date = QD + 1;
        q.onboard = ob;
    });
    assert!(js[0].arr == hm(9, 0) - DAY && matches!(js[0].legs[0], Leg::Ride { date, .. } if date == QD));
    let js = w.plan_q(hm(8, 30), &[], &[(m, 0)], |q| q.onboard = ob);
    assert_eq!((js[0].dep, js[0].arr), (hm(8, 30), hm(8, 30)));
    for bad in [Onboard { trip: w.t(ic), date: QD, next_pos: 9 }, Onboard { trip: 999, date: QD, next_pos: 0 }] {
        assert!(w.plan_q(hm(8, 12), &[], &[(z, 0)], |q| q.onboard = Some(bad)).is_empty());
    }
}

#[test]
fn onboard_with_continuation() {
    let mut b = Builder::new();
    let [a, x, z] = b.stops(["A", "X", "Z"]);
    let l = b.line("S1", Mode::Rail);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, z]));
    let (t1, t2) = (b.trip(p1, &[hm(8, 0), hm(8, 30)]), b.trip(p2, &[hm(8, 31), hm(9, 0)]));
    b.continuation(t1, t2, NONE);
    let w = World::new(b);
    let js = w.plan_q(hm(8, 5), &[], &[(z, 0)], |q| {
        q.onboard = Some(Onboard { trip: w.t(t1), date: QD, next_pos: 1 });
        q.max_transfers = 0;
    });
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
    let [a, z] = b.stops(["A", "Z"]);
    let (pr, pb) = (b.route("S1", Mode::Rail, &[a, z]), b.route("10", Mode::Bus, &[a, z]));
    let (tr, tb) = (b.trip(pr, &[hm(8, 0), hm(8, 10)]), b.trip(pb, &[hm(8, 5), hm(8, 40)]));
    let w = World::new(b);
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |_| {})), vec![(w.t(tr), 0, 1)]);
    let bm = Mode::Bus.bit() | Mode::Tram.bit();
    assert_eq!(rides0(&w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| q.modes = bm)), vec![(w.t(tb), 0, 1)]);
    assert_eq!(w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| {
        q.modes = bm;
        q.window = 3600;
    }).len(), 1);
    assert!(w.plan_q(hm(7, 50), &[(a, 0)], &[(z, 0)], |q| {
        q.modes = Mode::Boat.bit();
        q.window = 3600;
    }).is_empty());
}

#[test]
fn range_query_latest_departure() {
    let mut b = Builder::new();
    let [a, x, z] = b.stops(["A", "X", "Z"]);
    let l = b.line("1", Mode::Bus);
    let (p1, p2) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, z]));
    let (f, c) = (b.trips_every(p1, hm(8, 0), 600, 13, &[0, 600]), b.trips_every(p2, hm(8, 30), 1800, 4, &[0, 1200]));
    let w = World::new(b);
    let got: Vec<_> = w.plan_q(hm(7, 50), &[(a, 180)], &[(z, 0)], |q| q.window = hm(2, 0)).iter().map(|j| (j.dep, j.arr, rides(j)[0].0, rides(j)[1].0)).collect();
    assert_eq!(
        got,
        vec![
            (hm(8, 7), hm(8, 50), w.t(f[1]), w.t(c[0])),
            (hm(8, 37), hm(9, 20), w.t(f[4]), w.t(c[1])),
            (hm(9, 7), hm(9, 50), w.t(f[7]), w.t(c[2])),
            (hm(9, 37), hm(10, 20), w.t(f[10]), w.t(c[3])),
            (hm(9, 47), DAY + hm(8, 50), w.t(f[11]), w.t(c[0])),
        ]
    );
    assert_eq!(w.plan_q(hm(7, 50), &[(a, 180)], &[(z, 0)], |q| q.window = hm(0, 46)).iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), vec![(hm(8, 7), hm(8, 50)), (hm(8, 27), hm(9, 20))]);
    assert_eq!(w.plan_q(hm(7, 50), &[(a, 180)], &[(z, 0)], |q| q.window = hm(0, 16)).iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), vec![(hm(7, 57), hm(8, 50))]);
    let js = w.plan_q(hm(7, 50), &[(a, 180)], &[(z, 0)], |_| {});
    assert_eq!((js.len(), js[0].dep, js[0].arr, rides(&js[0])[0].0), (1, hm(7, 57), hm(8, 50), w.t(f[0])));
}

fn direct_vs_change_world() -> (World, StopIdx, StopIdx, Vec<usize>, Vec<usize>, Vec<usize>) {
    let mut b = Builder::new();
    let [a, x, z] = b.stops(["A", "X", "Z"]);
    let (direct, rail) = (b.route("B", Mode::Bus, &[a, z]), b.line("R", Mode::Rail));
    let (p1, p2) = (b.pattern(rail, &[a, x]), b.pattern(rail, &[x, z]));
    let (d, r1, r2) = (b.trips_every(direct, hm(8, 0), 3600, 3, &[0, 3600]), b.trips_every(p1, hm(8, 5), 3600, 3, &[0, 900]), b.trips_every(p2, hm(8, 25), 3600, 3, &[0, 900]));
    (World::new(b), a, z, d, r1, r2)
}

#[test]
fn pareto_direct_vs_faster_with_change() {
    let (w, a, z, d, r1, r2) = direct_vs_change_world();
    let js = w.plan_q(hm(7, 55), &[(a, 0)], &[(z, 0)], |_| {});
    assert_eq!((js.len(), js[0].dep, js[0].arr, js[0].transfers, rides(&js[0])), (2, hm(8, 0), hm(9, 0), 0, vec![(w.t(d[0]), 0, 1)]));
    assert_eq!((js[1].dep, js[1].arr, js[1].transfers, rides(&js[1])), (hm(8, 5), hm(8, 40), 1, vec![(w.t(r1[0]), 0, 1), (w.t(r2[0]), 0, 1)]));
    let win_got: Vec<_> = w.plan_q(hm(7, 55), &[(a, 0)], &[(z, 0)], |q| q.window = hm(2, 0)).iter().map(|j| (j.dep, j.arr, j.transfers)).collect();
    assert_eq!(win_got, vec![(hm(8, 0), hm(9, 0), 0), (hm(8, 5), hm(8, 40), 1), (hm(9, 0), hm(10, 0), 0), (hm(9, 5), hm(9, 40), 1)]);
    assert_eq!(w.plan_q(hm(7, 55), &[(a, 0)], &[(z, 0)], |q| {
        q.window = hm(2, 0);
        q.max_transfers = 0;
    }).len(), 2);
}

#[test]
fn latest_arrival_bound() {
    let mut b = Builder::new();
    let [a, m, z] = b.stops(["A", "M", "Z"]);
    let p = b.route("1", Mode::Bus, &[a, m, z]);
    let t0 = b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]);
    b.trip(p, &[hm(8, 30), hm(8, 40), hm(8, 50)]);
    let w = World::new(b);
    assert_eq!(w.plan_q(hm(8, 5), &[(a, 120)], &[(z, 60)], |q| q.max_arr = Some(hm(8, 51))).iter().map(|j| j.arr).collect::<Vec<_>>(), vec![hm(8, 51)]);
    assert!(w.plan_q(hm(8, 5), &[(a, 120)], &[(z, 60)], |q| q.max_arr = Some(hm(8, 51) - 1)).is_empty());
    assert_eq!(w.plan_q(hm(7, 50), &[(a, 120)], &[(z, 60)], |q| q.window = hm(1, 0)).len(), 2);
    let js = w.plan_q(hm(7, 50), &[(a, 120)], &[(z, 60)], |q| {
        q.window = hm(1, 0);
        q.max_arr = Some(hm(8, 50));
    });
    assert_eq!((js.len(), rides(&js[0]), js[0].arr), (1, vec![(w.t(t0), 0, 2)], hm(8, 21)));
    assert_eq!(w.plan_q(hm(7, 50), &[(a, 120)], &[(z, 60)], |q| {
        q.window = hm(1, 0);
        q.max_arr = Some(Secs::MAX);
    }).len(), 2);
    assert!(w.plan_q(hm(7, 50), &[(a, 120)], &[(z, 60)], |q| {
        q.window = hm(1, 0);
        q.max_arr = Some(Secs::MIN);
    }).is_empty());
}

#[test]
fn latest_arrival_bound_over_rounds() {
    let (w, a, z, _, _, _) = direct_vs_change_world();
    let run = |win, max_tr, arr| {
        w.plan_q(hm(7, 55), &[(a, 0)], &[(z, 0)], |q| {
            q.window = win;
            q.max_transfers = max_tr;
            q.max_arr = Some(arr);
        })
        .iter().map(|j| (j.dep, j.arr, j.transfers)).collect::<Vec<_>>()
    };
    assert_eq!(run(0, 5, hm(8, 40)), vec![(hm(8, 5), hm(8, 40), 1)]);
    assert!(run(0, 0, hm(8, 40)).is_empty());
    assert_eq!(run(0, 0, hm(9, 0)), vec![(hm(8, 0), hm(9, 0), 0)]);
    assert_eq!(run(0, 5, hm(9, 0)), vec![(hm(8, 0), hm(9, 0), 0), (hm(8, 5), hm(8, 40), 1)]);
    assert_eq!(run(hm(2, 0), 5, hm(9, 40)), vec![(hm(8, 0), hm(9, 0), 0), (hm(8, 5), hm(8, 40), 1), (hm(9, 5), hm(9, 40), 1)]);
}

#[test]
fn latest_arrival_bound_onboard() {
    let mut b = Builder::new();
    let [a, m, x, z, y] = b.stops(["A", "M", "X", "Z", "Y"]);
    let l = b.line("IC", Mode::Rail);
    let (p, p2) = (b.pattern(l, &[a, m, x, z]), b.pattern(l, &[x, y]));
    let ic = b.trip(p, &[hm(8, 0), hm(8, 20), hm(8, 40), hm(9, 0)]);
    b.trip(p2, &[hm(8, 50), hm(9, 9)]);
    let w = World::new(b);
    let ob = Some(Onboard { trip: w.t(ic), date: QD, next_pos: 1 });
    for (dest, egr_s, arr) in [(z, 45, hm(9, 0) + 45), (y, 0, hm(9, 9))] {
        let got: Vec<_> = w.plan_q(hm(8, 12), &[], &[(dest, egr_s)], |q| {
            q.onboard = ob;
            q.max_arr = Some(arr);
        }).iter().map(|j| j.arr).collect();
        assert_eq!(got, vec![arr]);
        assert!(w.plan_q(hm(8, 12), &[], &[(dest, egr_s)], |q| {
            q.onboard = ob;
            q.max_arr = Some(arr - 1);
        }).is_empty());
    }
}

#[test]
fn latest_arrival_bound_two_egress_stops() {
    let mut b = Builder::new();
    let [a, m, z] = b.stops(["A", "M", "Z"]);
    let p = b.route("1", Mode::Bus, &[a, m, z]);
    b.trip(p, &[hm(8, 0), hm(8, 10), hm(8, 20)]);
    let w = World::new(b);
    let run = |m_arr| w.plan_q(hm(7, 55), &[(a, 0)], &[(m, 900), (z, 60)], |q| q.max_arr = m_arr).iter().map(|j| j.arr).collect::<Vec<_>>();
    assert_eq!((run(None), run(Some(hm(8, 21))), run(Some(hm(8, 21) - 1))), (vec![hm(8, 21)], vec![hm(8, 21)], vec![]));
}

#[test]
fn several_access_and_egress_stops() {
    let mut b = Builder::new();
    let [a1, a2, z1, z2] = b.stops(["A1", "A2", "Z1", "Z2"]);
    let p = b.route("1", Mode::Bus, &[a1, a2, z1, z2]);
    let t = b.trips_every(p, hm(8, 0), 1200, 4, &[0, 300, 900, 1200]);
    let w = World::new(b);
    let js = w.plan_q(hm(7, 0), &[(a1, 60), (a2, 180), (a2, 500)], &[(z1, 600), (z2, 60)], |q| q.window = hm(1, 30));
    assert_eq!((js.len(), rides(&js[0]), js[0].dep, js[0].arr, js[1].dep), (2, vec![(w.t(t[0]), 1, 3)], hm(8, 2), hm(8, 21), hm(8, 22)));
}

#[test]
fn no_detour_to_catch_a_trip_that_passes_the_origin() {
    let mut b = Builder::new();
    let [h, o, z] = b.stops(["H", "O", "Z"]);
    let (p, back) = (b.route("10", Mode::Bus, &[h, o, z]), b.route("17", Mode::Bus, &[o, h]));
    b.trips_every(p, hm(8, 3), 600, 3, &[0, 120, 1200]);
    b.trip(back, &[hm(8, 17), hm(8, 18)]);
    let w = World::new(b);
    let js = w.plan_q(hm(8, 0), &[(o, 0)], &[(z, 0)], |q| {
        q.transfer_margin = 60;
        q.window = hm(0, 20);
    });
    assert_eq!(js.iter().map(|j| (j.dep, j.transfers)).collect::<Vec<_>>(), vec![(hm(8, 5), 0), (hm(8, 15), 0)]);
    assert_eq!(w.plan_q(hm(8, 0), &[(o, 0)], &[(z, 0)], |q| {
        q.transfer_margin = 60;
        q.window = hm(0, 25);
    }).len(), 3);
}

#[test]
fn night_trips_on_clock_change_days() {
    let ymd = |y, m, d| time::date_from_ymd(y, m, d).unwrap();
    let mk = |first: Date| {
        let mut b = Builder::new();
        b.starting(first);
        let (a, z) = (b.stop_at("A", 0.0, 0.0), b.stop_at("Z", 10_000.0, 0.0));
        let p = b.route("N", Mode::Bus, &[a, z]);
        let third = b.service(&[2]);
        let t = b.trip_on(p, third, &[(hm(24, 30), hm(24, 30)), (hm(24, 50), hm(24, 50))]);
        (World::new(b), a, z, t)
    };
    let sat = ymd(2027, 3, 27);
    let (w, a, z, t) = mk(sat - 2);
    let sun = sat + 1;
    assert_eq!(time::to_unix(sat, hm(24, 30)), time::to_unix(sun, hm(1, 30)));
    assert_eq!(w.rt.departures(&[a], sun, hm(0, 15), 3, None).iter().map(|e| (e.trip, e.date, e.dep)).collect::<Vec<_>>(), vec![(w.t(t), sat, hm(1, 30))]);
    let js = w.plan(&Query::new(sun, hm(1, 0), &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!((js.len(), js[0].dep, js[0].arr), (1, hm(1, 30), hm(1, 50)));
    assert!(matches!(js[0].legs[1], Leg::Ride { date, dep, arr, .. } if date == sat && dep == hm(1, 30) && arr == hm(1, 50)));
    assert!(w.rt.departures(&[a], sun, hm(1, 35), 3, None).is_empty());
    let all = BBox { min: LatLon::from_xy(-1000.0, -1000.0), max: LatLon::from_xy(11_000.0, 1000.0) };
    assert_eq!(w.rt.vehicles(&all, sun, hm(1, 40), None), vec![VehicleSeg { trip: w.t(t), date: sat, pos: 0, dwell: false, dep: hm(1, 30), arr: hm(1, 50) }]);
    assert_eq!(w.rt.departures(&[a], sat, hm(24, 0), 3, None).iter().map(|e| e.dep).collect::<Vec<_>>(), vec![hm(24, 30)]);

    let sat = ymd(2027, 10, 30);
    let (w, a, z, t) = mk(sat - 2);
    let sun = sat + 1;
    assert_eq!(time::to_unix(sat, hm(24, 30)), time::to_unix(sun, hm(23, 30) - DAY));
    assert_eq!(w.rt.departures(&[a], sun, hm(22, 0) - DAY, 3, None).iter().map(|e| (e.trip, e.date, e.dep)).collect::<Vec<_>>(), vec![(w.t(t), sat, hm(23, 30) - DAY)]);
    let js = w.plan(&Query::new(sun, hm(22, 0) - DAY, &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!((js.len(), js[0].dep, js[0].arr), (1, hm(23, 30) - DAY, hm(23, 50) - DAY));
    assert!(w.rt.departures(&[a], sun, hm(0, 0), 3, None).is_empty());
}

#[test]
fn in_seat_continuation_over_the_spring_night() {
    let sat = time::date_from_ymd(2027, 3, 27).unwrap();
    let mut b = Builder::new();
    b.starting(sat - 2);
    let [a, x, z] = b.stops(["A", "X", "Z"]);
    let l = b.line("N", Mode::Rail);
    let (p1, p2, on_sat, on_sun) = (b.pattern(l, &[a, x]), b.pattern(l, &[x, z]), b.service(&[2]), b.service(&[3]));
    let t1 = b.trip_on(p1, on_sat, &[(hm(23, 30), hm(23, 30)), (hm(24, 30), hm(24, 30))]);
    let early = b.trip_on(p2, on_sun, &[(hm(0, 35), hm(0, 35)), (hm(1, 0), hm(1, 0))]);
    let real = b.trip_on(p2, on_sun, &[(hm(1, 31), hm(1, 31)), (hm(2, 0), hm(2, 0))]);
    b.continuation(t1, early, NONE);
    b.continuation(t1, real, NONE);
    let w = World::new(b);
    let js = w.plan(&Query::new(sat, hm(23, 0), &[(a, 0)], &[(z, 0)], &w.none));
    assert_eq!(
        (js.len(), js[0].transfers, js[0].legs[2]),
        (1, 0, Leg::Ride { trip: w.t(real), date: sat + 1, from_pos: 0, to_pos: 1, dep: hm(24, 31), arr: hm(25, 0), stay_seated: true, onboard: false })
    );
}

#[test]
fn departure_board() {
    let mut b = Builder::new();
    let [a, a2, z] = b.stops(["A", "A2", "Z"]);
    let l = b.line("1", Mode::Bus);
    let (p, p2, p3) = (b.pattern(l, &[a, z]), b.pattern_flags(l, &[z, a2, a], &[0, FLAG_NO_PICKUP, 0]), b.pattern(l, &[a2, z]));
    let t = b.trips_every(p, hm(8, 0), 600, 4, &[0, 600]);
    b.trip(p2, &[hm(8, 1), hm(8, 2), hm(8, 3)]);
    let (other, prev_only) = (b.trip(p3, &[hm(8, 15), hm(8, 30)]), b.service(&[2]));
    let night = b.trip_on(p, prev_only, &[(hm(31, 55), hm(31, 55)), (hm(32, 30), hm(32, 30))]);
    let w = World::new(b);
    let ev = w.rt.departures(&[a, a2, a], QD, hm(7, 50), 4, None);
    assert_eq!(
        ev.iter().map(|e| (e.trip, e.stop, e.dep, e.date)).collect::<Vec<_>>(),
        vec![(w.t(night), a, hm(7, 55), QD - 1), (w.t(t[0]), a, hm(8, 0), QD), (w.t(t[1]), a, hm(8, 10), QD), (w.t(other), a2, hm(8, 15), QD)]
    );
    assert!(ev.iter().all(|e| e.pos == 0 && e.live_dep == e.dep && !e.cancelled));
    let next_day: Vec<_> = w.rt.departures(&[a], QD, hm(8, 25), 5, None).iter().map(|e| (e.dep, e.date)).collect();
    assert_eq!(next_day, vec![(hm(8, 30), QD), (DAY + hm(8, 0), QD + 1), (DAY + hm(8, 10), QD + 1), (DAY + hm(8, 20), QD + 1), (DAY + hm(8, 30), QD + 1)]);
    assert!(w.rt.departures(&[a], QD, hm(8, 0), 0, None).is_empty() && w.rt.departures(&[z], QD, hm(8, 0), 3, None).iter().all(|e| e.stop == z));
    let mut live = TestLive::default();
    live.delay(QD, w.t(t[0]), 2, 0, 720).cancel(QD, w.t(t[2]));
    let got: Vec<_> = w.rt.departures(&[a], QD, hm(8, 5), 4, Some(&live)).iter().map(|e| (e.trip, e.dep, e.live_dep, e.cancelled)).collect();
    assert_eq!(got, vec![(w.t(t[1]), hm(8, 10), hm(8, 10), false), (w.t(t[0]), hm(8, 0), hm(8, 12), false), (w.t(t[2]), hm(8, 20), hm(8, 20), true), (w.t(t[3]), hm(8, 30), hm(8, 30), false)]);
}

#[test]
fn vehicles_under_way() {
    let mut b = Builder::new();
    let (a, m, z) = (b.stop_at("A", 0.0, 0.0), b.stop_at("M", 10_000.0, 0.0), b.stop_at("Z", 20_000.0, 0.0));
    let p = b.route("1", Mode::Rail, &[a, m, z]);
    let t0 = b.trip_on(p, 0, &[(hm(8, 0), hm(8, 0)), (hm(8, 10), hm(8, 14)), (hm(8, 30), hm(8, 30))]);
    let t1 = b.trip_on(p, 0, &[(hm(8, 20), hm(8, 20)), (hm(8, 30), hm(8, 34)), (hm(8, 50), hm(8, 50))]);
    let prev_only = b.service(&[2]);
    let night = b.trip_on(p, prev_only, &[(hm(32, 0), hm(32, 0)), (hm(32, 10), hm(32, 14)), (hm(32, 40), hm(32, 40))]);
    let w = World::new(b);
    let bb = |x0, y0, x1, y1| BBox { min: LatLon::from_xy(x0, y0), max: LatLon::from_xy(x1, y1) };
    let (all, mid, off) = (bb(-1000.0, -1000.0, 21_000.0, 1000.0), bb(14_000.0, -50.0, 15_000.0, 50.0), bb(14_000.0, 500.0, 15_000.0, 900.0));
    let seg = |trip, date, pos, dwell, dep, arr| VehicleSeg { trip, date, pos, dwell, dep, arr };
    let sorted = |mut v: Vec<VehicleSeg>| {
        v.sort_by_key(|s| s.trip);
        v
    };
    assert_eq!(sorted(w.rt.vehicles(&all, QD, hm(8, 5), None)), sorted(vec![seg(w.t(t0), QD, 0, false, hm(8, 0), hm(8, 10)), seg(w.t(night), QD - 1, 0, false, hm(8, 0), hm(8, 10))]));
    let v = w.rt.vehicles(&all, QD, hm(8, 12), None);
    assert!(v.len() == 2 && v.iter().all(|s| s.dwell && s.pos == 1 && s.dep == hm(8, 14)));
    assert_eq!(
        sorted(w.rt.vehicles(&all, QD, hm(8, 25), None)).iter().map(|s| (s.trip, s.pos, s.dwell)).collect::<Vec<_>>(),
        sorted(vec![seg(w.t(t0), QD, 1, false, 0, 0), seg(w.t(t1), QD, 0, false, 0, 0), seg(w.t(night), QD - 1, 1, false, 0, 0)]).iter().map(|s| (s.trip, s.pos, s.dwell)).collect::<Vec<_>>()
    );
    let mid_got: Vec<_> = sorted(w.rt.vehicles(&mid, QD, hm(8, 25), None)).iter().map(|s| s.trip).collect();
    let mid_want: Vec<_> = sorted(vec![seg(w.t(t0), QD, 0, false, 0, 0), seg(w.t(night), QD, 0, false, 0, 0)]).iter().map(|s| s.trip).collect();
    assert_eq!(mid_got, mid_want);
    assert!(w.rt.vehicles(&off, QD, hm(8, 25), None).is_empty() && w.rt.vehicles(&mid, QD, hm(8, 12), None).is_empty());
    assert!(w.rt.vehicles(&all, QD, hm(7, 0), None).is_empty() && w.rt.vehicles(&all, QD, hm(9, 30), None).is_empty());
    let mut live = TestLive::default();
    live.delay(QD, w.t(t0), 3, 0, 1200).cancel(QD, w.t(t1));
    assert_eq!(sorted(w.rt.vehicles(&all, QD, hm(8, 25), Some(&live))), sorted(vec![seg(w.t(t0), QD, 0, false, hm(8, 20), hm(8, 30)), seg(w.t(night), QD - 1, 1, false, hm(8, 14), hm(8, 40))]));
    assert_eq!(w.rt.vehicles(&all, QD, hm(8, 45), Some(&live)), vec![seg(w.t(t0), QD, 1, false, hm(8, 34), hm(8, 50))]);
}

#[test]
fn id_lookup() {
    let mut b = Builder::new();
    let [a, z] = b.stops(["A", "Z"]);
    let p = b.route("1", Mode::Bus, &[a, z]);
    let ids = b.trips_every(p, hm(8, 0), 600, 7, &[0, 600]);
    let w = World::new(b);
    for (i, &id) in ids.iter().enumerate() { assert_eq!(w.rt.find_trip(&format!("trip{i}")), Some(w.t(id))); }
    assert_eq!((w.rt.find_trip("trip7"), w.rt.find_trip("")), (None, None));
    let mut got = w.rt.find_sjyid("ch:1:sjyid:1").to_vec();
    got.sort();
    assert_eq!((got, w.rt.find_sjyid("ch:1:sjyid:3")), (vec![w.t(ids[2]), w.t(ids[3])], &[w.t(ids[6])][..]));
    assert!(w.rt.find_sjyid("ch:1:sjyid:9").is_empty() && w.rt.find_sjyid("").is_empty());
}

#[test]
fn crowfly() {
    let mut b = Builder::new();
    let s: Vec<_> = [(0.0, 0.0), (100.0, 0.0), (0.0, 290.0), (310.0, 0.0), (5000.0, 5000.0), (-299.0, 0.0)].iter().enumerate().map(|(i, &(x, y))| b.stop_at(&format!("S{i}"), x, y)).collect();
    let tt = b.build().tt;
    let fp = crowfly_footpaths(&tt, 300.0, 1.5);
    let to = |i: usize| fp.from(s[i]).map(|(t, _, _)| t).collect::<Vec<_>>();
    assert_eq!((fp.off.len(), to(0), to(1), to(4).is_empty()), (tt.stops.len() + 1, vec![s[1], s[2], s[5]], vec![s[0], s[3]], true));
    let (v, f) = fp.get(s[0], s[1]).unwrap();
    assert!((v as i32 - 150).abs() <= 2 && f == 0 && fp.get(s[1], s[0]) == Some((v, f)));
    let (mut b, mut rng) = (Builder::new(), Rng(7));
    for i in 0..400 { b.stop_at(&format!("R{i}"), rng.below(4000) as f32, rng.below(4000) as f32); }
    let tt = b.build().tt;
    let fp = crowfly_footpaths(&tt, 250.0, 1.0);
    for i in 0..400u32 {
        let expect: Vec<u32> = (0..400u32).filter(|&j| j != i && tt.stops[i as usize].pos.dist_m(&tt.stops[j as usize].pos) < 250.0).collect();
        assert_eq!(fp.from(i).map(|(t, _, _)| t).collect::<Vec<_>>(), expect);
    }
}

#[test]
fn delay_index_repeated_stops_and_many_dates() {
    let mut b = Builder::new();
    let [a, x, c, d] = b.stops(["A", "X", "C", "D"]);
    let line = b.line("loop", Mode::Bus);
    let (lp, back) = (b.pattern(line, &[a, x, c, x, d]), b.pattern(line, &[d, a]));
    let (ts, bs) = (b.trips_every(lp, hm(8, 0), 3600, 3, &[0, 300, 600, 900, 1200]), b.trips_every(back, hm(8, 0), 3600, 3, &[0, 300]));
    let w = World::new(b);
    let tt = w.tt();
    let pat = |id: usize| tt.trips[w.t(id) as usize].pattern;
    let mut live = TestLive::default();
    live.delay(QD, w.t(ts[0]), 5, 3, 700).delay(QD, w.t(ts[1]), 5, 0, 60);
    let sparse: Vec<Date> = (1..=10).map(|i| QD + i).collect();
    for &date in &sparse { live.delay(date, w.t(ts[2]), 5, 0, 30); }
    live.index(tt);
    let bd = live.delay_bounds(QD);
    assert_eq!((bd.stop(a), bd.stop(x), bd.stop(c), bd.stop(d)), (Some(60), Some(700), Some(60), Some(700)));
    assert_eq!((bd.pattern(pat(ts[0])), bd.pattern(pat(bs[0]))), (Some(700), None));
    assert_eq!(sparse.iter().filter(|&&date| !live.delay_bounds(date).pattern.is_empty()).count(), DelayIndex::MAX_DATES - 1);
    for &date in &sparse {
        let bd = live.delay_bounds(date);
        assert_eq!((bd.max, bd.pattern(pat(ts[0])), bd.pattern(pat(bs[0]))), (30, Some(30), if bd.pattern.is_empty() { Some(30) } else { None }));
    }
}

#[test]
fn very_late_train_is_still_caught() {
    let mut b = Builder::new();
    let [a, x, c] = b.stops(["A", "X", "C"]);
    let (ic, feeder) = (b.route("IC", Mode::Rail, &[a, x]), b.route("bus", Mode::Bus, &[x, c]));
    let ics = b.trips_every(ic, hm(6, 0), 3600, 16, &[0, 1800]);
    b.trips_every(feeder, hm(6, 10), 1200, 50, &[0, 600]);
    let w = World::new(b);
    let mut live = TestLive::default();
    live.delay(QD, w.t(ics[0]), 2, 0, 10_478).index(w.tt());
    let js = w.plan_q(hm(8, 30), &[(a, 0)], &[(c, 0)], |q| q.live = Some(&live));
    assert_eq!(rides(&js[0])[0], (w.t(ics[0]), 0, 1));
    assert_eq!(js[0].legs.iter().find_map(|l| if let Leg::Ride { dep, .. } = l { Some(*dep) } else { None }), Some(hm(6, 0) + 10_478));
    let global = GlobalOnly(&live);
    assert_eq!(w.plan_q(hm(8, 30), &[(a, 0)], &[(c, 0)], |q| q.live = Some(&global)), js);
    let plain = w.plan_q(hm(8, 30), &[(a, 0)], &[(c, 0)], |q| q.date = QD + 7);
    let next_wk = w.plan_q(hm(8, 30), &[(a, 0)], &[(c, 0)], |q| {
        q.date = QD + 7;
        q.live = Some(&live);
    });
    assert_eq!((next_wk, rides(&plain[0])[0]), (plain, (w.t(ics[3]), 0, 1)));
}

// ───────────────────────── randomized & brute-force property tests ─────────────────────────

fn gen_world(seed: u64, large: bool, conts: bool) -> (World, Vec<Footpaths>) {
    let mut rng = Rng(if large { seed.wrapping_mul(6364136223846793005).wrapping_add(11) } else { seed * 2654435761 + 1 });
    let (mut decl, mut b) = (Vec::new(), Builder::new());
    let n_stops = if large { rng.range(15, 70) } else { rng.range(8, 14) } as usize;
    let span_xy = if large { 6000 } else { 3000 };
    let stops: Vec<_> = (0..n_stops).map(|i| b.stop_at(&format!("S{i}"), rng.below(span_xy) as f32, rng.below(span_xy) as f32)).collect();
    let lines = [b.line("bus", Mode::Bus), b.line("rail", Mode::Rail), b.line("tram", Mode::Tram)];
    let alt = [b.service(&[0, 1, 2, 4, 5, 6, 7]), b.service(&[3, 4, 5]), b.service(&[2, 3])];
    for _ in 0..if large { rng.range(10, 40) } else { rng.range(6, 14) } {
        let len = if large { rng.range(2, 10) } else { rng.range(2, 6) } as usize;
        let mut seq = Vec::new();
        while seq.len() < len {
            let s = stops[rng.below(n_stops as u64) as usize];
            if !seq.contains(&s) { seq.push(s); }
        }
        let flags: Vec<u8> = (0..len).map(|_| match rng.below(if large { 14 } else { 12 }) { 0 => FLAG_NO_PICKUP, 1 => FLAG_NO_DROPOFF, _ => 0 }).collect();
        let line = lines[rng.below(3) as usize];
        let p = b.pattern_flags(line, &seq, &flags);
        let mut offs = vec![(0, if large { rng.range(0, 1) * 60 } else { 0 })];
        for i in 1..len {
            let arr = offs[i - 1].1 + if large { rng.range(1, 25) } else { rng.range(2, 12) } * 60;
            offs.push((arr, arr + rng.range(0, if large { 3 } else { 2 }) * 30));
        }
        let (mut t, headway, fast) = (rng.range(if large { 180 } else { 240 }, 540) * 60, rng.range(if large { 5 } else { 4 }, if large { 70 } else { 50 }) * 60, large && rng.below(3) == 0);
        let until = if rng.below(4) == 0 { rng.range(28, 34) } else { rng.range(if large { 18 } else { 20 }, 27) } * 3600;
        while t < until {
            let service = if rng.below(4) == 0 { alt[rng.below(3) as usize] } else { 0 };
            let f = if fast && rng.below(3) == 0 { 0.7 } else { 1.0 };
            let times: Vec<_> = offs.iter().map(|&(a, d)| (t + (a as f32 * f) as Secs, t + (d as f32 * f) as Secs)).collect();
            decl.push((b.trip_on(p, service, &times), seq.clone(), times, line));
            t += headway;
        }
    }
    if conts {
        let count = if large { decl.len() / 4 } else { rng.range(4, 12) as usize };
        for _ in 0..count {
            let a = rng.below(decl.len() as u64) as usize;
            let arr = decl[a].2.last().unwrap().0;
            let cands: Vec<usize> = (0..decl.len()).filter(|&j| j != a && (large || decl[j].3 == decl[a].3) && (0..=3 * 3600).contains(&(decl[j].2[0].1 - arr))).collect();
            if cands.is_empty() { continue; }
            let same: Vec<usize> = if large { cands.iter().copied().filter(|&j| decl[j].1[0] == *decl[a].1.last().unwrap()).collect() } else { Vec::new() };
            let pick = if !same.is_empty() && rng.below(3) > 0 { same[rng.below(same.len() as u64) as usize] } else { cands[rng.below(cands.len() as u64) as usize] };
            let service = if large && rng.below(5) == 0 { alt[rng.below(3) as usize] } else { NONE };
            b.continuation(decl[a].0, decl[pick].0, service);
        }
    }
    let built = b.build();
    let n = built.tt.stops.len();
    let crow = crowfly_footpaths(&built.tt, if large { rng.range(300, 1500) as f32 } else { 500.0 }, 1.3);
    let mut fps = vec![crow];
    if large {
        let mut list = Vec::new();
        for _ in 0..n * 2 {
            let (x, y) = (rng.below(n as u64) as StopIdx, rng.below(n as u64) as StopIdx);
            if x != y && !list.iter().any(|&(a, b, _, _)| a == x && b == y) {
                list.push((x, y, rng.range(0, 900) as u16, rng.range(0, 120) as u16));
            }
        }
        fps.push(footpaths(n, &list));
        fps.push(footpaths(n, &[]));
    }
    let none = footpaths(n, &[]);
    (World { rt: Router::new(Arc::new(built.tt)), trips: built.trips, none }, fps)
}

fn oracle(tt: &Timetable, q: &Query, tau: Secs, seed_until: Secs) -> Vec<(usize, Secs)> {
    let (n, k_max) = (tt.stops.len(), (q.max_transfers as usize + 1).min(MAX_RIDES));
    let mut acc = vec![INF; n];
    for &(s, a) in q.access { acc[s as usize] = acc[s as usize].min(a); }
    let (mut ready, mut ride) = (vec![vec![INF; n]; k_max + 1], vec![vec![INF; n]; k_max + 1]);
    for s in 0..n { if acc[s] != INF { ready[0][s] = tau + acc[s]; } }
    let (mut front, mut best) = (Vec::new(), INF);
    for k in 1..=k_max {
        for d in -1..=1 {
            let date = q.date + d;
            for t in 0..tt.trips.len() as TripIdx {
                if !tt.trip_active(t, date) || q.modes & tt.trip_line(t).mode.bit() == 0 { continue; }
                let p = tt.trips[t as usize].pattern;
                let (stops, flags) = (tt.pattern_stops(p), tt.pattern_flags(p));
                for i in 0..stops.len() - 1 {
                    let (s, (_, dep, skip)) = (stops[i] as usize, live_times(tt, q, t, date, i));
                    if flags[i] & FLAG_NO_PICKUP != 0 || skip { continue; }
                    let ok = if k == 1 {
                        acc[s] != INF && dep >= tau + acc[s] && dep <= seed_until.saturating_add(acc[s])
                    } else {
                        let r = ready[k - 1][s];
                        r != INF && (0..k - 1).all(|j| ready[j][s] > r) && dep >= r && dep < ready[0][s]
                    };
                    if !ok { continue; }
                    for j in i + 1..stops.len() {
                        let (arr, dep, skip) = live_times(tt, q, t, date, j);
                        if flags[j] & FLAG_NO_DROPOFF == 0 && !skip { ride[k][stops[j] as usize] = ride[k][stops[j] as usize].min(arr); }
                        if k >= 2 && j + 1 < stops.len() && flags[j] & FLAG_NO_PICKUP == 0 && !skip && dep >= ready[0][stops[j] as usize] { break; }
                    }
                }
            }
        }
        for s in 0..n {
            let a = ride[k][s];
            if a == INF { continue; }
            ready[k][s] = ready[k][s].min(a + q.transfer_margin);
            for (to, v, f) in q.footpaths.from(s as StopIdx) {
                let w = walk_secs(v as f32, f as f32, q.walk_speed).ceil() as Secs;
                if w <= q.max_walk && to as usize != s { ready[k][to as usize] = ready[k][to as usize].min(a + w + q.transfer_margin); }
            }
        }
        let arr = q.egress.iter().filter(|e| ride[k][e.0 as usize] != INF).map(|e| ride[k][e.0 as usize] + e.1).min().unwrap_or(INF);
        if arr < best {
            best = arr;
            front.push((k, arr));
        }
    }
    front
}

fn oracle_range(tt: &Timetable, q: &Query) -> Vec<(Secs, usize, Secs)> {
    let mut taus = Vec::new();
    for &(s, a) in q.access {
        for &(p, pos) in tt.stop_patterns(s) {
            let pat = &tt.patterns[p as usize];
            for t in pat.trips_off..pat.trips_off + pat.n_trips {
                for d in -1..=1 {
                    if tt.trip_active(t, q.date + d) {
                        let dep = live_times(tt, q, t, q.date + d, pos as usize).1;
                        if dep - a >= q.from && dep - a <= q.from + q.window { taus.push(dep - a); }
                    }
                }
            }
        }
    }
    taus.sort();
    taus.dedup();
    let all: Vec<_> = taus.iter().flat_map(|&tau| oracle(tt, q, tau, q.from + q.window).into_iter().map(move |(k, arr)| (tau, k, arr))).collect();
    let mut out: Vec<_> = all.iter().filter(|a| !all.iter().any(|b| b != *a && b.0 >= a.0 && b.1 <= a.1 && b.2 <= a.2)).copied().collect();
    out.sort();
    out.dedup();
    out
}

#[derive(Clone)]
struct Case { acc: Vec<(StopIdx, Secs)>, egr: Vec<(StopIdx, Secs)>, date: Date, from: Secs, window: Secs, max_transfers: u8, margin: Secs, speed: f32, max_walk: Secs, modes: u16 }
impl Case {
    fn q<'a>(&'a self, fp: &'a Footpaths) -> Query<'a> {
        let mut q = Query::new(self.date, self.from, &self.acc, &self.egr, fp);
        (q.window, q.max_transfers, q.transfer_margin, q.walk_speed, q.max_walk, q.modes) = (self.window, self.max_transfers, self.margin, self.speed, self.max_walk, self.modes);
        q
    }
}

fn random_case(rng: &mut Rng, n_stops: usize) -> Case {
    let acc: Vec<_> = (0..rng.range(1, 3)).map(|_| (rng.below(n_stops as u64) as StopIdx, rng.range(0, 8) * 45)).collect();
    let (mut egr, n_egr) = (Vec::new(), rng.range(1, 3) as usize);
    while egr.len() < n_egr {
        let s = rng.below(n_stops as u64) as StopIdx;
        if acc.iter().all(|a| a.0 != s) { egr.push((s, rng.range(0, 8) * 45)); }
    }
    let from = match rng.below(4) { 0 => rng.range(0, 3 * 3600), 1 => rng.range(22 * 3600, 25 * 3600), _ => rng.range(5 * 3600, 21 * 3600) };
    Case {
        acc, egr,
        date: if rng.below(5) == 0 { D0 + [-1, 0, N_DAYS as i32 - 1, N_DAYS as i32][rng.below(4) as usize] } else { D0 + rng.range(2, 6) },
        from, window: 0, max_transfers: rng.range(0, 4) as u8, margin: rng.range(0, 4) * 60,
        speed: [0.8, 1.3, 1.8][rng.below(3) as usize], max_walk: [200, 600, 900][rng.below(3) as usize],
        modes: if rng.below(5) == 0 { Mode::Bus.bit() | Mode::Rail.bit() } else { ALL_MODES },
    }
}

fn gen_live(rng: &mut Rng, tt: &Timetable, dates: &[Date], with_outliers: bool) -> TestLive {
    let mut live = TestLive::default();
    let roll = if with_outliers { 14 } else { 10 };
    for t in 0..tt.trips.len() as TripIdx {
        let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
        for &date in dates {
            match rng.below(roll) {
                0 => { live.delay(date, t, n, rng.below(n as u64) as usize, rng.range(1, if with_outliers { 14 } else { 30 }) * 60); }
                1 => { live.delay(date, t, n, 0, if with_outliers { -rng.range(1, EARLY_SLACK / 30) * 30 } else { rng.range(-2, 5) * 30 }); }
                2 => { live.cancel(date, t); }
                3 => { live.skip(date, t, n, rng.below(n as u64) as usize); }
                4 | 5 if with_outliers => {
                    let l = live.map.entry((date, t)).or_insert_with(|| TripLive::with_stops(n));
                    l.resize_stops(n);
                    let mut d = rng.range(-EARLY_SLACK / 60, 10) * 60;
                    for i in 0..n {
                        l.set_arr_delay(i, d);
                        l.set_dep_delay(i, d + rng.range(0, 1) * 60);
                        d = (d + rng.range(-2, 4) * 60).max(-EARLY_SLACK);
                    }
                    l.observed_pos = -1;
                    if rng.below(3) == 0 {
                        for i in 0..n { if rng.below(4) == 0 { l.set_skipped(i, true); } }
                    }
                }
                _ => {}
            }
        }
    }
    if with_outliers {
        for _ in 0..rng.range(1, 3) {
            let t = rng.below(tt.trips.len() as u64) as TripIdx;
            let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
            live.delay(dates[rng.below(dates.len() as u64) as usize], t, n, rng.below(n as u64) as usize, 10_478 - rng.range(0, 60) * 60);
        }
        live.index(tt);
    }
    live
}

#[test]
fn random_earliest_arrival_matches_brute_force() {
    let mut found = 0;
    for seed in 1..=60 {
        let (w, fps) = gen_world(seed, false, false);
        let mut rng = Rng(seed * 977 + 5);
        for _ in 0..25 {
            let case = random_case(&mut rng, w.tt().stops.len());
            let q = case.q(&fps[0]);
            let js = w.plan(&q);
            let mut got: Vec<_> = js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect();
            got.sort();
            assert_eq!(got, oracle(w.tt(), &q, q.from, INF - 100_000), "seed {seed}");
            found += js.len();
        }
    }
    assert!(found > 1000, "too few journeys: {found}");
}

#[test]
fn random_range_matches_brute_force() {
    let mut found = 0;
    for seed in 1..=40 {
        let (w, fps) = gen_world(seed + 100, false, false);
        let mut rng = Rng(seed * 31 + 3);
        for _ in 0..12 {
            let mut case = random_case(&mut rng, w.tt().stops.len());
            case.window = rng.range(1, 16) * 900;
            let q = case.q(&fps[0]);
            let js = w.plan(&q);
            let mut got: Vec<_> = js.iter().map(|j| (j.dep, j.transfers as usize + 1, j.arr)).collect();
            got.sort();
            assert_eq!(got, oracle_range(w.tt(), &q), "seed {seed}");
            found += js.len();
        }
    }
    assert!(found > 2000, "too few journeys: {found}");
}

#[test]
fn random_live_journeys_are_feasible() {
    let (mut exact, mut total, dates) = (0, 0, (D0 + 1..D0 + 8).collect::<Vec<_>>());
    for seed in 1..=40 {
        let (w, fps) = gen_world(seed + 500, false, false);
        let (tt, mut rng) = (w.tt(), Rng(seed * 131 + 9));
        let live = gen_live(&mut rng, tt, &dates, false);
        for _ in 0..15 {
            let case = random_case(&mut rng, tt.stops.len());
            let mut q = case.q(&fps[0]);
            q.live = Some(&live);
            let (js, want) = (w.plan(&q), oracle(tt, &q, q.from, INF - 100_000));
            let mut got: Vec<_> = js.iter().map(|j| (j.transfers as usize + 1, j.arr)).collect();
            got.sort();
            for &(k, arr) in &got {
                assert!(want.iter().filter(|o| o.0 <= k).map(|o| o.1).min().is_some_and(|b| b <= arr), "seed {seed}");
            }
            total += 1;
            exact += (got == want) as usize;
            q.window = 3600;
            w.plan(&q);
        }
    }
    assert!(exact * 100 >= total * 90, "only {exact} of {total} live queries optimal");
}

#[test]
fn scratch_is_clean_between_queries_and_threads() {
    let (w, fps) = gen_world(4242, false, false);
    let (n, mut rng) = (w.tt().stops.len(), Rng(99));
    let cases: Vec<_> = (0..40)
        .map(|_| {
            let mut c = random_case(&mut rng, n);
            c.window = if rng.below(2) == 0 { 0 } else { 5400 };
            c
        })
        .collect();
    let run = |c: &Case| w.rt.plan(&c.q(&fps[0]));
    let reference: Vec<_> = cases.iter().map(|c| std::thread::scope(|s| s.spawn(|| run(c)).join().unwrap())).collect();
    for i in (0..cases.len()).rev().chain(0..cases.len()) { assert_eq!(run(&cases[i]), reference[i]); }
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
    let (w2, fps2) = gen_world(4243, false, false);
    w2.plan(&Query::new(QD, hm(8, 0), &[(0, 0)], &[(3, 0)], &fps2[0]));
    assert_eq!(run(&cases[0]), reference[0]);
}

#[test]
fn random_bound_equals_filtered_plan() {
    let (mut cut, dates) = (0, (D0 + 1..D0 + 8).collect::<Vec<_>>());
    for seed in 1..=40 {
        let (w, fps) = gen_world(seed + 900, false, false);
        let (tt, mut rng) = (w.tt(), Rng(seed * 53 + 7));
        let live = if seed % 2 == 0 { gen_live(&mut rng, tt, &dates, false) } else { TestLive::default() };
        for _ in 0..15 {
            let mut case = random_case(&mut rng, tt.stops.len());
            case.window = [0, 1800, 3 * 3600, 6 * 3600][rng.below(4) as usize];
            let mut q = case.q(&fps[0]);
            if seed % 2 == 0 { q.live = Some(&live); }
            let all = w.plan(&q);
            let mut bounds: Vec<Secs> = all.iter().flat_map(|j| [j.arr, j.arr - 1]).collect();
            bounds.push(q.from + rng.range(0, 4 * 3600));
            for _ in 0..3 {
                let m = bounds[rng.below(bounds.len() as u64) as usize];
                let want: Vec<_> = all.iter().filter(|j| j.arr <= m).cloned().collect();
                q.max_arr = Some(m);
                assert_eq!(plan_key(&q, &w.plan(&q)), plan_key(&q, &want), "seed {seed} bound {m}");
                cut += (want.len() < all.len()) as usize;
            }
        }
    }
    assert!(cut > 300, "too few bounds that cut anything: {cut}");
}

#[test]
fn live_bounds_match_global_lookback() {
    let (mut journeys, mut live_rides) = (0, 0);
    for seed in 1..=200 {
        let (w, fps) = gen_world(seed + 900, false, true);
        let (tt, mut rng) = (w.tt(), Rng(seed * 7919 + 1));
        let first = D0 + rng.range(1, 5);
        let dates: Vec<Date> = (first..first + rng.range(1, 3)).collect();
        let live = gen_live(&mut rng, tt, &dates, true);
        let global = GlobalOnly(&live);
        assert!(live.max_delay() > 6000);
        for _ in 0..30 {
            let mut case = random_case(&mut rng, tt.stops.len());
            case.window = [0, 0, 1800, 7200][rng.below(4) as usize];
            let mut q = case.q(&fps[0]);
            if rng.below(6) == 0 {
                let t = rng.below(tt.trips.len() as u64) as TripIdx;
                let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
                let date = q.date + rng.range(-1, 1);
                if tt.trip_active(t, date) { q.onboard = Some(Onboard { trip: t, date, next_pos: rng.below(n as u64) as u16 }); }
            }
            q.live = Some(&live);
            let got = w.rt.plan(&q);
            q.live = Some(&global);
            assert_eq!(plan_key(&q, &got), plan_key(&q, &w.rt.plan(&q)), "seed {seed}");
            journeys += got.len();
            live_rides += got.iter().flat_map(|j| &j.legs).filter(|l| matches!(l, Leg::Ride { trip, date, .. } if live.map.contains_key(&(*date, *trip)))).count();
            let stops: Vec<StopIdx> = (0..rng.range(1, 3)).map(|_| rng.below(tt.stops.len() as u64) as StopIdx).collect();
            let limit = rng.range(1, 12) as usize;
            assert_eq!(w.rt.departures(&stops, q.date, q.from, limit, Some(&live)), w.rt.departures(&stops, q.date, q.from, limit, Some(&global)), "seed {seed}");
        }
    }
    assert!(journeys > 1500 && live_rides > 300, "journeys={journeys} live_rides={live_rides}");
}

// ───────────────────────── lower-bounds differential & edge-case tests ─────────────────────────

fn bounds_overlay(tt: &Timetable, rng: &mut Rng, date: Date) -> TestLive {
    let mut live = TestLive::default();
    for t in 0..tt.trips.len() as TripIdx {
        let n = tt.pattern_stops(tt.trips[t as usize].pattern).len();
        for d in date - 1..=date + 1 {
            let r = rng.below(12);
            if r >= 6 { continue; }
            let mut l = TripLive::with_stops(n);
            match r {
                0 => l.cancelled = true,
                1 => { l.set_skipped(rng.below(n as u64) as usize, true); }
                _ => {
                    let (mut x, mut last) = (rng.range(-5, 25) * 60, Secs::MIN);
                    for i in 0..n {
                        let a = (tt.arr(t, i) + x).max(last) - tt.arr(t, i);
                        let dep = (a + rng.range(-1, 3) * 60).max(a.min(0));
                        l.set_arr_delay(i, a);
                        l.set_dep_delay(i, dep);
                        last = (tt.arr(t, i) + a).max(tt.dep(t, i) + dep);
                        x = a + rng.range(-8, 6) * 60;
                    }
                    if n > 2 && rng.below(3) == 0 {
                        let i = rng.range(1, n as i32 - 2) as usize;
                        l.set_skipped(i, true);
                        let junk = [0, l.arr_delay_at(i), rng.range(-30, 60) * 60][rng.below(3) as usize];
                        l.set_arr_delay(i, junk);
                        l.set_dep_delay(i, junk);
                    }
                }
            }
            live.map.insert((d, t), l);
        }
    }
    let live_at = |live: &TestLive, d: Date, t: TripIdx, i: usize| {
        let l = live.map.get(&(d, t));
        (tt.arr(t, i) + l.map_or(0, |l| l.arr_delay_at(i)), tt.dep(t, i) + l.map_or(0, |l| l.dep_delay_at(i)))
    };
    for _ in 0..20 {
        let mut changed = false;
        for c in tt.continuations.clone() {
            let (na, nb) = (tt.pattern_stops(tt.trips[c.from as usize].pattern).len(), tt.pattern_stops(tt.trips[c.to as usize].pattern).len());
            for d in date - 4..=date + 4 {
                for dd in [-1, 0, 1] {
                    if !(0..=3 * 3600).contains(&(tt.dep(c.to, 0) + dd * DAY - tt.arr(c.from, na - 1))) { continue; }
                    let (a0, d0) = live_at(&live, d + dd, c.to, 0);
                    let deficit = live_at(&live, d, c.from, na - 1).0 - (a0.max(d0) + dd * DAY);
                    if deficit > 0 {
                        let l = live.map.entry((d + dd, c.to)).or_insert_with(|| TripLive::with_stops(nb));
                        l.resize_stops(nb);
                        for i in 0..nb {
                            l.set_arr_delay(i, l.arr_delay_at(i) + deficit);
                            l.set_dep_delay(i, l.dep_delay_at(i) + deficit);
                        }
                        changed = true;
                    }
                }
            }
        }
        if !changed { return live; }
    }
    TestLive::default()
}

fn check_bounds_same(rt: &Router, q: &Query, what: &str) -> usize {
    rt.set_target_bounds(false);
    let off = rt.plan(q);
    rt.set_target_bounds(true);
    let on = rt.plan(q);
    assert_eq!(plan_key(q, &on), plan_key(q, &off), "{what}: bounds change the result\n{on:#?}\n{off:#?}");
    on.len()
}

#[test]
fn bounds_do_not_change_results() {
    let (before, mut journeys) = (lower_bounds::PRUNED.load(Ordering::Relaxed), 0);
    for seed in 1..=200 {
        let (w, fps) = gen_world(seed, true, true);
        let (tt, mut rng) = (w.tt().clone(), Rng(seed * 7919 + 1));
        let date = D0 + rng.range(2, 6);
        let mut live = bounds_overlay(&tt, &mut rng, date);
        if rng.below(2) == 0 { live.index(&tt); }
        let n = tt.stops.len() as u64;
        for i in 0..30 {
            let fp = &fps[rng.below(fps.len() as u64) as usize];
            let acc: Vec<_> = (0..rng.range(1, 3)).map(|_| (rng.below(n) as StopIdx, rng.range(0, 8) * 45)).collect();
            let egr: Vec<_> = (0..rng.range(1, 3)).map(|_| (rng.below(n) as StopIdx, rng.range(0, 10) * 45)).collect();
            let from = match rng.below(4) { 0 => rng.range(0, 3 * 3600), 1 => rng.range(21 * 3600, 25 * 3600), _ => rng.range(5 * 3600, 21 * 3600) };
            let mut q = Query::new(date, from, &acc, &egr, fp);
            q.window = [0, 0, 1800, 3600, 7200][rng.below(5) as usize];
            q.max_transfers = rng.range(0, 6) as u8;
            q.transfer_margin = rng.range(-3, 3).max(0) * 60;
            q.walk_speed = [0.8, 1.3, 1.8][rng.below(3) as usize];
            q.max_walk = [200, 600, 900, 3000][rng.below(4) as usize];
            if rng.below(6) == 0 { q.modes = Mode::Bus.bit() | Mode::Rail.bit(); }
            if rng.below(4) == 0 { q.max_arr = Some(from + rng.range(10, 240) * 60); }
            if rng.below(2) == 0 { q.live = Some(&live); }
            if rng.below(5) == 0 {
                let trip = rng.below(tt.trips.len() as u64) as TripIdx;
                let np = tt.pattern_stops(tt.trips[trip as usize].pattern).len();
                let ob = Onboard { trip, date: date + rng.range(-1, 1), next_pos: rng.range(1, np as i32 - 1) as u16 };
                (q.onboard, q.from) = (Some(ob), tt.arr(trip, 0) + (ob.date - date) * DAY + rng.range(0, 30) * 60);
            }
            journeys += check_bounds_same(&w.rt, &q, &format!("seed {seed} query {i}"));
        }
    }
    let pruned = lower_bounds::PRUNED.load(Ordering::Relaxed) - before;
    assert!(journeys > 3000 && pruned > 10_000, "journeys={journeys} pruned={pruned}");
}

fn two_ways(bus_arr: Secs, build: impl FnOnce(&mut Builder, StopIdx, StopIdx) -> Vec<usize>) -> (Router, Vec<TripIdx>, StopIdx, StopIdx) {
    let mut b = Builder::new();
    let [o, w, d] = b.stops(["O", "W", "D"]);
    let bus = b.line("bus", Mode::Bus);
    let (pc, pb) = (b.pattern(bus, &[o, w]), b.pattern(bus, &[o, d]));
    b.trip(pc, &[hm(7, 30), hm(7, 40)]);
    b.trip(pb, &[hm(7, 45), bus_arr]);
    let ids = build(&mut b, w, d);
    let built = b.build();
    let trips = ids.iter().map(|&i| built.trips[i]).collect();
    (Router::new(Arc::new(built.tt)), trips, o, d)
}

fn check_two_ways(rt: &Router, o: StopIdx, d: StopIdx, live: Option<&dyn LiveView>, arr: Secs) {
    let fp = footpaths(rt.timetable().stops.len(), &[]);
    let (acc, egr) = ([(o, 0)], [(d, 0)]);
    let mut q = Query::new(QD, hm(7, 25), &acc, &egr, &fp);
    (q.window, q.live) = (1800, live);
    check_bounds_same(rt, &q, "two ways");
    assert!(rt.plan(&q).iter().any(|j| j.dep == hm(7, 30) && j.arr == arr));
}

#[test]
fn continuation_to_another_stop() {
    let (rt, _, o, d) = two_ways(hm(7, 58), |b, w, d| {
        let [y, z] = b.stops(["Y", "Z"]);
        let rail = b.line("rail", Mode::Rail);
        let (pa, pb) = (b.pattern(rail, &[w, y]), b.pattern(rail, &[z, d]));
        let (a, c) = (b.trip(pa, &[hm(7, 45), hm(7, 50)]), b.trip(pb, &[hm(7, 50), hm(7, 55)]));
        b.continuation(a, c, NONE);
        vec![a, c]
    });
    check_two_ways(&rt, o, d, None, hm(7, 55));
}

#[test]
fn dwell_before_departure() {
    let (rt, _, o, d) = two_ways(hm(8, 1), |b, w, d| {
        let p = b.stop("P");
        let pa = b.route("rail", Mode::Rail, &[p, w, d]);
        vec![b.trip_on(pa, 0, &[(hm(7, 30), hm(7, 30)), (hm(7, 40), hm(7, 50)), (hm(8, 0), hm(8, 0))])]
    });
    check_two_ways(&rt, o, d, None, hm(8, 0));
}

#[test]
fn live_hop_faster_than_scheduled() {
    let (rt, trips, o, d) = two_ways(hm(7, 56), |b, w, d| {
        let pa = b.route("rail", Mode::Rail, &[w, d]);
        vec![b.trip(pa, &[hm(7, 40), hm(8, 0)])]
    });
    let mut live = TestLive::default();
    live.map.insert((QD, trips[0]), TripLive::from_delays(&[0, -300], &[300, -300]));
    check_two_ways(&rt, o, d, Some(&live), hm(7, 55));
    check_two_ways(&rt, o, d, Some(&GlobalOnly(&live)), hm(7, 55));
}

#[test]
fn skipped_stop_in_a_delayed_trip() {
    for at_m in [0, 900] {
        let (rt, trips, o, d) = two_ways(hm(7, 51), |b, w, d| {
            let m = b.stop("M");
            let pa = b.route("rail", Mode::Rail, &[w, m, d]);
            vec![b.trip(pa, &[hm(7, 28), hm(7, 38), hm(7, 48)])]
        });
        let mut live = TestLive::default();
        live.map.insert((QD, trips[0]), TripLive::from_delays(&[900, at_m, 120], &[900, at_m, 120]).with_skipped(&[false, true, false]));
        check_two_ways(&rt, o, d, Some(&live), hm(7, 50));
    }
}

#[test]
fn saturated_distances_decide_nothing() {
    let (rt, _, o, d) = two_ways(hm(8, 0), |b, w, d| {
        let pa = b.route("rail", Mode::Rail, &[w, d]);
        vec![b.trip(pa, &[hm(7, 45), hm(7, 50)])]
    });
    let (fp, far) = (footpaths(rt.timetable().stops.len(), &[]), Secs::MAX - 100);
    let (acc, egr) = ([(o, 0)], [(d, far)]);
    let mut q = Query::new(D0 + 4, hm(7, 25) - DAY, &acc, &egr, &fp);
    (q.window, q.max_arr) = (1800, Some(hm(7, 50) - DAY + far));
    check_bounds_same(&rt, &q, "saturated");
    assert_eq!(rt.plan(&q).iter().map(|j| (j.dep, j.arr)).collect::<Vec<_>>(), vec![(hm(7, 30) - DAY, hm(7, 50) - DAY + far)]);
}

#[test]
fn footpaths_of_one_station_pair() {
    let mut b = Builder::new();
    let [o, w, d, y, y2, z, z2] = b.stops(["O", "W", "D", "Y", "Y2", "Z", "Z2"]);
    let bus = b.line("bus", Mode::Bus);
    for (stops, times) in [([o, w], [hm(7, 30), hm(7, 40)]), ([o, d], [hm(7, 45), hm(7, 58)]), ([w, y2], [hm(7, 45), hm(7, 50)]), ([z2, d], [hm(7, 52), hm(7, 56)])] {
        let p = b.pattern(bus, &stops);
        b.trip(p, &times);
    }
    let mut tt = b.build().tt;
    (tt.stops[y2 as usize].station, tt.stops[z2 as usize].station) = (y, z);
    let rt = Router::new(Arc::new(tt));
    let fp = footpaths(rt.timetable().stops.len(), &[(y, z, 0, 600), (y2, z2, 0, 60)]);
    let (acc, egr) = ([(o, 0)], [(d, 0)]);
    let mut q = Query::new(QD, hm(7, 25), &acc, &egr, &fp);
    (q.window, q.transfer_margin) = (1800, 0);
    check_bounds_same(&rt, &q, "station pair");
    assert!(rt.plan(&q).iter().any(|j| j.dep == hm(7, 30) && j.arr == hm(7, 56)));
}

#[test]
fn footpath_between_stations() {
    let (rt, _, o, d) = two_ways(hm(7, 52), |b, w, d| {
        let (y, z) = (b.stop("Y"), b.stop_at("Z", 50_000.0, 0.0));
        let rail = b.line("rail", Mode::Rail);
        let (pa, pb) = (b.pattern(rail, &[w, y]), b.pattern(rail, &[z, d]));
        vec![b.trip(pa, &[hm(7, 40), hm(7, 45)]), b.trip(pb, &[hm(7, 47), hm(7, 51)])]
    });
    let fp = footpaths(rt.timetable().stops.len(), &[(3, 4, 0, 120)]);
    let (acc, egr) = ([(o, 0)], [(d, 0)]);
    let mut q = Query::new(QD, hm(7, 25), &acc, &egr, &fp);
    (q.window, q.transfer_margin) = (1800, 0);
    check_bounds_same(&rt, &q, "footpath");
    assert!(rt.plan(&q).iter().any(|j| j.dep == hm(7, 30) && j.arr == hm(7, 51)));
}
