//! Places by kind (`SearchRequest.tags`): "the pharmacies near here", "cash machines in this box".
//!
//! Every place has the OpenStreetMap tags it is a kind of ("amenity:restaurant", and "tourism:hotel" for a hotel's
//! restaurant: `cats::kind_tags`) and a prominence, how well known it is (`cats::prominence`). Some kinds a traveller
//! looks for are rarely named (a cash machine, a toilet, drinking water, a car park): those places
//! (`cats::utility`) are kept apart from the documents the text search reads, so a name typed never finds them and
//! the type-ahead ranks as before. They show their kind as their name ("Cash machine", "Cash machine (UBS)" with an
//! operator).
//!
//! The tag index lists, per tag, its places by latitude: a search by kind reads the band of latitudes of its box
//! and measures what is in it. All of this is [`More`], the part of the index this module adds.

use crate::osm::RawData;
use crate::text::{self, Toks};
use crate::*;
use kante_core::LocalFrame;
use rustc_hash::{FxHashMap, FxHashSet};

/// The nearest candidates a search by kind sorts and reads ([`SearchIndex::search_tags_named`]).
const TAG_NEAREST: usize = 20_000;

/// `More::t_ref`: one of the places found only by kind (`More::u_*`); without it, a place of `poi_code` (its rank).
pub(crate) const TAG_ONLY: u32 = 1 << 31;
const NO_TAG: u16 = u16::MAX;

/// What this module adds to the index (`present` false in one built without it, as by `build_from_raw` callers that skip it).
#[derive(Default, Serialize, Deserialize)]
pub(crate) struct More {
    pub present: bool,
    /// "amenity:pharmacy" …, sorted: tag ids index it.
    pub tag_names: Vec<String>,
    /// Per place of `poi_code` (by rank): how well known it is (0…100), and its own tag.
    pub prom: Arr<u8>,
    pub tag: Arr<u16>,
    // ---- places found only by kind, by OSM code ----
    pub u_code: Arr<u64>,
    pub u_lat: Arr<i32>,
    pub u_lon: Arr<i32>,
    /// "name\x1foperator\x1fstreet number"; the name is empty for most.
    pub u_strs: Pool,
    /// Category label: an index into `SearchIndex::cats`.
    pub u_cat: Arr<u16>,
    pub u_loc: Arr<u16>,
    /// Deduplicated encoded [`PoiInfo`] strings (id 0 is empty), indexed by `u_info_id`.
    pub u_info: Pool,
    pub u_info_id: Arr<u32>,
    pub u_prom: Arr<u8>,
    pub u_tag: Arr<u16>,
    // ---- the tag index: tag t's places are `t_off[t]..t_off[t + 1]`, by latitude ----
    pub t_off: Arr<u32>,
    pub t_lat: Arr<i32>,
    pub t_lon: Arr<i32>,
    pub t_ref: Arr<u32>,
}

impl More {
    pub(crate) fn heap(&self) -> usize {
        self.tag_names.iter().map(|s| s.len() + 24).sum::<usize>()
            + self.prom.len()
            + self.tag.len() * 2
            + self.u_code.len() * 8
            + (self.u_lat.len() + self.u_lon.len() + self.u_info_id.len()) * 4
            + self.u_loc.len() * 2
            + self.u_strs.heap()
            + self.u_info.heap()
            + self.u_cat.len() * 2
            + self.u_prom.len()
            + self.u_tag.len() * 2
            + (self.t_off.len() + self.t_lat.len() + self.t_lon.len() + self.t_ref.len()) * 4
    }
}

/// The locality of the house nearest to `p`, within about a kilometre (`LOC_NONE` when there is none).
fn nearest_house_loc(ix: &SearchIndex, p: LatLon) -> u16 {
    let n_houses = ix.h_dpos.len() as u32;
    let (cx, cy) = ix.fine.xy(p);
    let mut best = (f32::MAX, LOC_NONE);
    for r in 0..=6i32 {
        for dy in -r..=r {
            for dx in -r..=r {
                if dx.abs() != r && dy.abs() != r {
                    continue; // (the inside was the rings before)
                }
                for &it in ix.fine.cell(cx + dx, cy + dy) {
                    if it < n_houses {
                        let h = it as usize;
                        let d = p.dist_m(&ix.house_pos(h));
                        if d < best.0 {
                            best = (d, ix.h_loc[h]);
                        }
                    }
                }
            }
        }
        // the next ring is at least r cells (≈ 150 m each) away
        if best.1 != LOC_NONE && best.0 < r as f32 * 140.0 {
            break;
        }
    }
    best.1
}

/// Fill in [`More`]: the tags and prominence of the places `assemble` made documents of, and the places found only
/// by kind (`raw.extra`).
pub(crate) fn attach<'r>(ix: &mut SearchIndex, raw: &'r RawData, log: &mut dyn FnMut(String)) {
    let mut tag_ids: FxHashMap<&'r str, u32> = FxHashMap::default();
    let mut names: Vec<&'r str> = Vec::new();
    let mut intern = |t: &'r str| -> Option<u32> {
        // (a tag id is a u16 with one value kept for "none")
        if let Some(&i) = tag_ids.get(t) {
            return Some(i);
        }
        if names.len() >= NO_TAG as usize - 1 {
            return None;
        }
        names.push(t);
        tag_ids.insert(t, names.len() as u32 - 1);
        Some(names.len() as u32 - 1)
    };
    // (tag id, lat, lon, ref)
    let mut items: Vec<(u32, i32, i32, u32)> = Vec::new();

    // The documents' places, by rank.
    let mut by_code: FxHashMap<u64, u32> = FxHashMap::default();
    for (i, p) in raw.pois.iter().enumerate() {
        if !p.pos.is_none() && p.name.len > 0 {
            by_code.insert(p.code, i as u32);
        }
    }
    let n = ix.poi_code.len();
    let mut prom = vec![0u8; n];
    let mut own = vec![NO_TAG as u32; n];
    for r in 0..n {
        let info = ix.poi_info_at(r).unwrap_or_default();
        let Some(&pi) = by_code.get(&ix.poi_code[r]) else {
            prom[r] = cats::prominence(&info, 0);
            continue;
        };
        let p = &raw.pois[pi as usize];
        prom[r] = cats::prominence(&info, p.n_tags as u32);
        let d = ix.poi_doc[r] as usize;
        for (k, t) in raw.s(p.tags).split(' ').filter(|t| !t.is_empty()).enumerate() {
            if let Some(id) = intern(t) {
                if k == 0 {
                    own[r] = id;
                }
                items.push((id, ix.lat[d], ix.lon[d], r as u32));
            }
        }
    }
    drop(by_code);

    // The places found only by kind, by code (one each).
    let mut extra: Vec<u32> = (0..raw.extra.len() as u32).filter(|&i| !raw.extra[i as usize].pos.is_none()).collect();
    extra.sort_by_key(|&i| raw.extra[i as usize].code);
    extra.dedup_by_key(|i| raw.extra[*i as usize].code);
    let mut m = More { u_strs: Pool::new(), ..More::default() };
    let mut info_interner = PoiInfoInterner::new(&ix.poi_logos);
    let mut cat_ids: FxHashMap<String, u16> = ix.cats.iter().enumerate().map(|(i, c)| (c.clone(), i as u16)).collect();
    let locs: Vec<u16> = {
        use rayon::prelude::*;
        let ix = &*ix;
        extra.par_iter().map(|&i| nearest_house_loc(ix, raw.extra[i as usize].pos)).collect()
    };
    let mut u_own: Vec<u32> = Vec::with_capacity(extra.len());
    for (k, &i) in extra.iter().enumerate() {
        let p = &raw.extra[i as usize];
        let u = m.u_code.len() as u32;
        m.u_code.push(p.code);
        m.u_lat.push(p.pos.lat);
        m.u_lon.push(p.pos.lon);
        let mut s = String::new();
        s.push_str(raw.s(p.name));
        s.push('\x1f');
        s.push_str(raw.s(p.alt));
        s.push('\x1f');
        s.push_str(raw.s(p.street));
        if p.hn.len > 0 {
            s.push(' ');
            s.push_str(raw.s(p.hn));
        }
        m.u_strs.push(s.as_bytes());
        let label = raw.s(p.label);
        let cat = match cat_ids.get(label) {
            Some(&c) => c,
            None => {
                ix.cats.push(label.to_string());
                cat_ids.insert(label.to_string(), ix.cats.len() as u16 - 1);
                ix.cats.len() as u16 - 1
            }
        };
        m.u_cat.push(cat);
        m.u_loc.push(locs[k]);
        let info = raw.s(p.info);
        m.u_info_id.push(info_interner.intern(info, &mut ix.poi_logos));
        m.u_prom.push(cats::prominence(&PoiInfo::decode(info).unwrap_or_default(), p.n_tags as u32));
        let mut first = NO_TAG as u32;
        for (k, t) in raw.s(p.tags).split(' ').filter(|t| !t.is_empty()).enumerate() {
            if let Some(id) = intern(t) {
                if k == 0 {
                    first = id;
                }
                items.push((id, p.pos.lat, p.pos.lon, TAG_ONLY | u));
            }
        }
        u_own.push(first);
    }

    m.u_info = info_interner.infos;
    // Tags sorted by name; the index by tag, then latitude.
    let mut order: Vec<u32> = (0..names.len() as u32).collect();
    order.sort_by(|&a, &b| names[a as usize].cmp(names[b as usize]));
    let mut new_id = vec![0u32; names.len()];
    for (k, &old) in order.iter().enumerate() {
        new_id[old as usize] = k as u32;
    }
    let remap = |t: u32| if t == NO_TAG as u32 { NO_TAG } else { new_id[t as usize] as u16 };
    m.tag_names = order.iter().map(|&o| names[o as usize].to_string()).collect();
    m.prom = prom.into();
    m.tag = own.into_iter().map(remap).collect();
    m.u_tag = u_own.into_iter().map(remap).collect();
    for it in items.iter_mut() {
        it.0 = new_id[it.0 as usize];
    }
    items.sort_unstable();
    m.t_off = (vec![0; m.tag_names.len() + 1]).into();
    for it in &items {
        m.t_off[it.0 as usize + 1] += 1;
    }
    for i in 1..m.t_off.len() {
        m.t_off[i] += m.t_off[i - 1];
    }
    m.t_lat = items.iter().map(|it| it.1).collect();
    m.t_lon = items.iter().map(|it| it.2).collect();
    m.t_ref = items.iter().map(|it| it.3).collect();
    m.present = true;
    log(format!("tags: {} tags, {} places by kind, {} of them found by kind only", m.tag_names.len(), m.t_ref.len(), m.u_code.len()));
    ix.more = m;
}

/// One word typed to narrow a search by kind by name: does it match one of these words?
fn word_matches(q: &str, last: bool, word: &str, keyword: bool) -> bool {
    if word == q {
        return true;
    }
    // a category word counts only when typed (nearly) in full; a short word in the middle only as it is
    let min = if keyword { KEYWORD_MIN_PREFIX } else if last { 1 } else { 3 };
    q.len() >= min && word.starts_with(q)
}

impl SearchIndex {
    /// Has this index places by kind ([`SearchIndex::search_tags`]), prominence and tags (an index built
    /// with `tags.rs`)?
    pub fn has_tags(&self) -> bool {
        self.indexes().any(|ix| ix.more.present)
    }

    /// The tag id of "key:value".
    fn tag_id(&self, t: &str) -> Option<u16> {
        self.more.tag_names.binary_search_by(|n| n.as_str().cmp(t)).ok().map(|i| i as u16)
    }

    pub(crate) fn tag_name(&self, id: u16) -> &str {
        self.more.tag_names.get(id as usize).map(|s| s.as_str()).unwrap_or("")
    }

    /// The prominence and own tag of the place of rank `rank` (`poi_code`), when the index has them.
    pub(crate) fn place_extras(&self, rank: usize) -> (Option<u8>, String) {
        if !self.more.present || rank >= self.more.prom.len() {
            return (None, String::new());
        }
        (Some(self.more.prom[rank]), self.tag_name(self.more.tag[rank]).to_string())
    }

    /// Does document `d` (a place) have every word of `q` in its names or category words?
    fn doc_has_words(&self, d: usize, q: &Toks) -> bool {
        let f = &self.fwd[self.fwd_off[d] as usize..self.fwd_off[d + 1] as usize];
        let n = q.len();
        (0..n).all(|i| {
            let qt = q.get(i);
            f.iter().filter(|&&e| e >> CLS_SHIFT != CLS_LOC).any(|&e| {
                let keyword = e >> CLS_SHIFT == CLS_ALT && e & MINOR != 0;
                word_matches(qt, i + 1 == n, self.vocab.str((e & ID_MASK) as usize), keyword)
            })
        })
    }

    fn extra_has_words(&self, u: usize, q: &Toks) -> bool {
        let s = self.more.u_strs.str(u);
        let mut parts = s.split('\x1f');
        let mut words = text::tokens(parts.next().unwrap_or(""));
        words.extend(text::tokens(parts.next().unwrap_or("")));
        let n = q.len();
        (0..n).all(|i| words.iter().any(|w| word_matches(q.get(i), i + 1 == n, w, false)))
    }

    /// The hit of a place found only by kind; `score` is its distance.
    fn extra_hit(&self, u: usize, score: f32) -> Hit {
        let m = &self.more;
        let s = m.u_strs.str(u);
        let mut parts = s.split('\x1f');
        let (name, operator, address) = (parts.next().unwrap_or(""), parts.next().unwrap_or(""), parts.next().unwrap_or(""));
        let label = self.cats.get(m.u_cat[u] as usize).map(|s| s.as_str()).unwrap_or("Place");
        let name = match (name.is_empty(), operator.is_empty() || operator.len() > 40) {
            (false, _) => name.to_string(),
            (true, false) => format!("{label} ({operator})"),
            (true, true) => label.to_string(),
        };
        let city = self.loc_parts(m.u_loc[u]).1;
        let mut detail = label.to_string();
        if !address.is_empty() || !city.is_empty() {
            detail.push_str(" · ");
            detail.push_str(address);
            if !address.is_empty() && !city.is_empty() {
                detail.push_str(", ");
            }
            detail.push_str(city);
        }
        Hit {
            kind: HitKind::Poi,
            id: format!("poi:{}", m.u_code[u]),
            name,
            detail,
            pos: LatLon { lat: m.u_lat[u], lon: m.u_lon[u] },
            station: None,
            score,
            icon: cats::icon(label, cats::CLASS_POI).into(),
            category: label.to_string(),
            info: m.u_info_id.get(u).copied().filter(|&id| id != 0).and_then(|id| PoiInfo::decode_with_logos(m.u_info.str(id as usize), Some(&self.poi_logos))).map(Box::new),
            prominence: Some(m.u_prom[u]),
            tag: self.tag_name(m.u_tag[u]).to_string(),
        }
    }

    /// A place found only by kind, by its id ("poi:<code>").
    pub(crate) fn resolve_extra(&self, code: u64) -> Option<Hit> {
        let u = self.more.u_code.binary_search(&code).ok()?;
        Some(self.extra_hit(u, 0.0))
    }

    /// Places with any of the OpenStreetMap tags `tags` ("amenity:pharmacy"), nearest to `near` first: inside
    /// `within`, or else within `radius_m` of `near`. Places without a name are among them (a cash machine, a
    /// toilet). `q`, when not empty, keeps those whose name (or other names, or what they serve) has its words.
    /// `Hit::score` is the distance from `near` in metres; `Hit::tag` the tag asked for that the place has.
    pub fn search_tags(&self, tags: &[&str], q: &str, near: LatLon, within: Option<BBox>, radius_m: f32, limit: usize) -> Vec<Hit> {
        self.search_tags_named(tags, q, near, within, radius_m, limit, 0)
    }

    /// [`Self::search_tags`], and then the nearest places with a name until `named` of the results have one (at
    /// most `limit + named` results, nearest first): a list of cash machines or toilets is mostly places without a
    /// name, and the named ones a little farther stay within reach.
    #[allow(clippy::too_many_arguments)]
    pub fn search_tags_named(&self, tags: &[&str], q: &str, near: LatLon, within: Option<BBox>, radius_m: f32, limit: usize, named: usize) -> Vec<Hit> {
        if limit == 0 || near.is_none() { return Vec::new(); }
        let area = within.unwrap_or_else(|| BBox::around(near, radius_m));
        let mut candidates: Vec<_> = self.indexes().filter(|ix| ix.more.present && ix.bounds.is_none_or(|b| b.intersects(&area)))
            .flat_map(|ix| ix.tag_hits(tags, q, near, within, radius_m, limit, named)).collect();
        candidates.sort_by(|a, b| a.0.score.total_cmp(&b.0.score));
        let (mut hits, mut with_name) = (Vec::new(), 0);
        for (h, unnamed) in candidates {
            if (hits.len() >= limit && unnamed) || hits.iter().any(|o: &Hit| o.name == h.name && o.category == h.category && o.pos.dist_m(&h.pos) < if unnamed { 25.0 } else { 80.0 }) {
                continue;
            }
            hits.push(h);
            with_name += !unnamed as usize;
            if hits.len() >= limit && with_name >= named { break; }
        }
        hits
    }

    #[allow(clippy::too_many_arguments)]
    fn tag_hits(&self, tags: &[&str], q: &str, near: LatLon, within: Option<BBox>, radius_m: f32, limit: usize, named: usize) -> Vec<(Hit, bool)> {
        let m = &self.more;
        if !m.present || limit == 0 || near.is_none() {
            return Vec::new();
        }
        let mut ids: Vec<u16> = tags.iter().filter_map(|t| self.tag_id(t.trim())).collect();
        ids.sort_unstable();
        ids.dedup();
        let area = within.unwrap_or_else(|| BBox::around(near, radius_m));
        let frame = LocalFrame::new(near);
        let dist = |lat: i32, lon: i32| {
            let (dx, dy) = frame.xy32(LatLon { lat, lon });
            (dx * dx + dy * dy).sqrt()
        };
        // (distance, ref, tag) of everything of those kinds in the box
        let by_dist = |a: &(f32, u32, u16), b: &(f32, u32, u16)| a.0.total_cmp(&b.0).then(a.1.cmp(&b.1));
        let mut cand: Vec<(f32, u32, u16)> = Vec::new();
        for &t in &ids {
            let (a, b) = (m.t_off[t as usize] as usize, m.t_off[t as usize + 1] as usize);
            let lats = &m.t_lat[a..b];
            let from = a + lats.partition_point(|&l| l < area.min.lat);
            for k in from..b {
                if m.t_lat[k] > area.max.lat {
                    break;
                }
                if m.t_lon[k] < area.min.lon || m.t_lon[k] > area.max.lon {
                    continue;
                }
                let d = dist(m.t_lat[k], m.t_lon[k]);
                if within.is_none() && d > radius_m {
                    continue;
                }
                cand.push((d, m.t_ref[k], t));
                if cand.len() == 2 * TAG_NEAREST {
                    cand.select_nth_unstable_by(TAG_NEAREST, by_dist);
                    cand.truncate(TAG_NEAREST);
                }
            }
        }
        // A box of the whole country holds hundreds of thousands: only the nearest are sorted (far more than any answer
        // reads: `limit` and `named` are at most 40 each), so that a broad search costs a selection, not a sort of all.
        if cand.len() > TAG_NEAREST {
            cand.select_nth_unstable_by(TAG_NEAREST, by_dist);
            cand.truncate(TAG_NEAREST);
        }
        cand.sort_unstable_by(by_dist);
        let mut words = Toks::default();
        text::tokenize_query(q, &mut words);
        let mut seen: FxHashSet<u32> = FxHashSet::default();
        let mut hits: Vec<(Hit, bool)> = Vec::with_capacity(limit);
        let mut with_name = 0;
        for &(d, r, t) in &cand {
            let unnamed = r & TAG_ONLY != 0 && m.u_strs.get((r & !TAG_ONLY) as usize).first() == Some(&0x1f);
            // past the `limit` nearest: only places with a name, until `named` of them
            if hits.len() >= limit && unnamed {
                continue;
            }
            if !seen.insert(r) {
                continue;
            }
            let mut h = if r & TAG_ONLY != 0 {
                let u = (r & !TAG_ONLY) as usize;
                if words.len() > 0 && !self.extra_has_words(u, &words) {
                    continue;
                }
                self.extra_hit(u, d)
            } else {
                let doc = self.poi_doc[r as usize] as usize;
                if words.len() > 0 && !self.doc_has_words(doc, &words) {
                    continue;
                }
                self.doc_hit(doc as u32, d)
            };
            h.tag = self.tag_name(t).to_string();
            // The same place mapped twice (a node and its building) shows once; two car parks side by side, both
            // called "Car park", stay two.
            let apart = if unnamed { 25.0 } else { 80.0 };
            if hits.iter().any(|(o, _)| o.name == h.name && o.category == h.category && o.pos.dist_m(&h.pos) < apart) {
                continue;
            }
            hits.push((h, unnamed));
            with_name += !unnamed as usize;
            if hits.len() >= limit && with_name >= named {
                break;
            }
        }
        hits
    }

    /// The nearest named place within `max_m` of `pos` that is somewhere one goes (a shop, a museum; not a town, a
    /// lake or a street), for a pin dropped on it: (document, distance). Only OpenStreetMap's places, which have a
    /// tag: a postcode or a swissNAMES3D name (`official::add_places`) has none and names no pin.
    pub(crate) fn place_at(&self, pos: LatLon, max_m: f32) -> Option<(u32, f32)> {
        if !self.more.present {
            return None;
        }
        // not where one goes, as the app's reverse() had them (SKIP_KEYS in src/places.ts)
        const SKIP: [&str; 10] = ["place", "natural", "waterway", "landuse", "highway", "boundary", "information", "power", "barrier", "route"];
        let frame = LocalFrame::new(pos);
        let (cx, cy) = self.dgrid.xy(pos);
        let mut best: Option<(u32, f32)> = None;
        for dy in -1..=1 {
            for dx in -1..=1 {
                for &d in self.dgrid.cell(cx + dx, cy + dy) {
                    let di = d as usize;
                    if self.kind[di] != KIND_POI || (self.cat[di] >> 12) as u8 != cats::CLASS_POI {
                        continue;
                    }
                    let (x, y) = frame.xy32(LatLon { lat: self.lat[di], lon: self.lon[di] });
                    let dist = (x * x + y * y).sqrt();
                    if dist > max_m || best.is_some_and(|b| b.1 <= dist) {
                        continue;
                    }
                    let rank = self.ext[di] as usize;
                    let tag = self.more.tag.get(rank).map_or("", |&t| self.tag_name(t));
                    let key = tag.split(':').next().unwrap_or("");
                    if key.is_empty() || SKIP.contains(&key) {
                        continue;
                    }
                    best = Some((d, dist));
                }
            }
        }
        best
    }
}
