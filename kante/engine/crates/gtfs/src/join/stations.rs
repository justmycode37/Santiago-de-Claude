//! Station matching across feeds (by registry key, override, name, co-occurring journey calls, and place).

use super::pairs::Pair;
use super::{FeedCtx, Grid, RAIL};
use crate::ifopt::{is_registry_id, Local, LocalStation};
use crate::import::{Builder, Station, Stop};
use kante_core::*;
use rustc_hash::{FxHashMap, FxHashSet};

pub(crate) const NAME_M: f32 = 250.0;
pub(crate) const RAIL_NAME_M: f32 = 3000.0;
pub(crate) const RAIL_CALLS_M: f32 = 3000.0;
pub(crate) const CALLS_M: f32 = 400.0;
pub(crate) const CALLS_ONCE_M: f32 = 150.0;
const CALLS_TOL: i32 = 60;
pub(crate) const SAME_PLACE_M: f32 = 300.0;
pub(crate) const RAIL_PLACE_M: f32 = 200.0;

#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord)]
pub(crate) enum How { Key, Override, Name, Calls }

pub(crate) fn name_key(name: &str) -> String {
    words(name).concat()
}

pub(crate) fn rail_name_key(name: &str) -> String {
    let mut w = words(name);
    if w.len() > 1 && w.last().is_some_and(|l| l == "bf") {
        w.pop();
    }
    w.concat()
}

pub(crate) fn words(name: &str) -> Vec<String> {
    let n = kante_core::text::normalize(name);
    let mut out = Vec::new();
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

#[derive(Default)]
pub(crate) struct Overrides {
    pub same: Vec<(String, String)>,
    pub differ: FxHashSet<(String, String)>,
}

impl Overrides {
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
        Overrides::parse(include_str!("overrides.tsv")).expect("checked-in overrides.tsv parses")
    }
}

#[derive(Default)]
pub(crate) struct Places {
    pub by_key: FxHashMap<String, u32>,
    pub by_id: FxHashMap<String, u32>,
    pub stop_by_id: FxHashMap<String, u32>,
    pub rail: Vec<bool>,
    pub feeds_at: Vec<u32>,
    pub joined: Vec<[u64; 4]>,
}

impl Places {
    pub fn index(&mut self, b: &Builder, from_station: usize, from_stop: usize) {
        for st in from_station..b.stations.len() {
            let key = &b.station_keys[st].0;
            if !key.is_empty() {
                self.by_key.entry(key.clone()).or_insert(st as u32);
            }
            self.by_id.entry(b.stations[st].gtfs_id.clone()).or_insert(st as u32);
        }
        for (s, stop) in b.stops.iter().enumerate().skip(from_stop) {
            if is_registry_id(&stop.gtfs_id) {
                self.stop_by_id.entry(stop.gtfs_id.clone()).or_insert(s as u32);
            }
        }
        self.rail.resize(b.stations.len(), false);
    }

    pub fn mark_rail(&mut self, f: &FeedCtx) {
        for (st, on) in rail_stations(f, self.rail.len()).into_iter().enumerate() {
            self.rail[st] |= on;
        }
    }
}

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

#[derive(Clone, Copy)]
pub(crate) struct Owners<'a> {
    pub f: FeedIdx,
    pub owns: &'a [Vec<[u8; 2]>],
}

impl Owners<'_> {
    fn owner(&self, feed: FeedIdx, c: [u8; 2]) -> bool {
        c[0] != 0 && self.owns[feed as usize].contains(&c)
    }

    /// Two distinct keys of the same country from feeds owning that country are never one station.
    fn keys_differ(&self, b: &Builder, ls: &LocalStation, st: u32) -> bool {
        let (key, country) = &b.station_keys[st as usize];
        !ls.key.is_empty() && !key.is_empty() && ls.key != *key && ls.country == *country && self.owner(self.f, ls.country) && self.owner(b.station_feed[st as usize], *country)
    }
}

pub(crate) fn by_key_and_name(b: &Builder, places: &Places, own: Owners, local: &Local, rail: &[bool], overrides: &Overrides) -> Vec<Option<(u32, How)>> {
    let mut target = vec![None; local.stations.len()];
    let mut taken = FxHashSet::default();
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
    let grid = Grid::new(100.0, b.stations.iter().enumerate().map(|(st, s)| (st as u32, s.pos)));
    let written = b.names_as_written();
    let same = |a: &[String; 2], b: &[String; 2]| a.iter().any(|x| !x.is_empty() && b.contains(x));
    let mut names: FxHashMap<u32, ([String; 2], [String; 2])> = FxHashMap::default();
    let mut found = Vec::new();
    for (i, ls) in local.stations.iter().enumerate() {
        if target[i].is_some() || ls.pos.is_none() {
            continue;
        }
        let name = [name_key(&ls.name), name_key(&ls.written)];
        if name[0].is_empty() {
            continue;
        }
        let rail_name = [rail_name_key(&ls.name), rail_name_key(&ls.written)];
        let (reach, limit) = if rail[i] { (4, RAIL_NAME_M) } else { (1, NAME_M) };
        grid.near(ls.pos, reach, |st| {
            let e = &b.stations[st as usize];
            if rail[i] != places.rail[st as usize] {
                return;
            }
            let dist = e.pos.dist_m(&ls.pos);
            if dist > limit || own.keys_differ(b, ls, st) || overrides.differ.contains(&(ls.id.clone(), e.gtfs_id.clone())) {
                return;
            }
            let there = names.entry(st).or_insert_with(|| {
                let w = written.get(&st).copied().unwrap_or("");
                ([name_key(&e.name), name_key(w)], [rail_name_key(&e.name), rail_name_key(w)])
            });
            if same(&there.0, &name) || (rail[i] && same(&there.1, &rail_name)) {
                found.push((dist, i as u32, st));
            }
        });
    }
    found.sort_by(|a, b| a.partial_cmp(b).expect("distances are numbers"));
    for (_, i, st) in found {
        if target[i as usize].is_none() && taken.insert(st) {
            target[i as usize] = Some((st, How::Name));
        }
    }
    target
}

pub(crate) fn near_rail(b: &Builder, places: &Places, own: Owners, local: &Local, rail: &[bool], n_there: u32, target: &[Option<(u32, How)>]) -> super::pairs::Soft {
    let taken: FxHashSet<u32> = target.iter().flatten().map(|t| t.0).collect();
    let grid = Grid::new(25.0, (0..n_there).filter(|&st| places.rail[st as usize] && !taken.contains(&st)).map(|st| (st, b.stations[st as usize].pos)));
    let mut near = super::pairs::Soft::default();
    for (i, ls) in local.stations.iter().enumerate() {
        if target[i].is_some() || !rail[i] || ls.pos.is_none() {
            continue;
        }
        grid.near(ls.pos, 1, |st| {
            if b.stations[st as usize].pos.dist_m(&ls.pos) <= RAIL_CALLS_M && !own.keys_differ(b, ls, st) {
                near.insert((st, n_there + i as u32));
            }
        });
    }
    near
}

pub(crate) fn near_other_feed(b: &Builder, places: &Places) -> super::pairs::Soft {
    let grid = Grid::new(200.0, b.stations.iter().enumerate().filter(|&(st, _)| places.feeds_at.get(st).is_some_and(|&m| m != 0)).map(|(st, s)| (st as u32, s.pos)));
    let mut near = super::pairs::Soft::default();
    for (&(cy, cx), here) in &grid.cells {
        for y in cy - 1..=cy + 1 {
            for x in cx - 1..=cx + 1 {
                let Some(there) = grid.cells.get(&(y, x)) else { continue };
                for &s1 in here {
                    for &s2 in there {
                        if s1 < s2 && (places.feeds_at[s1 as usize] | places.feeds_at[s2 as usize]).count_ones() >= 2 && b.stations[s1 as usize].pos.dist_m(&b.stations[s2 as usize].pos) <= SAME_PLACE_M {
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

#[allow(clippy::too_many_arguments)]
pub(crate) fn by_place(b: &Builder, places: &Places, own: Owners, local: &Local, rail: &[bool], n_there: u32, target: &mut [Option<(u32, How)>], overrides: &Overrides) -> usize {
    let near = near_rail(b, places, own, local, rail, n_there, target);
    let mut close: Vec<(u32, u32)> = near
        .into_iter()
        .filter_map(|(st, l)| {
            let (e, ls) = (&b.stations[st as usize], &local.stations[(l - n_there) as usize]);
            (e.pos.dist_m(&ls.pos) <= RAIL_PLACE_M && !overrides.differ.contains(&(ls.id.clone(), e.gtfs_id.clone()))).then_some((st, l - n_there))
        })
        .collect();
    let (mut n_st, mut n_l): (FxHashMap<u32, u32>, FxHashMap<u32, u32>) = Default::default();
    for &(st, l) in &close {
        *n_st.entry(st).or_default() += 1;
        *n_l.entry(l).or_default() += 1;
    }
    close.sort_unstable();
    let mut made = 0;
    for (st, l) in close {
        if n_st[&st] == 1 && n_l[&l] == 1 {
            let y = words(&b.stations[st as usize].name);
            if words(&local.stations[l as usize].name).iter().any(|w| w.len() >= 4 && y.contains(w)) {
                target[l as usize] = Some((st, How::Name));
                made += 1;
            }
        }
    }
    made
}

#[allow(clippy::too_many_arguments)]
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
    let mut votes: FxHashMap<(u32, u32), u32> = FxHashMap::default();
    for p in pairs {
        let (fa, fb) = (&feeds[p.a.feed as usize], &feeds[p.b.feed as usize]);
        let (sa, sb) = (fa.stations(p.a.row), fb.stations(p.b.row));
        let ((ra, a0), (rb, b0)) = (fa.times(p.a.row), fb.times(p.b.row));
        let shift = p.k as i32 * 86_400;
        for &(i, j) in &p.m {
            if sb[j as usize] >= n_there && sa[i as usize] < n_there {
                *votes.entry((sa[i as usize], sb[j as usize] - n_there)).or_default() += 1;
            }
        }
        let (first, last) = (p.m[0], p.m[p.m.len() - 1]);
        let gaps = std::iter::once(((0, first.0 as usize), (0, first.1 as usize)))
            .chain(p.m.windows(2).map(|w| ((w[0].0 as usize + 1, w[1].0 as usize), (w[0].1 as usize + 1, w[1].1 as usize))))
            .chain(std::iter::once(((last.0 as usize + 1, sa.len()), (last.1 as usize + 1, sb.len()))));
        for ((i0, i1), (j0, j1)) in gaps {
            for j in (j0..j1).filter(|&j| sb[j] >= n_there) {
                for i in (i0..i1).filter(|&i| sa[i] < n_there) {
                    let d_arr = (b0 + rb[2 * j]) - (a0 + ra[2 * i]) - shift;
                    let d_dep = (b0 + rb[2 * j + 1]) - (a0 + ra[2 * i + 1]) - shift;
                    if d_arr.abs().min(d_dep.abs()) <= CALLS_TOL {
                        *votes.entry((sa[i], sb[j] - n_there)).or_default() += 1;
                    }
                }
            }
        }
    }
    let mut found = Vec::new();
    for (&(st, l), &n) in &votes {
        let (e, ls) = (&b.stations[st as usize], &local.stations[l as usize]);
        if target[l as usize].is_some() || e.pos.is_none() || ls.pos.is_none() || own.keys_differ(b, ls, st) || overrides.differ.contains(&(ls.id.clone(), e.gtfs_id.clone())) {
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
        if target[l as usize].is_none() && taken.insert(st) {
            target[l as usize] = Some((st, How::Calls));
            made += 1;
        }
    }
    made
}

pub(crate) fn place(b: &mut Builder, places: &mut Places, f: FeedIdx, owns: &[Vec<[u8; 2]>], local: Local, target: &[Option<(u32, How)>]) -> (Vec<u32>, Vec<u32>) {
    let (first_station, first_stop) = (b.stations.len(), b.stops.len());
    let (mut how, mut station_of_local, mut with_tracks) = ([0u64; 4], Vec::with_capacity(local.stations.len()), Vec::new());
    let owner = |feed: FeedIdx, c: [u8; 2]| c[0] != 0 && owns[feed as usize].contains(&c);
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
                let (s, theirs) = (st as usize, b.station_feed[st as usize]);
                let other_id = if owner(f, ls.country) && !owner(theirs, ls.country) {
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
                    (old, theirs)
                } else {
                    if b.station_keys[s].0.is_empty() && !ls.key.is_empty() {
                        b.station_keys[s] = (ls.key.clone(), ls.country);
                    }
                    b.add_name(st, f, NAME_OTHER_FEED, &ls.name);
                    b.add_name(st, f, NAME_OTHER_FEED, &ls.written);
                    b.set_town(st, &ls.town, false);
                    (ls.id.clone(), f)
                };
                if other_id.0 != b.stations[s].gtfs_id {
                    b.strings.push(other_id.0.clone());
                    b.station_aliases.push(StationAlias { id: b.strings.len() as u32 - 1, station: st, feed: other_id.1, pad: [0; 3] });
                    places.by_id.entry(other_id.0).or_insert(st);
                }
                places.by_id.entry(b.stations[s].gtfs_id.clone()).or_insert(st);
                if !b.station_keys[s].0.is_empty() {
                    places.by_key.entry(b.station_keys[s].0.clone()).or_insert(st);
                }
            }
        }
    }
    let mut stop_of_local = Vec::with_capacity(local.stops.len());
    for ls in local.stops {
        let station = station_of_local[ls.station as usize];
        match places.stop_by_id.get(&ls.stop.gtfs_id) {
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
            ("Freiburg(Breisgau) Hbf", "Freiburg (Breisgau) Hbf"), ("Wien Hauptbahnhof", "Wien Hbf"),
            ("Basel Badischer Bahnhof", "Basel Bad Bf"), ("Konstanz, Bahnhof", "Konstanz Bahnhof"),
            ("St. Gallen", "Sankt Gallen"), ("Lörrach, Baslerstrasse", "Lörrach Baslerstraße"), ("ZÜRICH HB", "Zürich HB"),
        ] {
            assert_eq!(name_key(a), name_key(b), "{a} / {b}");
        }
        assert_ne!(name_key("Konstanz"), name_key("Konstanz-Petershausen"));
        assert_ne!(name_key("Singen (Hohentwiel)"), name_key("Singen"));
        for (a, b) in [
            ("Feldkirch Bahnhof", "Feldkirch"),
            ("Allensbach Bahnhof", "Allensbach"),
            ("Böblingen Südbahnhof", "Böblingen Süd"),
            ("Singen-Landesgartenschau Bf", "Singen Landesgartenschau"),
        ] {
            assert_eq!(rail_name_key(a), rail_name_key(b), "{a} / {b}");
        }
        assert_ne!(rail_name_key("Wien Hbf"), rail_name_key("Wien"));
        assert_ne!(rail_name_key("Wien Hauptbahnhof"), rail_name_key("Wien"));
        assert_eq!(rail_name_key("Bahnhof"), "bf");
    }

    #[test]
    fn override_file() {
        let o = Overrides::parse("# a comment\nsame\tParent8014586\tde:08335:6554\ndiffer\ta\tb # why\n").unwrap();
        assert_eq!(o.same, [("Parent8014586".into(), "de:08335:6554".into())]);
        assert!(o.differ.contains(&("b".into(), "a".into())));
        assert!(Overrides::parse("same\tonly-one\n").is_err());
        Overrides::checked_in();
    }
}
