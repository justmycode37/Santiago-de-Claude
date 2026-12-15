//! The timetable being made: every feed appends its stops, lines, patterns and trips to one [`Builder`], the first
//! feed first, so that its stops, stations, patterns and trips have the indices they have when it is alone
//! (kante/docs/JOIN.md, "Order"). A timetable of one feed is byte for byte what the importer of one feed made.

use crate::import::{fmt_hms, frequency_departures, Calendar, FeedData, RawTransfers};
use crate::model::{self, Agency, Line, Station, Stop};
use crate::patterns::{self, Unit};
use crate::report::ImportReport;
use crate::runs::{call_flags, call_stop, Runs};
use anyhow::{bail, Result};
use kante_core::time::{Date, Secs};
use kante_core::*;
use rayon::prelude::*;
use rustc_hash::FxHashMap;

/// Weight of one departure in `Station::weight`. Rail dominates so that the
/// railway station outranks the bus stops named after it.
fn mode_weight(m: Mode) -> f64 {
    match m {
        Mode::Rail => 10.0,
        Mode::RackRail => 5.0,
        Mode::Metro => 4.0,
        Mode::Boat => 3.0,
        Mode::Tram | Mode::Funicular => 2.0,
        Mode::Bus | Mode::Cableway | Mode::Lift | Mode::Other => 1.0,
        Mode::OnDemand => 0.5,
    }
}

/// A piece of a trip the join cut (`crate::join`): the calls `from..=to` of trip row `src`.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) struct Piece {
    pub src: u32,
    pub from: u16,
    pub to: u16,
}

/// Where a feed's trips went.
pub(crate) struct Added {
    /// Per trip row: the trip it became (`NONE`: dropped, cut into pieces only, or a frequency template).
    pub final_of_src: Vec<u32>,
    /// Per piece: the trip it became.
    pub final_of_piece: Vec<u32>,
}

/// The days something holds, on the timetable's days (as a service's bits); `None`: whenever the trip runs.
pub(crate) type DaySet = Option<Vec<u64>>;

/// The trips a continuation means when it names the first or the last call of a trip row: one trip for a trip as
/// its feed gives it; for a trip the join cut, its pieces and the trips that stand for it, each with the days it
/// holds.
pub(crate) trait Ends {
    /// What begins where trip row `row` begins.
    fn starts(&self, row: u32, out: &mut Vec<(TripIdx, DaySet)>);
    /// What ends where trip row `row` ends.
    fn ends(&self, row: u32, out: &mut Vec<(TripIdx, DaySet)>);
}

struct Pool<'a> {
    strings: &'a mut Vec<String>,
    map: FxHashMap<&'a [u8], u32>,
    buf: &'a [u8],
}

impl<'a> Pool<'a> {
    fn intern(&mut self, sp: crate::import::Span) -> StrIdx {
        let raw = sp.raw(self.buf);
        if raw.is_empty() {
            return 0;
        }
        if let Some(&i) = self.map.get(raw) {
            return i;
        }
        let i = self.strings.len() as u32;
        self.strings.push(sp.text(self.buf));
        self.map.insert(raw, i);
        i
    }
    fn push(&mut self, s: String) -> StrIdx {
        self.strings.push(s);
        self.strings.len() as u32 - 1
    }
}

pub(crate) struct Builder {
    /// The days of the whole timetable: every feed's.
    pub start: Date,
    pub n_days: u32,
    pub words: usize,
    /// Service calendars, `words` each: the first feed's, then the next feed's, …, then the day sets the join made.
    pub bits: Vec<u64>,
    by_days: Option<FxHashMap<Vec<u64>, u32>>,

    pub agencies: Vec<Agency>,
    /// How many of them the first feed's `agency.txt` lists ([`model::flatten`]).
    listed_agencies: usize,
    pub lines: Vec<Line>,
    pub stations: Vec<Station>,
    pub stops: Vec<Stop>,
    pub stop_feed: Vec<FeedIdx>,
    pub stop_source: Vec<PosSource>,
    pub station_feed: Vec<FeedIdx>,
    /// Per station: its registry key and its country.
    pub station_keys: Vec<(String, [u8; 2])>,

    pub pats: Vec<Pattern>,
    pub pattern_stops: Vec<StopIdx>,
    pub pattern_flags: Vec<u8>,
    pub trips: Vec<Trip>,
    pub trip_times: Vec<TripTimes>,
    pub times: Vec<Secs>,
    pub strings: Vec<String>,
    pub continuations: Vec<Continuation>,
    pub official: Vec<OfficialTransfer>,
    pub guarantees: Vec<Guarantee>,
    pub trip_aliases: Vec<TripAlias>,
    /// The platforms other feeds name at calls (`Timetable::call_stops`).
    pub call_stops: Vec<CallStop>,
    pub station_aliases: Vec<StationAlias>,
    pub sector_points: Vec<SectorPoint>,
    /// The stops whose feed says which floor they are on, and the floor (`Timetable::stop_levels`).
    pub stop_levels: Vec<(StopIdx, i8)>,
    /// Names feeds give stations beside the one shown (`Timetable::station_names`): station, kind, feed, name.
    station_names: Vec<(StationIdx, u8, FeedIdx, String)>,
    /// Per station (as far as any has one): its town (`Timetable::station_towns`).
    station_towns: Vec<String>,

    pub feeds: Vec<Feed>,
    /// Per feed: the patterns it brought (`from..to`).
    feed_pats: Vec<(u32, u32)>,
}

impl Builder {
    /// For feeds that cover `start..=end` between them.
    pub fn new(start: Date, end: Date) -> Builder {
        let n = (end - start + 1) as usize;
        Builder {
            start,
            n_days: n as u32,
            words: n.div_ceil(64),
            bits: Vec::new(),
            by_days: None,
            agencies: Vec::new(),
            listed_agencies: 0,
            lines: Vec::new(),
            stations: Vec::new(),
            stops: Vec::new(),
            stop_feed: Vec::new(),
            stop_source: Vec::new(),
            station_feed: Vec::new(),
            station_keys: Vec::new(),
            pats: Vec::new(),
            pattern_stops: Vec::new(),
            pattern_flags: Vec::new(),
            trips: Vec::new(),
            trip_times: Vec::new(),
            times: Vec::new(),
            strings: vec![String::new()],
            continuations: Vec::new(),
            official: Vec::new(),
            guarantees: Vec::new(),
            trip_aliases: Vec::new(),
            call_stops: Vec::new(),
            station_aliases: Vec::new(),
            sector_points: Vec::new(),
            stop_levels: Vec::new(),
            station_names: Vec::new(),
            station_towns: Vec::new(),
            feeds: Vec::new(),
            feed_pats: Vec::new(),
        }
    }

    // ---- calendars

    pub fn n_services(&self) -> usize {
        self.bits.len() / self.words
    }

    #[inline]
    pub fn days(&self, svc: ServiceIdx) -> &[u64] {
        &self.bits[svc as usize * self.words..(svc as usize + 1) * self.words]
    }

    /// Adds a feed's services, in its order, each on the timetable's days; returns the number of its first.
    pub fn add_services(&mut self, cal: &Calendar) -> u32 {
        let base = self.n_services() as u32;
        let shift = (cal.start - self.start) as usize;
        if shift == 0 && cal.words == self.words {
            self.bits.extend_from_slice(&cal.bits);
            return base;
        }
        let at = self.bits.len();
        self.bits.resize(at + cal.n_services() * self.words, 0);
        for s in 0..cal.n_services() {
            let dst = &mut self.bits[at + s * self.words..at + (s + 1) * self.words];
            for (w, &word) in cal.bits[s * cal.words..(s + 1) * cal.words].iter().enumerate() {
                let mut x = word;
                while x != 0 {
                    let d = w * 64 + x.trailing_zeros() as usize + shift;
                    x &= x - 1;
                    dst[d >> 6] |= 1 << (d & 63);
                }
            }
        }
        base
    }

    /// The service that runs on exactly `days` (`words` long): one there is, else a new one.
    pub fn service_of(&mut self, days: &[u64]) -> ServiceIdx {
        debug_assert_eq!(days.len(), self.words);
        let words = self.words;
        if self.by_days.is_none() {
            let mut m: FxHashMap<Vec<u64>, u32> = FxHashMap::default();
            for s in 0..self.n_services() {
                m.entry(self.bits[s * words..(s + 1) * words].to_vec()).or_insert(s as u32);
            }
            self.by_days = Some(m);
        }
        let m = self.by_days.as_mut().expect("set above");
        if let Some(&s) = m.get(days) {
            return s;
        }
        let s = (self.bits.len() / words) as u32;
        self.bits.extend_from_slice(days);
        m.insert(days.to_vec(), s);
        s
    }

    // ---- lines

    /// Adds a feed's agencies and lines; returns the number of its first line. `prefix`: what the ids of a feed
    /// that is not the first begin with (`Timetable::feed_scoped_id`). `categories`: the feed gives its lines no
    /// category (`route_desc`), so each gets one from its name and kind ([`category_of`]). A line keeps the colour
    /// its feed gives it, else has the one of `listed` (by line: the region's lists, `colours.rs`), else none.
    pub fn add_lines(&mut self, data: &FeedData, prefix: &str, categories: bool, listed: &[[u8; 8]]) -> u32 {
        let (agency_base, line_base) = (self.agencies.len() as u32, self.lines.len() as u32);
        if agency_base == 0 && line_base == 0 {
            self.listed_agencies = data.listed_agencies;
        }
        self.agencies.extend(data.agencies.iter().map(|a| Agency { gtfs_id: format!("{prefix}{}", a.gtfs_id), name: a.name.clone() }));
        self.lines.extend(data.lines.iter().enumerate().map(|(i, l)| Line {
            gtfs_route_id: format!("{prefix}{}", l.gtfs_route_id),
            agency: l.agency + agency_base,
            category: if categories { category_of(&l.name, l.route_type, l.mode) } else { l.category.clone() },
            colors: if l.colors != [0; 8] { l.colors } else { listed.get(i).copied().unwrap_or_default() },
            ..l.clone()
        }));
        line_base
    }

    // ---- trips

    /// The stops of a trip of the timetable.
    pub fn trip_stops(&self, t: TripIdx) -> &[StopIdx] {
        let pat = &self.pats[self.trips[t as usize].pattern as usize];
        &self.pattern_stops[pat.stops_off as usize..pat.stops_off as usize + pat.n_stops as usize]
    }

    /// The running times of a trip of the timetable, and its start.
    pub fn trip_run(&self, t: TripIdx) -> (&[Secs], Secs) {
        let n = 2 * self.pats[self.trips[t as usize].pattern as usize].n_stops as usize;
        let TripTimes { off, start } = self.trip_times[t as usize];
        (&self.times[off as usize..off as usize + n], start)
    }

    fn describe(&self, t: TripIdx) -> String {
        let ((rel, start), st) = (self.trip_run(t), self.trip_stops(t));
        let name = |s: StopIdx| self.stations[self.stops[s as usize].station as usize].name.as_str();
        format!(
            "{} [{} {} -> {} {}]",
            self.strings[self.trips[t as usize].gtfs_id as usize],
            fmt_hms(start + rel[1]),
            name(st[0]),
            fmt_hms(start + rel[rel.len() - 2]),
            name(st[st.len() - 1])
        )
    }

    /// Adds the trips of feed `f` (the next feed), as `units` say: groups them into patterns and appends patterns,
    /// trips, times and texts. `stop_of_row`: the feed's stop rows as stops of the timetable; `line_base`:
    /// [`Self::add_lines`]; `prefix`: what its trips' ids begin with.
    #[allow(clippy::too_many_arguments)]
    pub fn add_trips(
        &mut self,
        f: FeedIdx,
        prefix: &str,
        data: &FeedData,
        runs: &Runs,
        units: Vec<Unit>,
        pieces: &[Piece],
        stop_of_row: &[u32],
        line_base: u32,
        rep: &mut ImportReport,
    ) -> Result<Added> {
        let (chains, n_keys) = patterns::build_patterns(runs, units);
        rep.pattern_keys = n_keys as u64;
        let n_out: usize = self.trips.len() + chains.iter().map(|c| c.len()).sum::<usize>();
        let n_pstops: usize = self.pattern_stops.len() + chains.iter().map(|c| runs.seqs.get(c[0].seq).len()).sum::<usize>();
        if n_out >= u32::MAX as usize || n_pstops >= u32::MAX as usize {
            bail!("timetable too large: {n_out} trips, {n_pstops} pattern stops");
        }
        let first_pat = self.pats.len() as u32;
        self.pats.reserve(chains.len());
        self.trips.reserve(n_out - self.trips.len());
        self.trip_times.reserve(n_out - self.trips.len());
        let mut added = Added { final_of_src: vec![NONE; data.trip_rows.len()], final_of_piece: vec![NONE; pieces.len()] };
        // where each of the feed's running times is in `times`, once it is there
        let mut rel_off = vec![NONE; runs.rels.len()];
        let trips_buf = data.trips_buf.as_slice();
        let mut pool = Pool { strings: &mut self.strings, map: FxHashMap::default(), buf: trips_buf };
        for c in &chains {
            let calls = runs.seqs.get(c[0].seq);
            let p = self.pats.len() as u32;
            self.pats.push(Pattern {
                line: line_base + c[0].line,
                stops_off: self.pattern_stops.len() as u32,
                n_stops: calls.len() as u16,
                trips_off: self.trips.len() as u32,
                n_trips: c.len() as u32,
                marks: 0,
            });
            for &cl in calls {
                self.pattern_stops.push(stop_of_row[call_stop(cl) as usize]);
                self.pattern_flags.push(call_flags(cl));
            }
            for u in c {
                let rel = runs.rels.get(u.rel);
                if rel_off[u.rel as usize] == NONE {
                    if self.times.len() + rel.len() >= u32::MAX as usize {
                        bail!("timetable too large: more than 4 G running times");
                    }
                    rel_off[u.rel as usize] = self.times.len() as u32;
                    self.times.extend_from_slice(rel);
                }
                let t = self.trips.len() as u32;
                self.trip_times.push(TripTimes { off: rel_off[u.rel as usize], start: u.start });
                let tr = &data.trip_rows[u.src as usize];
                let mut piece = 0;
                let gtfs_id = if u.freq {
                    // One id per materialised departure, so that an instance
                    // can be addressed in the API.
                    pool.push(format!("{prefix}{}@{}", tr.id.text(trips_buf), fmt_hms(u.start + rel[1])))
                } else if u.sub != 0 {
                    // a piece of a cut trip: an id of its own (`Timetable::trip_raw_id` takes the "#…" off again)
                    let pc = &pieces[u.sub as usize - 1];
                    added.final_of_piece[u.sub as usize - 1] = t;
                    piece = TRIP_PIECE;
                    pool.push(format!("{prefix}{}#{}-{}", tr.id.text(trips_buf), pc.from, pc.to))
                } else {
                    added.final_of_src[u.src as usize] = t;
                    pool.push(format!("{prefix}{}", tr.id.text(trips_buf)))
                };
                self.trips.push(Trip {
                    pattern: p,
                    service: u.service,
                    headsign: pool.intern(tr.headsign),
                    short_name: pool.intern(tr.short),
                    gtfs_id,
                    sjyid: pool.intern(tr.sjyid),
                    flags: if u.freq { TRIP_FREQUENCY } else { 0 } | tr.bikes << TRIP_BIKES_SHIFT | piece,
                    headway_s: u.headway,
                    feed: f,
                });
            }
        }
        debug_assert_eq!(self.feed_pats.len(), f as usize);
        self.feed_pats.push((first_pat, self.pats.len() as u32));
        Ok(added)
    }

    // ---- transfers

    /// Adds what a feed's `transfers.txt` says: minimum transfer times between stops, guaranteed connections, and
    /// in-seat continuations. `line_base`: the feed's first line ([`Builder::add_lines`]). `extra`: further
    /// continuations, from trip row to trip row on the days of a service of the timetable (a feed's blocks:
    /// [`block_links`]).
    #[allow(clippy::too_many_arguments)]
    pub fn add_transfers(&mut self, data: &FeedData, stop_of_row: &[u32], svc_base: u32, line_base: u32, ends: &dyn Ends, extra: &[(u32, u32, ServiceIdx)], rep: &mut ImportReport) {
        let raw_tf: &RawTransfers = &data.raw_tf;
        rep.transfer_rows = raw_tf.rows;
        rep.transfers_type1 = raw_tf.type1;
        rep.transfers_type1_unknown = raw_tf.type1_unknown;
        rep.transfers_type1_narrower = narrower_rows(data);
        self.add_guarantees(data, stop_of_row, line_base, ends, rep);
        rep.transfers_other_type = raw_tf.other_type;
        rep.transfers_malformed = raw_tf.malformed;
        rep.transfers_type2_unknown_stop = raw_tf.type2_unknown_stop;
        rep.transfers_type2_generic = raw_tf.generic.len() as u64;
        rep.transfers_type2_trip_specific = raw_tf.specific.len() as u64;
        rep.transfers_type4 = raw_tf.type4;
        rep.continuations_unknown_service = raw_tf.cont_unknown_service;
        rep.continuations_unknown_trip = raw_tf.cont_unknown_trip;

        let mut official: Vec<OfficialTransfer> = Vec::with_capacity(raw_tf.generic.len());
        for &(a, b, secs) in &raw_tf.generic {
            let (a, b) = (stop_of_row[a as usize], stop_of_row[b as usize]);
            if a == NONE || b == NONE {
                rep.transfers_type2_not_a_stop += 1;
                continue;
            }
            official.push(OfficialTransfer { from: a, to: b, secs: secs.min(u16::MAX as u32) as u16, pad: 0 });
        }
        official.par_sort_unstable_by_key(|o| (o.from, o.to, o.secs));
        let before = official.len();
        official.dedup_by_key(|o| (o.from, o.to));
        rep.transfers_type2_duplicates = (before - official.len()) as u64;

        let (mut from, mut to): (Vec<(TripIdx, DaySet)>, Vec<(TripIdx, DaySet)>) = (Vec::new(), Vec::new());
        // Trip-pair specific minimum times: not representable in the contract
        // today; measure what a consumer would get.
        let mut secs_hist: FxHashMap<u32, u64> = FxHashMap::default();
        for &(a, b, secs, ta, tb) in &raw_tf.specific {
            let (a, b) = (stop_of_row[a as usize], stop_of_row[b as usize]);
            let generic = if a == NONE || b == NONE {
                None
            } else {
                official.binary_search_by(|o| (o.from, o.to).cmp(&(a, b))).ok().map(|i| official[i].secs as u32)
            };
            match generic {
                None => rep.trip_specific_no_generic += 1,
                Some(g) if secs < g => rep.trip_specific_shorter += 1,
                Some(g) if secs == g => rep.trip_specific_equal += 1,
                Some(_) => rep.trip_specific_longer += 1,
            }
            *secs_hist.entry(secs).or_default() += 1;
            from.clear();
            to.clear();
            if ta != NONE {
                ends.starts(ta, &mut from);
            }
            if tb != NONE {
                ends.starts(tb, &mut to);
            }
            if let (Some(fa), Some(fb)) = (from.first().map(|x| x.0), to.first().map(|x| x.0)) {
                if a != NONE && b != NONE && self.trip_stops(fa).contains(&a) && self.trip_stops(fb).contains(&b) {
                    rep.trip_specific_resolvable += 1;
                }
            }
        }
        if !secs_hist.is_empty() {
            let mut h: Vec<(u32, u64)> = secs_hist.into_iter().collect();
            h.sort_unstable_by_key(|&(s, n)| (std::cmp::Reverse(n), s));
            rep.notes.push(format!(
                "trip-specific type 2 minimum times, most frequent (seconds x rows): {}",
                h.iter().take(8).map(|(s, n)| format!("{s} x {n}")).collect::<Vec<_>>().join(", ")
            ));
        }
        let mut continuations: Vec<Continuation> = Vec::with_capacity(raw_tf.continuations.len());
        let mut notes: Vec<String> = Vec::new();
        let mut examples = [0usize; 3];
        let rows = raw_tf.continuations.iter().map(|&(a, b, svc, f, t)| (a, b, if svc == NONE { NONE } else { svc + svc_base }, f, t));
        for (a, b, svc, from_stop, to_stop) in rows.chain(extra.iter().map(|&(a, b, svc)| (a, b, svc, NONE, NONE))) {
            from.clear();
            to.clear();
            ends.ends(a, &mut from);
            ends.starts(b, &mut to);
            if from.is_empty() || to.is_empty() {
                // A dropped trip or a frequency template.
                rep.continuations_unknown_trip += 1;
                continue;
            }
            for (a, sa_days) in &from {
                for (b, sb_days) in &to {
                    let (a, b) = (*a, *b);
                    // The link must be "last stop of `from`" → "first stop of `to`";
                    // that is the only shape `Continuation` can express.
                    let (sa, sb) = (self.trip_stops(a), self.trip_stops(b));
                    let from_ok = from_stop == NONE || stop_of_row[from_stop as usize] == sa[sa.len() - 1];
                    let to_ok = to_stop == NONE || stop_of_row[to_stop as usize] == sb[0];
                    if !from_ok || !to_ok {
                        rep.continuations_not_at_trip_ends += 1;
                        if examples[0] < 3 {
                            examples[0] += 1;
                            notes.push(format!(
                                "type 4 not at trip ends (dropped): {} at {} => {} at {}",
                                self.describe(a),
                                data.stop_rows.get(from_stop as usize).map(|r| r.id.as_str()).unwrap_or("?"),
                                self.describe(b),
                                data.stop_rows.get(to_stop as usize).map(|r| r.id.as_str()).unwrap_or("?")
                            ));
                        }
                        continue;
                    }
                    let sa_days = sa_days.as_ref().map_or(NONE, |d| self.service_of(d));
                    let sb_days = sb_days.as_ref().map_or(NONE, |d| self.service_of(d));
                    let Some(service) = self.days_of_link(svc, sa_days, sb_days) else { continue };
                    continuations.push(Continuation { from: a, to: b, service });
                }
            }
        }
        continuations.par_sort_unstable_by_key(|c| (c.from, c.to, c.service));
        let before = continuations.len();
        continuations.dedup_by_key(|c| (c.from, c.to, c.service));
        rep.continuations_duplicate = (before - continuations.len()) as u64;
        for c in &continuations {
            let (sa, sb) = (self.trip_stops(c.from), self.trip_stops(c.to));
            let (last, head) = (sa[sa.len() - 1], sb[0]);
            if last == head {
                rep.continuations_same_stop += 1;
            } else if self.stops[last as usize].station == self.stops[head as usize].station {
                rep.continuations_same_station += 1;
            } else {
                rep.continuations_other_station += 1;
                if examples[1] < 3 {
                    examples[1] += 1;
                    notes.push(format!("continuation between stations: {} => {}", self.describe(c.from), self.describe(c.to)));
                }
            }
            let ((ra, sa), (rb, sb)) = (self.trip_run(c.from), self.trip_run(c.to));
            let wait = (sb + rb[1]) - (sa + ra[ra.len() - 2]);
            if wait < 0 {
                rep.continuations_negative_wait += 1;
                rep.continuations_wait_about_minus_24h += (wait <= -(20 * 3600)) as u64;
                if examples[2] < 4 {
                    examples[2] += 1;
                    notes.push(format!("continuation with negative wait ({} s): {} => {}", wait, self.describe(c.from), self.describe(c.to)));
                }
            } else {
                rep.continuations_wait_over_1h += (wait > 3600) as u64;
            }
        }
        rep.notes.append(&mut notes);
        self.official.append(&mut official);
        self.continuations.append(&mut continuations);
    }

    /// A feed's guaranteed connections (`transfers.txt` type 1) as [`Guarantee`]s, by one rule for every feed: the
    /// stops as the timetable has them (the join's), a route as every line made of it, a trip as what stands for
    /// it in the timetable and calls at the row's stop (a trip the join cut: its pieces there). A row with a side
    /// that is not in the timetable is counted, not kept.
    fn add_guarantees(&mut self, data: &FeedData, stop_of_row: &[u32], line_base: u32, ends: &dyn Ends, rep: &mut ImportReport) {
        let raw = &data.raw_tf.guaranteed;
        if raw.is_empty() {
            return;
        }
        // a route row's lines: its own, and those made of it by train kind (`lines_by_train_kind`), which keep its id
        let mut lines_of: FxHashMap<&str, Vec<LineIdx>> = FxHashMap::default();
        for (i, l) in data.lines.iter().enumerate() {
            lines_of.entry(l.gtfs_route_id.as_str()).or_default().push(line_base + i as LineIdx);
        }
        let mut found: Vec<(TripIdx, DaySet)> = Vec::new();
        let mut side = |b: &Self, (scope, id): (GuaranteeScope, u32), at: StopIdx| -> Vec<u32> {
            match scope {
                GuaranteeScope::Stop => vec![NONE],
                GuaranteeScope::Line => lines_of.get(data.lines[id as usize].gtfs_route_id.as_str()).cloned().unwrap_or_default(),
                GuaranteeScope::Trip => {
                    found.clear();
                    ends.starts(id, &mut found);
                    ends.ends(id, &mut found);
                    let mut t: Vec<u32> = found.iter().map(|x| x.0).filter(|&t| b.trip_stops(t).contains(&at)).collect();
                    t.sort_unstable();
                    t.dedup();
                    t
                }
            }
        };
        let mut out: Vec<Guarantee> = Vec::new();
        for &(a, b, from, to) in raw {
            let (sa, sb) = (stop_of_row[a as usize], stop_of_row[b as usize]);
            if sa == NONE || sb == NONE {
                rep.guarantees_not_in_timetable += 1;
                continue;
            }
            let (fs, ts) = (side(self, from, sa), side(self, to, sb));
            if fs.is_empty() || ts.is_empty() {
                rep.guarantees_not_in_timetable += 1;
                continue;
            }
            match from.0.max(to.0) {
                GuaranteeScope::Stop => rep.guarantees_stop += 1,
                GuaranteeScope::Line => rep.guarantees_line += 1,
                GuaranteeScope::Trip => rep.guarantees_trip += 1,
            }
            for &f in &fs {
                for &t in &ts {
                    out.push(Guarantee { from_stop: sa, to_stop: sb, from: f, to: t, from_scope: from.0, to_scope: to.0, pad: [0; 2] });
                }
            }
        }
        out.sort_unstable_by_key(|g| g.key());
        out.dedup_by_key(|g| g.key());
        self.guarantees.append(&mut out);
    }

    /// The days a link holds that is restricted to service `a`, `b` and `c` at once (`NONE`: no restriction):
    /// `Some(NONE)` when none restricts it, `None` when no day is left.
    pub fn days_of_link(&mut self, a: ServiceIdx, b: ServiceIdx, c: ServiceIdx) -> Option<ServiceIdx> {
        let mut named = [a, b, c].into_iter().filter(|&s| s != NONE);
        let Some(first) = named.next() else { return Some(NONE) };
        let rest: Vec<ServiceIdx> = named.filter(|&s| s != first).collect();
        if rest.is_empty() {
            return Some(first);
        }
        let mut days = self.days(first).to_vec();
        for s in rest {
            for (d, o) in days.iter_mut().zip(self.days(s)) {
                *d &= o;
            }
        }
        if days.iter().all(|&w| w == 0) {
            return None;
        }
        Some(self.service_of(&days))
    }

    // ---- stations' names

    /// Another name of station `st` (`Timetable::station_names`); an empty one is none.
    pub fn add_name(&mut self, st: StationIdx, feed: FeedIdx, kind: u8, name: &str) {
        if !name.is_empty() {
            self.station_names.push((st, kind, feed, name.to_string()));
        }
    }

    /// The town of station `st`: `town` where it has none yet, and in any case when `over` (the word of the feed
    /// that owns the station) and `town` is one.
    pub fn set_town(&mut self, st: StationIdx, town: &str, over: bool) {
        let s = st as usize;
        if town.is_empty() || (!over && self.station_towns.get(s).is_some_and(|t| !t.is_empty())) {
            return;
        }
        if self.station_towns.len() <= s {
            self.station_towns.resize(s + 1, String::new());
        }
        self.station_towns[s] = town.to_string();
    }

    /// Per station whose shown name has the town in front: the name as its feed writes it.
    pub fn names_as_written(&self) -> FxHashMap<StationIdx, &str> {
        self.station_names.iter().filter(|n| n.1 == NAME_AS_WRITTEN && self.station_feed[n.0 as usize] == n.2).map(|n| (n.0, n.3.as_str())).collect()
    }

    /// `Timetable::stop_change_secs`: for every stop that stands for a whole station (`Precision::Station`) in a
    /// country one of the feeds owns, Switzerland apart, the least time of a change there: the feed's own time for
    /// the stop with itself, else the longest it gives between two stops of that station (it does not say which
    /// platforms the two calls are at), else [`CHANGE_RAIL_S`] where trains call at the stop and
    /// [`CHANGE_OTHER_S`] elsewhere. With how many of each: own, the station's, the default for trains, for others.
    /// Call after the stops' modes are set and the official transfers sorted.
    fn change_secs(&self) -> (Vec<u16>, [u64; 4]) {
        let mut how = [0u64; 4];
        let owned: Vec<[u8; 2]> = self.feeds.iter().flat_map(|f| f.countries.iter()).filter(|c| c.len() == 2 && c.as_str() != "ch").map(|c| [c.as_bytes()[0], c.as_bytes()[1]]).collect();
        if owned.is_empty() {
            return (Vec::new(), how);
        }
        let mut of_station: FxHashMap<StationIdx, u16> = FxHashMap::default();
        for o in &self.official {
            let (a, b) = (self.stops[o.from as usize].station, self.stops[o.to as usize].station);
            if a == b {
                let e = of_station.entry(a).or_default();
                *e = (*e).max(o.secs);
            }
        }
        let mut out = vec![0u16; self.stops.len()];
        for (s, stop) in self.stops.iter().enumerate() {
            if stop.precision != Precision::Station || !owned.contains(&self.station_keys[stop.station as usize].1) {
                continue;
            }
            let own = self.official.binary_search_by(|o| (o.from, o.to).cmp(&(s as u32, s as u32))).ok().map(|i| self.official[i].secs);
            out[s] = match (own, of_station.get(&stop.station)) {
                (Some(secs), _) => {
                    how[0] += 1;
                    secs.min(CHANGE_MAX_S)
                }
                (None, Some(&secs)) => {
                    how[1] += 1;
                    secs.min(CHANGE_MAX_S)
                }
                (None, None) if stop.modes & Mode::Rail.bit() != 0 => {
                    how[2] += 1;
                    CHANGE_RAIL_S
                }
                (None, None) => {
                    how[3] += 1;
                    CHANGE_OTHER_S
                }
            };
        }
        if how.iter().sum::<u64>() == 0 {
            out.clear();
        }
        (out, how)
    }

    /// `Timetable::station_names` of what the feeds said: without the name the station is shown by and without
    /// a name twice; a name as written is one only of the feed whose station it is now.
    fn station_names(&mut self) -> Vec<StationName> {
        let mut names = std::mem::take(&mut self.station_names);
        for n in names.iter_mut() {
            if n.1 == NAME_AS_WRITTEN && self.station_feed.get(n.0 as usize).copied().unwrap_or(0) != n.2 {
                n.1 = NAME_OTHER_FEED;
            }
        }
        names.sort();
        let mut out: Vec<StationName> = Vec::with_capacity(names.len());
        let mut first = 0;
        for (st, kind, feed, name) in names {
            if out.len() > first && out[first].station != st {
                first = out.len();
            }
            if name == self.stations[st as usize].name || out[first..].iter().any(|o| self.strings[o.name as usize] == name) {
                continue;
            }
            self.strings.push(name);
            out.push(StationName { name: self.strings.len() as u32 - 1, station: st, feed, kind, pad: [0; 2] });
        }
        out
    }

    // ---- the join

    /// What the join made of the cut trips: the in-seat continuations at the cuts, and the aliases.
    /// The platform a trip's copy in another feed names at a call where the trip itself names none
    /// (`Timetable::call_stops`; [`crate::join::cut`]: the loser's platforms). `stop_of_row`: per feed, its stop
    /// rows as stops of the timetable. Returns how many calls got one.
    pub fn add_call_stops(&mut self, res: &crate::join::cut::Resolver, stop_of_row: &[Vec<u32>]) -> u64 {
        let mut offers: std::collections::BTreeMap<(TripIdx, u16, StopIdx, FeedIdx), Vec<u64>> = Default::default();
        for (trip, pos, feed, row, days) in res.platforms() {
            let (stop, own) = (stop_of_row[feed as usize][row as usize], self.trip_stops(trip).get(pos as usize).copied().unwrap_or(NONE));
            if stop == NONE || own == NONE || stop == own {
                continue;
            }
            let (theirs, ours) = (&self.stops[stop as usize], &self.stops[own as usize]);
            let country = self.station_keys[ours.station as usize].1;
            let owns = |f: FeedIdx| res.feeds[f as usize].owns(country);
            if theirs.station != ours.station || !ours.label.is_empty() || theirs.label.is_empty() || !owns(feed) || owns(self.trips[trip as usize].feed) {
                continue;
            }
            crate::join::or_into(offers.entry((trip, pos, stop, feed)).or_insert_with(|| vec![0; self.words]), &days);
        }
        for ((trip, pos, stop, feed), days) in offers {
            let runs = self.days(self.trips[trip as usize].service);
            let days: Vec<u64> = days.iter().zip(runs).map(|(d, r)| d & r).collect();
            if days.iter().all(|&w| w == 0) {
                continue;
            }
            // (every day the trip runs says the same with less)
            let every_day = days.as_slice() == runs;
            let service = if every_day { NONE } else { self.service_of(&days) };
            self.call_stops.push(CallStop { trip, stop, service, pos, feed, pad: 0 });
        }
        // one stop for a call and its days: the first feed's word, where two feeds name one
        self.call_stops.sort_by_key(|c| (c.trip, c.pos, c.service, c.feed, c.stop));
        self.call_stops.dedup_by_key(|c| (c.trip, c.pos, c.service));
        self.call_stops.len() as u64
    }

    pub fn add_join(&mut self, res: &crate::join::cut::Resolver) -> (u64, u64) {
        let conts = res.continuations();
        let n_conts = conts.len() as u64;
        for (from, to, days) in conts {
            let service = self.service_of(&days);
            self.continuations.push(Continuation { from, to, service });
        }
        let aliases = res.aliases();
        let n_aliases = aliases.len() as u64;
        let mut ids: FxHashMap<crate::join::Tk, StrIdx> = FxHashMap::default();
        for (t, trip, from, to, days, shift) in aliases {
            let id = *ids.entry(t).or_insert_with(|| {
                self.strings.push(res.feeds[t.feed as usize].raw_id(t.row));
                self.strings.len() as u32 - 1
            });
            let last = self.pats[self.trips[trip as usize].pattern as usize].n_stops - 1;
            let service = match days {
                // (every day the trip runs says the same with less)
                Some(d) if d.as_slice() != self.days(self.trips[trip as usize].service) => self.service_of(&d),
                _ => NONE,
            };
            let to = if to >= last { TripAlias::WHOLE } else { to };
            self.trip_aliases.push(TripAlias { id, trip, service, from, to, feed: t.feed, days: shift, pad: [0; 2] });
        }
        (n_conts, n_aliases)
    }

    // ---- rides inside a region

    /// Writes the regions' rule on rides inside them into the patterns (`Region::inland`; kante/docs/JOIN.md,
    /// "Rides inside a region"): every call inside the territory of a region with the rule gets the region's number
    /// in its flags ([`inland_of`]), and its pattern the mark ([`PATTERN_INLAND`]), where the trip is of another
    /// region's feed, or of the region's own and stayed seated through with such a trip (tied to one by in-seat
    /// continuations, on any day): a seated ride is judged whole (`kante_core::inland_ride`). `feed_region`: per feed
    /// its region of the table (`None`: of no region). The report counts the other regions' trips.
    ///
    /// The rule is a region's that is built: of one of these feeds. Inside is where the call's station stands, by
    /// the territory (a station without a position, its stop's): every boarding point of a station is on its side,
    /// so a change of track, which keeps the station, keeps the side. Nothing is asked where every feed is of one region:
    /// a timetable of Switzerland alone has no number and no mark.
    pub fn mark_inland(&mut self, feed_region: &[Option<&'static region::Region>]) -> Vec<crate::join::report::InlandLine> {
        use crate::join::report::InlandLine;
        let mut ruled: Vec<(u8, &'static region::Region, &'static region::Territory)> = Vec::new();
        for r in feed_region.iter().flatten() {
            if let (Some(t), false) = (r.inland, ruled.iter().any(|x| x.1.id == r.id)) {
                ruled.push((region::inland_code(r), r, t));
            }
        }
        let own_of: Vec<u8> = (0..self.feed_pats.len()).map(|f| feed_region.get(f).copied().flatten().map_or(0, region::inland_code)).collect();
        if !own_of.iter().any(|&own| ruled.iter().any(|x| x.0 != own)) {
            return Vec::new();
        }
        // Per trip's group of trips tied by in-seat continuations: the ruled regions (bit by number) that one of
        // its trips is not of. A region's own trip in such a group is stayed seated through with another's.
        let n_trips = self.trips.len();
        let mut up = kante_core::Dsu::new(n_trips);
        for c in &self.continuations {
            up.union(c.from, c.to);
        }
        let foreign_bits = |own: u8| ruled.iter().filter(|x| x.0 != own).fold(0u32, |m, x| m | 1 << x.0);
        let mut group: Vec<u32> = vec![0; n_trips];
        for t in 0..n_trips as u32 {
            let r = up.find(t);
            group[r as usize] |= foreign_bits(own_of[self.trips[t as usize].feed as usize]);
        }
        const UNSEEN: u8 = u8::MAX;
        let mut side: Vec<u8> = vec![UNSEEN; self.stations.len()];
        let mut out: Vec<InlandLine> = Vec::new();
        for (f, &(from, to)) in self.feed_pats.iter().enumerate() {
            let own = own_of[f];
            // (region number, operator) → patterns, trips, and those of them with two calls inside
            let mut lines: FxHashMap<(u8, u32), [u64; 4]> = FxHashMap::default();
            for p in from as usize..to as usize {
                let (off, n) = (self.pats[p].stops_off as usize, self.pats[p].n_stops as usize);
                let (t0, nt) = (self.pats[p].trips_off, self.pats[p].n_trips);
                // the regions whose numbers its calls get: every other ruled one; its own where seated with another's
                let seated = (t0..t0 + nt).fold(0u32, |m, t| m | group[up.find(t) as usize]);
                let numbered = foreign_bits(own) | (seated & (1u32 << own) & !1);
                if numbered == 0 {
                    continue;
                }
                let mut calls = [0u16; 16];
                for i in off..off + n {
                    let s = self.pattern_stops[i] as usize;
                    let st = &self.stops[s];
                    let at = st.station as usize;
                    if side[at] == UNSEEN {
                        let pos = if self.stations[at].pos.is_none() { st.pos } else { self.stations[at].pos };
                        side[at] = ruled.iter().find(|x| x.2.contains(pos)).map_or(0, |x| x.0);
                    }
                    if side[at] != 0 && numbered & 1 << side[at] != 0 {
                        self.pattern_flags[i] |= side[at] << FLAG_INLAND_SHIFT;
                        self.pats[p].marks |= PATTERN_INLAND;
                        calls[side[at] as usize] += (side[at] != own) as u16;
                    }
                }
                let agency = self.lines[self.pats[p].line as usize].agency;
                for (code, &c) in calls.iter().enumerate().filter(|(_, &c)| c > 0) {
                    let l = lines.entry((code as u8, agency)).or_default();
                    let (trips, twice) = (self.pats[p].n_trips as u64, (c >= 2) as u64);
                    *l = [l[0] + 1, l[1] + trips, l[2] + twice, l[3] + twice * trips];
                }
            }
            let mut lines: Vec<_> = lines.into_iter().collect();
            lines.sort_unstable_by(|a, b| (a.0 .0, b.1[3], b.1[1], &self.agencies[a.0 .1 as usize].name).cmp(&(b.0 .0, a.1[3], a.1[1], &self.agencies[b.0 .1 as usize].name)));
            out.extend(lines.into_iter().map(|((code, agency), [patterns, trips, patterns_twice, trips_twice])| InlandLine {
                region: ruled.iter().find(|x| x.0 == code).map_or("", |x| x.1.id).to_string(),
                feed: f as FeedIdx,
                operator: self.agencies[agency as usize].name.clone(),
                patterns,
                trips,
                patterns_twice,
                trips_twice,
            }));
        }
        out
    }

    /// A train given in parts, end to end: by two feeds (the Swiss feed to the border station, the other feed
    /// from there), or by one feed (ÖBB gives RJX 162 as Hegyeshalom to Kufstein and Kufstein to Buchs, and its
    /// blocks do not always tie the two). The same number, the one ends where and when the other begins (up to
    /// [`CHAIN_WAIT`] later), on a common day: they are tied by an in-seat continuation. `infer`: per feed, whether
    /// its continuations may be inferred (`FeedSource::infer_continuations` of the region table); a pair is tied
    /// when one of its two trips is of such a feed, whatever the number or order of the feeds. A feed that may
    /// not (the Swiss feed) has its own trips tied as it says, and no further. Returns how many.
    pub fn chain_trains(&mut self, infer: &[bool]) -> u64 {
        let infers: Vec<bool> = self.trips.iter().map(|t| infer.get(t.feed as usize).copied().unwrap_or(false)).collect();
        // rail trips by number, with their ends
        let mut by_num: FxHashMap<u64, Vec<TripIdx>> = FxHashMap::default();
        for t in 0..self.trips.len() as u32 {
            let trip = &self.trips[t as usize];
            if self.lines[self.pats[trip.pattern as usize].line as usize].mode != Mode::Rail || trip.flags & TRIP_FREQUENCY != 0 {
                continue;
            }
            let n = crate::join::train_number(self.strings[trip.short_name as usize].as_bytes());
            if n != 0 {
                by_num.entry(n).or_default().push(t);
            }
        }
        let mut linked: rustc_hash::FxHashSet<(TripIdx, TripIdx)> = self.continuations.iter().map(|c| (c.from, c.to)).collect();
        let mut groups: Vec<Vec<TripIdx>> = by_num.into_values().filter(|g| g.len() > 1 && g.iter().any(|&t| infers[t as usize])).collect();
        groups.sort_unstable();
        let mut made = 0;
        let mut begins: FxHashMap<u32, Vec<TripIdx>> = FxHashMap::default();
        for g in groups {
            begins.clear();
            for &y in &g {
                begins.entry(self.stops[self.trip_stops(y)[0] as usize].station).or_default().push(y);
            }
            for &x in &g {
                let sx = self.trip_stops(x);
                let Some(next) = begins.get(&self.stops[sx[sx.len() - 1] as usize].station) else { continue };
                for &y in next {
                    if x == y || !(infers[x as usize] || infers[y as usize]) || linked.contains(&(x, y)) {
                        continue;
                    }
                    let ((rx, x0), (ry, y0)) = (self.trip_run(x), self.trip_run(y));
                    let wait = (y0 + ry[1]) - (x0 + rx[rx.len() - 2]);
                    // (a day apart where one feed counts a run past midnight to the day before)
                    let Some(k) = [0, 1, -1].into_iter().find(|k| (0..=CHAIN_WAIT).contains(&(wait + k * 86_400))) else { continue };
                    let dy = crate::join::shift_days(self.days(self.trips[y as usize].service), -k, self.n_days);
                    let common = crate::join::and_days(self.days(self.trips[x as usize].service), &dy);
                    if !crate::join::any_day(&common) {
                        continue;
                    }
                    let service = self.service_of(&common);
                    self.continuations.push(Continuation { from: x, to: y, service });
                    linked.insert((x, y));
                    made += 1;
                }
            }
        }
        made
    }

    // ---- the end

    /// The timetable: the index of patterns by stop, the stops' modes and the stations' weights are made here.
    /// `feed_version`: the first feed's.
    pub fn finish(mut self, feed_version: String) -> Timetable {
        let service_days: Vec<u32> = (0..self.n_services()).map(|s| self.days(s as u32).iter().map(|w| w.count_ones()).sum()).collect();
        // (a station's weight is its departures a day: each feed's over that feed's own days)
        let mut stop_weight: Vec<Vec<f64>> = self.feed_pats.iter().map(|_| vec![0f64; self.stops.len()]).collect();
        let mut counts = vec![0u32; self.stops.len() + 1];
        for (f, &(from, to)) in self.feed_pats.iter().enumerate() {
            for pat in &self.pats[from as usize..to as usize] {
                let line = &self.lines[pat.line as usize];
                let (bit, w) = (line.mode.bit(), mode_weight(line.mode));
                let days: u64 = self.trips[pat.trips_off as usize..(pat.trips_off + pat.n_trips) as usize].iter().map(|t| service_days[t.service as usize] as u64).sum();
                let n = pat.n_stops as usize;
                for i in 0..n {
                    let s = self.pattern_stops[pat.stops_off as usize + i] as usize;
                    self.stops[s].modes |= bit;
                    counts[s + 1] += 1;
                    if i + 1 < n && self.pattern_flags[pat.stops_off as usize + i] & FLAG_NO_PICKUP == 0 {
                        stop_weight[f][s] += w * days as f64;
                    }
                }
            }
        }
        for i in 0..self.stops.len() {
            counts[i + 1] += counts[i];
        }
        let stop_pattern_off = counts;
        let mut cursor = stop_pattern_off.clone();
        let mut stop_patterns = vec![StopPattern::default(); self.pattern_stops.len()];
        for (p, pat) in self.pats.iter().enumerate() {
            for i in 0..pat.n_stops as usize {
                let s = self.pattern_stops[pat.stops_off as usize + i] as usize;
                stop_patterns[cursor[s] as usize] = StopPattern::new(p as u32, i as u16);
                cursor[s] += 1;
            }
        }
        let feed_days: Vec<f64> = self.feeds.iter().map(|f| (f.end_date - f.start_date + 1) as f64).collect();
        for st in self.stations.iter_mut() {
            // Mode-weighted departures per day, averaged over the feed.
            let mut per_day = 0f64;
            for (f, sw) in stop_weight.iter().enumerate() {
                let mut w = 0f64;
                for &s in &st.stops {
                    w += sw[s as usize];
                }
                if w > 0.0 {
                    per_day += w / feed_days[f];
                }
            }
            for &s in &st.stops {
                st.modes |= self.stops[s as usize].modes;
            }
            st.weight = if per_day > 0.0 { (per_day.round() as u32).max(1) } else { 0 };
        }
        // Sorted as `Timetable` documents them, which its lookups search by (`continuations_from` by `from`): each
        // feed's own are, but two feeds may name the same pair of stops, and the join's continuations at its cuts
        // and the trains chained end to end come after them, also with one feed alone.
        self.official.par_sort_unstable_by_key(|o| (o.from, o.to, o.secs));
        self.official.dedup_by_key(|o| (o.from, o.to));
        self.guarantees.sort_unstable_by_key(|g| g.key());
        self.guarantees.dedup_by_key(|g| g.key());
        self.continuations.par_sort_unstable_by_key(|c| (c.from, c.to, c.service));
        self.continuations.dedup_by_key(|c| (c.from, c.to, c.service));
        self.trip_aliases.sort_unstable_by_key(|a| (a.trip, a.feed, a.from, a.to, a.service, a.id, a.days));
        self.trip_aliases.dedup();
        self.station_aliases.sort_unstable_by_key(|a| (a.station, a.feed, a.id));
        self.station_aliases.dedup();
        let mut stop_levels: Vec<i8> = Vec::new();
        if !self.stop_levels.is_empty() {
            stop_levels = vec![LEVEL_NONE; self.stops.len()];
            for &(s, l) in &self.stop_levels {
                stop_levels[s as usize] = l;
            }
        }
        let (stop_change_secs, how) = self.change_secs();
        if !stop_change_secs.is_empty() {
            eprintln!(
                "  changes at stops that stand for a station: {} with the feed's own time, {} with the longest of their station, {} with {CHANGE_RAIL_S} s (trains), {} with {CHANGE_OTHER_S} s",
                how[0], how[1], how[2], how[3]
            );
        }
        let station_names = self.station_names();
        let mut station_towns = std::mem::take(&mut self.station_towns);
        if !station_towns.is_empty() {
            station_towns.resize(self.stations.len(), String::new());
        }
        let flat = model::flatten(self.agencies, self.listed_agencies, self.lines, self.stations, self.stops);
        let mut tt = Timetable {
            feed_version,
            start_date: self.start,
            n_days: self.n_days,
            meta_strings: flat.meta_strings,
            agencies: flat.agencies.into(),
            lines: flat.lines.into(),
            stop_feed: self.stop_feed.into(),
            stop_source: self.stop_source.into(),
            station_feed: self.station_feed.into(),
            station_country: self.station_keys.iter().map(|k| k.1).collect(),
            station_keys: self.station_keys.iter().map(|k| k.0.as_str()).collect(),
            stations: flat.stations.into(),
            station_stops_off: Default::default(),
            station_stops: Default::default(),
            stops: flat.stops.into(),
            patterns: self.pats.into(),
            pattern_stops: self.pattern_stops.into(),
            pattern_flags: self.pattern_flags.into(),
            trips: self.trips.into(),
            trip_times: self.trip_times.into(),
            times: self.times.into(),
            strings: self.strings.into(),
            service_words: self.words as u32,
            service_bits: self.bits.into(),
            stop_pattern_off: stop_pattern_off.into(),
            stop_patterns: stop_patterns.into(),
            continuations: self.continuations.into(),
            official_transfers: self.official.into(),
            guarantees: self.guarantees.into(),
            feeds: self.feeds,
            trip_aliases: self.trip_aliases.into(),
            station_aliases: self.station_aliases.into(),
            line_colors: flat.line_colors.into(),
            sector_points: self.sector_points.into(),
            stop_levels: stop_levels.into(),
            station_names: station_names.into(),
            station_towns: station_towns.iter().map(|t| t.as_str()).collect(),
            call_stops: self.call_stops.into(),
            stop_change_secs: stop_change_secs.into(),
            // (the region's station registries give them once the feeds are one timetable: crate::numbers)
            station_numbers: Default::default(),
        };
        tt.set_station_stops(&flat.station_stops);
        tt
    }
}

/// The least time of a change at a stop that stands for a whole station, where its feed gives none: where trains
/// call, and elsewhere. DELFI's own `min_transfer_time` between the stops of a station is 300 s at the median of
/// the 6,796 stations trains call at and 180 s at the median of the 211,049 others, whatever the station's size
/// (kante/docs/JOIN.md, "Changes at a station without platforms").
const CHANGE_RAIL_S: u16 = 300;
const CHANGE_OTHER_S: u16 = 180;
/// A feed's own time counts up to this (DELFI has 24 rows of 99 minutes).
const CHANGE_MAX_S: u16 = 900;

/// A train may wait this long at the station where one feed's part of it ends and the other's begins.
const CHAIN_WAIT: i32 = 30 * 60;
/// A vehicle's next trip of the same block is one to stay seated into when it leaves within this time.
const BLOCK_WAIT: i32 = 15 * 60;

/// A line's category (`Line::category`: what the page takes the mode, the colour and the vehicle's length from)
/// for a feed that gives none (docs/line-colours.md, "Germany and Austria"): the letters its name begins with ("RE 5", "S3", "RJX",
/// "ICE 71", "U6", "STR"), else by its kind for trains (DB's long-distance lines are named by number: 101 is an ICE,
/// 102 an IC), else the mode's plain one.
pub(crate) fn category_of(name: &str, route_type: u16, mode: Mode) -> String {
    let letters: String = name.trim().chars().take_while(|c| c.is_alphabetic()).flat_map(|c| c.to_uppercase()).collect();
    if (1..=4).contains(&letters.chars().count()) {
        return letters;
    }
    match (mode, route_type) {
        (Mode::Rail, 101) => "ICE",
        (Mode::Rail, 102) => "IC",
        (Mode::Rail | Mode::RackRail, _) => "R",
        (Mode::Metro, _) => "U",
        (Mode::Tram, _) => "T",
        (Mode::Boat, _) => "BAT",
        (Mode::Cableway | Mode::Lift, _) => "PB",
        (Mode::Funicular, _) => "FUN",
        (Mode::Bus | Mode::OnDemand | Mode::Other, _) => "B",
    }
    .to_string()
}

/// A feed's blocks (`block_id`: the trips one vehicle runs one after the other) as continuations: on each day a trip
/// runs, the vehicle's next trip is the block's first one to leave after it arrives that day; where that one begins
/// at the station the trip ends at within [`BLOCK_WAIT`], the traveller may stay seated. One block can hold several
/// trips leaving within that time on days they share (DELFI's do: other vehicles' or other weeks' runs), but on a
/// day the vehicle goes on as one of them. `(from trip row, to trip row, the days)`.
pub(crate) fn block_links(data: &FeedData, station_of_row: &[u32], days: &dyn Fn(u32) -> Vec<u64>) -> Vec<(u32, u32, Vec<u64>)> {
    let runs = &data.runs;
    let mut blocks: FxHashMap<&[u8], Vec<u32>> = FxHashMap::default();
    for (t, tr) in data.trip_rows.iter().enumerate() {
        let block = tr.block.raw(&data.trips_buf);
        if !block.is_empty() && runs.has(t as u32) && !data.freq.contains_key(&(t as u32)) {
            blocks.entry(block).or_default().push(t as u32);
        }
    }
    let mut out = Vec::new();
    let first_dep = |t: u32| runs.start[t as usize] + runs.rels.get(runs.rel[t as usize])[1];
    for (_, mut trips) in blocks {
        if trips.len() < 2 {
            continue;
        }
        trips.sort_unstable_by_key(|&t| (first_dep(t), t));
        let deps: Vec<i32> = trips.iter().map(|&t| first_dep(t)).collect();
        for &a in &trips {
            let (calls, rel) = (runs.calls(a), runs.rels.get(runs.rel[a as usize]));
            let arr = runs.start[a as usize] + rel[rel.len() - 2];
            let end = station_of_row[call_stop(calls[calls.len() - 1]) as usize];
            let from = deps.partition_point(|&d| d < arr);
            // the days on which the vehicle's next trip after `a` is not known yet
            let mut open: Option<Vec<u64>> = None;
            for (i, &b) in trips.iter().enumerate().skip(from) {
                if deps[i] > arr + BLOCK_WAIT {
                    break;
                }
                if b == a {
                    continue;
                }
                let rest = open.get_or_insert_with(|| days(a));
                let next: Vec<u64> = days(b).iter().zip(rest.iter()).map(|(x, y)| x & y).collect();
                if next.iter().all(|&w| w == 0) {
                    continue;
                }
                for (r, n) in rest.iter_mut().zip(&next) {
                    *r &= !n;
                }
                if station_of_row[call_stop(runs.calls(b)[0]) as usize] == end {
                    out.push((a, b, next));
                }
                if rest.iter().all(|&w| w == 0) {
                    break;
                }
            }
        }
    }
    out.sort_unstable();
    out
}

/// The trips of a feed as it gives them: a unit for every trip row that has a run, a frequency template's
/// departures in the template's place. `svc_base`: [`Builder::add_services`].
pub(crate) fn units_of(data: &FeedData, min_headway: u32, svc_base: u32, rep: &mut ImportReport) -> Vec<Unit> {
    let runs = &data.runs;
    let mut units: Vec<Unit> = Vec::with_capacity(data.trip_rows.len());
    for (t, tr) in data.trip_rows.iter().enumerate() {
        if !runs.has(t as u32) {
            continue;
        }
        let unit = Unit {
            src: t as u32,
            sub: 0,
            seq: runs.seq[t],
            rel: runs.rel[t],
            start: runs.start[t],
            shift: 0,
            line: tr.route,
            service: svc_base + tr.service,
            headway: 0,
            freq: false,
        };
        match data.freq.get(&(t as u32)) {
            None => units.push(unit),
            Some(windows) => {
                rep.frequency_templates += 1;
                let first_dep = runs.start[t] + runs.rels.get(runs.rel[t])[1];
                for &(start, end, headway) in windows {
                    let Some(deps) = frequency_departures(start, end, headway, min_headway) else {
                        rep.frequency_malformed += 1;
                        continue;
                    };
                    for d in deps {
                        rep.frequency_trips_materialised += 1;
                        let shift = d - first_dep;
                        units.push(Unit { start: runs.start[t] + shift, shift, headway: headway.min(u16::MAX as u32) as u16, freq: true, ..unit });
                    }
                }
            }
        }
    }
    units
}

/// Type 1 rows of a feed that a more specific type 2 or 3 row of it speaks against for some pairs of vehicles: same
/// stops, each side the same or inside the type 1 row's (a trip of its route, anything at its stop), and not the
/// same row. Counted for the report; the guaranteed connection is kept.
fn narrower_rows(data: &FeedData) -> u64 {
    let raw = &data.raw_tf;
    if raw.guaranteed.is_empty() || raw.narrower.is_empty() {
        return 0;
    }
    let pairs: rustc_hash::FxHashSet<(u32, u32)> = raw.guaranteed.iter().map(|g| (g.0, g.1)).collect();
    let mut by_pair: FxHashMap<(u32, u32), Vec<((GuaranteeScope, u32), (GuaranteeScope, u32))>> = FxHashMap::default();
    for n in &raw.narrower {
        if pairs.contains(&(n.0, n.1)) {
            by_pair.entry((n.0, n.1)).or_default().push((n.2, n.3));
        }
    }
    let within = |outer: (GuaranteeScope, u32), inner: (GuaranteeScope, u32)| match outer.0 {
        GuaranteeScope::Stop => true,
        GuaranteeScope::Line => inner == outer || (inner.0 == GuaranteeScope::Trip && data.trip_rows.get(inner.1 as usize).is_some_and(|t| t.route == outer.1)),
        GuaranteeScope::Trip => inner == outer,
    };
    raw.guaranteed
        .iter()
        .filter(|g| by_pair.get(&(g.0, g.1)).is_some_and(|v| v.iter().any(|&(f, t)| (f, t) != (g.2, g.3) && within(g.2, f) && within(g.3, t))))
        .count() as u64
}
