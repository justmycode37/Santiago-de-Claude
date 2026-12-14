//! Query side: `search`, `resolve`, `reverse`.
//!
//! A query is split into canonical tokens. Every token becomes a [`Spec`]: a
//! few ranges of vocabulary ids (its prefix range, alias words, and — in the
//! typo fallback — words one edit away). A document matches when every token
//! matches one of its name, alternative-name or locality tokens.
//!
//! Candidates come from the rarest token's posting lists and are verified and
//! scored against the document's forward list. Because documents are numbered
//! by prominence, "too many candidates" is cut by taking the smallest ids
//! (or the precomputed top list of a frequent prefix); with a position, a ring
//! search over the document grid adds what is close by.
//!
//! A query that contains a house number is additionally read as
//! *street + number*: the remaining tokens select streets, the number selects
//! houses inside them.

use crate::cats::{CLASS_NATURE, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR};
use crate::country;
use crate::text::{self, Toks};
use crate::*;
use kante_core::LocalFrame;
use std::cell::RefCell;
use std::cmp::Ordering;

const MAX_Q: usize = 8;
/// Treat stations on both sides of a border as local. Do not transfer
/// the popularity of a local bus stop to a rail hub in a distant namesake.
const LOCAL_M: f32 = 25_000.;
const Q_FUZZY: u8 = 1;
const Q_PREFIX: u8 = 2;
/// A synonym of the typed word ("genf" for "Genève"): as good as exact for
/// deciding what kind of match this is, a touch below it in score.
const Q_ALIAS: u8 = 3;
const Q_EXACT: u8 = 4;

/// Most candidates verified for one multi-token query.
const BUDGET: usize = 12_000;
/// Documents looked at around the user's position.
const LOCAL_BUDGET: i32 = 8_000;

// ---- scoring (same scale as document prominence, 0..=127) ------------------
/// The query is the whole name.
const B_FULL: f32 = 60.0;
/// The query is the whole name plus (part of) its locality: "bundesgasse bern".
const B_FULL_LOC: f32 = 52.0;
/// The query is the stop's own name: "bundesplatz" for "Bern, Bundesplatz".
const B_SUB_FULL: f32 = 50.0;
/// The query is the beginning of the name.
const B_PREFIX: f32 = 40.0;
const B_SUB_PREFIX: f32 = 32.0;
/// All words of the name are typed, in another order.
const B_ALL_COVERED: f32 = 36.0;
/// All typed words are in the name.
const B_IN_NAME: f32 = 25.0;
/// A town is rarely where one wants to go — its stations are. An exact
/// locality name therefore sits among the station names that start with it.
const P_LOCALITY_FULL: f32 = 12.0;
/// The words typed start the name, the rest is its locality: "verkehrshaus luzern".
const B_PREFIX_LOC: f32 = 30.0;
/// The category was typed: "apotheke", "bahnhof" for a rail station.
const B_KEYWORD: f32 = 34.0;
/// Words of another name of the thing (other language, short name). How much
/// of that name was typed is unknown, so this stays below a real name match.
const B_ALT_EXACT: f32 = 24.0;
const B_ALT: f32 = 16.0;
/// Two typed words had to share one word of the name ("bern b" on "Bern").
const P_SHARED: f32 = 6.0;
const B_NAME_AND_ALT: f32 = 30.0;
/// The whole name plus a category word: "bern bahnhof" for the station "Bern".
const B_FULL_ALT: f32 = 46.0;
const B_NAME_AND_LOC: f32 = 12.0;
/// A category word plus a locality: "apotheke bern".
const B_ALT_AND_LOC: f32 = 12.0;
const P_ALIAS: f32 = 3.0;
/// Only the locality matched ("bern" finding a street in Bern).
const B_LOC_ONLY: f32 = -25.0;
const P_UNCOVERED: f32 = 1.5;
const P_MID_PREFIX: f32 = 3.0;
const P_FUZZY: f32 = 12.0;
const B_LAST_EXACT: f32 = 4.0;
const PROX_MAX: f32 = 45.0;
const PROX_HALF_M: f32 = 2_000.0;
const B_HOUSE: f32 = 45.0;
const B_HOUSE_PARTIAL: f32 = 28.0;
const B_HOUSE_PREFIX: f32 = 12.0;
/// A word matched only the municipality or canton of the locality ("sg" in "wil sg").
const P_REGION: f32 = 10.0;
/// The query read without some of its words (`relax`): a word that only says where or what kind ("in",
/// "Schweiz", "PLZ"), one that matches nothing at all, any other word (more for a rarer one).
const P_FILLER: f32 = 3.0;
const P_NO_MATCH: f32 = 6.0;
const P_DROP: f32 = 10.0;
const P_DROP_RANK: f32 = 15.0;
/// A country named among the words ("steg liechtenstein"): a result outside it ranks as if far away.
const P_OTHER_COUNTRY: f32 = 40.0;
/// A town (city, town, village: not a hamlet or a quarter) whose whole name is the query ranks above every result
/// that matches only part of its name, however near ([`lift_towns`]).
const FULL_NAME: u8 = 1;
const FULL_TOWN: u8 = 2;
/// The query is the town part of a stop's name ("Bern" of "Bern, Bahnhof"): one of the town's stops, which rank
/// among its name as before (a town is rarely where one wants to go: its stations are).
const TOWN_STOP: u8 = 3;
/// The same, for a stop whose name after the town only says it is the station ("Lörrach Hbf", "Bern, Bahnhof"):
/// the town's main station, which comes before the town's other stops however near those are ([`lift_main_stations`]).
const MAIN_STATION: u8 = 4;
/// A complete street name qualified by its own town or postcode, as
/// opposed to a prefix, a state, or a match after dropping the town.
const FULL_ADDRESS: u8 = 5;
/// The words of such a name: a town's station, in the languages of the timetable's names.
const STATION_WORDS: &[&[u8]] = &[b"hb", b"hbf", b"hauptbahnhof", b"bahnhof", b"bhf", b"bf", b"gare", b"stazione", b"sbb", b"cff", b"ffs", b"station"];

#[derive(Clone, Copy)]
struct Rng {
    lo: u32,
    hi: u32,
    q: u8,
}

/// What one query token may match.
#[derive(Default)]
struct Spec {
    ranges: Vec<Rng>,
    /// Vocabulary id spelled exactly like the token, if any.
    exact: u32,
    /// The token the user is still typing.
    last: bool,
    /// `ranges[0]` is the plain prefix range of the token.
    pure: bool,
    /// Typed length in bytes.
    len: usize,
}

impl Spec {
    #[inline]
    fn quality(&self, id: u32) -> u8 {
        if id == self.exact {
            return Q_EXACT;
        }
        let mut best = 0;
        for r in &self.ranges {
            if id >= r.lo && id < r.hi && r.q > best {
                best = r.q;
            }
        }
        best
    }
}

/// Each region widens independently. A spelling correction can still
/// match the entire query. Dropping words is a weaker reading.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Reading {
    Weak,
    Partial,
    WithPlace,
    Complete,
    Platform,
    Address,
}

/// Compared in declaration order. A named destination can override the
/// map centre. Among equally complete answers, prefer its local namesake.
#[derive(PartialEq, Eq, PartialOrd, Ord)]
struct Priority {
    named_country: bool,
    specific: bool,
    local_or_named: bool,
    reading: Reading,
    named_place: bool,
    numbered: bool,
    local: bool,
}

#[derive(Clone, Copy)]
struct Res {
    part: u16,
    score: f32,
    id: u32,
    house: bool,
    /// Only the locality matched (or a minor word of the name besides it, "la" of "Val la Bova"): not a reason to
    /// stop looking further (typos, `relax`).
    weak: bool,
    /// The query is the whole name, word for word: [`FULL_NAME`], [`FULL_TOWN`] for a town's; else 0.
    full: u8,
}

/// An exact town name before what matches only part of a name: "Eschen" (typed in full) is the village of Eschen
/// before the Eschenberg and Eschenz nearer the map, as it was with Photon. Other whole names (the station "Steg")
/// and the town's own stops ("Eschen, Dorfplatz") keep their place; the towns keep their order among themselves.
fn lift_towns(res: &mut [Res]) {
    let floor = res.iter().filter(|r| !r.weak && r.full == 0).map(|r| r.score).fold(f32::NEG_INFINITY, f32::max);
    if !floor.is_finite() {
        return;
    }
    for r in res.iter_mut().filter(|r| r.full == FULL_TOWN) {
        r.score = r.score.max(floor + 0.5 + r.score * 1e-3);
    }
}

/// "Lörrach": Lörrach Hbf before Lörrach-Stetten nearer the map. The main station of the town typed goes just above
/// the best of the town's other stops; nothing else moves.
fn lift_main_stations(index: &SearchIndex, res: &mut [Res]) {
    let Some(stop) = res.iter().filter(|r| r.full == TOWN_STOP)
        .max_by(|a, b| a.score.total_cmp(&b.score)) else { return; };
    let centre = index.position(stop);
    let floor = stop.score;
    for r in res.iter_mut().filter(|r| r.full == MAIN_STATION) {
        if centre.dist_m(&index.position(r)) <= LOCAL_M {
            r.score = r.score.max(floor + 0.5 + r.score * 1e-3);
        }
    }
}

#[derive(Default)]
struct Scratch {
    toks: Toks,
    specs: Vec<(u16, Vec<Spec>)>,
    cand: Vec<u32>,
    res: Vec<Res>,
    streets: Vec<Res>,
    tmp: Vec<u32>,
}

thread_local! {
    static SCRATCH: RefCell<Scratch> = RefCell::new(Scratch::default());
}

/// The user's position, and metres around it.
#[derive(Clone, Copy)]
struct Near(LocalFrame);

impl Near {
    fn new(p: LatLon) -> Near {
        Near(LocalFrame::new(p))
    }
    #[inline]
    fn dist(&self, lat: i32, lon: i32) -> f32 {
        // (64-bit differences: stray coordinates do not overflow)
        let (dx, dy) = self.0.xy32(LatLon { lat, lon });
        (dx * dx + dy * dy).sqrt()
    }
    #[inline]
    fn boost(&self, lat: i32, lon: i32) -> f32 {
        let d = self.dist(lat, lon);
        let r = d / PROX_HALF_M;
        PROX_MAX / (1.0 + r * r) + 5.0 / (1.0 + d / 20_000.0)
    }
}

fn bsearch(mut lo: usize, mut hi: usize, pred: impl Fn(usize) -> bool) -> usize {
    while lo < hi {
        let mid = (lo + hi) / 2;
        if pred(mid) {
            lo = mid + 1;
        } else {
            hi = mid;
        }
    }
    lo
}

/// Select the same most prominent documents as a full selection over the
/// concatenated postings. Discarded ids cannot enter the top k later, so
/// at most two batches are resident even for the commonest locality words.
fn top_postings(v: &mut Vec<u32>, at: usize, k: usize, ids: impl Iterator<Item = u32>) -> bool {
    let mut truncated = false;
    for id in ids {
        v.push(id);
        if v.len() == at + 2 * k {
            v[at..].select_nth_unstable(k);
            v.truncate(at + k);
            truncated = true;
        }
    }
    if v.len() <= at + k {
        return truncated;
    }
    v[at..].select_nth_unstable(k);
    v.truncate(at + k);
    true
}

fn category_match(toks: &Toks, label: &str) -> bool {
    let mut words = label.split_ascii_whitespace();
    for t in toks.iter() {
        let Some(word) = words.next() else { return false; };
        if word.eq_ignore_ascii_case(t) { continue; }
        if t.len() < 5 || t.len().abs_diff(word.len()) > 1 || !text::within1(t.as_bytes(), word.to_ascii_lowercase().as_bytes(), false) {
            return false;
        }
    }
    words.next().is_none()
}

impl SearchIndex {
    /// Type-ahead search. The last word is a prefix, every word must match,
    /// word order does not matter. `near` favours what is close without
    /// hiding an exact name match elsewhere.
    pub fn search(&self, query: &str, near: Option<LatLon>, limit: usize) -> Vec<Hit> {
        self.search_within(query, near, None, limit)
    }

    /// [`Self::search`], only what lies inside `within` (when given): the box is applied to every match before the
    /// best are taken, so a match inside it is not crowded out by better ones elsewhere.
    pub fn search_within(&self, query: &str, near: Option<LatLon>, within: Option<BBox>, limit: usize) -> Vec<Hit> {
        if limit == 0 || self.indexes().all(|ix| ix.kind.is_empty()) {
            return Vec::new();
        }
        SCRATCH.with(|s| match s.try_borrow_mut() {
            Ok(mut sc) => self.search_in(&mut sc, query, near, within.as_ref(), limit),
            Err(_) => self.search_in(&mut Scratch::default(), query, near, within.as_ref(), limit),
        })
    }

    fn search_in(&self, sc: &mut Scratch, query: &str, near: Option<LatLon>, within: Option<&BBox>, limit: usize) -> Vec<Hit> {
        let Scratch { toks, specs, cand, res, streets, tmp } = sc;
        toks.clear();
        if query.contains(['/', '-', '–']) {
            text::tokenize_address_query(query, toks);
        } else {
            text::tokenize_query(query, toks);
        }
        let n = toks.len().min(MAX_Q);
        if n == 0 {
            return Vec::new();
        }
        let near = near.filter(|p| !p.is_none()).map(Near::new);
        res.clear();
        // A country named among other words says where ("steg liechtenstein", "bern schweiz"): the query is read as
        // typed (a name with the word in it: "Kunstmuseum Liechtenstein", "Hotel Schweiz"; not relaxed: the second
        // reading is that), and without it, what is outside that country ranked as if far away.
        let last = |i: usize| i + 1 == toks.len();
        let country = if n >= 2 { (0..n).find_map(|i| country::named(toks.get(i), last(i))) } else { None };
        match country {
            None => self.read(toks, specs, near.as_ref(), within, None, cand, streets, tmp, true, res),
            Some(c) => {
                self.read(toks, specs, near.as_ref(), within, None, cand, streets, tmp, false, res);
                let mut rest = Toks::default();
                for i in 0..n {
                    if country::named(toks.get(i), last(i)).is_none() {
                        rest.push(toks.get(i));
                    }
                }
                if rest.len() > 0 {
                    let mut more = Vec::new();
                    self.read(&rest, specs, near.as_ref(), within, Some(c), cand, streets, tmp, true, &mut more);
                    for r in &mut more {
                        r.score -= match self.country_of(r) {
                            Some(found) if found == c => P_FILLER,
                            Some(_) => P_OTHER_COUNTRY,
                            None => P_OTHER_COUNTRY * 0.5,
                        };
                    }
                    // Do not add a partial name from another country
                    // just because a term also matched its locality.
                    if more.iter().any(|r| self.country_of(r) == Some(c)) {
                        res.retain(|r| r.full != 0 || self.country_of(r) == Some(c));
                    }
                    // the whole name typed, the country's name in it ("Hotel Schweiz"), still comes first
                    let floor = more.iter().filter(|r| !r.weak).map(|r| r.score).fold(f32::NEG_INFINITY, f32::max);
                    for r in res.iter_mut().filter(|r| r.full != 0 && floor.is_finite()) {
                        r.score = r.score.max(floor + 0.5 + r.score * 1e-3);
                    }
                    res.extend(more);
                }
            }
        }

        // A transposition can accidentally create an umlaut digraph
        // ("Prtaerbrücke"). Try the uncollapsed spelling only after a miss.
        if res.is_empty() && n == 1 {
            let raw = kante_core::text::normalize(query);
            if raw != toks.get(0) && !raw.contains(' ') && !raw.is_empty() {
                toks.clear();
                toks.push(&raw);
                self.read(toks, specs, near.as_ref(), within, None, cand, streets, tmp, false, res);
            }
        }
        // A category typed without a centre has no proximity signal.
        // Prefer a member of that category to an attraction whose name
        // happens to contain it (a pharmacy versus a pharmacy museum).
        if near.is_none() {
            for r in res.iter_mut().filter(|r| !r.house) {
                let ix = self.part(r.part);
                let i = r.id as usize;
                if ix.kind[i] == KIND_POI && ix.cats.get((ix.cat[i] & 0xfff) as usize)
                    .is_some_and(|label| category_match(toks, label)) {
                    r.score += 10.;
                }
            }
        }

        // Best `limit`, without sorting everything.
        let want = (limit * 2 + 8).min(res.len());
        let by_score = |a: &Res, b: &Res| (b.full == FULL_ADDRESS).cmp(&(a.full == FULL_ADDRESS))
            .then_with(|| b.score.total_cmp(&a.score)).then(a.house.cmp(&b.house)).then_with(|| {
            // Within a part document ids already order by prominence,
            // kind and source order. Compare those same keys across
            // parts, then by source order and position, independent of load order.
            let key = |r: &Res| {
                let ix = self.part(r.part);
                let i = r.id as usize;
                (std::cmp::Reverse(ix.stat[i]), ix.kind[i])
            };
            let order = if a.house { std::cmp::Ordering::Equal } else { key(a).cmp(&key(b)) };
            order.then(a.id.cmp(&b.id)).then_with(|| {
                let p = self.position(a);
                let q = self.position(b);
                (p.lat, p.lon).cmp(&(q.lat, q.lon))
            })
        });
        if res.len() > want {
            res.select_nth_unstable_by(want, by_score);
            res.truncate(want);
        }
        res.sort_unstable_by(by_score);
        res.dedup_by(|b, a| a.part == b.part && a.house == b.house && a.id == b.id);
        let mut hits: Vec<Hit> = Vec::with_capacity(limit);
        for r in res.iter() {
            let ix = self.part(r.part);
            let h = if r.house { ix.house_hit(r.id, r.score) } else { ix.doc_hit(r.id, r.score) };
            // The same thing mapped twice (a node and its building) shows once.
            if hits.iter().any(|o| o.kind == h.kind && o.name == h.name && o.detail == h.detail && o.pos.dist_m(&h.pos) < 200.0) {
                continue;
            }
            hits.push(h);
            if hits.len() == limit {
                break;
            }
        }
        hits
    }

    /// The results for the words `toks` into `res` (empty): as typed, then with typos allowed when that finds next to
    /// nothing, then (`relax`) without the words that stop it from matching.
    #[allow(clippy::too_many_arguments)]
    fn read(&self, toks: &Toks, specs: &mut Vec<(u16, Vec<Spec>)>, near: Option<&Near>, within: Option<&BBox>, country: Option<Country>, cand: &mut Vec<u32>, streets: &mut Vec<Res>, tmp: &mut Vec<u32>, relax: bool, res: &mut Vec<Res>) {
        let mut closest = f32::INFINITY;
        let mut groups = Vec::new();
        let mut has_place = false;
        for region in self.regions(within) {
            let distance = near.map_or(0., |n| region.distance(self, n.0.origin));
            closest = closest.min(distance);
            let place = region.place_mask(self, toks, toks.len().min(MAX_Q));
            has_place |= place != 0;
            let mut hits = Vec::new();
            let stage = self.read_region(toks, specs, near, within, cand, streets, tmp, relax, &mut hits, region.parts, place);
            if !hits.is_empty() {
                let named = country.is_some_and(|c| hits.iter().any(|r| !r.weak && self.country_of(r) == Some(c)));
                let anchored = stage == Reading::WithPlace || (stage >= Reading::Complete && place != 0);
                groups.push((distance, stage, named, anchored, hits));
            }
        }

        // Follow a cross-border stop to the same site in another feed,
        // even if the user is typing a prefix from farther away.
        let mut centres = Vec::new();
        if near.is_some() && groups.len() > 1 {
            for (distance, stage, _, _, hits) in &groups {
                if *distance <= closest + 100. && *stage >= Reading::Complete {
                    if let Some(r) = hits.iter().filter(|r| !r.house && !r.weak)
                        .max_by(|a, b| a.score.total_cmp(&b.score)) {
                        if self.part(r.part).kind[r.id as usize] == KIND_STATION {
                            centres.push(self.position(r));
                        }
                    }
                }
            }
        }
        let nearby_place = groups.iter().any(|(d, _, _, place, _)| *place && *d <= closest + 100.);
        let mut best = None;
        for (distance, stage, named, anchored, mut hits) in groups {
            // A nearby map supplies wider completions. Admit matches
            // across its edge and widen beyond it for a named destination
            // or if no local reading works.
            let home = distance <= closest + 100.;
            let mut local = home;
            if !home && !named {
                if has_place && stage == Reading::Partial {
                    continue;
                }
                if let Some(n) = near {
                    let close = |r: &Res| self.distance(r, n) <= LOCAL_M ||
                        (!r.house && self.part(r.part).kind[r.id as usize] == KIND_STATION
                            && centres.iter().any(|c| c.dist_m(&self.position(r)) < 750.));
                    if hits.iter().any(|r| !r.weak && close(r)) {
                        if !anchored || (nearby_place && stage <= Reading::Complete) {
                            hits.retain(close);
                        }
                        local = true;
                    }
                }
            }
            let rank = Priority {
                named_country: named,
                specific: stage >= Reading::Platform,
                local_or_named: anchored || local,
                reading: stage,
                named_place: anchored,
                numbered: stage == Reading::WithPlace && hits.iter().any(|r| r.house),
                local,
            };
            if best.as_ref().is_some_and(|b| rank < *b) {
                continue;
            }
            if best.as_ref() != Some(&rank) {
                res.clear();
                best = Some(rank);
            }
            res.append(&mut hits);
        }
        self.prefer_rail(res, near);
    }

    fn country_of(&self, r: &Res) -> Option<Country> {
        let ix = self.part(r.part);
        let i = r.id as usize;
        let station = (!r.house && ix.kind[i] == KIND_STATION).then(|| (ix.cat[i], &ix.st_ids[ix.ext[i] as usize]));
        country::region(ix.country, station, self.position(r))
    }

    fn distance(&self, r: &Res, near: &Near) -> f32 {
        let p = self.position(r);
        near.dist(p.lat, p.lon)
    }

    fn position(&self, r: &Res) -> LatLon {
        let ix = self.part(r.part);
        let i = r.id as usize;
        if r.house { LatLon { lat: ix.h_lat[i], lon: ix.h_lon[i] } } else { ix.doc_pos(i) }
    }

    // Where a town name denotes a rail hub, keep a nearby bus platform
    // or a prominent attraction from displacing that hub. Resolve
    // namesakes by the same scores as other station matches.
    fn prefer_rail(&self, res: &mut [Res], near: Option<&Near>) {
        let mut rail = f32::NEG_INFINITY;
        let mut floor = f32::NEG_INFINITY;
        let eligible = |r: &Res| {
            if r.house || !matches!(r.full, FULL_NAME | MAIN_STATION) {
                return false;
            }
            let ix = self.part(r.part);
            let j = r.id as usize;
            ix.kind[j] == KIND_STATION && ix.cat[j] & RAIL != 0
                && near.is_none_or(|n| n.dist(ix.lat[j], ix.lon[j]) <= LOCAL_M)
        };
        for r in res.iter() {
            floor = floor.max(r.score);
            if eligible(r) {
                rail = rail.max(r.score);
            }
        }
        if rail.is_finite() && res.iter().any(|r| r.score == floor && !eligible(r)) {
            for r in res.iter_mut().filter(|r| r.score == rail && eligible(r)) {
                r.score = floor + 0.5;
            }
        }
    }

    // Strongest reading in this region: explicit platform, whole query,
    // spelling correction, dropped words, or locality-only.
    #[allow(clippy::too_many_arguments)]
    fn read_region(&self, toks: &Toks, specs: &mut Vec<(u16, Vec<Spec>)>, near: Option<&Near>, within: Option<&BBox>, cand: &mut Vec<u32>, streets: &mut Vec<Res>, tmp: &mut Vec<u32>, relax: bool, res: &mut Vec<Res>, parts: Vec<u16>, place: u8) -> Reading {
        let n = toks.len().min(MAX_Q);
        specs.resize_with(parts.len(), Default::default);
        for (id, (part, local)) in parts.into_iter().zip(specs.iter_mut()) {
            *part = id;
            let ix = self.part(id);
            local.resize_with(n, Spec::default);
            for (i, spec) in local.iter_mut().enumerate() {
                ix.make_spec(toks.get(i), i + 1 == n, spec);
            }
        }
        let all: Vec<u8> = (0..n as u8).collect();
        // A platform number belongs to the stop, even if the timetable
        // joins the individual platforms into one station. Try the whole
        // station first. "Bahnhof 1" can also be a street address so keep
        // that reading too. A literal platform label need not search streets.
        if n >= 3
            && toks.get(n - 1).len() <= 3 && toks.get(n - 1).bytes().all(|b| b.is_ascii_digit()) {
            let prior = toks.get(n - 2);
            let explicit = matches!(prior, "gleis" | "gl" | "bahnsteig" | "steig" | "platform" | "voie" | "binario" | "quai");
            if explicit || matches!(prior, "bahnhof" | "hbf" | "bf" | "bhf" | "zob") {
                let mut end = if explicit { n - 2 } else { n - 1 };
                while explicit && end > 1 && matches!(toks.get(end - 1), "train" | "station" | "bus" | "stop") {
                    end -= 1;
                }
                for (id, local) in specs.iter() {
                    let ix = self.part(*id);
                    if ix.n_stations != 0 {
                        let start = res.len();
                        ix.run(local, &all[..end], false, near, cand, res);
                        for r in &mut res[start..] {
                            r.part = *id;
                        }
                    }
                }
                // A combined in-memory index can also return a matching
                // street or POI. Only stations can own a platform.
                res.retain(|r| !r.house && matches!(r.full, FULL_NAME | MAIN_STATION)
                    && self.part(r.part).kind[r.id as usize] == KIND_STATION
                    && within.is_none_or(|b| b.contains(&self.position(r))));
                if explicit && !res.is_empty() {
                    lift_main_stations(self, res);
                    return Reading::Platform;
                }
            }
        }
        self.run_parts(toks, specs, &all, near, cand, streets, res);
        let strong = |res: &[Res]| res.iter().filter(|r| !r.weak).count();
        if let Some(b) = within {
            res.retain(|r| b.contains(&self.position(r)));
        }
        if strong(res) < 3 {
            let empty: Vec<_> = (0..n).map(|i| specs.iter().all(|(_, local)| local[i].ranges.is_empty())).collect();
            let any_empty = empty.contains(&true);
            let mut changed = false;
            for (i, &missing) in empty.iter().enumerate() {
                let t = toks.get(i);
                if t.len() < 5 || t.as_bytes()[0].is_ascii_digit() || (any_empty && !missing) {
                    continue;
                }
                for (id, local) in specs.iter_mut() {
                    let ix = self.part(*id);
                    if let Some(spec) = local.get_mut(i) {
                        changed |= ix.add_fuzzy(t, i + 1 == n, spec, tmp);
                    }
                }
            }
            if changed {
                self.run_parts(toks, specs, &all, near, cand, streets, res);
            }
        }
        if let Some(b) = within {
            res.retain(|r| b.contains(&self.position(r)));
        }
        let complete = strong(res);
        let retained = relax && complete < 3 && n >= 2
            && self.relax(toks, specs, near, within, cand, streets, res, place);
        lift_main_stations(self, res);
        lift_towns(res);
        if res.iter().any(|r| r.full == FULL_ADDRESS) {
            Reading::Address
        } else if complete > 0 {
            Reading::Complete
        } else if retained {
            Reading::WithPlace
        } else if strong(res) > 0 {
            Reading::Partial
        } else {
            Reading::Weak
        }
    }

    /// Every reading of the query: all words as text, and each number as a house number.
    #[allow(clippy::too_many_arguments)]
    fn run_parts(&self, toks: &Toks, specs: &[(u16, Vec<Spec>)], keep: &[u8], near: Option<&Near>, cand: &mut Vec<u32>, streets: &mut Vec<Res>, res: &mut Vec<Res>) {
        for (id, local) in specs {
            let ix = self.part(*id);
            let at = res.len();
            if !local.is_empty() {
                ix.run_kept(toks, local, keep, near, cand, streets, res);
            }
            for r in &mut res[at..] {
                r.part = *id;
            }
        }
    }

    /// Run one reading in this part.
    #[allow(clippy::too_many_arguments)]
    fn run_kept(&self, toks: &Toks, specs: &[Spec], keep: &[u8], near: Option<&Near>, cand: &mut Vec<u32>, streets: &mut Vec<Res>, res: &mut Vec<Res>) {
        let n = keep.len();
        self.run(specs, keep, false, near, cand, res);
        if n < 2 {
            return;
        }
        let mut sel = [0u8; MAX_Q];
        let mut tried = 0;
        for k in (0..n).rev() {
            let tk = keep[k] as usize;
            if !text::is_house_number(toks.get(tk)) {
                continue;
            }
            let mut m = 0;
            for &i in keep.iter().filter(|&&i| i as usize != tk) {
                sel[m] = i;
                m += 1;
            }
            streets.clear();
            self.run(specs, &sel[..m], true, near, cand, streets);
            // still being typed only when it is the query's last word (not the last one left by `relax`)
            self.houses(toks.get(tk), tk + 1 == specs.len(), near, streets, res);
            tried += 1;
            if tried == 3 {
                break;
            }
        }
    }

    /// The query without the words that keep it from matching, for when all of them found fewer than three
    /// results ("goldgasse 13 in balsthal", "plz 3011", "mörlialp talstation"): first without the words that only
    /// say where or what kind (`text::is_filler`) and those that match nothing at all, then without any one more
    /// word, then any two. Of the others, the more common a word, the less it said: leaving it out costs least
    /// ("talstation" before "mörlialp"). Each step ranks below everything found before it.
    #[allow(clippy::too_many_arguments)]
    fn relax(&self, toks: &Toks, specs: &[(u16, Vec<Spec>)], near: Option<&Near>, within: Option<&BBox>, cand: &mut Vec<u32>, streets: &mut Vec<Res>, res: &mut Vec<Res>, place: u8) -> bool {
        let n = toks.len().min(MAX_Q);
        let mut base: Vec<(usize, u8)> = Vec::with_capacity(n);
        // A trailing transport type describes what is sought at the
        // named place. Dropping the name instead loses the destination.
        let suffix = if n > 3 && toks.get(n - 1) == "station" && matches!(
            (toks.get(n - 3), toks.get(n - 2)), ("main", "train") | ("cable", "car")
        ) { 3 } else if n > 2 && toks.get(n - 2) == "train" && toks.get(n - 1) == "station" { 2 } else { 0 };
        let mut base_cost = 0.0;
        for i in 0..n {
            let count = specs.iter().map(|(id, local)| {
                let ix = self.part(*id);
                let (nn, l) = ix.counts(&local[i]);
                nn + l
            }).sum::<usize>();
            let t = toks.get(i);
            // (a house number has no postings of its own: it is looked for in the streets the other words find)
            if i >= n - suffix {
                base_cost += P_FILLER;
            } else if count == 0 && !text::is_house_number(t) {
                base_cost += P_NO_MATCH;
            } else if text::is_filler(t) {
                base_cost += P_FILLER;
            } else {
                base.push((count, i as u8));
            }
        }
        // the cost of leaving out each word: least for the most common
        let mut cost = [0f32; MAX_Q];
        let mut by_count: Vec<(usize, u8)> = base.clone();
        by_count.sort_by_key(|&(c, i)| (std::cmp::Reverse(c), i));
        for (r, &(_, i)) in by_count.iter().enumerate() {
            cost[i as usize] = P_DROP + P_DROP_RANK * r as f32;
        }
        let base: Vec<u8> = base.iter().map(|&(_, i)| i).collect();
        let mut floor = res.iter().filter(|r| !r.weak).map(|r| r.score).fold(f32::INFINITY, f32::min);
        let mut found = res.iter().filter(|r| !r.weak).count();
        // A recognised town or postcode is stronger evidence than a
        // generic word left after dropping it ("Lausanne main station").
        let mut kept_place = false;
        // one step: its readings, ranked below what was found before
        let mut step = |readings: &[(Vec<u8>, f32)], res: &mut Vec<Res>, floor: &mut f32| {
            let at = res.len();
            for (keep, penalty) in readings {
                // Articles left after dropping the name ("in der Nähe")
                // cannot identify a destination on their own.
                if base.len() < n && keep.iter().all(|&i| text::is_minor(toks.get(i as usize))) {
                    continue;
                }
                let a = res.len();
                self.run_parts(toks, specs, keep, near, cand, streets, res);
                if let Some(b) = within {
                    res.extract_if(a.., |r| !b.contains(&self.position(r))).for_each(drop);
                }
                kept_place |= res[a..].iter().any(|r| !r.weak) && keep.iter().any(|&i| place & (1 << i) != 0);
                for r in &mut res[a..] {
                    r.score -= penalty;
                    r.full = 0;
                }
            }
            for r in &mut res[at..] {
                if floor.is_finite() {
                    r.score = r.score.min(*floor - 0.5);
                }
            }
            *floor = res[at..].iter().filter(|r| !r.weak).map(|r| r.score).fold(*floor, f32::min);
            res[at..].iter().filter(|r| !r.weak).count()
        };
        if base.len() < n && !base.is_empty() {
            found += step(&[(base.clone(), base_cost)], res, &mut floor);
        }
        if found < 3 && base.len() >= 2 {
            let one: Vec<(Vec<u8>, f32)> =
                (0..base.len()).map(|skip| (base.iter().enumerate().filter(|&(j, _)| j != skip).map(|(_, &k)| k).collect(), base_cost + cost[base[skip] as usize])).collect();
            found += step(&one, res, &mut floor);
            if found < 3 && base.len() >= 3 {
                let mut two = Vec::new();
                for a in 0..base.len() {
                    for b in a + 1..base.len() {
                        let keep = base.iter().enumerate().filter(|&(j, _)| j != a && j != b).map(|(_, &k)| k).collect();
                        two.push((keep, base_cost + cost[base[a] as usize] + cost[base[b] as usize]));
                    }
                }
                step(&two, res, &mut floor);
            }
        }
        kept_place
    }

    // -----------------------------------------------------------------------
    // Tokens → vocabulary ranges
    // -----------------------------------------------------------------------

    fn prefix_range(&self, p: &[u8]) -> (u32, u32) {
        let n = self.vocab.len();
        let lo = bsearch(0, n, |i| self.vocab.get(i) < p);
        let hi = bsearch(lo, n, |i| self.vocab.get(i).starts_with(p));
        (lo as u32, hi as u32)
    }

    pub(crate) fn vocab_find(&self, t: &[u8]) -> Option<u32> {
        let n = self.vocab.len();
        let lo = bsearch(0, n, |i| self.vocab.get(i) < t);
        (lo < n && self.vocab.get(lo) == t).then_some(lo as u32)
    }

    fn make_spec(&self, tok: &str, last: bool, spec: &mut Spec) {
        spec.ranges.clear();
        spec.exact = NONE;
        spec.last = last;
        spec.pure = false;
        spec.len = tok.len();
        let b = tok.as_bytes();
        let digit = b[0].is_ascii_digit();
        // Short words in the middle ("de", "la", "3") must match as they are.
        if last || (b.len() >= 3 && !digit) {
            let (lo, hi) = self.prefix_range(b);
            if lo < hi {
                spec.ranges.push(Rng { lo, hi, q: Q_PREFIX });
                spec.pure = true;
                if self.vocab.get(lo as usize) == b {
                    spec.exact = lo;
                }
            }
        } else if let Some(id) = self.vocab_find(b) {
            spec.ranges.push(Rng { lo: id, hi: id + 1, q: Q_EXACT });
            spec.exact = id;
        }
        if !digit && b.len() >= 2 {
            for (src, dst) in text::aliases(self.n_stations != 0) {
                let q = if src == tok {
                    Q_ALIAS
                } else if last && b.len() >= 3 && src.starts_with(tok) {
                    Q_PREFIX
                } else {
                    continue;
                };
                if let Some(id) = self.vocab_find(dst.as_bytes()) {
                    spec.ranges.push(Rng { lo: id, hi: id + 1, q });
                }
            }
        }
    }

    /// Add vocabulary words one edit away from `tok`. Returns whether any were found.
    fn add_fuzzy(&self, tok: &str, last: bool, spec: &mut Spec, tmp: &mut Vec<u32>) -> bool {
        let q = tok.as_bytes();
        let n = q.len();
        tmp.clear();
        // An edit leaves the beginning or the end of the word intact. Short
        // words: scan everything with the same first letter; long words: the
        // same first two letters, or the same ending.
        let h = if n <= 6 { 1 } else { 2 };
        let swapped = (n <= 40 && tok.contains("ss")).then(|| text::swap_ss(q));
        let (lo, hi) = self.prefix_range(&q[..h]);
        for id in lo..hi {
            let t = self.vocab.get(id as usize);
            if t.len() + 1 < n {
                continue;
            }
            if (t.len() <= n + 1 && text::within1(q, t, false)) || (last && text::within1(q, t, true))
                || swapped.as_ref().is_some_and(|v| v.iter().any(|s| t == s)) {
                tmp.push(id);
            }
        }
        if n >= 7 {
            let suf = &q[3..];
            let nv = self.vocab_rev.len();
            let mut i = bsearch(0, nv, |i| self.vocab.get(self.vocab_rev[i] as usize).iter().rev().cmp(suf.iter().rev()) == Ordering::Less);
            while i < nv {
                let id = self.vocab_rev[i];
                let t = self.vocab.get(id as usize);
                if !t.ends_with(suf) {
                    break;
                }
                if t.len() + 1 >= n && t.len() <= n + 1 && text::within1(q, t, false) {
                    tmp.push(id);
                }
                i += 1;
            }
        }
        tmp.sort_unstable();
        tmp.dedup();
        let before = spec.ranges.len();
        let mut i = 0;
        while i < tmp.len() && spec.ranges.len() < before + 48 {
            let lo = tmp[i];
            let mut hi = lo + 1;
            i += 1;
            while i < tmp.len() && tmp[i] == hi {
                hi += 1;
                i += 1;
            }
            // Skip what the token already matches properly.
            if !(lo..hi).all(|id| spec.quality(id) >= Q_PREFIX) {
                spec.ranges.push(Rng { lo, hi, q: Q_FUZZY });
            }
        }
        if spec.ranges.len() > before {
            spec.pure = spec.pure && before > 0;
            true
        } else {
            false
        }
    }

    #[inline]
    pub(crate) fn npost(&self, lo: u32, hi: u32) -> &[u32] {
        &self.npost[self.npost_off[lo as usize] as usize..self.npost_off[hi as usize] as usize]
    }

    #[inline]
    fn lpost(&self, lo: u32, hi: u32) -> &[u32] {
        &self.lpost[self.lpost_off[lo as usize] as usize..self.lpost_off[hi as usize] as usize]
    }

    fn counts(&self, spec: &Spec) -> (usize, usize) {
        let (mut n, mut l) = (0, 0);
        for r in &spec.ranges {
            n += self.npost(r.lo, r.hi).len();
            l += self.lpost(r.lo, r.hi).len();
        }
        (n, l)
    }

    fn heavy_list(&self, p: &[u8]) -> Option<&[u32]> {
        if p.len() > HEAVY_MAX_LEN {
            return None;
        }
        let n = self.heavy_keys.len();
        let i = bsearch(0, n, |i| self.heavy_keys.get(i) < p);
        (i < n && self.heavy_keys.get(i) == p).then(|| &self.heavy[self.heavy_off[i] as usize..self.heavy_off[i + 1] as usize])
    }

    // -----------------------------------------------------------------------
    // Candidates → scored documents
    // -----------------------------------------------------------------------

    /// Score every document matching the tokens `sel` of `specs` into `out`.
    fn run(&self, specs: &[Spec], sel: &[u8], streets_only: bool, near: Option<&Near>, cand: &mut Vec<u32>, out: &mut Vec<Res>) {
        let m = sel.len();
        if m == 0 {
            return;
        }
        let mut driver = 0;
        let mut driver_n = usize::MAX;
        let mut name_n = 0;
        for (i, &s) in sel.iter().enumerate() {
            let (n, l) = self.counts(&specs[s as usize]);
            if n + l == 0 {
                return;
            }
            if n + l < driver_n {
                driver_n = n + l;
                driver = i;
                name_n = n;
            }
        }
        let spec = &specs[sel[driver] as usize];
        cand.clear();
        let truncated;
        // One word alone means a name, unless it hardly exists as one ("3011").
        let name_only = m == 1 && name_n >= 200;
        let need_name = streets_only || name_only;
        let street = |d: &u32| self.kind[*d as usize] == KIND_STREET;

        if m == 1 && name_n > HEAVY_MIN && !streets_only {
            // A frequent prefix: its precomputed top list, plus the best
            // documents spelled exactly like the token.
            truncated = true;
            let mut rest = 0;
            if let Some(list) = spec.pure.then(|| self.heavy_list(self.vocab_prefix_of(spec))).flatten() {
                cand.extend_from_slice(list);
                rest = 1;
            }
            if spec.exact != NONE {
                let list = self.npost(spec.exact, spec.exact + 1);
                cand.extend(list.iter().take(HEAVY_TOP).map(|&d| d & POST_MASK));
                // Documents whose whole name is the token, further down the list.
                cand.extend(list.iter().take(40_000).skip(HEAVY_TOP).filter(|&&d| d & SOLE != 0).take(HEAVY_TOP / 2).map(|&d| d & POST_MASK));
            }
            for r in &spec.ranges[rest..] {
                let list = self.npost(r.lo, r.hi);
                if r.hi - r.lo == 1 {
                    cand.extend(list.iter().take(HEAVY_TOP).map(|&d| d & POST_MASK));
                } else {
                    let at = cand.len();
                    top_postings(cand, at, HEAVY_TOP * 4, list.iter().map(|&d| d & POST_MASK));
                }
            }
        } else {
            let ids = spec.ranges.iter().flat_map(|r| {
                let locs = if name_only { &[][..] } else { self.lpost(r.lo, r.hi) };
                self.npost(r.lo, r.hi).iter().map(|&d| d & POST_MASK).chain(locs.iter().copied())
            });
            truncated = top_postings(cand, 0, BUDGET, ids.filter(|d| !streets_only || street(d)));
        }
        cand.sort_unstable();
        cand.dedup();

        for &d in cand.iter() {
            if streets_only && self.kind[d as usize] != KIND_STREET {
                continue;
            }
            if let Some((score, weak, full)) = self.score_doc(d, specs, sel, near, need_name, streets_only) {
                out.push(Res { part: 0, score, id: d, house: false, weak, full });
            }
        }

        // The cut kept the most prominent matches; add the closest ones.
        if let (true, Some(nr)) = (truncated, near) {
            let (cx, cy) = self.dgrid.xy(nr.0.origin);
            let mut budget = LOCAL_BUDGET;
            let mut found = 0;
            for r in 0..=8i32 {
                let mut visit = |x: i32, y: i32| {
                    for &d in self.dgrid.cell(x, y) {
                        if streets_only && self.kind[d as usize] != KIND_STREET {
                            continue;
                        }
                        budget -= 1;
                        if cand.binary_search(&d).is_ok() {
                            continue;
                        }
                        if let Some((score, weak, full)) = self.score_doc(d, specs, sel, near, need_name, streets_only) {
                            out.push(Res { part: 0, score, id: d, house: false, weak, full });
                            found += 1;
                        }
                    }
                };
                if r == 0 {
                    visit(cx, cy);
                } else {
                    for dx in -r..=r {
                        visit(cx + dx, cy - r);
                        visit(cx + dx, cy + r);
                    }
                    for dy in -r + 1..r {
                        visit(cx - r, cy + dy);
                        visit(cx + r, cy + dy);
                    }
                }
                if budget <= 0 || (r >= 2 && found >= 30) {
                    break;
                }
            }
        }
    }

    /// The spelling of a pure spec's prefix (any term in its range starts with it).
    fn vocab_prefix_of(&self, spec: &Spec) -> &[u8] {
        let r = spec.ranges[0];
        let a = self.vocab.get(r.lo as usize);
        let b = self.vocab.get(r.hi as usize - 1);
        let n = a.iter().zip(b.iter()).take_while(|(x, y)| x == y).count();
        &a[..n]
    }

    /// Does document `d` match all tokens, and how well?
    fn score_doc(&self, d: u32, specs: &[Spec], sel: &[u8], near: Option<&Near>, need_name: bool, streets_only: bool) -> Option<(f32, bool, u8)> {
        let di = d as usize;
        if !self.suppressed.is_empty() && self.suppressed.binary_search(&d).is_ok() {
            return None;
        }
        let f = &self.fwd[self.fwd_off[di] as usize..self.fwd_off[di + 1] as usize];
        let n_name = f.iter().take_while(|&&e| e >> CLS_SHIFT == CLS_NAME).count();
        let n_alt = f[n_name..].iter().take_while(|&&e| e >> CLS_SHIFT == CLS_ALT).count();
        let (name, rest) = f.split_at(n_name);
        let (alt, loc) = rest.split_at(n_alt);
        let m = sel.len();

        // Give every query token its own name token where possible.
        let mut used = 0u32;
        let mut qual = [0u8; MAX_Q];
        let mut wher = [0u8; MAX_Q]; // 1 name, 2 alternative name, 3 locality
        let mut at = [0u8; MAX_Q];
        let mut shared = false;
        let mut plain_alt = false;
        let mut alt_used = 0u32;
        let mut n_region = 0usize;
        for (i, &si) in sel.iter().enumerate() {
            let sp = &specs[si as usize];
            let (mut bq, mut bj) = (0u8, 0usize);
            for (j, &e) in name.iter().enumerate() {
                if (used >> j) & 1 == 1 {
                    continue;
                }
                let q = sp.quality(e & ID_MASK);
                if q > bq {
                    bq = q;
                    bj = j;
                    if q == Q_EXACT {
                        break;
                    }
                }
            }
            // "Hbf" in the other feed's name can be exact even though
            // the owner's "Hauptbahnhof" matched it as an abbreviation.
            if m > 1 && bq > 0 && bq < Q_EXACT && sp.exact != NONE && self.kind[di] == KIND_STATION
                && alt.iter().any(|&e| e & MINOR == 0 && e & ID_MASK == sp.exact) {
                bq = 0;
            }
            if bq > 0 {
                used |= 1 << bj;
                qual[i] = bq;
                wher[i] = 1;
                at[i] = bj as u8;
                continue;
            }
            for (j, &e) in alt.iter().enumerate() {
                let q = sp.quality(e & ID_MASK);
                // A category keyword must be typed (nearly) in full: "b" is not "bahnhof".
                if e & MINOR != 0 && q < Q_ALIAS && (q < Q_PREFIX || sp.len < KEYWORD_MIN_PREFIX) {
                    continue;
                }
                if q > bq {
                    bq = q;
                    bj = j;
                }
            }
            if bq > 0 {
                qual[i] = bq;
                wher[i] = 2;
                plain_alt |= alt[bj] & MINOR == 0;
                if n_name + bj < 32 {
                    alt_used |= 1 << (n_name + bj);
                }
                continue;
            }
            // (a word of the municipality or canton only, marked minor, counts for less)
            let mut region = false;
            for &e in loc {
                let q = sp.quality(e & ID_MASK);
                if q > bq || (q == bq && q > 0 && region && e & MINOR == 0) {
                    bq = q;
                    region = e & MINOR != 0;
                }
            }
            if bq > 0 {
                qual[i] = bq;
                wher[i] = 3;
                n_region += region as usize;
                continue;
            }
            // Last resort: share a name token another query token already took.
            for (j, &e) in name.iter().enumerate() {
                let q = sp.quality(e & ID_MASK);
                if q > bq {
                    bq = q;
                    bj = j;
                }
            }
            if bq == 0 {
                return None;
            }
            qual[i] = bq;
            wher[i] = 1;
            at[i] = bj as u8;
            shared = true;
        }

        let in_name = wher[..m].iter().filter(|&&w| w == 1).count();
        let in_alt = wher[..m].iter().filter(|&&w| w == 2).count();
        let in_loc = m - in_name - in_alt;
        // the name matched by minor words only ("la"), the rest by the locality: as good as the locality alone
        let minor_only = in_name > 0 && in_alt == 0 && in_loc > 0 && (0..m).all(|i| wher[i] != 1 || name[at[i] as usize] & MINOR != 0);
        if need_name && in_name + in_alt == 0 {
            return None;
        }
        let covered = used.count_ones() as usize;
        let name_exact = (0..m).all(|i| wher[i] != 1 || qual[i] >= Q_ALIAS);
        let in_order = (0..m).all(|i| wher[i] == 1 && at[i] as usize == i);
        let sub = if self.kind[di] == KIND_STATION { (self.cat[di] & 0xf) as usize } else { 0 };
        let class = if self.kind[di] == KIND_POI { (self.cat[di] >> 12) as u8 } else { 0 };
        let locality = class == CLASS_PLACE_MAJOR || class == CLASS_PLACE_MINOR;
        // Words of the name that mean something, and how many of them were typed.
        let (mut sig, mut sig_cov) = (0usize, 0usize);
        for (j, &e) in name.iter().enumerate() {
            if e & MINOR == 0 {
                sig += 1;
                sig_cov += ((used >> j) & 1) as usize;
            }
        }

        // For a bare station type, a town in the displayed name must not
        // keep the nearby main station below a distant "Hauptbahnhof".
        let main = self.kind[di] == KIND_STATION && m == 1 && in_name == 1 && name_exact
            && matches!(self.vocab.get((name[at[0] as usize] & ID_MASK) as usize), b"hbf" | b"hauptbahnhof");
        let feed_name = !self.forms.is_empty() && self.kind[di] == KIND_STATION
            && in_loc == 0 && !shared && (used | alt_used).count_ones() as usize == m
            && qual[..m].iter().all(|&q| q >= Q_ALIAS)
            && self.forms.binary_search(&(((di as u64) << 32) | (used | alt_used) as u64)).is_ok();
        let bonus = if main || feed_name {
            B_FULL
        } else if minor_only {
            B_LOC_ONLY
        } else if shared {
            B_IN_NAME - P_SHARED
        } else if in_name == m {
            if covered == n_name && name_exact {
                B_FULL - if locality { P_LOCALITY_FULL } else { 0.0 }
            } else {
                let base = if in_order {
                    B_PREFIX + if covered == n_name { 5.0 } else { 0.0 }
                } else if sub > 0 && name_exact && covered == n_name - sub && used == (((1u32 << n_name) - 1) & !((1u32 << sub) - 1)) {
                    B_SUB_FULL
                } else if sub > 0 && (0..m).all(|i| at[i] as usize == sub + i) {
                    B_SUB_PREFIX
                } else if covered == n_name {
                    B_ALL_COVERED
                } else {
                    B_IN_NAME
                };
                // "paul klee" is most of "Zentrum Paul Klee": the more of the
                // name is typed, the closer to a full match.
                let frac = if sig > 0 && sig_cov < sig { sig_cov as f32 / sig as f32 } else { 0.0 };
                base.max(B_IN_NAME + 30.0 * frac * frac)
            }
        } else if in_name > 0 {
            let name_full = covered == n_name && name_exact;
            if in_alt == 0 && name_full {
                B_FULL_LOC
            } else if in_loc == 0 && name_full && (0..m).all(|i| qual[i] >= Q_ALIAS) {
                B_FULL_ALT
            } else if in_loc == 0 {
                B_NAME_AND_ALT
            } else if in_alt == 0 && {
                let mut k = 0;
                (0..m).all(|i| {
                    wher[i] != 1 || {
                        k += 1;
                        at[i] as usize == k - 1
                    }
                })
            } {
                B_PREFIX_LOC
            } else {
                B_NAME_AND_LOC
            }
        } else if in_alt > 0 {
            if in_loc > 0 {
                B_ALT_AND_LOC
            } else if !plain_alt {
                B_KEYWORD
            } else if (0..m).all(|i| qual[i] >= Q_ALIAS) {
                B_ALT_EXACT
            } else {
                B_ALT
            }
        } else {
            B_LOC_ONLY
        };

        let mut s = self.stat[di] as f32 * 0.5 + bonus - P_REGION * n_region as f32;
        if in_name > 0 && !feed_name {
            s -= (P_UNCOVERED * (sig - sig_cov.min(sig)) as f32).min(6.0);
        }
        for (i, &si) in sel.iter().enumerate() {
            let last = specs[si as usize].last;
            match qual[i] {
                Q_FUZZY => {
                    s -= P_FUZZY;
                    // Correcting a whole word is stronger than correcting
                    // a prefix of a longer word.
                    if specs.len() == 1 && wher[i] == 1 && self.vocab.get((name[at[i] as usize] & ID_MASK) as usize).len() > specs[si as usize].len + 1 {
                        s -= P_MID_PREFIX;
                    }
                }
                Q_PREFIX if !last => s -= P_MID_PREFIX,
                Q_ALIAS => s -= P_ALIAS,
                Q_EXACT if last => s += B_LAST_EXACT,
                _ => {}
            }
        }
        if let Some(nr) = near {
            s += nr.boost(self.lat[di], self.lon[di]);
        }
        let whole = feed_name || (!minor_only && !shared && in_name == m && covered == n_name && name_exact);
        let town_stop = sub > 0 && !shared && in_name == m && name_exact && used == (1u32 << sub) - 1;
        let full = if streets_only && covered == n_name && !shared && in_loc > 0
            && n_region == 0 && qual[..m].iter().all(|&q| q >= Q_ALIAS) {
            FULL_ADDRESS
        } else if self.kind[di] == KIND_STATION && self.cat[di] & RAIL != 0 && name_exact
            && in_name == m && !shared && in_order && covered < n_name
            && name[covered..].iter().enumerate().all(|(i, &e)| {
                let word = self.vocab.get((e & ID_MASK) as usize);
                STATION_WORDS.contains(&word) || word.ends_with(b"bahnhof")
                    || (i == 0 && self.cat[di] & QUALIFIED != 0)
            }) {
            MAIN_STATION
        } else if town_stop {
            if name[sub..].iter().all(|&e| {
                let word = self.vocab.get((e & ID_MASK) as usize);
                STATION_WORDS.contains(&word)
            }) {
                MAIN_STATION
            } else {
                TOWN_STOP
            }
        } else if !whole {
            0
        } else if locality && self.is_town(di) {
            FULL_TOWN
        } else {
            FULL_NAME
        };
        Some((s, minor_only || in_name + in_alt == 0, full))
    }

    /// Is place document `di` a city, town or village (not a hamlet, quarter or farm)?
    fn is_town(&self, di: usize) -> bool {
        self.cats.get((self.cat[di] & 0xfff) as usize).is_some_and(|l| matches!(l.as_str(), "City" | "Town" | "Village"))
    }

    /// House numbers inside the matched `streets`.
    fn houses(&self, num: &str, num_is_last: bool, near: Option<&Near>, streets: &mut Vec<Res>, out: &mut Vec<Res>) {
        let n_int = text::leading_int(num);
        if n_int == u32::MAX || streets.is_empty() {
            return;
        }
        const TOP: usize = 40;
        if streets.len() > TOP {
            streets.select_nth_unstable_by(TOP, |a, b| (b.full == FULL_ADDRESS).cmp(&(a.full == FULL_ADDRESS))
                .then_with(|| b.score.total_cmp(&a.score)).then(a.id.cmp(&b.id)));
            streets.truncate(TOP);
        }
        let pure_digits = num.bytes().all(|b| b.is_ascii_digit());
        // House-number ids are ordered by leading integer.
        let ids_of = |lo: u32, hi: u32| -> (u32, u32) { (self.hn_int.partition_point(|&x| x < lo) as u32, self.hn_int.partition_point(|&x| x <= hi) as u32) };
        let same = ids_of(n_int, n_int);
        let mut any_exact = false;
        for st in streets.iter_mut() {
            let di = st.id as usize;
            let s = self.ext[di] as usize;
            let (a, b) = (self.house_off[s] as usize, self.house_off[s + 1] as usize);
            let hs = &self.h_hn[a..b];
            let base = st.score - near.map_or(0.0, |n| n.boost(self.lat[di], self.lon[di]));
            let mut push = |h: usize, bonus: f32| {
                let prox = near.map_or(0.0, |n| n.boost(self.h_lat[h], self.h_lon[h]));
                let full = if bonus == B_HOUSE && st.full == FULL_ADDRESS { FULL_ADDRESS } else { 0 };
                out.push(Res { part: 0, score: base + bonus + prox, id: h as u32, house: true, weak: false, full });
            };
            let mut exact = false;
            let mut extra = 0.0f32;
            let i0 = hs.partition_point(|&x| x < same.0);
            for (k, &hn) in hs[i0..].iter().enumerate() {
                if hn >= same.1 {
                    break;
                }
                let key = self.hn_key.get(hn as usize);
                if key == num.as_bytes() {
                    exact = true;
                    push(a + i0 + k, B_HOUSE);
                } else if key.starts_with(num.as_bytes()) && extra < 4.0 {
                    // "3" also offers 3a, 3b …; "12" offers "12-14".
                    extra += 0.5;
                    push(a + i0 + k, B_HOUSE_PARTIAL - extra);
                } else if !pure_digits && key.iter().all(|c| c.is_ascii_digit()) {
                    // "3c" asked, only "3" exists.
                    push(a + i0 + k, B_HOUSE_PREFIX);
                }
            }
            if num_is_last && pure_digits && !num.starts_with('0') {
                // Still typing: 3 → 30…39, 300…399. No house number starts with 0.
                let mut mult = 10u32;
                let mut shown = 0.0f32;
                while mult <= 1000 && n_int < 10_000 && shown < 3.0 {
                    let r = ids_of(n_int * mult, n_int * mult + mult - 1);
                    let j0 = hs.partition_point(|&x| x < r.0);
                    for (k, &hn) in hs[j0..].iter().enumerate() {
                        if hn >= r.1 || shown >= 3.0 {
                            break;
                        }
                        shown += 0.5;
                        push(a + j0 + k, B_HOUSE_PREFIX - shown);
                    }
                    mult *= 10;
                }
            }
            st.house = exact;
            any_exact |= exact;
        }
        // No such number anywhere (yet): offer the streets themselves — unless
        // the "number" has four digits and is far more likely a postcode.
        if !any_exact && num.len() < 4 {
            for st in streets.iter().filter(|s| !s.house) {
                out.push(Res { part: 0, score: st.score - 6.0, id: st.id, house: false, weak: st.weak, full: 0 });
            }
        }
    }

    // -----------------------------------------------------------------------
    // Results
    // -----------------------------------------------------------------------

    pub(crate) fn loc_parts(&self, loc: u32) -> (&str, &str) {
        if loc == NONE || loc as usize >= self.locs.len() {
            return ("", "");
        }
        let s = self.locs.str(loc as usize);
        s.split_once('\x1f').unwrap_or((s, ""))
    }

    /// "3011 Bern"
    fn loc_label(&self, loc: u32) -> String {
        let (pc, city) = self.loc_parts(loc);
        match (pc.is_empty(), city.is_empty()) {
            (false, false) => format!("{pc} {city}"),
            (true, _) => city.to_string(),
            (_, true) => pc.to_string(),
        }
    }

    pub(crate) fn doc_pos(&self, d: usize) -> LatLon {
        LatLon { lat: self.lat[d], lon: self.lon[d] }
    }

    pub(crate) fn doc_hit(&self, d: u32, score: f32) -> Hit {
        let di = d as usize;
        let full = self.strs.str(di);
        let (name, sub) = full.split_once('\x1f').unwrap_or((full, ""));
        let pos = self.doc_pos(di);
        match self.kind[di] {
            KIND_STATION => {
                let st = self.ext[di];
                Hit {
                    kind: HitKind::Station,
                    id: format!("st:{}", &self.st_ids[st as usize]),
                    name: name.to_string(),
                    detail: String::new(),
                    pos,
                    station: Some(st),
                    score,
                    icon: "station".into(),
                    category: String::new(),
                    info: None,
                    prominence: None,
                    tag: String::new(),
                }
            }
            KIND_POI => {
                let label = self.cats.get((self.cat[di] & 0xfff) as usize).map(|s| s.as_str()).unwrap_or("Place");
                let class = (self.cat[di] >> 12) as u8;
                let (pc, city) = self.loc_parts(self.loc[di]);
                let mut detail = String::with_capacity(label.len() + sub.len() + city.len() + 12);
                detail.push_str(label);
                match class {
                    CLASS_PLACE_MAJOR => {}
                    CLASS_PLACE_MINOR => {
                        // A village is its own locality: show the postcode. A quarter shows its town.
                        let own = kante_core::text::normalize(city) == kante_core::text::normalize(name);
                        let tail = if own { pc.to_string() } else { self.loc_label(self.loc[di]) };
                        if !tail.is_empty() {
                            detail.push_str(" · ");
                            detail.push_str(&tail);
                        }
                    }
                    CLASS_NATURE => {
                        if !city.is_empty() {
                            detail.push_str(" · ");
                            detail.push_str(city);
                        }
                    }
                    _ => {
                        if !sub.is_empty() || !city.is_empty() {
                            detail.push_str(" · ");
                            detail.push_str(sub);
                            if !sub.is_empty() && !city.is_empty() {
                                detail.push_str(", ");
                            }
                            detail.push_str(city);
                        }
                    }
                }
                let rank = self.ext[di] as usize;
                let code = self.poi_code.get(rank).copied().unwrap_or(0);
                let info = if rank < self.poi_info.len() { PoiInfo::decode(self.poi_info.str(rank)).map(Box::new) } else { None };
                let (prominence, tag) = self.place_extras(rank);
                Hit {
                    kind: HitKind::Poi,
                    id: format!("poi:{code}"),
                    name: name.to_string(),
                    detail,
                    pos,
                    station: None,
                    score,
                    icon: crate::cats::icon(label, class).into(),
                    category: label.to_string(),
                    info,
                    prominence,
                    tag,
                }
            }
            _ => {
                // A street through several postcodes shows only the town.
                let detail = if self.cat[di] == 1 { self.loc_parts(self.loc[di]).1.to_string() } else { self.loc_label(self.loc[di]) };
                Hit {
                    kind: HitKind::Address,
                    id: format!("addr:{}", self.address_base + (self.ext[di] as u64) * 2 + 1),
                    name: name.to_string(),
                    detail,
                    pos,
                    station: None,
                    score,
                    icon: "address".into(),
                    category: String::new(),
                    info: None,
                    prominence: None,
                    tag: String::new(),
                }
            }
        }
    }

    fn house_hit(&self, h: u32, score: f32) -> Hit {
        let hi = h as usize;
        let street = self.house_off.partition_point(|&o| o <= h) - 1;
        let d = self.street_doc.get(street).copied().unwrap_or(NONE);
        let sname = if d == NONE { "" } else { self.doc_name(d as usize) };
        // the building address register's outbuilding of a house ("21.1", a garage of number 21) is named as the house
        let hn = text::outbuilding_of(self.hn_raw.str(self.h_hn[hi] as usize));
        Hit {
            kind: HitKind::Address,
            id: format!("addr:{}", self.address_base + h as u64 * 2),
            name: format!("{sname} {hn}"),
            detail: self.loc_label(self.h_loc[hi]),
            pos: LatLon { lat: self.h_lat[hi], lon: self.h_lon[hi] },
            station: None,
            score,
            icon: "address".into(),
            category: String::new(),
            info: None,
            prominence: None,
            tag: String::new(),
        }
    }

    /// The hit for an id returned earlier by `search` or `reverse` of this index.
    pub fn resolve(&self, id: &str) -> Option<Hit> {
        self.indexes().find_map(|ix| ix.resolve_local(id))
    }

    fn resolve_local(&self, id: &str) -> Option<Hit> {
        if let Some(g) = id.strip_prefix("st:") {
            let i = self.st_sorted.binary_search_by(|&s| self.st_ids[s as usize].cmp(g)).ok()?;
            let d = self.st_doc[self.st_sorted[i] as usize];
            return (d != NONE).then(|| self.doc_hit(d, self.stat[d as usize] as f32 * 0.5));
        }
        if let Some(n) = id.strip_prefix("poi:") {
            let code: u64 = n.parse().ok()?;
            let Ok(i) = self.poi_code.binary_search(&code) else {
                // a place found only by kind (a cash machine)
                return self.resolve_extra(code);
            };
            let d = self.poi_doc[i];
            return Some(self.doc_hit(d, self.stat[d as usize] as f32 * 0.5));
        }
        let n = id.strip_prefix("addr:")?.parse::<u64>().ok()?.checked_sub(self.address_base)?;
        if n & 1 == 1 {
            let d = *self.street_doc.get((n >> 1) as usize)?;
            (d != NONE).then(|| self.doc_hit(d, self.stat[d as usize] as f32 * 0.5))
        } else {
            let h = n >> 1;
            (h < self.h_lat.len() as u64).then(|| {
                let street = self.house_off.partition_point(|&o| o as u64 <= h) - 1;
                let d = self.street_doc.get(street).copied().unwrap_or(NONE);
                self.house_hit(h as u32, if d == NONE { 0.0 } else { self.stat[d as usize] as f32 * 0.5 })
            })
        }
    }

    /// Nearest address / place name for a coordinate ("Bundesgasse 3", "3003 Bern"):
    /// a named place one goes to within 30 m and no farther than the nearest
    /// house (a shop, a museum; with an index that has places by kind,
    /// `has_tags`), else the nearest house within 60 m, else the nearest named
    /// street within 150 m, else the nearest place within a few kilometres.
    /// `Hit::score` is the distance in metres.
    pub fn reverse(&self, pos: LatLon) -> Option<Hit> {
        if pos.is_none() {
            return None;
        }
        let area = BBox::around(pos, 8500.);
        self.indexes()
            .filter(|ix| !ix.split && ix.bounds.is_none_or(|b| b.intersects(&area)))
            .filter_map(|ix| ix.reverse_local(pos))
            .min_by(|a, b| a.0.cmp(&b.0).then(a.1.total_cmp(&b.1))).map(|(_, _, hit)| hit)
    }

    fn reverse_local(&self, pos: LatLon) -> Option<(u8, f32, Hit)> {
        let nr = Near::new(pos);
        let n_houses = self.h_lat.len() as u32;
        let (cx, cy) = self.fine.xy(pos);
        let mut house = (60.0f32, NONE);
        let mut street = (150.0f32, NONE);
        // A 150 m east-west span can cross two cells at North Sea latitudes.
        let dx_max = if pos.lat_deg() > 48. { 2 } else { 1 };
        for dy in -1..=1 {
            for dx in -dx_max..=dx_max {
                for &it in self.fine.cell(cx + dx, cy + dy) {
                    if it < n_houses {
                        let d = nr.dist(self.h_lat[it as usize], self.h_lon[it as usize]);
                        if d < house.0 {
                            house = (d, it);
                        }
                    } else {
                        let i = (it - n_houses) as usize;
                        let d = nr.dist(self.sp_lat[i], self.sp_lon[i]);
                        if d < street.0 {
                            street = (d, self.sp_street[i]);
                        }
                    }
                }
            }
        }
        // the nearest of the two, as the app's labels had it from Photon (a car park entrance next door does not
        // name the house the pin is on)
        if let Some((d, dist)) = self.place_at(pos, house.0.min(30.0)) {
            return Some((0, dist, self.doc_hit(d, dist)));
        }
        if house.1 != NONE {
            return Some((0, house.0, self.house_hit(house.1, house.0)));
        }
        if street.1 != NONE {
            let d = self.street_doc[street.1 as usize];
            if d != NONE {
                let mut h = self.doc_hit(d, street.0);
                h.pos = pos;
                return Some((1, street.0, h));
            }
        }
        // Open country: the nearest named place, localities preferred.
        let (cx, cy) = self.dgrid.xy(pos);
        let mut best = (f32::MAX, NONE);
        for r in 0..=10i32 {
            let mut visit = |x: i32, y: i32| {
                for &d in self.dgrid.cell(x, y) {
                    let di = d as usize;
                    if self.kind[di] != KIND_POI || self.suppressed.binary_search(&d).is_ok() {
                        continue;
                    }
                    let class = (self.cat[di] >> 12) as u8;
                    let dist = nr.dist(self.lat[di], self.lon[di]);
                    // A named locality 800 m away says more than a bench-level POI 300 m away.
                    let eff = if class == CLASS_PLACE_MAJOR || class == CLASS_PLACE_MINOR { dist * 0.4 } else { dist };
                    if eff < best.0 {
                        best = (eff, d);
                    }
                }
            };
            if r == 0 {
                visit(cx, cy);
            } else {
                for dx in -r..=r {
                    visit(cx + dx, cy - r);
                    visit(cx + dx, cy + r);
                }
                for dy in -r + 1..r {
                    visit(cx - r, cy + dy);
                    visit(cx + r, cy + dy);
                }
            }
            // Everything in the next ring is at least r cells (≈ 500 m each) away.
            if best.1 != NONE && best.0 < r as f32 * 450.0 * 0.4 {
                break;
            }
        }
        (best.1 != NONE).then(|| {
            let di = best.1 as usize;
            (2, best.0, self.doc_hit(best.1, nr.dist(self.lat[di], self.lon[di])))
        })
    }
}
