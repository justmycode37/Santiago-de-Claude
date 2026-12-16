//! Journey search: range RAPTOR with per-round labels.
//!
//! # Labels
//!
//! Per stop and round `k` (= number of rides used) there are two times:
//! `ride` — earliest arrival at the stop *in a vehicle* after exactly `k`
//! rides, and `ready` — earliest time a traveller can board the next vehicle
//! there (`ride` + change time, or the access time in round 0). Egress is taken
//! from `ride`, boarding from `ready`.
//!
//! Labels of one stop for all rounds lie together (two cache lines). A candidate is
//! accepted only if it beats the stop's label in the same *and every lower*
//! round; that makes labels of earlier range iterations (later departures)
//! prune later iterations correctly without copying labels between rounds.
//! The minimum over those rounds is cached per stop for the running phase
//! (`Star`), so the common case — the candidate loses — reads 8 bytes.
//!
//! # Iterations
//!
//! Round 1 is seeded explicitly: every departure from an access stop inside
//! the window is a *seed*. Seeds are processed latest first, one iteration per
//! distinct origin departure time; an iteration rides its seed trips (round 1)
//! and then runs ordinary rounds from the stops that improved. From round 2 on
//! a pattern is boarded only at stops whose `ready` label improved in the
//! previous round, and only on trips leaving before the label's previous value
//! (`bound`): later trips were already ridden from there by an earlier
//! iteration or a lower round. When that interval is short, the patterns to
//! scan are read off the stop's departure list instead of scanning every
//! pattern through the stop.
//!
//! Journeys are read off the parent pointers at the end of every iteration.
//! A parent chain stays valid when labels improve later: every label only
//! ever gets earlier, so whatever boarded from it still can.
//!
//! # Trip lookup
//!
//! "First trip of a pattern leaving position `i` at or after `t`" is a binary
//! search in the day's column of scheduled departures (`DayData`), per
//! service date (`date - 1`, `date`, `date + 1`, shifted by the real length
//! of the night between them: 23, 24 or 25 h, see `DaySet::shift`). With live
//! data the search starts earlier by the largest delay of the pattern's trips
//! on that date and compares live times; a pattern without live trips on a
//! date is searched as without live data. The same per-date bounds, per stop,
//! size the window of the stop departure lists.
//!
//! # Vias
//!
//! With `Query::via` every stop has one set of labels per *layer*: layer `j`
//! holds the journeys that went through the first `j` vias, in order. A stop
//! of layer `j` is index `j * n_stops + stop` of the per-stop arrays (without
//! vias there is one layer, and nothing changes). Getting off at a stop of via
//! `j` in layer `j` also reaches the stop in layer `j + 1`, `stay` later; a
//! vehicle that passes such a stop with stay 0 rides on in layer `j + 1`
//! (staying seated through the via, also into a trip it goes on as; not when
//! the live feed has it skip the stop). Walking from the origin to a stop of
//! via 1 starts there in layer 1, after the stay; walking to one between two
//! rides boards there in the next layer, after the stay. Only the last layer
//! reaches the destination. A pattern is scanned once per round for all
//! layers, with one vehicle per layer.
//!
//! A via is also a place, a node of its own: the stops of its `arrive` list
//! are layer `j`'s egress stops, the earliest arrival at the place per round
//! is kept (`Engine::vbest`), and after the round's rides it seeds layer
//! `j + 1` at the stops of its `leave` list, once for all of them. The first
//! via's place walked to from the origin seeds them as access stops are.

use crate::days::{Boardable, DaySet, PatDays, ENT_BITS, MAX_DAY};
use crate::{Journey, Leg, Onboard, Query, Router, EARLY_SLACK, MAX_RIDES, MAX_VIA};
use kante_core::time::{Date, Secs, DAY};
use kante_core::timetable::TripTimes;
use kante_core::{walk_secs, DelayBounds, Footpaths, LiveView, PatternIdx, StopIdx, Timetable, TripIdx, TripLive, FLAG_NO_DROPOFF, FLAG_NO_PICKUP, NONE};
use rustc_hash::FxHashMap;

/// Developer counters and phase timers (feature `stats`), per thread.
#[cfg(feature = "stats")]
pub mod stats {
    use std::cell::Cell;
    pub const NAMES: [&str; 22] = [
        "iterations", "seeds", "queue_pairs", "pattern_scans", "scan_steps", "lookups", "boardings", "ride_steps", "arrivals", "fp_relax", "ready_set", "marked",
        "us_seeds", "us_seed_rides", "us_queue", "us_scan", "us_transfers", "us_collect", "us_reset", "lb_pruned", "lb_settled", "us_bounds",
    ];
    thread_local! {
        pub static C: [Cell<u64>; 22] = const { [const { Cell::new(0) }; 22] };
    }
    #[inline]
    pub fn add(i: usize, n: u64) {
        C.with(|c| c[i].set(c[i].get() + n));
    }
    /// Counters since the last call; timers in microseconds.
    pub fn take() -> Vec<(&'static str, u64)> {
        C.with(|c| NAMES.iter().zip(c).map(|(n, c)| (*n, if n.starts_with("us_") { c.replace(0) / 1000 } else { c.replace(0) })).collect())
    }
}
macro_rules! count {
    ($i:expr) => {
        count!($i, 1)
    };
    ($i:expr, $n:expr) => {
        #[cfg(feature = "stats")]
        stats::add($i, $n as u64);
    };
}
/// Run a block, adding its wall time to timer `$i` when `stats` is on.
macro_rules! timed {
    ($i:expr, $e:expr) => {{
        #[cfg(feature = "stats")]
        let t0 = std::time::Instant::now();
        let r = $e;
        #[cfg(feature = "stats")]
        stats::add($i, t0.elapsed().as_nanos() as u64);
        r
    }};
}

const INF: Secs = Secs::MAX;
/// Label slots per stop: rounds `0 ..= MAX_RIDES`.
const R: usize = MAX_RIDES + 1;
/// A continuation must leave its first stop within this time after the
/// previous trip reached it (scheduled times).
const MAX_CONT_GAP: Secs = 3 * 3600;

const F_TOUCHED: u8 = 1;
const F_IMPROVED: u8 = 2;
const F_MARKED: u8 = 4;
const F_EGRESS: u8 = 8;
const F_ACCESS: u8 = 16;
/// A stop of via `j`, in layer `j`.
const F_VIA: u8 = 32;
/// ... and that via has no stay: passing the stop seated goes through it.
const F_PASS: u8 = 64;
/// `par_from` and `hits` from here up: through the place of via `(x - VIA_PAR) / 2`, reached from one of its own stops
/// when `(x - VIA_PAR) % 2 == 1` (see `Engine::vbest`).
const VIA_PAR: u32 = NONE - 2 * MAX_VIA as u32;
/// Label layers: none, or one, two, three vias passed.
const L: usize = MAX_VIA + 1;

#[derive(Clone, Copy)]
#[repr(C)]
struct Label {
    ride: Secs,
    ready: Secs,
}

const NO_LABEL: Label = Label { ride: INF, ready: INF };

#[derive(Clone, Copy, Default)]
struct Star {
    v: Secs,
    /// Valid when equal to the engine's stamp of the running phase.
    stamp: u32,
}

/// How a vehicle was boarded; ride labels point here.
#[derive(Clone, Copy)]
struct Board {
    trip: TripIdx,
    /// Record of the trip this one continues in-seat, or `NONE`.
    prev: u32,
    pos: u16,
    /// Service date relative to the query date.
    day: i8,
    /// `lv(layer, vstart) << 1 | onboard`, in a byte to keep a record 12 bytes. `layer`: of the stop the trip was
    /// boarded at (of the first record of a chain); `vstart`: boarded at a stop walked to from the first via's place,
    /// walked to from the origin.
    bits: u8,
}

impl Board {
    fn onboard(&self) -> bool {
        self.bits & 1 != 0
    }
    fn layer(&self) -> usize {
        (self.bits >> 2) as usize
    }
    fn vstart(&self) -> bool {
        self.bits & 2 != 0
    }
}

// (as small as without vias: the range loop sorts the seeds, and a plan pushes a record per boarding)
const _: () = assert!(std::mem::size_of::<Board>() == 12 && std::mem::size_of::<Seed>() == 12);

/// A layer and whether it started at the first via's place, in a byte (ordered by layer first).
#[inline]
fn lv(layer: u8, vstart: bool) -> u8 {
    layer << 1 | vstart as u8
}

#[derive(Clone, Copy)]
struct Seed {
    /// Departure from the origin that just catches this trip.
    tau: Secs,
    trip: TripIdx,
    pos: u16,
    day: i8,
    /// [`lv`]
    lv: u8,
}

/// Per-thread working memory, reused across queries. Everything is reset by
/// walking the lists of touched entries.
#[derive(Default)]
struct Scratch {
    n_stops: usize,
    n_patterns: usize,
    /// Label layers the per-stop arrays below have room for (`n_stops` entries each; `access` has one).
    layers: usize,
    lab: Vec<Label>,
    par_board: Vec<u32>,
    par_pos: Vec<u16>,
    /// The layer stop (`layer * n_stops + stop`) a change came from: a walk to a via changes the layer.
    par_from: Vec<StopIdx>,
    sflags: Vec<u8>,
    /// Valid while a stop is marked: trips leaving at or after this were
    /// already tried from the stop.
    bound: Vec<Secs>,
    /// Per stop, the best `ride` (`ready`) label over rounds `0..=k` for the
    /// phase that is running, filled on first use in that phase. Most
    /// candidates fail against it, and it is sixteen times denser than `lab`.
    star_ride: Vec<Star>,
    star_ready: Vec<Star>,
    /// Phase counter for the `Star` caches.
    stamp: u32,
    access: Vec<Secs>,
    egress: Vec<Secs>,
    queue_pos: Vec<u16>,
    touched: Vec<StopIdx>,
    marked: Vec<StopIdx>,
    improved: Vec<StopIdx>,
    queue: Vec<PatternIdx>,
    acc_stops: Vec<StopIdx>,
    /// `Query::access_late` of each of `acc_stops`.
    acc_late: Vec<Secs>,
    boards: Vec<Board>,
    seeds: Vec<Seed>,
    /// (trip, day, layer) of continuation trips already ridden → lowest round.
    cont_done: FxHashMap<(TripIdx, i8, u8), u8>,
    kept: kante_core::mem::Kept<{ kante_core::mem::SCRATCH_PLAN }>,
}

impl Scratch {
    fn ensure(&mut self, n_stops: usize, n_patterns: usize, layers: usize) {
        if self.n_stops == n_stops && self.n_patterns == n_patterns && self.layers >= layers {
            return;
        }
        let n = n_stops * layers;
        *self = Scratch {
            n_stops,
            n_patterns,
            layers,
            lab: vec![NO_LABEL; n * R],
            par_board: vec![NONE; n * R],
            par_pos: vec![0; n * R],
            par_from: vec![NONE; n * R],
            sflags: vec![0; n],
            bound: vec![INF; n],
            star_ride: vec![Star::default(); n],
            star_ready: vec![Star::default(); n],
            stamp: 0,
            access: vec![INF; n_stops],
            egress: vec![INF; n],
            queue_pos: vec![u16::MAX; n_patterns],
            ..Default::default()
        };
        let per_stop = R * (std::mem::size_of::<Label>() + 4 + 2 + std::mem::size_of::<StopIdx>()) + 1 + 4 + 2 * std::mem::size_of::<Star>() + 4;
        self.kept.set(n * per_stop + n_stops * 4 + n_patterns * 2);
    }
}

/// Working memory of the searches running at once ([`kante_core::pool`]). Only searches without vias keep theirs:
/// one through vias holds labels per via and one more, and kept, those would add to what the others keep.
static SCRATCH: kante_core::pool::Pool<Scratch> = kante_core::pool::Pool::new(Scratch::default);

/// A trip on a service date, with everything needed to read its live times.
#[derive(Clone, Copy)]
struct Cur<'a> {
    /// Index of `arr₀` in `Timetable::times` (the trip's running times, from its start).
    base: usize,
    /// Seconds from the query date's to the trip's service date.
    shift: Secs,
    /// Seconds to add to the running times to get times relative to the query date: the trip's start plus `shift`.
    t0: Secs,
    live: Option<&'a TripLive>,
    trip: TripIdx,
    /// `Board` record, created when the first label needs it.
    rec: u32,
    prev: u32,
    /// Index of the trip among its pattern's trips of its service date, if known.
    slot: u32,
    pos: u16,
    day: i8,
    onboard: bool,
    /// Layer of the stops it reaches now (it rose past a via without stay), and of the stop it was boarded at.
    lay: u8,
    blay: u8,
    vstart: bool,
}

impl Cur<'_> {
    #[inline]
    fn arr(&self, times: &[Secs], i: usize) -> Secs {
        let t = times[self.base + 2 * i] + self.t0;
        match self.live {
            Some(l) => t + l.arr_delay_at(i),
            None => t,
        }
    }
    #[inline]
    fn dep(&self, times: &[Secs], i: usize) -> Secs {
        let t = times[self.base + 2 * i + 1] + self.t0;
        match self.live {
            Some(l) => t + l.dep_delay_at(i),
            None => t,
        }
    }
    #[inline]
    fn skipped(&self, i: usize) -> bool {
        match self.live {
            // The traveller sits in the on-board trip: a cancellation flag cannot apply to it.
            Some(l) if self.onboard => l.skipped.get(i).copied().unwrap_or(false),
            Some(l) => l.is_skipped(i),
            None => false,
        }
    }
}

struct Engine<'a> {
    rt: &'a Router,
    tt: &'a Timetable,
    days: &'a DaySet,
    q: &'a Query<'a>,
    live: Option<&'a dyn LiveView>,
    max_delay: Secs,
    /// Delay bounds of the service dates `q.date - 1 ..= q.date + 1`.
    bounds: [DelayBounds<'a>; 3],
    fp: Option<&'a Footpaths>,
    s: &'a mut Scratch,
    /// Highest round = maximum number of rides.
    rounds: usize,
    speed: f32,
    margin: Secs,
    min_egress: Secs,
    lb: crate::lower_bounds::TargetBounds<'a>,
    /// Best arrival at the destination with at most `k` rides, over all iterations so far.
    target_best: [Secs; R],
    /// Egress stop through which `target_best[k]` improved in the current iteration.
    hits: [StopIdx; R],
    /// Stamps of the running ride phase and transfer phase (see `Star`).
    ride_stamp: u32,
    ready_stamp: u32,
    /// Label layers: the vias + 1.
    nl: usize,
    /// The least stay at each via.
    stays: [Secs; MAX_VIA],
    /// Per via and round, the earliest arrival at its place (from a stop not its own, from one of its own) and the
    /// layer stop of the ride walked from: kept over iterations, as labels are.
    vbest: [[[(Secs, u32); 2]; R]; MAX_VIA],
    /// Vias whose place was reached sooner in the running round.
    vdirty: u8,
    /// Seconds from the origin straight to the first via's place, and from the last via's place straight to the
    /// destination (`Via::from_origin`, `Via::to_dest`; `INF`: not walked so).
    w0: Secs,
    to_dest: Secs,
}

/// Of a via's place reached two ways (from a stop not its own, from one of its own; see `Engine::vbest`), the earliest
/// to go on from to a stop that is one of its own (`own`) or not, and which way: not from one of its own stops to
/// another, that is a change at the station.
fn pick(v: [Secs; 2], own: bool) -> (Secs, usize) {
    if own || v[0] <= v[1] {
        (v[0], 0)
    } else {
        (v[1], 1)
    }
}

pub(crate) fn plan(rt: &Router, q: &Query) -> Vec<Journey> {
    // (a via's place walked to straight from the origin, or the destination straight from the last's, ends the
    // journey as a stop near it does)
    let walk = |w: Option<Secs>| w.is_some_and(|w| w >= 0);
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    let (via_start, via_end) = (vias.first().is_some_and(|v| walk(v.from_origin)), vias.last().is_some_and(|v| walk(v.to_dest)));
    if (q.egress.is_empty() && !via_end) || (q.onboard.is_none() && q.access.is_empty() && !via_start) {
        return Vec::new();
    }
    let days = rt.days.set(&rt.tt, &rt.pat_span, q.date);
    if q.via.is_empty() {
        SCRATCH.with(|s| run(rt, &days, q, s))
    } else {
        // A via search's labels are not kept (they would stay beside the plain ones): it makes its own, in the room of
        // as many idle plain sets, so the sets in memory are no more than plain searches alone make. Its memory goes
        // back to the system when it ends, also when it panics.
        // shortcut: a plain search after it allocates the sets it shed again, and via windows running on every core hold
        // more sets than plain ones can (see FOOTPRINT.md); pool label layers across both kinds, counted against the
        // cores, if either shows in plain times or memory
        struct Fresh(Scratch);
        impl Drop for Fresh {
            fn drop(&mut self) {
                drop(std::mem::take(&mut self.0));
                kante_core::pool::released();
            }
        }
        SCRATCH.shed(q.via.len().min(MAX_VIA) + 1);
        run(rt, &days, q, &mut Fresh(Scratch::default()).0)
    }
}

fn run(rt: &Router, days: &DaySet, q: &Query, s: &mut Scratch) -> Vec<Journey> {
    let tt: &Timetable = &rt.tt;
    let vias = &q.via[..q.via.len().min(MAX_VIA)];
    s.ensure(tt.stops.len(), tt.patterns.len(), vias.len() + 1);
    let mut stays = [0; MAX_VIA];
    for (s, v) in stays.iter_mut().zip(vias) {
        *s = v.stay.max(0);
    }
    let fp = (q.footpaths.off.len() == tt.stops.len() + 1).then_some(q.footpaths);
    let speed = if q.walk_speed.is_finite() && q.walk_speed > 0.05 { q.walk_speed } else { kante_core::DEFAULT_SPEED_MPS };
    // Without live data on any date the search can touch (continuations and
    // on-board starts reach ±3 days), plan as without live data.
    let live = q.live.filter(|l| (-(MAX_DAY as i32)..=MAX_DAY as i32).any(|d| l.delay_bounds(q.date.saturating_add(d)).any()));
    let bounds = match live {
        Some(l) => [0, 1, 2].map(|d| l.delay_bounds(q.date + d - 1).fit(tt.patterns.len(), tt.stops.len())),
        None => [DelayBounds::NONE; 3],
    };
    let mut e = Engine {
        rt,
        tt,
        days,
        q,
        live,
        max_delay: live.map_or(0, |l| l.max_delay().max(0)),
        bounds,
        fp,
        s,
        // The ride the traveller is already on is round 0 and counts as a ride.
        rounds: (q.max_transfers as usize + q.onboard.is_none() as usize).min(MAX_RIDES),
        speed,
        margin: q.transfer_margin.max(0),
        min_egress: INF,
        lb: crate::lower_bounds::TargetBounds::new(rt, q, live, fp, speed),
        // Arriving exactly at `max_arr` is still accepted: candidates must beat `target_best`.
        target_best: [q.max_arr.map_or(INF, |m| m.saturating_add(1)); R],
        hits: [NONE; R],
        ride_stamp: 0,
        ready_stamp: 0,
        nl: vias.len() + 1,
        stays,
        vbest: [[[(INF, NONE); 2]; R]; MAX_VIA],
        vdirty: 0,
        w0: INF,
        to_dest: INF,
    };
    e.set_egress();
    e.set_vias(vias);
    let ok = e.min_egress != INF;
    let mut out = Vec::new();
    if ok {
        match q.onboard {
            Some(ob) => e.run_onboard(ob, &mut out),
            None => e.run_access(&mut out),
        }
    }
    timed!(18, e.reset());
    finalize(out)
}

impl<'a> Engine<'a> {
    /// A new phase for the `Star` caches: everything cached before is stale.
    fn next_stamp(&mut self) -> u32 {
        let s = &mut *self.s;
        s.stamp = s.stamp.wrapping_add(1);
        if s.stamp == 0 {
            // Wrapped after 4 billion phases: forget all stamps.
            s.star_ride.fill(Star::default());
            s.star_ready.fill(Star::default());
            s.stamp = 1;
        }
        s.stamp
    }

    /// `vs`: a stop of a layer (`layer * n_stops + stop`).
    #[inline]
    fn touch(&mut self, vs: usize) {
        let f = &mut self.s.sflags[vs];
        if *f & F_TOUCHED == 0 {
            *f |= F_TOUCHED;
            self.s.touched.push(vs as StopIdx);
        }
    }

    /// Offset of the last layer's stops: only that one reaches the destination.
    #[inline]
    fn last_off(&self) -> usize {
        (self.nl - 1) * self.s.n_stops
    }

    fn set_egress(&mut self) {
        let n = self.s.n_stops;
        let off = self.last_off();
        for &(s, secs) in self.q.egress {
            if (s as usize) < n && secs >= 0 {
                let vs = off + s as usize;
                self.touch(vs);
                self.s.sflags[vs] |= F_EGRESS;
                let e = &mut self.s.egress[vs];
                *e = (*e).min(secs);
                self.min_egress = self.min_egress.min(secs);
            }
        }
    }

    fn set_vias(&mut self, vias: &[crate::Via]) {
        let n = self.s.n_stops;
        for (j, v) in vias.iter().enumerate() {
            let f = if self.stays[j] == 0 { F_VIA | F_PASS } else { F_VIA };
            for &s in v.stops.iter().filter(|&&s| (s as usize) < n) {
                self.touch(j * n + s as usize);
                self.s.sflags[j * n + s as usize] |= f;
            }
            // the place is layer `j`'s destination
            for &(s, secs) in v.arrive.iter().filter(|&&(s, secs)| (s as usize) < n && secs >= 0) {
                let vs = j * n + s as usize;
                self.touch(vs);
                self.s.sflags[vs] |= F_EGRESS;
                self.s.egress[vs] = self.s.egress[vs].min(secs);
            }
        }
        // the first via's place walked to straight from the origin, the destination straight from the last's
        let ok = |w: Option<Secs>| w.filter(|&w| w >= 0).unwrap_or(INF);
        if let (Some(first), Some(last)) = (vias.first(), vias.last()) {
            (self.w0, self.to_dest) = (ok(first.from_origin), ok(last.to_dest));
            self.min_egress = self.min_egress.min(self.to_dest);
        }
    }

    /// The layers a journey can start in at access stop `s` (walking to a via is going through it), from layer
    /// `first` on, with the stays that adds, and whether to board there in that layer (not when the next layer has
    /// it as early: a via without stay).
    fn start_layers(&self, s: StopIdx, first: usize) -> std::iter::Take<std::iter::Skip<std::array::IntoIter<(usize, Secs, bool), L>>> {
        let n = self.s.n_stops;
        let mut v = [(first, 0, true); L];
        let (mut j, mut extra) = (first, 0);
        while j + 1 < self.nl && self.s.sflags[j * n + s as usize] & F_VIA != 0 {
            v[j].2 = self.stays[j] > 0;
            extra += self.stays[j];
            j += 1;
            v[j] = (j, extra, true);
        }
        v.into_iter().skip(first).take(j + 1 - first)
    }

    fn reset(&mut self) {
        let s = &mut *self.s;
        for &st in &s.touched {
            let b = st as usize * R;
            s.lab[b..b + R].fill(NO_LABEL);
            s.sflags[st as usize] = 0;
        }
        s.touched.clear();
        let off = (self.nl - 1) * s.n_stops;
        for &(st, _) in self.q.egress {
            if (st as usize) < s.n_stops {
                s.egress[off + st as usize] = INF;
            }
        }
        for (j, v) in self.q.via.iter().take(self.nl - 1).enumerate() {
            for &(st, _) in v.arrive {
                if (st as usize) < s.n_stops {
                    s.egress[j * s.n_stops + st as usize] = INF;
                }
            }
        }
        for &st in &s.acc_stops {
            s.access[st as usize] = INF;
        }
        s.acc_stops.clear();
        s.marked.clear();
        s.improved.clear();
        s.boards.clear();
        s.seeds.clear();
        s.cont_done.clear();
    }

    /// Trip instance `trip` on `q.date + day`, boarded at `pos`.
    fn inst(&self, trip: TripIdx, day: i8, pos: u16) -> Cur<'a> {
        let TripTimes { off, start } = self.tt.trip_times[trip as usize];
        let shift = self.days.shift(day as i32);
        let live: Option<&'a dyn LiveView> = self.live;
        Cur {
            base: off as usize,
            shift,
            t0: start + shift,
            live: live.and_then(|l| l.trip(self.q.date + day as Date, trip)),
            trip,
            rec: NONE,
            prev: NONE,
            slot: NONE,
            pos,
            day,
            onboard: false,
            lay: 0,
            blay: 0,
            vstart: false,
        }
    }

    #[inline]
    fn rec(&mut self, cur: &mut Cur<'a>) -> u32 {
        if cur.rec == NONE {
            cur.rec = self.s.boards.len() as u32;
            self.s.boards.push(Board { trip: cur.trip, prev: cur.prev, pos: cur.pos, day: cur.day, bits: lv(cur.blay, cur.vstart) << 1 | cur.onboard as u8 });
        }
        cur.rec
    }

    /// How far before a live departure of pattern `p` on day `d` (0 = the date
    /// before the query date) its scheduled one can be, `None` if no trip of
    /// the pattern has live data on that date.
    #[inline]
    fn pat_back(&self, d: usize, p: PatternIdx) -> Option<Secs> {
        self.bounds[d].pattern(p).map(|b| b.min(self.max_delay))
    }

    /// The same for the departures from stop `s`.
    #[inline]
    fn stop_back(&self, d: usize, s: StopIdx) -> Option<Secs> {
        self.bounds[d].stop(s).map(|b| b.min(self.max_delay))
    }

    /// The trip of pattern `p` with the earliest (live) departure at position
    /// `i` in `[t, before)`, over the three service dates.
    fn earliest(&self, h: &PatDays, p: PatternIdx, i: usize, t: Secs, before: Secs) -> Option<Cur<'a>> {
        count!(5);
        let (pmin, pmax) = (h.min, h.max);
        let backs = [0, 1, 2].map(|d| self.pat_back(d, p));
        // No live trip of the pattern on any of the dates: as without live data.
        let live: Option<&'a dyn LiveView> = if backs == [None; 3] { None } else { self.live };
        let mut best_dep = before;
        let mut best: Option<(TripIdx, usize, usize, Option<&'a TripLive>)> = None;
        match live {
            None => {
                // Plain binary search in the day's departure column. Service
                // dates follow each other in time unless the pattern runs
                // round the clock, so the first hit is normally the answer.
                let wraps = h.wraps();
                for d in 0..3usize {
                    let shift = self.days.shift(d as i32 - 1);
                    if pmax + shift < t {
                        continue;
                    }
                    if pmin + shift >= best_dep {
                        break;
                    }
                    let (col, trips) = self.days.column(h, d, i);
                    let j = col.partition_point(|&x| x + shift < t);
                    if j < col.len() {
                        let dep = col[j] + shift;
                        if dep < best_dep {
                            best_dep = dep;
                            best = Some((trips[j], d, j, None));
                        }
                        if !wraps {
                            break;
                        }
                    }
                }
            }
            Some(lv) => {
                for d in 0..3usize {
                    let shift = self.days.shift(d as i32 - 1);
                    let Some(back) = backs[d] else {
                        // No live trip on this date: the first scheduled one at or after `t`.
                        if pmax + shift < t || pmin + shift >= best_dep {
                            continue;
                        }
                        let (col, trips) = self.days.column(h, d, i);
                        let j = col.partition_point(|&x| x + shift < t);
                        if j < col.len() && col[j] + shift < best_dep {
                            best_dep = col[j] + shift;
                            best = Some((trips[j], d, j, None));
                        }
                        continue;
                    };
                    // Delays can reorder trips: start `back` earlier and
                    // compare live times until no later-scheduled trip can win.
                    let lo = t.saturating_sub(back);
                    if pmax + shift < lo {
                        continue;
                    }
                    if pmin + shift >= best_dep.saturating_add(EARLY_SLACK) {
                        break;
                    }
                    let (col, trips) = self.days.column(h, d, i);
                    let date = self.q.date + d as Date - 1;
                    for j in col.partition_point(|&x| x + shift < lo)..col.len() {
                        let sd = col[j] + shift;
                        if sd >= best_dep.saturating_add(EARLY_SLACK) {
                            break;
                        }
                        let l = lv.trip(date, trips[j]);
                        let ld = match l {
                            Some(l) => {
                                if l.is_skipped(i) {
                                    continue;
                                }
                                sd + l.dep_delay_at(i)
                            }
                            None => sd,
                        };
                        if ld >= t && ld < best_dep {
                            best_dep = ld;
                            best = Some((trips[j], d, j, l));
                        }
                    }
                }
            }
        }
        best.map(|(trip, d, j, live)| {
            let TripTimes { off, start } = self.tt.trip_times[trip as usize];
            let shift = self.days.shift(d as i32 - 1);
            Cur {
                base: off as usize,
                shift,
                t0: start + shift,
                live,
                trip,
                rec: NONE,
                prev: NONE,
                slot: j as u32,
                pos: i as u16,
                day: d as i8 - 1,
                onboard: false,
                lay: 0,
                blay: 0,
                vstart: false,
            }
        })
    }

    /// Scheduled departure at position `i` of the trip before `c` in its
    /// pattern (same service date, else the last trip of an earlier one).
    /// Only meaningful without live data and for patterns that do not wrap.
    #[inline]
    fn prev_dep(&self, h: &PatDays, i: usize, c: &Cur<'a>) -> Option<Secs> {
        let d = (c.day + 1) as usize;
        if c.slot > 0 {
            let (col, _) = self.days.column(h, d, i);
            return Some(col[c.slot as usize - 1] + c.shift);
        }
        (0..d).rev().find_map(|dd| {
            let (col, _) = self.days.column(h, dd, i);
            col.last().map(|&x| x + self.days.shift(dd as i32 - 1))
        })
    }

    /// Every trip of pattern `p` with a (live) departure at position `i` in `[lo, hi]`.
    fn trips_in(&self, h: &PatDays, p: PatternIdx, i: usize, lo: Secs, hi: Secs, mut f: impl FnMut(TripIdx, i8, Secs)) {
        let (pmin, pmax) = (h.min, h.max);
        for d in 0..3usize {
            let shift = self.days.shift(d as i32 - 1);
            let (back, ahead, live) = match self.pat_back(d, p) {
                Some(b) => (b, EARLY_SLACK, self.live),
                None => (0, 0, None),
            };
            let (slo, shi) = (lo.saturating_sub(back), hi.saturating_add(ahead));
            if pmax + shift < slo || pmin + shift > shi {
                continue;
            }
            let (col, trips) = self.days.column(h, d, i);
            let date = self.q.date + d as Date - 1;
            for j in col.partition_point(|&x| x + shift < slo)..col.len() {
                let sd = col[j] + shift;
                if sd > shi {
                    break;
                }
                let ld = match live.and_then(|l| l.trip(date, trips[j])) {
                    Some(l) => {
                        if l.is_skipped(i) {
                            continue;
                        }
                        sd + l.dep_delay_at(i)
                    }
                    None => sd,
                };
                if ld >= lo && ld <= hi {
                    f(trips[j], d as i8 - 1, ld);
                }
            }
        }
    }

    /// A vehicle boarded as `cur` reaches `stop` (position `pos`) at `a` in round `k`, in the layer whose stops
    /// start at `off`.
    #[inline]
    fn arrive(&mut self, k: usize, off: usize, stop: StopIdx, a: Secs, cur: &mut Cur<'a>, pos: usize) {
        if a.saturating_add(self.min_egress) >= self.target_best[k] {
            return;
        }
        let vs = off + stop as usize;
        let b = vs * R;
        {
            let s = &mut *self.s;
            let st = &mut s.star_ride[vs];
            if st.stamp != self.ride_stamp {
                *st = Star { v: s.lab[b..=b + k].iter().map(|l| l.ride).min().unwrap(), stamp: self.ride_stamp };
            }
            if a >= st.v {
                return;
            }
        }
        if self.lb.prune(stop, a, self.target_best[k]) {
            return;
        }
        self.s.star_ride[vs].v = a;
        count!(8);
        let rec = self.rec(cur);
        let s = &mut *self.s;
        s.lab[b + k].ride = a;
        s.par_board[b + k] = rec;
        s.par_pos[b + k] = pos as u16;
        let f = &mut s.sflags[vs];
        let fl = *f;
        if fl & F_IMPROVED == 0 {
            *f = fl | F_IMPROVED | F_TOUCHED;
            s.improved.push(vs as StopIdx);
            if fl & F_TOUCHED == 0 {
                s.touched.push(vs as StopIdx);
            }
        }
        if fl & F_EGRESS != 0 {
            let at = a + s.egress[vs];
            if vs < (self.nl - 1) * s.n_stops {
                self.via_arrived(k, vs, at, fl & F_VIA != 0);
            } else if at < self.target_best[k] {
                for t in &mut self.target_best[k..] {
                    *t = (*t).min(at);
                }
                self.hits[k] = vs as StopIdx;
            }
        }
        // (only when this layer's label improved: an earlier arrival here already reached the next layer earlier)
        if fl & F_VIA != 0 {
            self.via_reached(k, off, stop, a, cur, pos);
        }
    }

    /// Got off at a stop of the next via: the stop is reached in the next layer, after the stay.
    #[cold]
    #[inline(never)]
    fn via_reached(&mut self, k: usize, off: usize, stop: StopIdx, a: Secs, cur: &mut Cur<'a>, pos: usize) {
        let n = self.s.n_stops;
        self.arrive(k, off + n, stop, a + self.stays[off / n], cur, pos);
    }

    /// Reached the place of via `j` at `at` after `k` rides, walking from layer stop `vs` (of layer `j`; `own`: a stop
    /// of the via's station). Kept where it is the earliest so far that way; its `leave` stops are boarded from after
    /// the round (`via_left`). After the last via, the destination is a walk away.
    #[cold]
    #[inline(never)]
    fn via_arrived(&mut self, k: usize, vs: usize, at: Secs, own: bool) {
        let (j, o) = (vs / self.s.n_stops, own as usize);
        if self.vbest[j][..=k].iter().any(|b| b[o].0 <= at) {
            return;
        }
        self.vbest[j][k][o] = (at, vs as u32);
        self.vdirty |= 1 << j;
        // (no walk to the destination: `INF` plus a time before the query date's midnight is no arrival)
        if j + 2 == self.nl && self.to_dest != INF {
            let t = at + self.stays[j] + self.to_dest;
            if t < self.target_best[k] {
                for x in &mut self.target_best[k..] {
                    *x = (*x).min(t);
                }
                self.hits[k] = VIA_PAR + 2 * j as u32 + o as u32;
            }
        }
    }

    /// On from the place of via `j`, reached sooner in round `k`: boarding at the stops of its `leave` list, in the
    /// next layer, after the stay, the walk and the change time (a ride came before); and on through the vias after
    /// it that have the stop, after their stays.
    #[cold]
    #[inline(never)]
    fn via_left(&mut self, k: usize, j: usize) {
        let n = self.s.n_stops;
        let leave = self.q.via[j].leave;
        let best = self.vbest[j][k].map(|b| b.0);
        for &(t, w) in leave {
            if t as usize >= n || w < 0 {
                continue;
            }
            let (b, o) = pick(best, self.s.sflags[j * n + t as usize] & F_VIA != 0);
            if b == INF {
                continue;
            }
            let (vt, cand, from) = ((j + 1) * n + t as usize, b + self.stays[j] + w + self.margin, VIA_PAR + (2 * j + o) as u32);
            let star = self.ready_star(k, vt);
            self.set_ready(k, vt, t, cand, from, star);
            self.via_walked(k, vt, t, cand, from as usize);
        }
    }

    /// Past a stop of the next via that has no stay, the vehicle rides on in the next layer. (Not past a stop it
    /// skips: call only when `cur` serves it.)
    #[inline]
    fn pass(&self, cur: &mut Cur<'a>, stop: StopIdx) {
        let n = self.s.n_stops;
        while self.s.sflags[cur.lay as usize * n + stop as usize] & F_PASS != 0 {
            cur.lay += 1;
        }
    }

    /// Best `ready` label of layer stop `vs` over rounds `0..=k` in the running transfer phase.
    #[inline]
    fn ready_star(&mut self, k: usize, vs: usize) -> Secs {
        let s = &mut *self.s;
        let st = &mut s.star_ready[vs];
        if st.stamp != self.ready_stamp {
            let b = vs * R;
            *st = Star { v: s.lab[b..=b + k].iter().map(|l| l.ready).min().unwrap(), stamp: self.ready_stamp };
        }
        st.v
    }

    /// Boarding at `to` (layer stop `vs`) becomes possible at `cand` after `k` rides, coming from layer stop `from`.
    /// `best` is `ready_star(k, vs)`.
    #[inline]
    fn set_ready(&mut self, k: usize, vs: usize, to: StopIdx, cand: Secs, from: StopIdx, best: Secs) {
        if cand >= best || cand.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(to, cand, self.target_best[k + 1]) {
            return;
        }
        count!(10);
        let b = vs * R;
        let s = &mut *self.s;
        s.star_ready[vs].v = cand;
        s.lab[b + k].ready = cand;
        s.par_from[b + k] = from;
        let f = &mut s.sflags[vs];
        let fl = *f;
        if fl & F_MARKED == 0 {
            *f = fl | F_MARKED | F_TOUCHED;
            s.marked.push(vs as StopIdx);
            // First improvement in this phase: `best` is still the value from
            // before it, i.e. what earlier iterations and lower rounds had.
            s.bound[vs] = best;
            if fl & F_TOUCHED == 0 {
                s.touched.push(vs as StopIdx);
            }
        }
    }

    /// Ride `cur` from position `from` to the end of the trip and on into its continuations.
    fn ride(&mut self, k: usize, cur: &mut Cur<'a>, from: usize) {
        let tt = self.tt;
        let pat = &tt.patterns[tt.trips[cur.trip as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &tt.pattern_stops[off..off + n];
        let flags = &tt.pattern_flags[off..off + n];
        let (vias, n_st) = (self.nl > 1, self.s.n_stops);
        let mut off = cur.lay as usize * n_st;
        count!(7, n - from - 1);
        for i in from + 1..n {
            if flags[i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(&tt.times, i);
                self.arrive(k, off, stops[i], a, cur, i);
            }
            if k >= 2 && self.walkable(off + stops[i] as usize, flags[i], cur, i, n) {
                return;
            }
            if vias && !cur.skipped(i) {
                self.pass(cur, stops[i]);
                off = cur.lay as usize * n_st;
            }
        }
        self.follow(k, cur);
    }

    /// Riding on from here is pointless: the traveller could have walked from
    /// the origin to this access stop and boarded the same vehicle with fewer
    /// rides and a later departure. (Inside the window that journey is found
    /// by its own seed; this also drops the detour when it lies outside.)
    #[inline]
    fn walkable(&self, vs: usize, flag: u8, cur: &Cur<'a>, i: usize, n: usize) -> bool {
        self.s.sflags[vs] & F_ACCESS != 0
            && i + 1 < n
            && flag & FLAG_NO_PICKUP == 0
            && !cur.skipped(i)
            && cur.dep(&self.tt.times, i) >= self.s.lab[vs * R].ready
    }

    /// Stay seated: at the last stop of `cur` keep riding the trips it continues as.
    fn follow(&mut self, k: usize, cur: &mut Cur<'a>) {
        if !self.rt.trip_has_cont(cur.trip) {
            return;
        }
        let tt = self.tt;
        let n = tt.patterns[tt.trips[cur.trip as usize].pattern as usize].n_stops as usize;
        if cur.skipped(n - 1) {
            return;
        }
        let date_a = self.q.date + cur.day as Date;
        let sched_arr = tt.times[cur.base + 2 * (n - 1)] + cur.t0;
        for c in tt.continuations_from(cur.trip) {
            if c.service != NONE && !tt.service_active(c.service, date_a) {
                continue;
            }
            let b = c.to;
            let pb = &tt.patterns[tt.trips[b as usize].pattern as usize];
            if pb.n_stops < 2 {
                continue;
            }
            let TripTimes { off, start } = tt.trip_times[b as usize];
            let base = off as usize;
            let dep0 = tt.times[base + 1] + start;
            // The continuation normally runs on the same service date; around
            // midnight the feed may attach it to a neighbouring one.
            let mut found = None;
            for dd in [0, 1, -1] {
                let day = cur.day as i32 + dd;
                if day.abs() > MAX_DAY as i32 || !tt.trip_active(b, date_a + dd) {
                    continue;
                }
                let gap = dep0 + self.days.shift(day) - sched_arr;
                if (0..=MAX_CONT_GAP).contains(&gap) {
                    found = Some(day as i8);
                    break;
                }
            }
            let Some(day) = found else { continue };
            let live: Option<&'a dyn LiveView> = self.live;
            let live_b = live.and_then(|l| l.trip(self.q.date + day as Date, b));
            if live_b.is_some_and(|l| l.is_skipped(0)) {
                continue;
            }
            // Live data that has the trip leave before the vehicle arrives (it went with another vehicle, or the
            // feeds contradict each other): no staying seated into it. (The live snapshot carries a late vehicle's
            // lateness into the trip it goes on as, so this is what is left over.)
            let b_dep0 = dep0 + self.days.shift(day as i32) + live_b.map_or(0, |l| l.dep_delay_at(0));
            if b_dep0 < cur.arr(&tt.times, n - 1) {
                continue;
            }
            let shift = self.days.shift(day as i32);
            let mut child = Cur { base, shift, t0: start + shift, live: live_b, trip: b, rec: NONE, prev: NONE, slot: NONE, pos: 0, day, onboard: false, lay: cur.lay, blay: cur.blay, vstart: false };
            // (seated through its first stop, which may be a via's)
            if self.nl > 1 {
                self.pass(&mut child, tt.pattern_stops[pb.stops_off as usize]);
            }
            // A continuation trip is ridden from its first stop whoever feeds
            // it, so once per trip instance and round is enough.
            match self.s.cont_done.get(&(b, day, child.lay)) {
                Some(&done) if done as usize <= k => continue,
                _ => {}
            }
            self.s.cont_done.insert((b, day, child.lay), k as u8);
            child.prev = self.rec(cur);
            self.ride(k, &mut child, 0);
        }
    }

    /// The pattern scan leaves vehicle `c` at position `i` of `stops`: follow it into its continuations, in the layer
    /// it reaches at the end of its trip (past the vias without stay from there on).
    fn leave(&mut self, k: usize, c: &mut Cur<'a>, stops: &[StopIdx], i: usize) {
        if self.nl > 1 && self.rt.trip_has_cont(c.trip) {
            for (p, &s) in stops.iter().enumerate().skip(i) {
                if !c.skipped(p) {
                    self.pass(c, s);
                }
            }
        }
        self.follow(k, c);
    }

    /// Does this trip leave out a stop after position `i` today?
    #[inline]
    fn skips_after(c: &Cur<'a>, i: usize) -> bool {
        c.live.is_some_and(|l| l.skipped.iter().skip(i + 1).any(|&x| x))
    }

    /// The earliest trip normally stands for all later trips of its pattern.
    /// Not when it leaves out stops further on: then the following trips are
    /// ridden from position `i` as well, until one serves every stop.
    fn ride_alternatives(&mut self, k: usize, h: &PatDays, p: PatternIdx, i: usize, first: &Cur<'a>, before: Secs) {
        let mut c = *first;
        for _ in 0..4 {
            if !Self::skips_after(&c, i) {
                return;
            }
            let Some(mut alt) = self.earliest(h, p, i, c.dep(&self.tt.times, i) + 1, before) else { return };
            (alt.lay, alt.blay) = (first.lay, first.blay);
            self.ride(k, &mut alt, i);
            c = alt;
        }
    }

    /// Round `k >= 1`: scan pattern `p` from position `start`, boarding at marked stops, for `N` layers (1 without
    /// vias, else `L`; one vehicle each).
    fn scan_pattern<const N: usize>(&mut self, k: usize, p: PatternIdx, start: usize) {
        let tt = self.tt;
        let pat = &tt.patterns[p as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        let stops = &tt.pattern_stops[off..off + n];
        let flags = &tt.pattern_flags[off..off + n];
        let times = &tt.times[..];
        let days: &'a DaySet = self.days;
        let h = days.pat(p);
        if h.mode & self.q.modes == 0 {
            return;
        }
        let plain = !h.wraps() && (0..3).all(|d| self.pat_back(d, p).is_none());
        let (nl, n_st) = (if N == 1 { 1 } else { self.nl }, self.s.n_stops);
        let mut curs: [Option<Cur<'a>>; N] = [None; N];
        count!(3);
        count!(4, n - start);
        for i in start..n {
            let s = stops[i];
            let f = flags[i];
            for (j, cur) in curs.iter_mut().enumerate().take(nl) {
                if let Some(c) = cur.as_mut() {
                    if f & FLAG_NO_DROPOFF == 0 && !c.skipped(i) {
                        let a = c.arr(times, i);
                        self.arrive(k, j * n_st, s, a, c, i);
                    }
                    if k >= 2 && self.walkable(j * n_st + s as usize, f, c, i, n) {
                        *cur = None;
                    }
                }
            }
            if N > 1 {
                // Past a via without stay the vehicle goes on in the next layer, unless that has an earlier one (or
                // it skips the stop).
                for j in 0..nl - 1 {
                    if self.s.sflags[j * n_st + s as usize] & F_PASS == 0 {
                        continue;
                    }
                    let Some(mut c) = curs[j].take_if(|c| !c.skipped(i)) else { continue };
                    c.lay += 1;
                    // (by the timetable when the other one skips the stop: the feed's time there is stale)
                    let planned = |v: &Cur<'a>| times[v.base + 2 * i] + v.t0;
                    let mut left = match &curs[j + 1] {
                        Some(o) if o.skipped(i) && planned(o) <= planned(&c) => c,
                        Some(o) if !o.skipped(i) && o.arr(times, i) <= c.arr(times, i) => c,
                        _ => match curs[j + 1].replace(c) {
                            Some(o) => o,
                            None => continue,
                        },
                    };
                    self.leave(k, &mut left, stops, i);
                }
            }
            if i + 1 == n || f & FLAG_NO_PICKUP != 0 {
                continue;
            }
            for (j, cur) in curs.iter_mut().enumerate().take(nl) {
                let vs = j * n_st + s as usize;
                if self.s.sflags[vs] & F_MARKED == 0 {
                    continue;
                }
                let r = self.s.lab[vs * R + k - 1].ready;
                let mut upper = self.s.bound[vs];
                // At a stop of the via before, the vehicle already boarded is boarded here (as the same journey):
                // not ridden past the via and back through it.
                let again = N > 1 && j > 0 && self.s.sflags[vs - n_st] & F_VIA != 0;
                if let Some(c) = cur {
                    upper = upper.min(c.dep(times, i) + again as Secs);
                }
                // With a vehicle already boarded, an earlier one can only be
                // caught here if its predecessor leaves at or after `r`.
                let worth = match cur {
                    Some(c) if plain && c.slot != NONE && !again => self.prev_dep(h, i, c).is_some_and(|d| d >= r),
                    _ => true,
                };
                if r < upper && worth {
                    if let Some(mut nc) = self.earliest(h, p, i, r, upper) {
                        (nc.lay, nc.blay) = (j as u8, j as u8);
                        // The trip we leave may still continue somewhere useful.
                        if let Some(mut old) = cur.take() {
                            self.leave(k, &mut old, stops, i);
                        }
                        count!(6);
                        self.ride_alternatives(k, h, p, i, &nc, self.s.bound[vs]);
                        *cur = Some(nc);
                    }
                }
            }
        }
        for c in curs.iter_mut().take(nl).flatten() {
            self.follow(k, c);
        }
    }

    fn scan_round(&mut self, k: usize) {
        self.ride_stamp = self.next_stamp();
        let marked = std::mem::take(&mut self.s.marked);
        let mut queue = std::mem::take(&mut self.s.queue);
        let modes = self.q.modes;
        count!(11, marked.len());
        let days: &'a DaySet = self.days;
        let tt = self.tt;
        let n_st = self.s.n_stops;
        timed!(14, for &vs in &marked {
            let vs = vs as usize;
            let s = if vs < n_st { vs } else { vs % n_st } as StopIdx;
            let all = days.boardable(s);
            // Only trips leaving in [ready, bound) can be boarded here. When
            // that interval is bounded and holds few departures, queue just
            // their patterns (read off the stop's departure list) instead of
            // every pattern that calls at the stop.
            let bound = self.s.bound[vs];
            let mut listed = bound != INF && all.len() > 1;
            if listed {
                let ready = self.s.lab[vs * R + k - 1].ready;
                let mut budget = 2 * all.len() + 8;
                let list = tt.stop_patterns(s);
                'days: for d in 0..3usize {
                    let day = &days.days[d];
                    let shift = days.shift(d as i32 - 1);
                    if !day.sd_ok {
                        listed = false;
                        break;
                    }
                    let (back, ahead) = match self.stop_back(d, s) {
                        Some(b) => (b, EARLY_SLACK),
                        None => (0, 0),
                    };
                    let (lo_t, hi_t) = (ready.saturating_sub(back), bound.saturating_add(ahead));
                    // (A date without service has t_min = MAX, t_max = MIN.)
                    if day.t_max.saturating_add(shift) < lo_t || day.t_min.saturating_add(shift) >= hi_t {
                        continue;
                    }
                    let deps = day.stop_departures(s);
                    let from = ((lo_t - shift).max(0) as u32) << ENT_BITS;
                    for &x in &deps[deps.partition_point(|&x| x < from)..] {
                        if (x >> ENT_BITS) as Secs + shift >= hi_t {
                            break;
                        }
                        if budget == 0 {
                            listed = false;
                            break 'days;
                        }
                        budget -= 1;
                        count!(2);
                        let (p, pos) = list[(x & ((1 << ENT_BITS) - 1)) as usize];
                        let qp = &mut self.s.queue_pos[p as usize];
                        if *qp == u16::MAX {
                            queue.push(p);
                            *qp = pos;
                        } else if pos < *qp {
                            *qp = pos;
                        }
                    }
                }
            }
            if listed {
                continue;
            }
            count!(2, all.len());
            for &Boardable { pattern: p, pos, mode } in all {
                if mode & modes == 0 {
                    continue;
                }
                let qp = &mut self.s.queue_pos[p as usize];
                if *qp == u16::MAX {
                    queue.push(p);
                    *qp = pos;
                } else if pos < *qp {
                    *qp = pos;
                }
            }
        });
        timed!(15, for &p in &queue {
            let start = std::mem::replace(&mut self.s.queue_pos[p as usize], u16::MAX) as usize;
            if self.nl == 1 {
                self.scan_pattern::<1>(k, p, start);
            } else {
                self.scan_pattern::<L>(k, p, start);
            }
        });
        for &s in &marked {
            self.s.sflags[s as usize] &= !F_MARKED;
        }
        queue.clear();
        self.s.queue = queue;
        debug_assert!(self.s.marked.is_empty());
        let mut marked = marked;
        marked.clear();
        self.s.marked = marked;
    }

    /// After the rides of round `k`: change times and footpaths from every
    /// stop whose `ride` label improved; marks the stops for round `k + 1`.
    fn transfers(&mut self, k: usize) {
        let improved = std::mem::take(&mut self.s.improved);
        let onward = k < self.rounds;
        let n_stops = self.s.n_stops;
        self.ready_stamp = self.next_stamp();
        for &vs in &improved {
            let vs = vs as usize;
            self.s.sflags[vs] &= !F_IMPROVED;
            if !onward {
                continue;
            }
            let s = if vs < n_stops { vs } else { vs % n_stops };
            let off = vs - s;
            let s = s as StopIdx;
            let a = self.s.lab[vs * R + k].ride + self.margin;
            if a.saturating_add(self.min_egress) >= self.target_best[k + 1] || self.lb.prune(s, a, self.target_best[k + 1]) {
                continue;
            }
            let best = self.ready_star(k, vs);
            self.set_ready(k, vs, s, a, vs as StopIdx, best);
            if let Some(fp) = self.fp {
                for e in fp.off[s as usize] as usize..fp.off[s as usize + 1] as usize {
                    let to = fp.to[e];
                    if to == s || to as usize >= n_stops {
                        continue;
                    }
                    count!(9);
                    let vt = off + to as usize;
                    // (a via walked to may still improve the next layers)
                    let via = self.nl > 1 && self.s.sflags[vt] & F_VIA != 0;
                    // Cannot improve even with a zero-length walk: skip the division.
                    let best = self.ready_star(k, vt);
                    if a >= best && !via {
                        continue;
                    }
                    let w = walk_secs(fp.var_m[e] as f32, fp.fix_s[e] as f32, self.speed).ceil() as Secs;
                    if w > self.q.max_walk {
                        continue;
                    }
                    self.set_ready(k, vt, to, a + w, vs as StopIdx, best);
                    if via {
                        self.via_walked(k, vt, to, a + w, vs);
                    }
                }
            }
        }
        let mut improved = improved;
        improved.clear();
        self.s.improved = improved;
        let mut d = std::mem::take(&mut self.vdirty);
        while onward && d != 0 {
            let j = d.trailing_zeros() as usize;
            d &= d - 1;
            self.via_left(k, j);
        }
    }

    /// Walked from layer stop `from` to a stop of the next via (layer stop `vt`), boarding possible there at `cand`:
    /// boarding there in the next layer after the stay (and on through the vias after it that have the stop).
    #[cold]
    #[inline(never)]
    fn via_walked(&mut self, k: usize, mut vt: usize, to: StopIdx, mut cand: Secs, from: usize) {
        let n = self.s.n_stops;
        while self.s.sflags[vt] & F_VIA != 0 {
            cand += self.stays[vt / n];
            vt += n;
            let best = self.ready_star(k, vt);
            self.set_ready(k, vt, to, cand, from as StopIdx, best);
        }
    }

    fn rounds_from(&mut self, first: usize) {
        let mut k = first;
        while k <= self.rounds && !self.s.marked.is_empty() {
            self.scan_round(k);
            timed!(16, self.transfers(k));
            k += 1;
        }
    }

    fn collect(&mut self, out: &mut Vec<Journey>) {
        for k in 0..=self.rounds {
            let s = std::mem::replace(&mut self.hits[k], NONE);
            if s != NONE {
                if let Some(j) = self.build(k, s) {
                    out.push(j);
                }
            }
        }
    }

    fn run_access(&mut self, out: &mut Vec<Journey>) {
        let q = self.q;
        let window = q.window.max(0);
        let n_stops = self.s.n_stops;
        let mut acc = std::mem::take(&mut self.s.acc_stops);
        // `access[s]` is the walk and the seconds the stop's departures count earlier by (`Query::access_late`):
        // what a departure there is compared and reported with. The walk alone (`access[s] - late`) says which
        // departures can be caught, and when the traveller can be at the stop.
        let mut late = std::mem::take(&mut self.s.acc_late);
        late.clear();
        for (n, &(s, secs)) in q.access.iter().enumerate() {
            if (s as usize) < n_stops && secs >= 0 {
                let h = q.access_late.get(n).copied().unwrap_or(0).clamp(0, DAY);
                let a = &mut self.s.access[s as usize];
                if *a == INF {
                    acc.push(s);
                    late.push(h);
                    *a = secs.saturating_add(h);
                } else if secs.saturating_add(h) < *a {
                    *a = secs.saturating_add(h);
                    if let Some(i) = acc.iter().position(|&x| x == s) {
                        late[i] = h;
                    }
                }
                self.touch(s as usize);
                self.s.sflags[s as usize] |= F_ACCESS;
            }
        }

        // Seeds: the departures from access stops that a journey can start with.
        let mut seeds = std::mem::take(&mut self.s.seeds);
        #[cfg(feature = "stats")]
        let t_seeds = std::time::Instant::now();
        for (n, &s) in acc.iter().enumerate() {
            // (no via: one layer, as on main)
            if self.nl == 1 {
                let a = self.s.access[s as usize];
                self.seeds_at(s, a, a - late[n], 0, false, &mut seeds);
                continue;
            }
            for (layer, extra, board) in self.start_layers(s, 0) {
                if !board {
                    continue;
                }
                // (the stay at the vias walked to counts as time spent getting to the stop)
                let a = self.s.access[s as usize] + extra;
                self.seeds_at(s, a, a - late[n], layer as u8, false, &mut seeds);
            }
        }
        // the first via's place walked to straight from the origin, and on from it to the stops of its `leave` list
        // (and through the vias after it that have the stop)
        if self.w0 != INF {
            for &(t, w) in q.via[0].leave.iter().filter(|&&(t, w)| (t as usize) < n_stops && w >= 0) {
                for (layer, extra, _) in self.start_layers(t, 1).filter(|l| l.2) {
                    let a = self.w0 + self.stays[0] + w + extra;
                    self.seeds_at(t, a, a, layer as u8, true, &mut seeds);
                }
            }
        }

        #[cfg(feature = "stats")]
        stats::add(12, t_seeds.elapsed().as_nanos() as u64);
        if window == 0 {
            // (not for a stop the traveller would rather not walk to: see the range iterations below)
            self.set_access_ready(&acc, &late, q.from);
            count!(0);
            count!(1, seeds.len());
            self.ride_stamp = self.next_stamp();
            for sd in &seeds {
                self.ride_seed(sd);
            }
            self.transfers(1);
            self.rounds_from(2);
            self.collect(out);
        } else {
            // Latest departure first; labels persist, so every later iteration
            // only explores what leaving earlier improves.
            seeds.sort_unstable_by(|a, b| b.tau.cmp(&a.tau).then(a.trip.cmp(&b.trip)).then(a.pos.cmp(&b.pos)).then(a.lv.cmp(&b.lv)));
            let mut i = 0;
            count!(1, seeds.len());
            while i < seeds.len() {
                count!(0);
                let tau = seeds[i].tau;
                // When the traveller of this iteration can be at each access stop by walking there: a ride or a
                // change that reaches the stop later is dropped for the journey that walks there and boards the same
                // vehicle (`walkable`, `set_ready`). Never before `q.from` (`tau` is before it in the iterations of
                // the first departures of a stop with `access_late`). And not at all at a stop with `access_late`:
                // the journey that walks there is another offer, not the same one made better. It is found by its
                // own seed and compared as it is counted; and where its seed lies past the window, the journey
                // through the stop must not go for one that is not in the answer.
                self.set_access_ready(&acc, &late, tau.max(q.from));
                self.ride_stamp = self.next_stamp();
                timed!(13, while i < seeds.len() && seeds[i].tau == tau {
                    let sd = seeds[i];
                    self.ride_seed(&sd);
                    i += 1;
                });
                timed!(16, self.transfers(1));
                self.rounds_from(2);
                timed!(17, self.collect(out));
            }
        }
        seeds.clear();
        self.s.seeds = seeds;
        self.s.acc_stops = acc;
        self.s.acc_late = late;
    }

    /// Seeds at stop `s`, boarded in layer `layer`: the departures there that the traveller who leaves at `q.from`
    /// (the window's start) or later can catch, being there `walk` after leaving; a seed's departure from the origin
    /// is `a` before it.
    fn seeds_at(&self, s: StopIdx, a: Secs, walk: Secs, layer: u8, vstart: bool, seeds: &mut Vec<Seed>) {
        let (tt, q) = (self.tt, self.q);
        let window = q.window.max(0);
        let r0 = q.from.saturating_add(walk);
        for &Boardable { pattern: p, pos, mode } in self.days.boardable(s) {
            if mode & q.modes == 0 {
                continue;
            }
            let i = pos as usize;
            let h = self.days.pat(p);
            if window == 0 {
                let mut next = self.earliest(h, p, i, r0, INF);
                let mut tries = 0;
                while let Some(c) = next {
                    let dep = c.dep(&tt.times, i);
                    seeds.push(Seed { tau: dep - a, trip: c.trip, pos, day: c.day, lv: lv(layer, vstart) });
                    // See `ride_alternatives`.
                    tries += 1;
                    next = if tries < 5 && Self::skips_after(&c, i) { self.earliest(h, p, i, dep + 1, INF) } else { None };
                }
            } else {
                self.trips_in(h, p, i, r0, r0.saturating_add(window), |trip, day, dep| seeds.push(Seed { tau: dep - a, trip, pos, day, lv: lv(layer, vstart) }));
            }
        }
    }

    /// Round 0 at the access stops: the traveller who leaves at `t` can board there (in every layer they start in).
    fn set_access_ready(&mut self, acc: &[StopIdx], late: &[Secs], t: Secs) {
        // (no via: main's loop, it runs once per range iteration for every access stop)
        if self.nl == 1 {
            for (i, &s) in acc.iter().enumerate() {
                self.s.lab[s as usize * R].ready = if late[i] > 0 { INF } else { t + self.s.access[s as usize] };
                self.touch(s as usize);
            }
            return;
        }
        let n = self.s.n_stops;
        for (i, &s) in acc.iter().enumerate() {
            for (layer, extra, _) in self.start_layers(s, 0) {
                let vs = layer * n + s as usize;
                self.s.lab[vs * R].ready = if late[i] > 0 { INF } else { t + self.s.access[s as usize] + extra };
                self.touch(vs);
            }
        }
    }

    fn ride_seed(&mut self, sd: &Seed) {
        let mut cur = self.inst(sd.trip, sd.day, sd.pos);
        (cur.lay, cur.blay, cur.vstart) = (sd.lv >> 1, sd.lv >> 1, sd.lv & 1 != 0);
        self.ride(1, &mut cur, sd.pos as usize);
    }

    fn run_onboard(&mut self, ob: Onboard, out: &mut Vec<Journey>) {
        let tt = self.tt;
        let day = ob.date - self.q.date;
        if ob.trip as usize >= tt.trips.len() || day.abs() > MAX_DAY as i32 {
            return;
        }
        let pat = &tt.patterns[tt.trips[ob.trip as usize].pattern as usize];
        let (off, n) = (pat.stops_off as usize, pat.n_stops as usize);
        if ob.next_pos as usize >= n {
            return;
        }
        let mut cur = self.inst(ob.trip, day as i8, ob.next_pos);
        cur.onboard = true;
        self.ride_stamp = self.next_stamp();
        let n_st = self.s.n_stops;
        for i in ob.next_pos as usize..n {
            let stop = tt.pattern_stops[off + i];
            if tt.pattern_flags[off + i] & FLAG_NO_DROPOFF == 0 && !cur.skipped(i) {
                let a = cur.arr(&tt.times, i).max(self.q.from);
                self.arrive(0, cur.lay as usize * n_st, stop, a, &mut cur, i);
            }
            if self.nl > 1 && !cur.skipped(i) {
                self.pass(&mut cur, stop);
            }
        }
        self.follow(0, &mut cur);
        self.transfers(0);
        self.rounds_from(1);
        self.collect(out);
    }

    /// The walk to the place of via `x` (a `VIA_PAR` code) that boarding after `k` rides came from: pushed as a
    /// `ToVia` leg; its layer stop and when the place is reached.
    fn to_via(&self, k: usize, x: u32, legs: &mut Vec<Leg>) -> Option<(usize, usize, Secs)> {
        let s = &*self.s;
        let (j, o) = ((x - VIA_PAR) as usize / 2, (x - VIA_PAR) as usize % 2);
        let fv = self.vbest[j][k][o].1;
        if fv == NONE {
            return None;
        }
        let fv = fv as usize;
        // (the ride's label now: an earlier one reaches the place earlier)
        let a = s.lab[fv * R + k].ride;
        let at = a + s.egress[fv];
        legs.push(Leg::ToVia { via: j as u8, from: (fv % s.n_stops) as StopIdx, dep: a, arr: at });
        Some((j, fv, at))
    }

    /// Seconds from via `j`'s place to stop `t` (`Via::leave`).
    fn leave_walk(&self, j: usize, t: StopIdx) -> Option<Secs> {
        self.q.via[j].leave.iter().filter(|l| l.0 == t && l.1 >= 0).map(|l| l.1).min()
    }

    /// Follow the parent pointers back from the `k`-ride arrival at egress stop `vs` (of the last layer), or at the
    /// last via's place (a `VIA_PAR` code) with the destination a walk away.
    fn build(&self, k: usize, vs: StopIdx) -> Option<Journey> {
        let tt = self.tt;
        let s = &*self.s;
        let q = self.q;
        let n_st = s.n_stops;
        let onboard_mode = q.onboard.is_some();
        let mut legs: Vec<Leg> = Vec::with_capacity(2 * k + 3);
        let (arr, vs) = if vs >= VIA_PAR {
            let mut to = Vec::with_capacity(1);
            let (j, fv, at) = self.to_via(k, vs, &mut to)?;
            let dep = at + self.stays[j];
            let arr = dep + self.to_dest;
            legs.push(Leg::FromVia { via: j as u8, to: NONE, dep, arr });
            legs.extend(to);
            (arr, fv)
        } else {
            let a = s.lab[vs as usize * R + k].ride;
            let arr = a + s.egress[vs as usize];
            // (after the stay, when the destination is a walk from the last via)
            legs.push(Leg::Egress { from: (vs as usize % n_st) as StopIdx, dep: a, arr });
            (arr, vs as usize)
        };
        let (mut k, mut vs) = (k, vs);
        let dep;
        loop {
            let li = vs * R + k;
            let mut rec = *s.boards.get(s.par_board[li] as usize)?;
            let mut to_pos = s.par_pos[li] as usize;
            let (first_dep, board_stop);
            loop {
                let c = self.inst(rec.trip, rec.day, rec.pos);
                let pat = &tt.patterns[tt.trips[rec.trip as usize].pattern as usize];
                let (r_dep, r_arr) = if rec.onboard() {
                    (q.from, c.arr(&tt.times, to_pos).max(q.from))
                } else {
                    (c.dep(&tt.times, rec.pos as usize), c.arr(&tt.times, to_pos))
                };
                legs.push(Leg::Ride {
                    trip: rec.trip,
                    date: q.date + rec.day as Date,
                    from_pos: rec.pos,
                    to_pos: to_pos as u16,
                    dep: r_dep,
                    arr: r_arr,
                    stay_seated: rec.prev != NONE,
                    onboard: rec.onboard(),
                });
                if rec.prev == NONE {
                    first_dep = r_dep;
                    board_stop = tt.pattern_stops[pat.stops_off as usize + rec.pos as usize];
                    break;
                }
                rec = *s.boards.get(rec.prev as usize)?;
                to_pos = tt.patterns[tt.trips[rec.trip as usize].pattern as usize].n_stops as usize - 1;
            }
            if rec.onboard() {
                dep = q.from;
                break;
            }
            if k == 0 {
                return None;
            }
            let off = rec.layer() * n_st;
            // (boarded in a later layer than the walk from via `j`'s place reaches: the stays at the vias after it
            // that have the stop, before the ride)
            let after = |j: usize| -> Secs { self.stays[j + 1..rec.layer()].iter().sum() };
            if rec.vstart() {
                // walked from the origin to the first via's place, and on from it (see `run_access`)
                let w = self.leave_walk(0, board_stop)?;
                let on = first_dep - after(0);
                dep = on - w - self.stays[0] - self.w0;
                legs.push(Leg::FromVia { via: 0, to: board_stop, dep: on - w, arr: on });
                legs.push(Leg::ToVia { via: 0, from: NONE, dep, arr: dep + self.w0 });
                break;
            }
            if k == 1 && !onboard_mode {
                let acc = s.access[board_stop as usize];
                if acc == INF {
                    return None;
                }
                // boarded in a later layer: the stays at the vias walked to (see `start_layers`)
                let extra: Secs = self.stays[..rec.layer()].iter().sum();
                dep = first_dep - acc - extra;
                legs.push(Leg::Access { to: board_stop, dep, arr: dep + acc });
                break;
            }
            k -= 1;
            // (in the layer before when the walk went to a via)
            let from_vs = s.par_from[(off + board_stop as usize) * R + k];
            if from_vs == NONE {
                return None;
            }
            if from_vs >= VIA_PAR {
                // walked to a via's place and on from it, as late as catches the ride
                let j = (from_vs - VIA_PAR) as usize / 2;
                let on = first_dep - self.margin - after(j);
                let w = self.leave_walk(j, board_stop)?;
                legs.push(Leg::FromVia { via: j as u8, to: board_stop, dep: on - w, arr: on });
                vs = self.to_via(k, from_vs, &mut legs)?.1;
                continue;
            }
            let from = (from_vs as usize % n_st) as StopIdx;
            let t_dep = s.lab[from_vs as usize * R + k].ride;
            let (var_m, fix_s, walk) = if from == board_stop {
                (0, 0, 0)
            } else {
                let (v, f) = self.fp?.get(from, board_stop)?;
                (v, f, walk_secs(v as f32, f as f32, self.speed).ceil() as Secs)
            };
            // walked to a via: its stay comes after the walk (see `via_walked`)
            let stay: Secs = self.stays[from_vs as usize / n_st..rec.layer()].iter().sum();
            legs.push(Leg::Transfer { from, to: board_stop, dep: t_dep, arr: t_dep + walk, var_m, fix_s, stay });
            vs = from_vs as usize;
        }
        legs.reverse();
        // Got off at a via: the walk starts after the stay there (the label there is after it).
        for i in 1..legs.len() {
            if let (Leg::Ride { arr: r, .. }, Leg::Transfer { dep, stay, .. }) = (legs[i - 1], &mut legs[i]) {
                *stay += (*dep - r).max(0);
            }
        }
        let rides = legs.iter().filter(|l| matches!(l, Leg::Ride { stay_seated: false, .. })).count();
        Some(Journey { dep, arr, transfers: rides.saturating_sub(1) as u8, legs })
    }
}

/// Sort by departure and drop journeys dominated in (departure, arrival, transfers).
fn finalize(mut v: Vec<Journey>) -> Vec<Journey> {
    v.sort_by(|a, b| a.dep.cmp(&b.dep).then(a.arr.cmp(&b.arr)).then(a.transfers.cmp(&b.transfers)));
    let n = v.len();
    let mut keep = vec![true; n];
    for i in 0..n {
        for j in 0..n {
            if i == j || !keep[j] {
                continue;
            }
            let (a, b) = (&v[i], &v[j]);
            let no_worse = b.dep >= a.dep && b.arr <= a.arr && b.transfers <= a.transfers;
            let better = b.dep > a.dep || b.arr < a.arr || b.transfers < a.transfers;
            if no_worse && (better || j < i) {
                keep[i] = false;
                break;
            }
        }
    }
    let mut it = keep.into_iter();
    v.retain(|_| it.next().unwrap());
    v
}
