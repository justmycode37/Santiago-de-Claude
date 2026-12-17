//! Query side: `search`, `search_within`, `search_tags`, `search_tags_named`, `resolve`, `reverse`, and tag index attachment.

use crate::cats::{CLASS_NATURE, CLASS_PLACE_MAJOR, CLASS_PLACE_MINOR};
use crate::country;
use crate::text::{self, Toks};
use crate::*;
use kante_core::LocalFrame;
use rustc_hash::{FxHashMap, FxHashSet};
use std::cell::RefCell;
use std::cmp::Ordering;

const MAX_Q: usize = 8;
const Q_FUZZY: u8 = 1;
const Q_PREFIX: u8 = 2;
const Q_ALIAS: u8 = 3;
const Q_EXACT: u8 = 4;
const BUDGET: usize = 12_000;
const LOCAL_BUDGET: i32 = 8_000;
const TAG_NEAREST: usize = 20_000;
const TAG_ONLY: u32 = 1 << 31;
const NO_TAG: u16 = u16::MAX;
const FULL_NAME: u8 = 1;
const FULL_TOWN: u8 = 2;
const TOWN_STOP: u8 = 3;
const MAIN_STATION: u8 = 4;
const STATION_WORDS: &[&[u8]] = &[b"hb", b"hbf", b"bahnhof", b"bhf", b"bf", b"gare", b"stazione", b"sbb", b"cff", b"ffs", b"station"];

#[derive(Default, Serialize, Deserialize)]
pub(crate) struct More {
    pub present: bool, pub tag_names: Vec<String>, pub prom: Arr<u8>, pub tag: Arr<u16>,
    pub u_code: Arr<u64>, pub u_lat: Arr<i32>, pub u_lon: Arr<i32>, pub u_strs: Pool,
    pub u_cat: Arr<u16>, pub u_loc: Arr<u16>, pub u_info: Pool, pub u_info_id: Arr<u32>, pub u_prom: Arr<u8>, pub u_tag: Arr<u16>,
    pub t_off: Arr<u32>, pub t_lat: Arr<i32>, pub t_lon: Arr<i32>, pub t_ref: Arr<u32>,
}

impl More {
    pub(crate) fn heap(&self) -> usize {
        self.tag_names.iter().map(|s| s.len() + 24).sum::<usize>()
            + self.prom.len() + self.u_prom.len() + (self.tag.len() + self.u_loc.len() + self.u_cat.len() + self.u_tag.len()) * 2
            + (self.u_lat.len() + self.u_lon.len() + self.u_info_id.len() + self.t_off.len() + self.t_lat.len() + self.t_lon.len() + self.t_ref.len()) * 4
            + self.u_code.len() * 8 + self.u_strs.heap() + self.u_info.heap()
    }
}
fn for_ring(cx: i32, cy: i32, r: i32, mut f: impl FnMut(i32, i32)) {
    if r == 0 { return f(cx, cy); }
    for dx in -r..=r {
        f(cx + dx, cy - r);
        f(cx + dx, cy + r);
    }
    for dy in -r + 1..r {
        f(cx - r, cy + dy);
        f(cx + r, cy + dy);
    }
}
fn nearest_house_loc(ix: &SearchIndex, p: LatLon) -> u16 {
    let (n_houses, (cx, cy), mut best) = (ix.h_dpos.len() as u32, ix.fine.xy(p), (f32::MAX, LOC_NONE));
    for r in 0..=6i32 {
        for_ring(cx, cy, r, |x, y| {
            for &it in ix.fine.cell(x, y) {
                if it < n_houses {
                    let d = p.dist_m(&ix.house_pos(it as usize));
                    if d < best.0 { best = (d, ix.h_loc[it as usize]); }
                }
            }
        });
        if best.1 != LOC_NONE && best.0 < r as f32 * 140.0 { break; }
    }
    best.1
}
pub(crate) fn attach_tags<'r>(ix: &mut SearchIndex, raw: &'r RawData, log: &mut dyn FnMut(String)) {
    let (mut tag_ids, mut names): (FxHashMap<&'r str, u32>, Vec<&'r str>) = Default::default();
    let mut items: Vec<(u32, i32, i32, u32)> = Vec::new();
    let mut push_tags = |tags_str: &'r str, lat: i32, lon: i32, rref: u32| -> u32 {
        let mut first = NO_TAG as u32;
        for (k, t) in tags_str.split(' ').filter(|t| !t.is_empty()).enumerate() {
            let id = if let Some(&i) = tag_ids.get(t) {
                i
            } else if names.len() < NO_TAG as usize - 1 {
                let id = names.len() as u32;
                names.push(t);
                tag_ids.insert(t, id);
                id
            } else {
                continue;
            };
            if k == 0 { first = id; }
            items.push((id, lat, lon, rref));
        }
        first
    };
    let by_code: FxHashMap<u64, u32> = raw.pois.iter().enumerate().filter(|(_, p)| !p.pos.is_none() && p.name.len > 0).map(|(i, p)| (p.code, i as u32)).collect();
    let n = ix.poi_code.len();
    let (mut prom, mut own) = (vec![0u8; n], vec![NO_TAG as u32; n]);
    for r in 0..n {
        let info = ix.poi_info_at(r).unwrap_or_default();
        let Some(&pi) = by_code.get(&ix.poi_code[r]) else {
            prom[r] = cats::prominence(&info, 0);
            continue;
        };
        let (p, d) = (&raw.pois[pi as usize], ix.poi_doc[r] as usize);
        prom[r] = cats::prominence(&info, p.n_tags as u32);
        own[r] = push_tags(raw.s(p.tags), ix.lat[d], ix.lon[d], r as u32);
    }
    drop(by_code);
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
    let mut u_own = Vec::with_capacity(extra.len());
    for (k, &i) in extra.iter().enumerate() {
        let (p, u) = (&raw.extra[i as usize], m.u_code.len() as u32);
        m.u_code.push(p.code);
        m.u_lat.push(p.pos.lat);
        m.u_lon.push(p.pos.lon);
        let s = format!("{}\x1f{}\x1f{}{}", raw.s(p.name), raw.s(p.alt), raw.s(p.street), if p.hn.len > 0 { format!(" {}", raw.s(p.hn)) } else { String::new() });
        m.u_strs.push(s.as_bytes());
        let label = raw.s(p.label);
        let cat = *cat_ids.entry(label.to_string()).or_insert_with(|| {
            ix.cats.push(label.to_string());
            ix.cats.len() as u16 - 1
        });
        m.u_cat.push(cat);
        m.u_loc.push(locs[k]);
        let info = raw.s(p.info);
        m.u_info_id.push(info_interner.intern(info, &mut ix.poi_logos));
        m.u_prom.push(cats::prominence(&PoiInfo::decode(info).unwrap_or_default(), p.n_tags as u32));
        u_own.push(push_tags(raw.s(p.tags), p.pos.lat, p.pos.lon, TAG_ONLY | u));
    }
    m.u_info = info_interner.infos;
    let mut order: Vec<u32> = (0..names.len() as u32).collect();
    order.sort_by(|&a, &b| names[a as usize].cmp(names[b as usize]));
    let mut new_id = vec![0u32; names.len()];
    for (k, &old) in order.iter().enumerate() { new_id[old as usize] = k as u32; }
    let remap = |t: u32| if t == NO_TAG as u32 { NO_TAG } else { new_id[t as usize] as u16 };
    (m.tag_names, m.prom, m.tag, m.u_tag) = (order.iter().map(|&o| names[o as usize].to_string()).collect(), prom.into(), own.into_iter().map(remap).collect(), u_own.into_iter().map(remap).collect());
    for it in &mut items { it.0 = new_id[it.0 as usize]; }
    items.sort_unstable();
    let mut t_off = vec![0u32; m.tag_names.len() + 1];
    for it in &items { t_off[it.0 as usize + 1] += 1; }
    prefix_sum(&mut t_off);
    (m.t_off, m.t_lat, m.t_lon, m.t_ref, m.present) = (t_off.into(), items.iter().map(|it| it.1).collect(), items.iter().map(|it| it.2).collect(), items.iter().map(|it| it.3).collect(), true);
    log(format!("tags: {} tags, {} places by kind, {} of them found by kind only", m.tag_names.len(), m.t_ref.len(), m.u_code.len()));
    ix.more = m;
}
fn word_matches(q: &str, last: bool, word: &str, keyword: bool) -> bool {
    word == q || (q.len() >= if keyword { KEYWORD_MIN_PREFIX } else if last { 1 } else { 3 } && word.starts_with(q))
}

#[derive(Clone, Copy)]
struct Rng { lo: u32, hi: u32, q: u8 }
#[derive(Default)]
struct Spec { ranges: Vec<Rng>, exact: u32, last: bool, pure: bool, len: usize }
impl Spec {
    #[inline]
    fn quality(&self, id: u32) -> u8 {
        if id == self.exact { return Q_EXACT; }
        self.ranges.iter().filter(|r| id >= r.lo && id < r.hi).map(|r| r.q).max().unwrap_or(0)
    }
}

#[derive(Clone, Copy)]
struct Res { score: f32, id: u32, house: bool, weak: bool, full: u8 }
fn lift(res: &mut [Res], floor_pred: impl Fn(&Res) -> bool, lift_flag: u8) {
    let floor = res.iter().filter(|r| floor_pred(r)).map(|r| r.score).fold(f32::NEG_INFINITY, f32::max);
    if floor.is_finite() {
        for r in res.iter_mut().filter(|r| r.full == lift_flag) { r.score = r.score.max(floor + 0.5 + r.score * 1e-3); }
    }
}
fn top_k_sort<T>(v: &mut Vec<T>, k: usize, cmp: impl Fn(&T, &T) -> Ordering) {
    if v.len() > k {
        v.select_nth_unstable_by(k, &cmp);
        v.truncate(k);
    }
    v.sort_unstable_by(cmp);
}

#[derive(Default)]
struct Scratch { toks: Toks, specs: Vec<Spec>, cand: Vec<u32>, res: Vec<Res>, streets: Vec<Res>, tmp: Vec<u32> }
thread_local! { static SCRATCH: RefCell<Scratch> = RefCell::new(Scratch::default()); }

#[derive(Clone, Copy)]
struct Near(LocalFrame);
impl Near {
    fn new(p: LatLon) -> Near { Near(LocalFrame::new(p)) }
    #[inline]
    fn dist(&self, lat: i32, lon: i32) -> f32 {
        let (dx, dy) = self.0.xy32(LatLon { lat, lon });
        (dx * dx + dy * dy).sqrt()
    }
    #[inline]
    fn boost(&self, lat: i32, lon: i32) -> f32 {
        let d = self.dist(lat, lon);
        let r = d / 2_000.0;
        45.0 / (1.0 + r * r) + 5.0 / (1.0 + d / 20_000.0)
    }
}
fn bsearch(mut lo: usize, mut hi: usize, pred: impl Fn(usize) -> bool) -> usize {
    while lo < hi {
        let mid = (lo + hi) / 2;
        if pred(mid) { lo = mid + 1; } else { hi = mid; }
    }
    lo
}
fn keep_smallest(v: &mut Vec<u32>, k: usize) -> bool {
    if v.len() <= k { return false; }
    v.select_nth_unstable(k);
    v.truncate(k);
    true
}
fn hit_base(kind: HitKind, id: String, name: String, detail: String, pos: LatLon, score: f32, icon: &str) -> Hit {
    Hit { kind, id, name, detail, pos, station: None, score, icon: icon.into(), category: String::new(), info: None, prominence: None, tag: String::new() }
}

impl SearchIndex {
    pub fn has_tags(&self) -> bool { self.more.present }
    fn tag_id(&self, t: &str) -> Option<u16> { self.more.tag_names.binary_search_by(|n| n.as_str().cmp(t)).ok().map(|i| i as u16) }
    fn tag_name(&self, id: u16) -> &str { self.more.tag_names.get(id as usize).map_or("", String::as_str) }
    fn place_extras(&self, rank: usize) -> (Option<u8>, String) {
        if !self.more.present || rank >= self.more.prom.len() { (None, String::new()) }
        else { (Some(self.more.prom[rank]), self.tag_name(self.more.tag[rank]).to_string()) }
    }
    fn doc_has_words(&self, d: usize, q: &Toks) -> bool {
        let f = &self.fwd[self.fwd_off[d] as usize..self.fwd_off[d + 1] as usize];
        (0..q.len()).all(|i| f.iter().filter(|&&e| e >> CLS_SHIFT != CLS_LOC).any(|&e| {
            word_matches(q.get(i), i + 1 == q.len(), self.vocab.str((e & ID_MASK) as usize), e >> CLS_SHIFT == CLS_ALT && e & MINOR != 0)
        }))
    }
    fn extra_has_words(&self, u: usize, q: &Toks) -> bool {
        let mut p = self.more.u_strs.str(u).split('\x1f');
        let mut words = text::tokens(p.next().unwrap_or(""));
        words.extend(text::tokens(p.next().unwrap_or("")));
        (0..q.len()).all(|i| words.iter().any(|w| word_matches(q.get(i), i + 1 == q.len(), w, false)))
    }
    fn extra_hit(&self, u: usize, score: f32) -> Hit {
        let m = &self.more;
        let mut p = m.u_strs.str(u).split('\x1f');
        let (name, op, addr) = (p.next().unwrap_or(""), p.next().unwrap_or(""), p.next().unwrap_or(""));
        let label = self.cats.get(m.u_cat[u] as usize).map_or("Place", String::as_str);
        let name = if !name.is_empty() { name.to_string() } else if !op.is_empty() && op.len() <= 40 { format!("{label} ({op})") } else { label.to_string() };
        let detail = join_detail(label, addr, self.loc_parts(m.u_loc[u]).1);
        let mut h = hit_base(HitKind::Poi, format!("poi:{}", m.u_code[u]), name, detail, LatLon { lat: m.u_lat[u], lon: m.u_lon[u] }, score, cats::icon(label, cats::CLASS_POI));
        h.category = label.to_string();
        h.info = m.u_info_id.get(u).copied().filter(|&id| id != 0).and_then(|id| PoiInfo::decode_with_logos(m.u_info.str(id as usize), Some(&self.poi_logos))).map(Box::new);
        (h.prominence, h.tag) = (Some(m.u_prom[u]), self.tag_name(m.u_tag[u]).to_string());
        h
    }

    pub fn search_tags(&self, tags: &[&str], q: &str, near: LatLon, within: Option<BBox>, radius_m: f32, limit: usize) -> Vec<Hit> {
        self.search_tags_named(tags, q, near, within, radius_m, limit, 0)
    }

    #[allow(clippy::too_many_arguments)]
    pub fn search_tags_named(&self, tags: &[&str], q: &str, near: LatLon, within: Option<BBox>, radius_m: f32, limit: usize, named: usize) -> Vec<Hit> {
        let m = &self.more;
        if !m.present || limit == 0 || near.is_none() { return Vec::new(); }
        let mut ids: Vec<u16> = tags.iter().filter_map(|t| self.tag_id(t.trim())).collect();
        ids.sort_unstable();
        ids.dedup();
        let (area, nr, mut cand) = (within.unwrap_or_else(|| BBox::around(near, radius_m)), Near::new(near), Vec::new());
        for &t in &ids {
            let (a, b) = (m.t_off[t as usize] as usize, m.t_off[t as usize + 1] as usize);
            let from = a + m.t_lat[a..b].partition_point(|&l| l < area.min.lat);
            for k in from..b {
                if m.t_lat[k] > area.max.lat { break; }
                if m.t_lon[k] < area.min.lon || m.t_lon[k] > area.max.lon { continue; }
                let d = nr.dist(m.t_lat[k], m.t_lon[k]);
                if within.is_some() || d <= radius_m { cand.push((d, m.t_ref[k], t)); }
            }
        }
        top_k_sort(&mut cand, TAG_NEAREST, |a, b| a.0.total_cmp(&b.0).then(a.1.cmp(&b.1)));
        let mut words = Toks::default();
        text::tokenize_query(q, &mut words);
        let (mut seen, mut hits, mut with_name) = (FxHashSet::default(), Vec::with_capacity(limit), 0);
        for &(d, r, t) in &cand {
            let unnamed = r & TAG_ONLY != 0 && m.u_strs.get((r & !TAG_ONLY) as usize).first() == Some(&0x1f);
            if (hits.len() >= limit && unnamed) || !seen.insert(r) { continue; }
            let mut h = if r & TAG_ONLY != 0 {
                let u = (r & !TAG_ONLY) as usize;
                if words.len() > 0 && !self.extra_has_words(u, &words) { continue; }
                self.extra_hit(u, d)
            } else {
                let doc = self.poi_doc[r as usize] as usize;
                if words.len() > 0 && !self.doc_has_words(doc, &words) { continue; }
                self.doc_hit(doc as u32, d)
            };
            h.tag = self.tag_name(t).to_string();
            let apart = if unnamed { 25.0 } else { 80.0 };
            if hits.iter().any(|o: &Hit| o.name == h.name && o.category == h.category && o.pos.dist_m(&h.pos) < apart) { continue; }
            hits.push(h);
            with_name += usize::from(!unnamed);
            if hits.len() >= limit && with_name >= named { break; }
        }
        hits
    }
    fn place_at(&self, pos: LatLon, max_m: f32) -> Option<(u32, f32)> {
        if !self.more.present { return None; }
        const SKIP: [&str; 10] = ["place", "natural", "waterway", "landuse", "highway", "boundary", "information", "power", "barrier", "route"];
        let (nr, (cx, cy), mut best) = (Near::new(pos), self.dgrid.xy(pos), None::<(u32, f32)>);
        for r in 0..=1 {
            for_ring(cx, cy, r, |x, y| {
                for &d in self.dgrid.cell(x, y) {
                    let di = d as usize;
                    if self.kind[di] != KIND_POI || (self.cat[di] >> 12) as u8 != cats::CLASS_POI { continue; }
                    let dist = nr.dist(self.lat[di], self.lon[di]);
                    if dist > max_m || best.is_some_and(|b| b.1 <= dist) { continue; }
                    let key = self.more.tag.get(self.ext[di] as usize).map_or("", |&t| self.tag_name(t)).split(':').next().unwrap_or("");
                    if !key.is_empty() && !SKIP.contains(&key) { best = Some((d, dist)); }
                }
            });
        }
        best
    }

    pub fn search(&self, query: &str, near: Option<LatLon>, limit: usize) -> Vec<Hit> { self.search_within(query, near, None, limit) }

    pub fn search_within(&self, query: &str, near: Option<LatLon>, within: Option<BBox>, limit: usize) -> Vec<Hit> {
        if limit == 0 || self.kind.is_empty() { return Vec::new(); }
        SCRATCH.with(|s| match s.try_borrow_mut() {
            Ok(mut sc) => self.search_in(&mut sc, query, near, within.as_ref(), limit),
            Err(_) => self.search_in(&mut Scratch::default(), query, near, within.as_ref(), limit),
        })
    }
    fn res_pos(&self, r: &Res) -> LatLon { if r.house { self.house_pos(r.id as usize) } else { self.doc_pos(r.id as usize) } }
    fn search_in(&self, sc: &mut Scratch, query: &str, near: Option<LatLon>, within: Option<&BBox>, limit: usize) -> Vec<Hit> {
        let Scratch { toks, specs, cand, res, streets, tmp } = sc;
        toks.clear();
        text::tokenize_query(query, toks);
        let n = toks.len().min(MAX_Q);
        if n == 0 { return Vec::new(); }
        let near = near.filter(|p| !p.is_none()).map(Near::new);
        res.clear();
        let last = |i: usize| i + 1 == toks.len();
        let country = (n >= 2).then(|| (0..n).find_map(|i| country::named(toks.get(i), last(i)))).flatten();
        match country {
            None => self.read(toks, specs, near.as_ref(), cand, streets, tmp, true, res),
            Some(c) => {
                self.read(toks, specs, near.as_ref(), cand, streets, tmp, false, res);
                let mut rest = Toks::default();
                for i in 0..n { if country::named(toks.get(i), last(i)).is_none() { rest.push(toks.get(i)); } }
                if rest.len() > 0 {
                    let mut more = Vec::new();
                    self.read(&rest, specs, near.as_ref(), cand, streets, tmp, true, &mut more);
                    for r in &mut more { r.score -= if country::of(self.res_pos(r)) == c { 3.0 } else { 40.0 }; }
                    let floor = more.iter().filter(|r| !r.weak).map(|r| r.score).fold(f32::NEG_INFINITY, f32::max);
                    if floor.is_finite() {
                        for r in res.iter_mut().filter(|r| r.full != 0) { r.score = r.score.max(floor + 0.5 + r.score * 1e-3); }
                    }
                    res.extend(more);
                }
            }
        }
        if let Some(b) = within { res.retain(|r| b.contains(&self.res_pos(r))); }
        top_k_sort(res, (limit * 2 + 8).min(res.len()), |a, b| b.score.total_cmp(&a.score).then(a.house.cmp(&b.house)).then(a.id.cmp(&b.id)));
        res.dedup_by(|b, a| a.house == b.house && a.id == b.id);
        let mut hits = Vec::with_capacity(limit);
        for r in res.iter() {
            let h = if r.house { self.house_hit(r.id, r.score) } else { self.doc_hit(r.id, r.score) };
            if hits.iter().any(|o: &Hit| o.kind == h.kind && o.name == h.name && o.detail == h.detail && o.pos.dist_m(&h.pos) < 200.0) { continue; }
            hits.push(h);
            if hits.len() == limit { break; }
        }
        hits
    }

    #[allow(clippy::too_many_arguments)]
    fn read(&self, toks: &Toks, specs: &mut Vec<Spec>, near: Option<&Near>, cand: &mut Vec<u32>, streets: &mut Vec<Res>, tmp: &mut Vec<u32>, relax: bool, res: &mut Vec<Res>) {
        let n = toks.len().min(MAX_Q);
        specs.resize_with(specs.len().max(n), Spec::default);
        for (i, spec) in specs.iter_mut().enumerate().take(n) { self.make_spec(toks.get(i), i + 1 == n, spec); }
        let all: Vec<u8> = (0..n as u8).collect();
        self.run_kept(toks, &specs[..n], &all, near, cand, streets, res);
        let strong = |res: &[Res]| res.iter().filter(|r| !r.weak).count();
        if strong(res) < 3 {
            let empty: Vec<bool> = specs[..n].iter().map(|s| s.ranges.is_empty()).collect();
            let any_empty = empty.iter().any(|&e| e);
            let mut changed = false;
            for i in 0..n {
                let t = toks.get(i);
                if t.len() >= 5 && !t.as_bytes()[0].is_ascii_digit() && (!any_empty || empty[i]) {
                    changed |= self.add_fuzzy(t, i + 1 == n, &mut specs[i], tmp);
                }
            }
            if changed { self.run_kept(toks, &specs[..n], &all, near, cand, streets, res); }
        }
        if relax && strong(res) < 3 && n >= 2 { self.relax(toks, &specs[..n], near, cand, streets, res); }
        lift(res, |r| r.full == TOWN_STOP, MAIN_STATION);
        lift(res, |r| !r.weak && r.full == 0, FULL_TOWN);
    }

    #[allow(clippy::too_many_arguments)]
    fn run_kept(&self, toks: &Toks, specs: &[Spec], keep: &[u8], near: Option<&Near>, cand: &mut Vec<u32>, streets: &mut Vec<Res>, res: &mut Vec<Res>) {
        self.run(specs, keep, false, near, cand, res);
        if keep.len() < 2 { return; }
        let (mut sel, mut tried) = ([0u8; MAX_Q], 0);
        for &tk_u8 in keep.iter().rev() {
            let tk = tk_u8 as usize;
            if !text::is_house_number(toks.get(tk)) { continue; }
            let mut m = 0;
            for &i in keep.iter().filter(|&&i| i as usize != tk) { (sel[m], m) = (i, m + 1); }
            streets.clear();
            self.run(specs, &sel[..m], true, near, cand, streets);
            self.houses(toks.get(tk), tk + 1 == specs.len(), near, streets, res);
            tried += 1;
            if tried == 3 { break; }
        }
    }
    fn relax(&self, toks: &Toks, specs: &[Spec], near: Option<&Near>, cand: &mut Vec<u32>, streets: &mut Vec<Res>, res: &mut Vec<Res>) {
        let (mut base, mut base_cost) = (Vec::with_capacity(specs.len()), 0.0);
        for (i, sp) in specs.iter().enumerate() {
            let ((nn, l), t) = (self.counts(sp), toks.get(i));
            if nn + l == 0 && !text::is_house_number(t) { base_cost += 6.0; }
            else if text::is_filler(t) { base_cost += 3.0; }
            else { base.push((nn + l, i as u8)); }
        }
        let mut cost = [0f32; MAX_Q];
        let mut by_count = base.clone();
        by_count.sort_by_key(|&(c, i)| (std::cmp::Reverse(c), i));
        for (r, &(_, i)) in by_count.iter().enumerate() { cost[i as usize] = 10.0 + 15.0 * r as f32; }
        let base: Vec<u8> = base.iter().map(|&(_, i)| i).collect();
        let mut floor = res.iter().filter(|r| !r.weak).map(|r| r.score).fold(f32::INFINITY, f32::min);
        let mut found = res.iter().filter(|r| !r.weak).count();
        let mut step = |readings: &[(Vec<u8>, f32)], res: &mut Vec<Res>, floor: &mut f32| {
            let at = res.len();
            for (keep, penalty) in readings {
                let a = res.len();
                self.run_kept(toks, specs, keep, near, cand, streets, res);
                for r in &mut res[a..] { (r.score, r.full) = (r.score - penalty, 0); }
            }
            if floor.is_finite() { for r in &mut res[at..] { r.score = r.score.min(*floor - 0.5); } }
            *floor = res[at..].iter().filter(|r| !r.weak).map(|r| r.score).fold(*floor, f32::min);
            res[at..].iter().filter(|r| !r.weak).count()
        };
        if base.len() < specs.len() && !base.is_empty() { found += step(&[(base.clone(), base_cost)], res, &mut floor); }
        if found < 3 && base.len() >= 2 {
            let one: Vec<_> = (0..base.len()).map(|s| (base.iter().enumerate().filter(|&(j, _)| j != s).map(|(_, &k)| k).collect(), base_cost + cost[base[s] as usize])).collect();
            found += step(&one, res, &mut floor);
            if found < 3 && base.len() >= 3 {
                let two: Vec<_> = (0..base.len()).flat_map(|a| (a + 1..base.len()).map(move |b| (a, b)))
                    .map(|(a, b)| (base.iter().enumerate().filter(|&(j, _)| j != a && j != b).map(|(_, &k)| k).collect(), base_cost + cost[base[a] as usize] + cost[base[b] as usize]))
                    .collect();
                step(&two, res, &mut floor);
            }
        }
    }
    fn prefix_range(&self, p: &[u8]) -> (u32, u32) {
        let n = self.vocab.len();
        let lo = bsearch(0, n, |i| self.vocab.get(i) < p);
        (lo as u32, bsearch(lo, n, |i| self.vocab.get(i).starts_with(p)) as u32)
    }
    fn vocab_find(&self, t: &[u8]) -> Option<u32> {
        let (n, lo) = (self.vocab.len(), bsearch(0, self.vocab.len(), |i| self.vocab.get(i) < t));
        (lo < n && self.vocab.get(lo) == t).then_some(lo as u32)
    }
    fn make_spec(&self, tok: &str, last: bool, spec: &mut Spec) {
        spec.ranges.clear();
        (spec.exact, spec.last, spec.pure, spec.len) = (NONE, last, false, tok.len());
        let (b, digit) = (tok.as_bytes(), tok.as_bytes()[0].is_ascii_digit());
        if last || (b.len() >= 3 && !digit) {
            let (lo, hi) = self.prefix_range(b);
            if lo < hi {
                spec.ranges.push(Rng { lo, hi, q: Q_PREFIX });
                spec.pure = true;
                if self.vocab.get(lo as usize) == b { spec.exact = lo; }
            }
        } else if let Some(id) = self.vocab_find(b) {
            spec.ranges.push(Rng { lo: id, hi: id + 1, q: Q_EXACT });
            spec.exact = id;
        }
        if !digit && b.len() >= 2 {
            for &(src, dst) in text::ALIASES {
                let q = if src == tok { Q_ALIAS } else if last && b.len() >= 3 && src.starts_with(tok) { Q_PREFIX } else { continue };
                if let Some(id) = self.vocab_find(dst.as_bytes()) { spec.ranges.push(Rng { lo: id, hi: id + 1, q }); }
            }
        }
    }
    fn add_fuzzy(&self, tok: &str, last: bool, spec: &mut Spec, tmp: &mut Vec<u32>) -> bool {
        let (q, n) = (tok.as_bytes(), tok.len());
        tmp.clear();
        let (lo, hi) = self.prefix_range(&q[..if n <= 6 { 1 } else { 2 }]);
        for id in lo..hi {
            let t = self.vocab.get(id as usize);
            if t.len() + 1 >= n && ((t.len() <= n + 1 && text::within1(q, t, false)) || (last && text::within1(q, t, true))) { tmp.push(id); }
        }
        if n >= 7 {
            let (suf, nv) = (&q[3..], self.vocab_rev.len());
            let mut i = bsearch(0, nv, |i| self.vocab.get(self.vocab_rev[i] as usize).iter().rev().cmp(suf.iter().rev()) == Ordering::Less);
            while i < nv {
                let id = self.vocab_rev[i];
                let t = self.vocab.get(id as usize);
                if !t.ends_with(suf) { break; }
                if t.len() + 1 >= n && t.len() <= n + 1 && text::within1(q, t, false) { tmp.push(id); }
                i += 1;
            }
        }
        tmp.sort_unstable();
        tmp.dedup();
        let (before, mut i) = (spec.ranges.len(), 0);
        while i < tmp.len() && spec.ranges.len() < before + 48 {
            let (lo, mut hi) = (tmp[i], tmp[i] + 1);
            i += 1;
            while i < tmp.len() && tmp[i] == hi { (hi, i) = (hi + 1, i + 1); }
            if !(lo..hi).all(|id| spec.quality(id) >= Q_PREFIX) { spec.ranges.push(Rng { lo, hi, q: Q_FUZZY }); }
        }
        if spec.ranges.len() > before {
            spec.pure = spec.pure && before > 0;
            true
        } else { false }
    }

    #[inline] fn npost(&self, lo: u32, hi: u32) -> &[u32] { &self.npost[self.npost_off[lo as usize] as usize..self.npost_off[hi as usize] as usize] }
    #[inline] fn lpost(&self, lo: u32, hi: u32) -> &[u32] { &self.lpost[self.lpost_off[lo as usize] as usize..self.lpost_off[hi as usize] as usize] }
    fn counts(&self, spec: &Spec) -> (usize, usize) {
        spec.ranges.iter().fold((0, 0), |(n, l), r| (n + self.npost(r.lo, r.hi).len(), l + self.lpost(r.lo, r.hi).len()))
    }
    fn heavy_list(&self, p: &[u8]) -> Option<&[u32]> {
        if p.len() > HEAVY_MAX_LEN { return None; }
        let (n, i) = (self.heavy_keys.len(), bsearch(0, self.heavy_keys.len(), |i| self.heavy_keys.get(i) < p));
        (i < n && self.heavy_keys.get(i) == p).then(|| &self.heavy[self.heavy_off[i] as usize..self.heavy_off[i + 1] as usize])
    }
    fn run(&self, specs: &[Spec], sel: &[u8], streets_only: bool, near: Option<&Near>, cand: &mut Vec<u32>, out: &mut Vec<Res>) {
        let m = sel.len();
        if m == 0 { return; }
        let (mut driver, mut driver_n, mut name_n) = (0, usize::MAX, 0);
        for (i, &s) in sel.iter().enumerate() {
            let (n, l) = self.counts(&specs[s as usize]);
            if n + l == 0 { return; }
            if n + l < driver_n { (driver_n, driver, name_n) = (n + l, i, n); }
        }
        let spec = &specs[sel[driver] as usize];
        cand.clear();
        let name_only = m == 1 && name_n >= 200;
        let need_name = streets_only || name_only;
        let truncated = if m == 1 && name_n > HEAVY_MIN && !streets_only {
            let mut rest = 0;
            if let Some(list) = spec.pure.then(|| {
                let r = spec.ranges[0];
                let (a, b) = (self.vocab.get(r.lo as usize), self.vocab.get(r.hi as usize - 1));
                self.heavy_list(&a[..a.iter().zip(b).take_while(|(x, y)| x == y).count()])
            }).flatten() {
                cand.extend_from_slice(list);
                rest = 1;
            }
            if spec.exact != NONE {
                let list = self.npost(spec.exact, spec.exact + 1);
                cand.extend(list.iter().take(HEAVY_TOP).map(|&d| d & POST_MASK));
                cand.extend(list.iter().take(40_000).skip(HEAVY_TOP).filter(|&&d| d & SOLE != 0).take(HEAVY_TOP / 2).map(|&d| d & POST_MASK));
            }
            for r in &spec.ranges[rest..] {
                let list = self.npost(r.lo, r.hi);
                if r.hi - r.lo == 1 {
                    cand.extend(list.iter().take(HEAVY_TOP).map(|&d| d & POST_MASK));
                } else {
                    let at = cand.len();
                    cand.extend(list.iter().map(|&d| d & POST_MASK));
                    if cand.len() - at > HEAVY_TOP * 4 {
                        cand[at..].select_nth_unstable(HEAVY_TOP * 4);
                        cand.truncate(at + HEAVY_TOP * 4);
                    }
                }
            }
            true
        } else {
            for r in &spec.ranges {
                cand.extend(self.npost(r.lo, r.hi).iter().map(|&d| d & POST_MASK));
                if !name_only { cand.extend_from_slice(self.lpost(r.lo, r.hi)); }
            }
            if streets_only { cand.retain(|&d| self.kind[d as usize] == KIND_STREET); }
            keep_smallest(cand, BUDGET)
        };
        cand.sort_unstable();
        cand.dedup();
        for &d in cand.iter() {
            if streets_only && self.kind[d as usize] != KIND_STREET { continue; }
            if let Some((score, weak, full)) = self.score_doc(d, specs, sel, near, need_name) {
                out.push(Res { score, id: d, house: false, weak, full });
            }
        }
        if let (true, Some(nr)) = (truncated, near) {
            let ((cx, cy), mut budget, mut found) = (self.dgrid.xy(nr.0.origin), LOCAL_BUDGET, 0);
            for r in 0..=8i32 {
                for_ring(cx, cy, r, |x, y| {
                    for &d in self.dgrid.cell(x, y) {
                        if streets_only && self.kind[d as usize] != KIND_STREET { continue; }
                        budget -= 1;
                        if cand.binary_search(&d).is_ok() { continue; }
                        if let Some((score, weak, full)) = self.score_doc(d, specs, sel, near, need_name) {
                            out.push(Res { score, id: d, house: false, weak, full });
                            found += 1;
                        }
                    }
                });
                if budget <= 0 || (r >= 2 && found >= 30) { break; }
            }
        }
    }
    fn score_doc(&self, d: u32, specs: &[Spec], sel: &[u8], near: Option<&Near>, need_name: bool) -> Option<(f32, bool, u8)> {
        let di = d as usize;
        let f = &self.fwd[self.fwd_off[di] as usize..self.fwd_off[di + 1] as usize];
        let n_name = f.iter().take_while(|&&e| e >> CLS_SHIFT == CLS_NAME).count();
        let n_alt = f[n_name..].iter().take_while(|&&e| e >> CLS_SHIFT == CLS_ALT).count();
        let ((name, rest), m) = (f.split_at(n_name), sel.len());
        let (alt, loc) = rest.split_at(n_alt);
        let (mut used, mut qual, mut wher, mut at) = (0u32, [0u8; MAX_Q], [0u8; MAX_Q], [0u8; MAX_Q]);
        let (mut shared, mut plain_alt, mut n_region) = (false, false, 0usize);
        for (i, &si) in sel.iter().enumerate() {
            let sp = &specs[si as usize];
            let (mut bq, mut bj) = (0u8, 0usize);
            for (j, &e) in name.iter().enumerate() {
                if (used >> j) & 1 == 1 { continue; }
                let q = sp.quality(e & ID_MASK);
                if q > bq {
                    (bq, bj) = (q, j);
                    if q == Q_EXACT { break; }
                }
            }
            if bq > 0 {
                used |= 1 << bj;
                (qual[i], wher[i], at[i]) = (bq, 1, bj as u8);
                continue;
            }
            for &e in alt {
                let q = sp.quality(e & ID_MASK);
                if e & MINOR != 0 && q < Q_ALIAS && (q < Q_PREFIX || sp.len < KEYWORD_MIN_PREFIX) { continue; }
                if q > bq { (bq, bj) = (q, usize::from(e & MINOR == 0)); }
            }
            if bq > 0 {
                (qual[i], wher[i]) = (bq, 2);
                plain_alt |= bj == 1;
                continue;
            }
            let mut region = false;
            for &e in loc {
                let q = sp.quality(e & ID_MASK);
                if q > bq || (q == bq && q > 0 && region && e & MINOR == 0) { (bq, region) = (q, e & MINOR != 0); }
            }
            if bq > 0 {
                (qual[i], wher[i]) = (bq, 3);
                n_region += usize::from(region);
                continue;
            }
            for (j, &e) in name.iter().enumerate() {
                let q = sp.quality(e & ID_MASK);
                if q > bq { (bq, bj) = (q, j); }
            }
            if bq == 0 { return None; }
            (qual[i], wher[i], at[i], shared) = (bq, 1, bj as u8, true);
        }
        let in_name = wher[..m].iter().filter(|&&w| w == 1).count();
        let in_alt = wher[..m].iter().filter(|&&w| w == 2).count();
        let in_loc = m - in_name - in_alt;
        let minor_only = in_name > 0 && in_alt == 0 && in_loc > 0 && (0..m).all(|i| wher[i] != 1 || name[at[i] as usize] & MINOR != 0);
        if need_name && in_name + in_alt == 0 { return None; }
        let (covered, name_exact, in_order) = (used.count_ones() as usize, (0..m).all(|i| wher[i] != 1 || qual[i] >= Q_ALIAS), (0..m).all(|i| wher[i] == 1 && at[i] as usize == i));
        let sub = if self.kind[di] == KIND_STATION { self.cat[di] as usize } else { 0 };
        let class = if self.kind[di] == KIND_POI { (self.cat[di] >> 12) as u8 } else { 0 };
        let locality = class == CLASS_PLACE_MAJOR || class == CLASS_PLACE_MINOR;
        let (sig, sig_cov) = name.iter().enumerate().filter(|(_, &e)| e & MINOR == 0).fold((0usize, 0usize), |(s, c), (j, _)| (s + 1, c + ((used >> j) & 1) as usize));
        let bonus = if minor_only { -25.0 }
        else if shared { 19.0 }
        else if in_name == m {
            if covered == n_name && name_exact { 60.0 - if locality { 12.0 } else { 0.0 } }
            else {
                let base: f32 = if in_order { 40.0 + if covered == n_name { 5.0 } else { 0.0 } }
                    else if sub > 0 && name_exact && covered == n_name - sub && used == (((1u32 << n_name) - 1) & !((1u32 << sub) - 1)) { 50.0 }
                    else if sub > 0 && (0..m).all(|i| at[i] as usize == sub + i) { 32.0 }
                    else if covered == n_name { 36.0 } else { 25.0 };
                let frac = if sig > 0 && sig_cov < sig { sig_cov as f32 / sig as f32 } else { 0.0 };
                base.max(25.0 + 30.0 * frac * frac)
            }
        } else if in_name > 0 {
            let name_full = covered == n_name && name_exact;
            if in_alt == 0 && name_full { 52.0 }
            else if in_loc == 0 && name_full && (0..m).all(|i| qual[i] >= Q_ALIAS) { 46.0 }
            else if in_loc == 0 || (in_alt == 0 && {
                let mut k = 0;
                (0..m).all(|i| wher[i] != 1 || { k += 1; at[i] as usize == k - 1 })
            }) { 30.0 }
            else { 12.0 }
        } else if in_alt > 0 {
            if in_loc > 0 { 12.0 } else if !plain_alt { 34.0 } else if (0..m).all(|i| qual[i] >= Q_ALIAS) { 24.0 } else { 16.0 }
        } else { -25.0 };
        let mut s = self.stat[di] as f32 * 0.5 + bonus - 10.0 * n_region as f32;
        if in_name > 0 { s -= (1.5 * (sig - sig_cov.min(sig)) as f32).min(6.0); }
        for (i, &si) in sel.iter().enumerate() {
            let last = specs[si as usize].last;
            match qual[i] { Q_FUZZY => s -= 12.0, Q_PREFIX if !last => s -= 3.0, Q_ALIAS => s -= 3.0, Q_EXACT if last => s += 4.0, _ => {} }
        }
        if let Some(nr) = near { s += nr.boost(self.lat[di], self.lon[di]); }
        let whole = !minor_only && !shared && in_name == m && covered == n_name && name_exact;
        let town_stop = sub > 0 && !shared && in_name == m && name_exact && used == (1u32 << sub) - 1;
        let full = if town_stop {
            if name[sub..].iter().all(|&e| STATION_WORDS.contains(&self.vocab.get((e & ID_MASK) as usize))) { MAIN_STATION } else { TOWN_STOP }
        } else if !whole { 0 }
        else if locality && self.cats.get((self.cat[di] & 0xfff) as usize).is_some_and(|l| matches!(l.as_str(), "City" | "Town" | "Village")) { FULL_TOWN }
        else { FULL_NAME };
        Some((s, minor_only || in_name + in_alt == 0, full))
    }
    fn houses(&self, num: &str, num_is_last: bool, near: Option<&Near>, streets: &mut Vec<Res>, out: &mut Vec<Res>) {
        let n_int = text::leading_int(num);
        if n_int == u32::MAX || streets.is_empty() { return; }
        if streets.len() > 40 {
            streets.select_nth_unstable_by(40, |a, b| b.score.total_cmp(&a.score));
            streets.truncate(40);
        }
        let pure_digits = num.bytes().all(|b| b.is_ascii_digit());
        let ids_of = |lo: u32, hi: u32| (self.hn_int.partition_point(|&x| x < lo) as u32, self.hn_int.partition_point(|&x| x <= hi) as u32);
        let (same, mut any_exact) = (ids_of(n_int, n_int), false);
        for st in streets.iter_mut() {
            let (di, s) = (st.id as usize, self.ext[st.id as usize] as usize);
            let (a, b) = (self.house_off[s] as usize, self.house_off[s + 1] as usize);
            let (hs, base_pos) = (&self.h_hn[a..b], self.doc_pos(di));
            let base = st.score - near.map_or(0.0, |n| n.boost(base_pos.lat, base_pos.lon));
            let mut push = |h: usize, bonus: f32| {
                let hp = self.house_pos_on(h, base_pos);
                out.push(Res { score: base + bonus + near.map_or(0.0, |n| n.boost(hp.lat, hp.lon)), id: h as u32, house: true, weak: false, full: 0 });
            };
            let (mut exact, mut extra, i0) = (false, 0.0f32, hs.partition_point(|&x| x < same.0));
            for (k, &hn) in hs[i0..].iter().enumerate() {
                if hn >= same.1 { break; }
                let key = self.hn_key.get(hn as usize);
                if key == num.as_bytes() {
                    exact = true;
                    push(a + i0 + k, 45.0);
                } else if key.starts_with(num.as_bytes()) && extra < 4.0 {
                    extra += 0.5;
                    push(a + i0 + k, 28.0 - extra);
                } else if !pure_digits && key.iter().all(u8::is_ascii_digit) {
                    push(a + i0 + k, 12.0);
                }
            }
            if num_is_last && pure_digits && !num.starts_with('0') {
                let (mut mult, mut shown) = (10u32, 0.0f32);
                while mult <= 1000 && n_int < 10_000 && shown < 3.0 {
                    let r = ids_of(n_int * mult, n_int * mult + mult - 1);
                    let j0 = hs.partition_point(|&x| x < r.0);
                    for (k, &hn) in hs[j0..].iter().enumerate() {
                        if hn >= r.1 || shown >= 3.0 { break; }
                        shown += 0.5;
                        push(a + j0 + k, 12.0 - shown);
                    }
                    mult *= 10;
                }
            }
            st.house = exact;
            any_exact |= exact;
        }
        if !any_exact && num.len() < 4 {
            for st in streets.iter().filter(|s| !s.house) {
                out.push(Res { score: st.score - 6.0, id: st.id, house: false, weak: st.weak, full: 0 });
            }
        }
    }
    fn loc_parts(&self, loc: u16) -> (&str, &str) {
        if loc == LOC_NONE || loc as usize >= self.locs.len() { return ("", ""); }
        let s = self.locs.str(loc as usize);
        s.split_once('\x1f').unwrap_or((s, ""))
    }
    fn loc_label(&self, loc: u16) -> String {
        match self.loc_parts(loc) { ("", c) => c.to_string(), (p, "") => p.to_string(), (p, c) => format!("{p} {c}") }
    }
    fn doc_pos(&self, d: usize) -> LatLon { LatLon { lat: self.lat[d], lon: self.lon[d] } }
    fn doc_stat_hit(&self, d: u32) -> Option<Hit> { (d != NONE).then(|| self.doc_hit(d, self.stat[d as usize] as f32 * 0.5)) }
    fn doc_hit(&self, d: u32, score: f32) -> Hit {
        let di = d as usize;
        let (name, sub) = self.strs.str(di).split_once('\x1f').unwrap_or((self.strs.str(di), ""));
        let pos = self.doc_pos(di);
        match self.kind[di] {
            KIND_STATION => {
                let st = self.ext[di];
                let mut h = hit_base(HitKind::Station, format!("st:{}", self.st_ids[st as usize]), name.into(), String::new(), pos, score, "station");
                h.station = Some(st);
                h
            }
            KIND_POI => {
                let (label, class) = (self.cats.get((self.cat[di] & 0xfff) as usize).map_or("Place", String::as_str), (self.cat[di] >> 12) as u8);
                let (pc, city) = self.loc_parts(self.loc[di]);
                let detail = match class {
                    CLASS_PLACE_MAJOR => label.to_string(),
                    CLASS_PLACE_MINOR => {
                        let tail = if kante_core::text::normalize(city) == kante_core::text::normalize(name) { pc.to_string() } else { self.loc_label(self.loc[di]) };
                        join_detail(label, &tail, "")
                    }
                    CLASS_NATURE => join_detail(label, city, ""),
                    _ => join_detail(label, sub, city),
                };
                let rank = self.ext[di] as usize;
                let mut h = hit_base(HitKind::Poi, format!("poi:{}", self.poi_code.get(rank).copied().unwrap_or(0)), name.into(), detail, pos, score, cats::icon(label, class));
                (h.category, h.info) = (label.into(), self.poi_info_at(rank).map(Box::new));
                (h.prominence, h.tag) = self.place_extras(rank);
                h
            }
            _ => {
                let detail = if self.cat[di] == 1 { self.loc_parts(self.loc[di]).1.to_string() } else { self.loc_label(self.loc[di]) };
                hit_base(HitKind::Address, format!("addr:{}", (self.ext[di] as u64) * 2 + 1), name.into(), detail, pos, score, "address")
            }
        }
    }
    fn house_hit(&self, h: u32, score: f32) -> Hit {
        let hi = h as usize;
        let d = self.street_doc.get(self.house_off.partition_point(|&o| o <= h) - 1).copied().unwrap_or(NONE);
        let (sname, base) = if d == NONE { ("", LatLon::NONE) } else { (self.doc_name(d as usize), self.doc_pos(d as usize)) };
        let hn = text::outbuilding_of(self.hn_raw.str(self.h_hn[hi] as usize));
        hit_base(HitKind::Address, format!("addr:{}", h as u64 * 2), format!("{sname} {hn}"), self.loc_label(self.h_loc[hi]), self.house_pos_on(hi, base), score, "address")
    }

    pub fn resolve(&self, id: &str) -> Option<Hit> {
        if let Some(g) = id.strip_prefix("st:") {
            let i = self.st_sorted.binary_search_by(|&s| self.st_ids[s as usize].as_str().cmp(g)).ok()?;
            return self.doc_stat_hit(self.st_doc[self.st_sorted[i] as usize]);
        }
        if let Some(n) = id.strip_prefix("poi:") {
            let code: u64 = n.parse().ok()?;
            return match self.poi_code.binary_search(&code) {
                Ok(i) => self.doc_stat_hit(self.poi_doc[i]),
                Err(_) => self.more.u_code.binary_search(&code).ok().map(|u| self.extra_hit(u, 0.0)),
            };
        }
        let n: u64 = id.strip_prefix("addr:")?.parse().ok()?;
        if n & 1 == 1 {
            self.doc_stat_hit(*self.street_doc.get((n >> 1) as usize)?)
        } else {
            let h = n >> 1;
            (h < self.h_dpos.len() as u64).then(|| {
                let d = self.street_doc.get(self.house_off.partition_point(|&o| o as u64 <= h) - 1).copied().unwrap_or(NONE);
                self.house_hit(h as u32, if d == NONE { 0.0 } else { self.stat[d as usize] as f32 * 0.5 })
            })
        }
    }

    pub fn reverse(&self, pos: LatLon) -> Option<Hit> {
        if pos.is_none() { return None; }
        let (nr, n_houses, (cx, cy)) = (Near::new(pos), self.h_dpos.len() as u32, self.fine.xy(pos));
        let (mut house, mut street) = ((60.0f32, NONE), (150.0f32, NONE));
        for r in 0..=1 {
            for_ring(cx, cy, r, |x, y| {
                for &it in self.fine.cell(x, y) {
                    if it < n_houses {
                        let hp = self.house_pos(it as usize);
                        let d = nr.dist(hp.lat, hp.lon);
                        if d < house.0 { house = (d, it); }
                    } else {
                        let i = (it - n_houses) as usize;
                        let d = nr.dist(self.sp_lat[i], self.sp_lon[i]);
                        if d < street.0 { street = (d, self.sp_street[i]); }
                    }
                }
            });
        }
        if let Some((d, dist)) = self.place_at(pos, house.0.min(30.0)) { return Some(self.doc_hit(d, dist)); }
        if house.1 != NONE { return Some(self.house_hit(house.1, house.0)); }
        if street.1 != NONE {
            let d = self.street_doc[street.1 as usize];
            if d != NONE {
                let mut h = self.doc_hit(d, street.0);
                h.pos = pos;
                return Some(h);
            }
        }
        let ((cx, cy), mut best) = (self.dgrid.xy(pos), (f32::MAX, NONE));
        for r in 0..=10i32 {
            for_ring(cx, cy, r, |x, y| {
                for &d in self.dgrid.cell(x, y) {
                    let di = d as usize;
                    if self.kind[di] != KIND_POI { continue; }
                    let class = (self.cat[di] >> 12) as u8;
                    let dist = nr.dist(self.lat[di], self.lon[di]);
                    let eff = if class == CLASS_PLACE_MAJOR || class == CLASS_PLACE_MINOR { dist * 0.4 } else { dist };
                    if eff < best.0 { best = (eff, d); }
                }
            });
            if best.1 != NONE && best.0 < r as f32 * 450.0 * 0.4 { break; }
        }
        (best.1 != NONE).then(|| self.doc_hit(best.1, nr.dist(self.lat[best.1 as usize], self.lon[best.1 as usize])))
    }
}
fn join_detail(label: &str, a: &str, b: &str) -> String {
    match (a.is_empty(), b.is_empty()) {
        (true, true) => label.to_string(),
        (false, true) => format!("{label} · {a}"),
        (true, false) => format!("{label} · {b}"),
        (false, false) => format!("{label} · {a}, {b}"),
    }
}
