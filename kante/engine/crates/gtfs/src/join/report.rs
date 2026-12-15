//! Join report (`built/join-report.txt`) and regression limits ([`JoinReport::check`]).

use super::cut::ByPair;
use super::pairs::{PairStats, Rule};
use kante_core::time::{self, Date};
use kante_core::Mode;
use std::fmt;

#[derive(Clone, Debug, Default)]
pub struct FeedLine {
    pub id: String,
    pub name: String,
    pub start: Date,
    pub end: Date,
    pub expired: bool,
    pub stations: u64,
    pub stops: u64,
    pub joined: [u64; 4],
    pub trips_read: u64,
    pub calls_at_station: u64,
    pub calls_left_out: u64,
    pub calls_impossible: u64,
    pub trips_impossible: u64,
    pub trips: u64,
    pub patterns: u64,
    pub trips_gone: u64,
    pub trips_cut: u64,
    pub trips_fewer_days: u64,
    pub pieces: u64,
    pub block_links: u64,
}

#[derive(Clone, Debug, Default)]
pub struct Unjoined {
    pub id: String,
    pub name: String,
    pub feed: String,
    pub country: String,
    pub per_day: f64,
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct InlandLine {
    pub region: String,
    pub feed: u8,
    pub operator: String,
    pub patterns: u64,
    pub trips: u64,
    pub patterns_twice: u64,
    pub trips_twice: u64,
}

#[derive(Clone, Debug, Default)]
pub struct JoinReport {
    pub feeds: Vec<FeedLine>,
    pub warnings: Vec<String>,
    pub stations: u64,
    pub stops: u64,
    pub station_aliases: u64,
    pub numbered: Vec<(String, u64, u64)>,
    pub unjoined: Vec<Unjoined>,
    pub unjoined_busy: u64,
    pub pairs: PairStats,
    pub joined: Vec<(String, u64)>,
    pub unclean: Vec<(String, u64)>,
    pub unclean_examples: Vec<String>,
    pub conflicts: u64,
    pub too_many_covers: u64,
    pub ends_given: u64,
    pub continuations: u64,
    pub aliases: u64,
    pub call_stops: u64,
    pub chain_links: u64,
    pub inland: Vec<InlandLine>,
    pub secs: f64,
}

/// Station counts as busy from this many train departures a day.
pub const BUSY_PER_DAY: f64 = 10.0;

/// Thresholds checked by [`JoinReport::check`] (`kante/docs/JOIN.md`, "The report and its limits").
pub struct Limits {
    /// Busy stations left unjoined.
    pub unjoined_busy: u64,
    /// Unclean same-number rail pairs per thousand …
    pub unclean_rail_per_mille: u64,
    /// … once there are at least this many rail pairs.
    pub rail_pairs_floor: u64,
}

/// Calibrated on 2026-12-14 (CH, DELFI, ÖBB, Wiener Linien: 0 unjoined busy stations, 62/10,035 ≈ 6‰ unclean rail pairs).
pub const LIMITS: Limits = Limits { unjoined_busy: 10, unclean_rail_per_mille: 30, rail_pairs_floor: 1000 };

pub(crate) fn by_pair_lines(m: &ByPair, feed: &dyn Fn(u8) -> String) -> Vec<(String, u64)> {
    m.iter()
        .map(|(&(rule, a, b, mode), &n)| {
            let mode = Mode::ALL.iter().find(|x| **x as u8 == mode).map_or("?", |x| x.as_str());
            (format!("{} / {} by {}, {}", feed(a), feed(b), if rule == Rule::Number { "number" } else { "time" }, mode), n)
        })
        .collect()
}

impl JoinReport {
    fn rail_pairs(v: &[(String, u64)]) -> u64 {
        v.iter().filter(|(k, _)| k.contains("by number")).map(|(_, n)| n).sum()
    }

    pub fn summary(&self) -> String {
        let joined: u64 = self.feeds.iter().map(|f| f.joined.iter().sum::<u64>()).sum();
        let (pairs, left): (u64, u64) = (self.joined.iter().map(|x| x.1).sum(), self.unclean.iter().map(|x| x.1).sum());
        let (gone, cut): (u64, u64) = (self.feeds.iter().map(|f| f.trips_gone).sum(), self.feeds.iter().map(|f| f.trips_cut).sum());
        format!("{} feeds, {joined} stations joined, {} busy ones left; {pairs} pairs of journeys joined ({gone} trips gone, {cut} cut), {left} left as they are", self.feeds.len(), self.unjoined_busy)
    }

    pub fn check(&self) -> anyhow::Result<()> {
        self.check_against(&LIMITS)
    }

    pub fn check_against(&self, limits: &Limits) -> anyhow::Result<()> {
        if self.feeds.len() < 2 {
            return Ok(());
        }
        if self.unjoined_busy > limits.unjoined_busy {
            anyhow::bail!(
                "join: {} busy stations of one feed in another feed's country did not meet that feed's (limit {}); the first: {}",
                self.unjoined_busy,
                limits.unjoined_busy,
                self.unjoined.iter().take(5).map(|u| format!("{} ({})", u.name, u.id)).collect::<Vec<_>>().join(", ")
            );
        }
        let (joined, unclean) = (Self::rail_pairs(&self.joined), Self::rail_pairs(&self.unclean));
        if joined + unclean >= limits.rail_pairs_floor && unclean * 1000 > limits.unclean_rail_per_mille * (joined + unclean) {
            anyhow::bail!("join: {unclean} of {} pairs of trains with the same number could not be joined (limit {} in a thousand)", joined + unclean, limits.unclean_rail_per_mille);
        }
        Ok(())
    }
}

impl fmt::Display for JoinReport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        writeln!(f, "join report ({:.1} s)", self.secs)?;
        writeln!(f, "timetable: {} stations, {} boarding points, {} station aliases", self.stations, self.stops, self.station_aliases)?;
        for w in &self.warnings {
            writeln!(f, "WARNING: {w}")?;
        }
        writeln!(f, "\nfeeds")?;
        for l in &self.feeds {
            writeln!(f, "  {} ({}): {} to {}{}", l.id, l.name, time::fmt_date(l.start), time::fmt_date(l.end), if l.expired { "  EXPIRED" } else { "" })?;
            writeln!(f, "    stations {} new, joined {} by key, {} by override, {} by name, {} by calls; boarding points {} new", l.stations, l.joined[0], l.joined[1], l.joined[2], l.joined[3], l.stops)?;
            writeln!(f, "    trips {} read, {} in the timetable, {} patterns", l.trips_read, l.trips, l.patterns)?;
            if l.calls_at_station + l.calls_left_out > 0 {
                writeln!(f, "    stop times at an entrance or a passage, not a stop: {} taken as calls at its station, {} left out", l.calls_at_station, l.calls_left_out)?;
            }
            if l.calls_impossible > 0 {
                writeln!(f, "    calls no vehicle can make (the stop is not where the trip goes): {} left out, {} trips gone with them", l.calls_impossible, l.trips_impossible)?;
            }
            writeln!(f, "    duplicates: {} trips gone, {} cut into {} pieces, {} kept whole on fewer days; {} block continuations", l.trips_gone, l.trips_cut, l.pieces, l.trips_fewer_days, l.block_links)?;
        }
        if !self.numbered.is_empty() {
            writeln!(f, "\nstations with a UIC number (of all stations with trains)")?;
            for (c, with, all) in &self.numbered {
                writeln!(f, "  {c}: {with} of {all}")?;
            }
        }
        let p = &self.pairs;
        writeln!(f, "\nsame journeys")?;
        writeln!(f, "  by number: {} candidates, {} without two calls at the same time, {} never on the same day", p.number_candidates, p.number_not_aligned, p.number_no_common_day)?;
        writeln!(f, "  by time: {} candidates, {} not aligned, {} never on the same day, {} same line, {} by most of the way, {} turned down (another line)", p.time_candidates, p.time_not_aligned, p.time_no_common_day, p.time_same_line, p.time_by_stretch, p.time_other_line)?;
        writeln!(f, "  joined")?;
        for (k, n) in &self.joined {
            writeln!(f, "    {k}: {n}")?;
        }
        writeln!(f, "  left as they are (the two do not begin or end where what they share does)")?;
        for (k, n) in &self.unclean {
            writeln!(f, "    {k}: {n}")?;
        }
        for e in &self.unclean_examples {
            writeln!(f, "      e.g. {e}")?;
        }
        writeln!(f, "  ends of a train only one feed calls at, within the other's run and gone to it: {}", self.ends_given)?;
        writeln!(f, "  covers dropped for a stretch already given away: {}; trips with too many covers: {}", self.conflicts, self.too_many_covers)?;
        writeln!(f, "  in-seat continuations at cuts: {}; trip aliases: {}; trains chained end to end: {}", self.continuations, self.aliases, self.chain_links)?;
        writeln!(f, "  calls with the platform the other feed's copy of the trip names: {}", self.call_stops)?;
        if !self.inland.is_empty() {
            let sum = |of: &dyn Fn(&InlandLine) -> u64, region: &str, feed: Option<u8>| self.inland.iter().filter(|l| l.region == region && feed.is_none_or(|x| x == l.feed)).map(of).sum::<u64>();
            let mut regions: Vec<&str> = self.inland.iter().map(|l| l.region.as_str()).collect();
            regions.sort_unstable();
            regions.dedup();
            for r in regions {
                writeln!(f, "\nrides inside {r} are its own feeds' alone: trips of other feeds that call inside (and of them, those that call inside twice or more: no ride between those calls)")?;
                writeln!(f, "  all: {} trips of {} patterns ({} of {})", sum(&|l| l.trips, r, None), sum(&|l| l.patterns, r, None), sum(&|l| l.trips_twice, r, None), sum(&|l| l.patterns_twice, r, None))?;
                let mut feeds: Vec<u8> = self.inland.iter().filter(|l| l.region == r).map(|l| l.feed).collect();
                feeds.sort_unstable();
                feeds.dedup();
                for x in feeds {
                    let name = self.feeds.get(x as usize).map_or("?", |l| l.id.as_str());
                    writeln!(f, "  {name}: {} trips of {} patterns ({} of {})", sum(&|l| l.trips, r, Some(x)), sum(&|l| l.patterns, r, Some(x)), sum(&|l| l.trips_twice, r, Some(x)), sum(&|l| l.patterns_twice, r, Some(x)))?;
                    for l in self.inland.iter().filter(|l| l.region == r && l.feed == x) {
                        writeln!(f, "    {}: {} trips of {} patterns ({} of {})", if l.operator.is_empty() { "(no name)" } else { &l.operator }, l.trips, l.patterns, l.trips_twice, l.patterns_twice)?;
                    }
                }
            }
        }
        writeln!(f, "\nstations left unjoined in another feed's country with {BUSY_PER_DAY} or more train departures a day: {}", self.unjoined_busy)?;
        for u in &self.unjoined {
            writeln!(f, "  {:7.1}  {}  {}  ({}, {})", u.per_day, u.id, u.name, u.feed, u.country)?;
        }
        Ok(())
    }
}
