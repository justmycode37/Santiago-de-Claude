//! Which stations of a feed are stations the timetable already has.
//!
//! Feeds are joined one after the other, each to what is there: the Swiss feed first, so its stations keep their
//! numbers. A station of the feed being added *is* one that is there when
//!
//! - **key**: both have the same registry key (`ch:1:sloid:10` in DELFI is Basel SBB; `at:49:1349` is the same
//!   station in DELFI and in Austria's feeds);
//! - **override**: the checked-in file says so (`overrides.tsv`: `same`), and never when it says `differ`;
//! - **name**: both have the same name ([`name_key`]: "Freiburg(Breisgau) Hbf" is "Freiburg (Breisgau) Hbf",
//!   "Wien Hauptbahnhof" is "Wien Hbf") and lie within [`NAME_M`], or within [`RAIL_NAME_M`] when trains call at
//!   both (a station's point is the middle of its tracks in one feed, the station building in another; and
//!   "Feldkirch Bahnhof" is then "Feldkirch"). A station trains call at is never, by its name, one they do not
//!   call at: the bus stop in front of the station is called "X, Bahnhof" too;
//! - **calls**: trips that are the same journey ([`super::pairs`]) call at both at the same minute, in the same
//!   place in their order, and the two lie close enough to be one ([`by_calls`]). This finds the stations whose
//!   names differ ("Basel Bad Bf", "Basel Badischer Bahnhof");
//! - **place**: what is left of train stations that lie on each other and whose names share a word ([`by_place`]).
//!
//! One station of a feed is one station at most, and two stations of one feed are never the same one: a registry
//! names each of its stations once. Two keys of the same country are two stations for the same reason, when both
//! come from feeds of that country (a feed's ids for stations abroad are its own: [`Owners`]).
//!
//! **Whose station it is** (kante/docs/JOIN.md, "Which stations are the same"). A joined station keeps its number. It is known by the
//! record (id, name, place, key) of the feed that owns its country, and every other id it had is an alias: Konstanz
//! is `de:08335:6554`, and `Parent8003400`, the Swiss feed's id for it, still finds it. Its UIC number, which only
//! the Swiss feed gives, stays (`Station::didok`): that is where German and Austrian stations get theirs.
//!
//! **Its other names.** What the other feeds call it stays too, as names to find it by
//! (`Timetable::station_names`): the Swiss feed's "Wien Hbf" beside ÖBB's "Wien Hauptbahnhof". The stations are
//! compared by the names they are shown by ([`crate::names`]: DELFI's "Hauptbahnhof" in Stuttgart is "Stuttgart
//! Hauptbahnhof" here, and so the Swiss feed's "Stuttgart Hbf") and by the names as written (the Swiss feed's
//! "Bietingen, Zoll" is DELFI's "Bietingen, Zoll", which is shown as "Gottmadingen Bietingen, Zoll").

use super::pairs::Pair;
use super::{FeedCtx, RAIL};
use crate::assemble::Builder;
use crate::ifopt::{is_registry_id, Local, LocalStation};
use crate::model::{Station, Stop};
use kante_core::*;
use rustc_hash::{FxHashMap, FxHashSet};

/// Two stations with the same name this close are one.
pub(crate) const NAME_M: f32 = 250.0;
/// … and this close when trains call at both.
pub(crate) const RAIL_NAME_M: f32 = 3000.0;
/// Two stations the same journeys call at at the same minute are one when this close: trains, everything else.
pub(crate) const RAIL_CALLS_M: f32 = 3000.0;
pub(crate) const CALLS_M: f32 = 400.0;
/// … on the word of a single journey only when this close.
pub(crate) const CALLS_ONCE_M: f32 = 150.0;
/// "The same minute".
const CALLS_TOL: i32 = 60;
/// Two stations of different feeds this close are one place to begin or end a journey ([`near_other_feed`]).
pub(crate) const SAME_PLACE_M: f32 = 300.0;
/// Two train stations this close are in the same place ([`by_place`]).
pub(crate) const RAIL_PLACE_M: f32 = 200.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum How {
    Key,
    Override,
    Name,
    Calls,
}

/// A station's name as it is compared: without case, marks, punctuation and spaces, and with the words feeds write
/// in more than one way written in one.
pub(crate) fn name_key(name: &str) -> String {
    words(name).concat()
}

/// A train station's name without the word that says it is one at its end ("Feldkirch Bahnhof" is "Feldkirch",
/// "Böblingen Südbahnhof" is "Böblingen Süd"; "Wien Hbf" stays): for two stations trains call at.
pub(crate) fn rail_name_key(name: &str) -> String {
    let mut w = words(name);
    if w.len() > 1 && w.last().is_some_and(|l| l == "bf") {
        w.pop();
    }
    w.concat()
}

/// The words of a name as they are compared.
pub(crate) fn words(name: &str) -> Vec<String> {
    let n = kante_core::text::normalize(name);
    let mut out: Vec<String> = Vec::new();
    for tok in n.split(' ').filter(|t| !t.is_empty()) {
        match tok {
            "hauptbahnhof" | "hbf" => out.push("hbf".into()),
            "bahnhof" | "bhf" | "bf" => out.push("bf".into()),
            "sankt" => out.push("st".into()),
            "badischer" => out.push("bad".into()),
            t => {
                if let Some(stem) = t.strip_suffix("strasse") {
                    out.push(format!("{stem}str"));
                } else if let Some(stem) = t.strip_suffix("bahnhof").filter(|s| !s.is_empty() && *s != "haupt") {
                    // "Südbahnhof", "Stadtbahnhof"
                    out.push(stem.into());
                    out.push("bf".into());
                } else {
                    out.push(t.into());
                }
            }
        }
    }
    out
}

/// The checked-in corrections of the station join.
#[derive(Default)]
pub(crate) struct Overrides {
    /// Station ids (as a feed gives them, or as the timetable has them) that are one station.
    pub same: Vec<(String, String)>,
    /// … that are not, whatever the rules find.
    pub differ: FxHashSet<(String, String)>,
}

impl Overrides {
    /// The file: a line is `same<TAB>id<TAB>id` or `differ<TAB>id<TAB>id`; `#` begins a comment.
    pub fn parse(text: &str) -> Result<Overrides, String> {
        let mut o = Overrides::default();
        for (n, line) in text.lines().enumerate() {
            let line = line.split('#').next().unwrap_or("").trim_end();
            if line.trim().is_empty() {
                continue;
            }
            let f: Vec<&str> = line.split('\t').map(str::trim).collect();
            match f.as_slice() {
                ["same", a, b] if !a.is_empty() && !b.is_empty() => o.same.push((a.to_string(), b.to_string())),
                ["differ", a, b] if !a.is_empty() && !b.is_empty() => {
                    o.differ.insert((a.to_string(), b.to_string()));
                    o.differ.insert((b.to_string(), a.to_string()));
                }
                _ => return Err(format!("station overrides, line {}: expected `same` or `differ` and two ids, tab-separated", n + 1)),
            }
        }
        Ok(o)
    }

    pub fn checked_in() -> Overrides {
        Overrides::parse(include_str!("overrides.tsv")).expect("the checked-in override file parses (a test holds it to that)")
    }
}

/// The stations of the timetable being made, as the join looks them up.
#[derive(Default)]
pub(crate) struct Places {
    /// Station by registry key.
    pub by_key: FxHashMap<String, u32>,
    /// Station by any id it has or had.
    pub by_id: FxHashMap<String, u32>,
    /// Stop by registry id.
    pub stop_by_id: FxHashMap<String, u32>,
    /// Per station: trains call there, or its registry says it has tracks.
    pub rail: Vec<bool>,
    /// Per station: the feeds that have it, a bit a feed.
    pub feeds_at: Vec<u32>,
    /// Per feed: its stations that are stations of a feed before it, by how that was found.
    pub joined: Vec<[u64; 4]>,
}

impl Places {
    /// Takes in the stations and stops feed `f` brought as they are (the first feed's).
    pub fn index(&mut self, b: &Builder, from_station: usize, from_stop: usize) {
        for st in from_station..b.stations.len() {
            let key = &b.station_keys[st].0;
            if !key.is_empty() {
                self.by_key.entry(key.clone()).or_insert(st as u32);
            }
            self.by_id.entry(b.stations[st].gtfs_id.clone()).or_insert(st as u32);
        }
        for s in from_stop..b.stops.len() {
            if is_registry_id(&b.stops[s].gtfs_id) {
                self.stop_by_id.entry(b.stops[s].gtfs_id.clone()).or_insert(s as u32);
            }
        }
        self.rail.resize(b.stations.len(), false);
    }

    /// Marks the stations feed `f`'s trains call at.
    pub fn mark_rail(&mut self, f: &FeedCtx) {
        for (st, on) in rail_stations(f, self.rail.len()).into_iter().enumerate() {
            self.rail[st] |= on;
        }
    }
}

/// Per station (`n` of them): a train of the feed calls there.
pub(crate) fn rail_stations(f: &FeedCtx, n: usize) -> Vec<bool> {
    let mut seq_rail = vec![false; f.data.runs.seqs.len()];
    for (row, &m) in f.trips.mode.iter().enumerate() {
        if m == RAIL {
            seq_rail[f.data.runs.seq[row] as usize] = true;
        }
    }
    let mut out = vec![false; n];
    for (seq, _) in seq_rail.iter().enumerate().filter(|(_, &r)| r) {
        for &st in f.trips.seq_stations(seq as u32) {
            out[st as usize] = true;
        }
    }
    out
}

/// Whose word a station's key is: the feed joined now (`f`) and which countries each feed owns.
#[derive(Clone, Copy)]
pub(crate) struct Owners<'a> {
    pub f: FeedIdx,
    pub owns: &'a [Vec<[u8; 2]>],
}

impl Owners<'_> {
    fn owner(&self, feed: FeedIdx, c: [u8; 2]) -> bool {
        c[0] != 0 && self.owns[feed as usize].contains(&c)
    }

    /// Two registry keys of the same country, each from a feed of that country: two stations, whatever else says
    /// they are one. What a feed calls a station abroad is its own affair: ÖBB's `ch:23016:20309` is St.
    /// Margrethen, `ch:1:sloid:…` in the Swiss feed.
    fn keys_differ(&self, b: &Builder, ls: &LocalStation, st: u32) -> bool {
        let (key, country) = &b.station_keys[st as usize];
        !ls.key.is_empty() && !key.is_empty() && ls.key != *key && ls.country == *country && self.owner(self.f, ls.country) && self.owner(b.station_feed[st as usize], *country)
    }
}

/// The stations of `local` that are stations of the timetable by key, override and name. `rail`: per local
/// station, trains call there. Per local station: the station it is, and how that was found.
pub(crate) fn by_key_and_name(b: &Builder, places: &Places, own: Owners, local: &Local, rail: &[bool], overrides: &Overrides) -> Vec<Option<(u32, How)>> {
    let mut target: Vec<Option<(u32, How)>> = vec![None; local.stations.len()];
    let mut taken: FxHashSet<u32> = FxHashSet::default();
    let local_by_id: FxHashMap<&str, u32> = local.stations.iter().enumerate().map(|(i, s)| (s.id.as_str(), i as u32)).collect();
    for (i, ls) in local.stations.iter().enumerate() {
        if let Some(&st) = (!ls.key.is_empty()).then(|| places.by_key.get(&ls.key)).flatten() {
            if taken.insert(st) {
                target[i] = Some((st, How::Key));
            }
        }
    }
    for (x, y) in &overrides.same {
        for (l, e) in [(x, y), (y, x)] {
            if let (Some(&i), Some(&st)) = (local_by_id.get(l.as_str()), places.by_id.get(e)) {
                if target[i as usize].is_none() && taken.insert(st) {
                    target[i as usize] = Some((st, How::Override));
                }
            }
        }
    }
    // by name: the stations there are, on a grid of about a kilometre
    let cell = |p: LatLon| ((p.lat_deg() * 100.0).floor() as i32, (p.lon_deg() * 100.0).floor() as i32);
    let mut grid: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
    for (st, s) in b.stations.iter().enumerate() {
        if !s.pos.is_none() {
            grid.entry(cell(s.pos)).or_default().push(st as u32);
        }
    }
    // (a name: as shown, and as written where that is another; the same when one of the one is one of the other)
    let written = b.names_as_written();
    let same = |a: &[String; 2], b: &[String; 2]| a.iter().any(|x| !x.is_empty() && b.contains(x));
    let mut names: FxHashMap<u32, ([String; 2], [String; 2])> = FxHashMap::default();
    let mut found: Vec<(f32, u32, u32)> = Vec::new();
    for (i, ls) in local.stations.iter().enumerate() {
        if target[i].is_some() || ls.pos.is_none() {
            continue;
        }
        let name = [name_key(&ls.name), name_key(&ls.written)];
        if name[0].is_empty() {
            continue;
        }
        let rail_name = [rail_name_key(&ls.name), rail_name_key(&ls.written)];
        let (cy, cx) = cell(ls.pos);
        let reach = if rail[i] { 4 } else { 1 };
        for y in cy - reach..=cy + reach {
            for x in cx - reach..=cx + reach {
                for &st in grid.get(&(y, x)).map_or(&[][..], |v| v.as_slice()) {
                    let e = &b.stations[st as usize];
                    let dist = e.pos.dist_m(&ls.pos);
                    // a train station is a train station, and the bus stop in front of it ("X, Bahnhof") is not it
                    if rail[i] != places.rail[st as usize] {
                        continue;
                    }
                    let limit = if rail[i] { RAIL_NAME_M } else { NAME_M };
                    if dist > limit || own.keys_differ(b, ls, st) || overrides.differ.contains(&(ls.id.clone(), e.gtfs_id.clone())) {
                        continue;
                    }
                    let there = names.entry(st).or_insert_with(|| {
                        let w = written.get(&st).copied().unwrap_or("");
                        ([name_key(&e.name), name_key(w)], [rail_name_key(&e.name), rail_name_key(w)])
                    });
                    if same(&there.0, &name) || (rail[i] && same(&there.1, &rail_name)) {
                        found.push((dist, i as u32, st));
                    }
                }
            }
        }
    }
    found.sort_by(|a, b| a.partial_cmp(b).expect("distances are numbers"));
    for (_, i, st) in found {
        if target[i as usize].is_none() && !taken.contains(&st) {
            taken.insert(st);
            target[i as usize] = Some((st, How::Name));
        }
    }
    target
}

/// Which of the feed's train stations not yet joined may be which train station there: those within
/// [`RAIL_CALLS_M`] of each other ([`super::pairs::Soft`]). `rail`: per local station, trains call there.
pub(crate) fn near_rail(b: &Builder, places: &Places, own: Owners, local: &Local, rail: &[bool], n_there: u32, target: &[Option<(u32, How)>]) -> super::pairs::Soft {
    let taken: FxHashSet<u32> = target.iter().flatten().map(|t| t.0).collect();
    let cell = |p: LatLon| ((p.lat_deg() * 25.0).floor() as i32, (p.lon_deg() * 25.0).floor() as i32);
    let mut grid: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
    for st in 0..n_there {
        let s = &b.stations[st as usize];
        if places.rail[st as usize] && !s.pos.is_none() && !taken.contains(&st) {
            grid.entry(cell(s.pos)).or_default().push(st);
        }
    }
    let mut near = super::pairs::Soft::default();
    for (i, ls) in local.stations.iter().enumerate() {
        if target[i].is_some() || !rail[i] || ls.pos.is_none() {
            continue;
        }
        let (cy, cx) = cell(ls.pos);
        for y in cy - 1..=cy + 1 {
            for x in cx - 1..=cx + 1 {
                for &st in grid.get(&(y, x)).map_or(&[][..], |v| v.as_slice()) {
                    if b.stations[st as usize].pos.dist_m(&ls.pos) <= RAIL_CALLS_M && !own.keys_differ(b, ls, st) {
                        near.insert((st, n_there + i as u32));
                    }
                }
            }
        }
    }
    near
}

/// Stations of different feeds that lie within [`SAME_PLACE_M`] of each other, both ways round
/// ([`super::pairs::Soft`]): not one station, but one place for a journey that begins or ends there.
pub(crate) fn near_other_feed(b: &Builder, places: &Places) -> super::pairs::Soft {
    let cell = |p: LatLon| ((p.lat_deg() * 200.0).floor() as i32, (p.lon_deg() * 200.0).floor() as i32);
    // only where more than one feed is: the stations of two feeds, or of one beside another's
    let mut grid: FxHashMap<(i32, i32), Vec<u32>> = FxHashMap::default();
    for (st, s) in b.stations.iter().enumerate() {
        if !s.pos.is_none() && places.feeds_at.get(st).is_some_and(|&m| m != 0) {
            grid.entry(cell(s.pos)).or_default().push(st as u32);
        }
    }
    let mut near = super::pairs::Soft::default();
    for (&(cy, cx), here) in &grid {
        for y in cy - 1..=cy + 1 {
            for x in cx - 1..=cx + 1 {
                let Some(there) = grid.get(&(y, x)) else { continue };
                for &s1 in here {
                    for &s2 in there {
                        let (m1, m2) = (places.feeds_at[s1 as usize], places.feeds_at[s2 as usize]);
                        if s1 < s2 && (m1 | m2).count_ones() >= 2 && b.stations[s1 as usize].pos.dist_m(&b.stations[s2 as usize].pos) <= SAME_PLACE_M {
                            near.insert((s1, s2));
                            near.insert((s2, s1));
                        }
                    }
                }
            }
        }
    }
    near
}

/// The train stations left after every other rule that lie on a train station there ([`RAIL_PLACE_M`]) whose name
/// has a word of theirs (of four letters or more), when neither has another such station that close: "Weil i. S.
/// Troppel" is "Weil im Schönbuch Troppel", "Oberndorf (Rudersberg)" is "Rudersberg-Oberndorf", "FN Stadtbahnhof"
/// is "Friedrichshafen Stadt". Counted with the names. Adds to `target`; returns how many.
pub(crate) fn by_place(b: &Builder, places: &Places, own: Owners, local: &Local, rail: &[bool], n_there: u32, target: &mut [Option<(u32, How)>], overrides: &Overrides) -> usize {
    let near = near_rail(b, places, own, local, rail, n_there, target);
    let a_word = |x: &str, y: &str| {
        let y = words(y);
        words(x).iter().any(|w| w.len() >= 4 && y.contains(w))
    };
    let mut close: Vec<(u32, u32)> = Vec::new();
    for &(st, l) in &near {
        let (e, ls) = (&b.stations[st as usize], &local.stations[(l - n_there) as usize]);
        if e.pos.dist_m(&ls.pos) <= RAIL_PLACE_M && !overrides.differ.contains(&(ls.id.clone(), e.gtfs_id.clone())) {
            close.push((st, l - n_there));
        }
    }
    let (mut n_st, mut n_l): (FxHashMap<u32, u32>, FxHashMap<u32, u32>) = Default::default();
    for &(st, l) in &close {
        *n_st.entry(st).or_default() += 1;
        *n_l.entry(l).or_default() += 1;
    }
    close.sort_unstable();
    let mut made = 0;
    for (st, l) in close {
        if n_st[&st] == 1 && n_l[&l] == 1 && a_word(&local.stations[l as usize].name, &b.stations[st as usize].name) {
            target[l as usize] = Some((st, How::Name));
            made += 1;
        }
    }
    made
}

/// The stations of the feed being joined (`feeds`' last) that are stations of the timetable because journeys
/// that are the same call at both. `n_there`: the stations the timetable has: the feed's own not yet joined are
/// numbered from there, in `local`'s order. Adds to `target`; returns how many.
pub(crate) fn by_calls(
    b: &Builder,
    places: &Places,
    own: Owners,
    feeds: &[FeedCtx],
    pairs: &[Pair],
    local: &Local,
    n_there: u32,
    target: &mut [Option<(u32, How)>],
    overrides: &Overrides,
) -> usize {
    let mut taken: FxHashSet<u32> = target.iter().flatten().map(|t| t.0).collect();
    // (the station there, the local one) → journeys that say so
    let mut votes: FxHashMap<(u32, u32), u32> = FxHashMap::default();
    for p in pairs {
        let (fa, fb) = (&feeds[p.a.feed as usize], &feeds[p.b.feed as usize]);
        let (sa, sb) = (fa.stations(p.a.row), fb.stations(p.b.row));
        let ((ra, a0), (rb, b0)) = (fa.times(p.a.row), fb.times(p.b.row));
        let shift = p.k as i32 * 86_400;
        // what the trains' numbers found: two stations close by, called at at the same time
        for &(i, j) in &p.m {
            if sb[j as usize] >= n_there && sa[i as usize] < n_there {
                *votes.entry((sa[i as usize], sb[j as usize] - n_there)).or_default() += 1;
            }
        }
        // the calls between two shared ones, before the first and after the last
        let mut gaps: Vec<((usize, usize), (usize, usize))> = Vec::with_capacity(p.m.len() + 1);
        let first = p.m[0];
        gaps.push(((0, first.0 as usize), (0, first.1 as usize)));
        for w in p.m.windows(2) {
            gaps.push(((w[0].0 as usize + 1, w[1].0 as usize), (w[0].1 as usize + 1, w[1].1 as usize)));
        }
        let last = p.m[p.m.len() - 1];
        gaps.push(((last.0 as usize + 1, sa.len()), (last.1 as usize + 1, sb.len())));
        for ((i0, i1), (j0, j1)) in gaps {
            for j in j0..j1 {
                if sb[j] < n_there {
                    continue;
                }
                for i in i0..i1 {
                    if sa[i] >= n_there {
                        continue;
                    }
                    let d_arr = (b0 + rb[2 * j]) - (a0 + ra[2 * i]) - shift;
                    let d_dep = (b0 + rb[2 * j + 1]) - (a0 + ra[2 * i + 1]) - shift;
                    if d_arr.abs().min(d_dep.abs()) <= CALLS_TOL {
                        *votes.entry((sa[i], sb[j] - n_there)).or_default() += 1;
                    }
                }
            }
        }
    }
    let mut found: Vec<(std::cmp::Reverse<u32>, u32, u32, u32)> = Vec::new();
    for (&(st, l), &n) in &votes {
        let (e, ls) = (&b.stations[st as usize], &local.stations[l as usize]);
        if target[l as usize].is_some() || e.pos.is_none() || ls.pos.is_none() {
            continue;
        }
        if own.keys_differ(b, ls, st) || overrides.differ.contains(&(ls.id.clone(), e.gtfs_id.clone())) {
            continue;
        }
        let dist = e.pos.dist_m(&ls.pos);
        let limit = if n < 2 { CALLS_ONCE_M } else if places.rail[st as usize] { RAIL_CALLS_M } else { CALLS_M };
        if dist <= limit {
            found.push((std::cmp::Reverse(n), dist as u32, l, st));
        }
    }
    found.sort_unstable();
    let mut made = 0;
    for (_, _, l, st) in found {
        if target[l as usize].is_none() && !taken.contains(&st) {
            taken.insert(st);
            target[l as usize] = Some((st, How::Calls));
            made += 1;
        }
    }
    made
}

/// Puts the stops and stations of feed `f` into the timetable: a station that is one there joins it, every other
/// is new, in `local`'s order. Returns, per stop row of the feed, its stop and its station.
pub(crate) fn place(b: &mut Builder, places: &mut Places, f: FeedIdx, owns: &[Vec<[u8; 2]>], local: Local, target: &[Option<(u32, How)>]) -> (Vec<u32>, Vec<u32>) {
    let (first_station, first_stop) = (b.stations.len(), b.stops.len());
    let mut how = [0u64; 4];
    let mut station_of_local: Vec<u32> = Vec::with_capacity(local.stations.len());
    let owner = |feed: FeedIdx, c: [u8; 2]| c[0] != 0 && owns[feed as usize].contains(&c);
    let mut with_tracks: Vec<u32> = Vec::new();
    for (ls, t) in local.stations.iter().zip(target) {
        if ls.tracks {
            with_tracks.push(t.map_or(b.stations.len() as u32, |t| t.0));
        }
        match *t {
            None => {
                let st = b.stations.len() as u32;
                station_of_local.push(st);
                b.stations.push(Station { gtfs_id: ls.id.clone(), name: ls.name.clone(), pos: ls.pos, didok: 0, stops: Vec::new(), weight: 0, modes: 0 });
                b.station_feed.push(f);
                b.station_keys.push((ls.key.clone(), ls.country));
                b.set_town(st, &ls.town, true);
                b.add_name(st, f, NAME_AS_WRITTEN, &ls.written);
            }
            Some((st, h)) => {
                how[h as usize] += 1;
                station_of_local.push(st);
                let s = st as usize;
                let theirs = b.station_feed[s];
                let other_id = if owner(f, ls.country) && !owner(theirs, ls.country) {
                    // the feed's own country: its record is the station's from now on
                    let old = std::mem::replace(&mut b.stations[s].gtfs_id, ls.id.clone());
                    let old_name = std::mem::replace(&mut b.stations[s].name, ls.name.clone());
                    b.add_name(st, theirs, NAME_OTHER_FEED, &old_name);
                    b.add_name(st, f, NAME_AS_WRITTEN, &ls.written);
                    b.set_town(st, &ls.town, true);
                    if !ls.pos.is_none() {
                        b.stations[s].pos = ls.pos;
                    }
                    b.station_keys[s] = (ls.key.clone(), ls.country);
                    b.station_feed[s] = f;
                    Some((old, theirs))
                } else {
                    if b.station_keys[s].0.is_empty() && !ls.key.is_empty() {
                        b.station_keys[s] = (ls.key.clone(), ls.country);
                    }
                    b.add_name(st, f, NAME_OTHER_FEED, &ls.name);
                    b.add_name(st, f, NAME_OTHER_FEED, &ls.written);
                    b.set_town(st, &ls.town, false);
                    Some((ls.id.clone(), f))
                };
                if let Some((id, feed)) = other_id.filter(|(id, _)| *id != b.stations[s].gtfs_id) {
                    b.strings.push(id.clone());
                    b.station_aliases.push(StationAlias { id: b.strings.len() as u32 - 1, station: st, feed, pad: [0; 3] });
                    places.by_id.entry(id).or_insert(st);
                }
                places.by_id.entry(b.stations[s].gtfs_id.clone()).or_insert(st);
                if !b.station_keys[s].0.is_empty() {
                    places.by_key.entry(b.station_keys[s].0.clone()).or_insert(st);
                }
            }
        }
    }
    let mut stop_of_local: Vec<u32> = Vec::with_capacity(local.stops.len());
    for ls in local.stops {
        let station = station_of_local[ls.station as usize];
        match places.stop_by_id.get(&ls.stop.gtfs_id) {
            // the same boarding point as another feed's: one stop
            Some(&s) if is_registry_id(&ls.stop.gtfs_id) => stop_of_local.push(s),
            _ => {
                let s = b.stops.len() as u32;
                stop_of_local.push(s);
                b.stations[station as usize].stops.push(s);
                b.stop_feed.push(f);
                b.stop_source.push(ls.source);
                if ls.level != LEVEL_NONE {
                    b.stop_levels.push((s, ls.level));
                }
                b.stops.push(Stop { station, ..ls.stop });
            }
        }
    }
    places.index(b, first_station, first_stop);
    for st in with_tracks {
        places.rail[st as usize] = true;
    }
    if places.joined.len() <= f as usize {
        places.joined.resize(f as usize + 1, [0; 4]);
    }
    places.joined[f as usize] = how;
    let stop_of_row: Vec<u32> = local.stop_of_row.iter().map(|&l| if l == NONE { NONE } else { stop_of_local[l as usize] }).collect();
    let station_of_row: Vec<u32> = stop_of_row.iter().map(|&s| if s == NONE { NONE } else { b.stops[s as usize].station }).collect();
    (stop_of_row, station_of_row)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names() {
        for (a, b) in [
            ("Freiburg(Breisgau) Hbf", "Freiburg (Breisgau) Hbf"),
            ("Wien Hauptbahnhof", "Wien Hbf"),
            ("Basel Badischer Bahnhof", "Basel Bad Bf"),
            ("Konstanz, Bahnhof", "Konstanz Bahnhof"),
            ("St. Gallen", "Sankt Gallen"),
            ("Lörrach, Baslerstrasse", "Lörrach Baslerstraße"),
            ("ZÜRICH HB", "Zürich HB"),
        ] {
            assert_eq!(name_key(a), name_key(b), "{a} / {b}");
        }
        assert_ne!(name_key("Konstanz"), name_key("Konstanz-Petershausen"));
        for (a, b) in [("Feldkirch Bahnhof", "Feldkirch"), ("Allensbach Bahnhof", "Allensbach"), ("Böblingen Südbahnhof", "Böblingen Süd"), ("Singen-Landesgartenschau Bf", "Singen Landesgartenschau")] {
            assert_eq!(rail_name_key(a), rail_name_key(b), "{a} / {b}");
        }
        assert_ne!(rail_name_key("Wien Hbf"), rail_name_key("Wien"));
        assert_ne!(rail_name_key("Wien Hauptbahnhof"), rail_name_key("Wien"));
        assert_eq!(rail_name_key("Bahnhof"), "bf");
        assert_ne!(name_key("Singen (Hohentwiel)"), name_key("Singen"));
    }

    #[test]
    fn override_file() {
        let o = Overrides::parse("# a comment\nsame\tParent8014586\tde:08335:6554\ndiffer\ta\tb # why\n").unwrap();
        assert_eq!(o.same, [("Parent8014586".to_string(), "de:08335:6554".to_string())]);
        assert!(o.differ.contains(&("b".to_string(), "a".to_string())));
        assert!(Overrides::parse("same\tonly-one\n").is_err());
        Overrides::checked_in();
    }
}
