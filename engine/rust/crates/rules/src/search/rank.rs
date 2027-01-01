//! The order of what was found, and what of the library goes with it.
use super::places::{geographic, Hit};
use super::wire::Kept;
use crate::geo::{dist_m, Place};
use crate::search_intent::{fold, words};
use std::cmp::Ordering::Equal;
use std::sync::Arc;

pub type Hits = Vec<Arc<Hit>>;

/// What was found, by who found it: the engine by name, the map's files by kind and by name, and the engine's places.
#[derive(Default)]
pub struct Found {
    pub engine: Hits,
    pub kinds: Hits,
    pub names: Hits,
    pub places: Hits,
    /// Toilets of the map's files, where those were asked for.
    pub toilets: Vec<Place>,
}
pub struct Asked<'a> {
    /// Folded, as the engine was asked.
    pub text: &'a str,
    pub origin: Place,
    pub gps: Option<Place>,
    /// A kind of place was asked for, not a name.
    pub category: bool,
    pub house: Option<&'a str>,
    /// Only a stop can be meant.
    pub stops: bool,
}

/// What tells whether two rows are the same place. Titles are folded.
struct Who<'a> {
    id: &'a str,
    title: &'a str,
    alias: &'a str,
    at: Option<Place>,
    kind: &'a str,
}
impl<'a> Who<'a> {
    fn hit(h: &'a Hit) -> Self {
        Self { id: &h.found.id, title: &h.title, alias: "", at: h.found.at, kind: h.kind }
    }
    fn same(&self, other: &Self) -> bool {
        let (a, b) = (self.id, other.id);
        if !a.is_empty() && !b.is_empty() {
            // (the numbers of two sources cannot be compared)
            let foreign = |id: &str| id.starts_with("pl:") || id.starts_with("swisstopo:");
            if a == b || a.split(':').next() == b.split(':').next() || !(foreign(a) || foreign(b)) {
                return a == b;
            }
        }
        let Some((p, q)) = self.at.zip(other.at) else { return false };
        let metres = dist_m(p, q);
        if self.kind == "toilet" || other.kind == "toilet" {
            return self.kind == other.kind && metres < 5.;
        }
        metres < if self.kind == "address" || other.kind == "address" { 30. } else { 150. }
            && (self.title == other.title
                || !self.alias.is_empty() && self.alias == other.title
                || !other.alias.is_empty() && other.alias == self.title)
    }
}

fn metres(a: &Hit, b: &Hit) -> f64 {
    a.found.at.zip(b.found.at).map_or(f64::INFINITY, |(p, q)| dist_m(p, q))
}
/// Twice in one answer. (Offline a stop may have another number than in the timetable.)
fn twice(a: &Hit, b: &Hit) -> bool {
    a.file.is_none() && Who::hit(a).same(&Who::hit(b))
        || a.kind == "station" && b.kind == "station" && a.title == b.title && metres(a, b) < 150.
        || a.is_settlement() && a.title == b.title && a.found.detail == b.found.detail
}

/// A famous place seems nearer, one without a name further away.
fn felt(h: &Hit, from: Place) -> f64 {
    let fame = (h.found.prominence.unwrap_or_default() - 50.).max(0.);
    (h.from(from) + if h.unnamed { 250. } else { 0. }) * (-fame / 15.).exp2()
}

fn pull(km: f64) -> f64 {
    1.5 * (km.clamp(0., 200.).ln_1p() / 200_f64.ln_1p())
}

pub fn merge(found: &Found, a: &Asked) -> Hits {
    let mut hits: Vec<(usize, Arc<Hit>)> = Vec::new();
    // The names of the map's files are better than what a lookup by kind has of the same place.
    for (source, rows) in [&found.engine, &found.kinds, &found.names, &found.places].into_iter().enumerate() {
        for h in rows {
            if source == 3 && h.found.at.is_some_and(|p| found.toilets.iter().any(|&t| dist_m(p, t) < 50.)) {
                continue;
            }
            // A park can be a label of the land for the engine and a place on the map: the place is the one to show,
            // but it hides no stop of that name.
            let who = Who::hit(h);
            let hidden = a.category && source == 0 && !h.place && h.found.id.starts_with("poi:") && {
                found.kinds.iter().chain(&found.names).any(|p| p.place && who.same(&Who::hit(p)))
            };
            let known = || {
                hits.iter().any(|(s, k)| {
                    if *s == source {
                        twice(k, h)
                    } else {
                        who.same(&Who::hit(k)) && (!a.category || k.place == h.place)
                    }
                })
            };
            if !hidden && !known() {
                hits.push((source, h.clone()));
            }
        }
    }
    if a.category {
        hits.sort_by(|(_, x), (_, y)| {
            y.place.cmp(&x.place).then_with(|| {
                if x.place {
                    felt(x, a.origin).total_cmp(&felt(y, a.origin))
                } else {
                    Equal
                }
            })
        });
        return hits.into_iter().map(|(_, h)| h).collect();
    }
    if !found.names.is_empty() {
        let key = |(s, h): &(usize, Arc<Hit>)| if *s < 2 { -1. } else { h.from(a.origin) };
        hits.sort_by(|x, y| key(x).total_cmp(&key(y)));
    } else {
        hits.sort_by_key(|(s, _)| *s);
    }
    // Something near may change places with its neighbour. What was typed word for word stays, unless a namesake is ten times nearer.
    let km = |h: &Hit| a.gps.zip(h.found.at).map_or(0., |(g, p)| dist_m(g, p) / 1000.);
    let nearest = [&found.engine, &found.kinds, &found.names, &found.places]
        .into_iter()
        .flatten()
        .filter(|h| h.found.at.is_some() && (h.title == a.text || h.title.rsplit(", ").next() == Some(a.text)))
        .map(|h| km(h))
        .fold(f64::INFINITY, f64::min);
    let house = a.house.map(|n| format!(" {}", fold(n)));
    let mut scored: Vec<_> = hits
        .into_iter()
        .enumerate()
        .map(|(i, (_, h))| {
            let far = km(&h);
            let exact = !a.text.is_empty() && h.title == a.text && !(far > 30. && nearest < far / 10.);
            let station = h.kind == "station";
            let mut score = i as f64 + if exact { 0. } else { pull(far) };
            score -= if exact && station { 100. } else { 0. } + if a.stops && station { 50. } else { 0. };
            if h.kind == "address" && house.as_ref().is_some_and(|n| h.title.ends_with(&**n)) {
                score -= 40.;
            }
            (score, h)
        })
        .collect();
    scored.sort_by(|a, b| a.0.total_cmp(&b.0));
    scored.into_iter().map(|(_, h)| h).collect()
}

/// The best places of a kind for a list: of the nearest ones and the nearest with a name, those in view first.
pub fn best(hits: &Hits, from: Place, offices: bool, sees: impl Fn(Option<Place>) -> bool, limit: usize) -> Hits {
    let mut kept: Hits = Vec::new();
    for h in hits {
        let same = |k: &Arc<Hit>| k.title == h.title && metres(k, h) < 80.;
        match kept.iter_mut().find(|k| same(k)) {
            Some(k) if k.building && !h.building => *k = h.clone(),
            Some(_) => {}
            None => kept.push(h.clone()),
        }
    }
    kept.sort_by(|a, b| felt(a, from).total_cmp(&felt(b, from)));
    const POOL: usize = 30;
    let (mut all, mut named) = (0, 0);
    kept.retain(|h| {
        all += 1;
        named += usize::from(!h.unnamed);
        all <= POOL || !h.unnamed && named <= POOL
    });
    let score = |h: &Hit| {
        let office = offices && ["migra", "einwohner", "integration", "population"].iter().any(|w| h.title.contains(w));
        h.from(from) * 0.0006 + if sees(h.found.at) { 0. } else { 3. } - if office { 4. } else { 0. }
    };
    kept.sort_by(|a, b| score(a).total_cmp(&score(b)));
    kept.truncate(limit);
    kept
}

/// Where that was asked for: open ones first, closed ones last.
pub fn open_first(hits: &mut Hits, now: f64) {
    hits.sort_by_cached_key(|h| match h.open(now).and_then(|o| o.0) {
        Some(true) => 0,
        None => 1,
        Some(false) => 2,
    });
}

/// What an older text found, as long as nothing newer is there: what fits this one too, and what never fitted word for word.
pub fn narrow(hits: &Hits, text: &str, was: &str) -> Option<(Hits, usize)> {
    if !text.starts_with(was) {
        return None;
    }
    let mut fitting = 0;
    let fits = |h: &Hit, text: &str| {
        words(text).all(|q| [&h.title, &h.found.detail].iter().any(|t| words(&fold(t)).any(|w| w.starts_with(q))))
    };
    let kept = hits
        .iter()
        .filter(|h| {
            let now = fits(h, text);
            fitting += usize::from(now);
            now || !fits(h, was)
        })
        .cloned()
        .collect();
    Some((kept, fitting))
}

/// A place they saved or searched for, with its words ready.
pub struct Own {
    pub kept: Kept,
    title: String,
    alias: String,
}
impl Own {
    pub fn new(kept: Kept) -> Self {
        Self { title: fold(&kept.title), alias: fold(kept.name.as_deref().unwrap_or_default()), kept }
    }
    fn who(&self) -> Who<'_> {
        let k = &self.kept;
        Who {
            id: k.id.as_deref().unwrap_or_default(),
            title: &self.title,
            alias: &self.alias,
            at: k.at,
            kind: if k.origin == "address" { "address" } else { &k.kind },
        }
    }
    /// It has a card of its own.
    pub fn is_place(&self) -> bool {
        let id = self.kept.id.as_deref().unwrap_or_default();
        let poi = id.starts_with("poi:") && !geographic(&self.kept.kind);
        self.kept.at.is_some() && (poi || self.kept.origin == "place" || id.starts_with("ev:") || id.starts_with("pl:"))
    }
    pub fn is(&self, other: &Self) -> bool {
        self.who().same(&other.who())
    }
    pub fn score(&self, now: f64) -> f64 {
        crate::place_store::score(self.kept.t, self.kept.s, now)
    }
    fn fits(&self, query: &[&str]) -> bool {
        let role = match self.kept.role.as_deref() {
            Some("home") => "home zuhause zu hause daheim heim maison chez moi domicile casa",
            Some("work") => "work arbeit buro geschaft office travail bureau lavoro ufficio",
            _ => "",
        };
        query.iter().all(|q| [&self.title, &self.alias, role].iter().any(|t| words(t).any(|w| w.starts_with(q))))
    }
}

/// Up to two each of what fits the text and is not among the rows. Home and Work go first.
pub fn own<'a>(text: &str, rows: &Hits, lists: [Vec<(usize, &'a Own)>; 2], now: f64) -> [Vec<usize>; 2] {
    let query: Vec<_> = words(text).collect();
    let mut shown: Vec<&'a Own> = vec![];
    lists.map(|mut list| {
        list.retain(|(_, o)| !query.is_empty() && o.fits(&query));
        let star = |o: &Own| o.kept.role.as_deref() == Some("fav");
        list.sort_by(|(_, a), (_, b)| star(a).cmp(&star(b)).then(b.score(now).total_cmp(&a.score(now))));
        let mut chosen = vec![];
        for (i, o) in list {
            let known = rows.iter().any(|h| Who::hit(h).same(&o.who())) || shown.iter().any(|s| s.is(o));
            if !known && chosen.len() < 2 {
                chosen.push(i);
                shown.push(o);
            }
        }
        chosen
    })
}
