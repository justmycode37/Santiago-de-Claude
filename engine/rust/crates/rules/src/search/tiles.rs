//! The places that the app's map shows, by kind and by name: toilets, drinking water, help … A big town has tens of thousands of them, so they come once.
use super::places::{Found, Hit, Is};
use super::rank::Hits;
use super::wire::{Box4, Now};
use crate::geo::{dist_km, Place};
use crate::search_intent::{fold, map_words, near_phrase, stem_phrase, words, ALIASES};
use serde::Deserialize;
use std::collections::HashSet;
use std::sync::Arc;

/// A file of the map's places. `kinds` comes with the first one: those of before are forgotten then.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Map {
    pub kinds: Option<Vec<Kind>>,
    /// A number the app chose for it.
    pub file: u32,
    #[serde(default)]
    pub rows: Vec<Spot>,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Kind {
    pub label: String,
    pub group: String,
    pub group_label: String,
    pub rank: u32,
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Deserialize)]
pub struct Spot {
    pub at: Place,
    pub kind: usize,
    #[serde(default)]
    pub name: String,
    #[serde(default)]
    pub access: String,
    #[serde(default)]
    pub address: String,
    #[serde(default)]
    pub hours: String,
}

struct Ready {
    label: String,
    group: String,
    rank: u32,
    words: Vec<String>,
    group_words: Vec<String>,
}
struct File {
    number: u32,
    rows: Vec<Spot>,
    /// The folded names, each with a line's end after it, and where each begins.
    names: String,
    starts: Vec<usize>,
}
#[derive(Default)]
pub struct Tiles {
    /// Counts what came.
    pub version: u32,
    kinds: Vec<Ready>,
    files: Vec<File>,
}

/// What a text asks the map for.
pub struct Wanted {
    plain: Vec<String>,
    kinds: Vec<usize>,
    /// The words of a kind, whole.
    whole: bool,
}
impl Wanted {
    pub fn asks_kind(&self) -> bool {
        !self.kinds.is_empty()
    }
}

#[derive(Default)]
pub struct Matches {
    pub kinds: Hits,
    pub names: Hits,
    /// Where toilets are, if those and nothing else are asked for: one that the engine has within 50 m of one is the same.
    pub toilets: Vec<Place>,
}

fn inside(p: Place, [w, s, e, n]: Box4) -> bool {
    p.lon >= w && p.lon <= e && p.lat >= s && p.lat <= n
}

/// Signs and the like, that nobody looks for by their name.
fn is_silent(group: &str, label: &str) -> bool {
    group == "transit"
        || matches!(
            label,
            "Info stand / kiosk"
                | "Mobile recycling point"
                | "Recycling"
                | "Bike pump"
                | "Bike parking"
                | "Disabled parking"
                | "Taxi rank"
                | "Car sharing"
                | "EV parking"
                | "Tactile paving"
                | "Acoustic crossing signal"
        )
}

impl File {
    fn new(number: u32, rows: Vec<Spot>) -> Self {
        let (mut names, mut starts) = (String::new(), Vec::with_capacity(rows.len()));
        for row in &rows {
            starts.push(names.len());
            names.push_str(&fold(&row.name));
            names.push('\n');
        }
        Self { number, rows, names, starts }
    }
    fn name(&self, i: usize) -> &str {
        let end = self.starts.get(i + 1).copied().unwrap_or(self.names.len());
        &self.names[self.starts[i]..end - 1]
    }
    /// Those with all the words in their name.
    fn named(&self, words: &[String]) -> Vec<usize> {
        let Some(longest) = words.iter().max_by_key(|w| w.len()).filter(|w| !w.is_empty()) else { return vec![] };
        let (mut found, mut at) = (Vec::new(), 0);
        while let Some(hit) = self.names[at..].find(&**longest) {
            let i = self.starts.partition_point(|&s| s <= at + hit) - 1;
            if words.iter().all(|w| self.name(i).contains(&**w)) {
                found.push(i);
            }
            at = self.starts.get(i + 1).copied().unwrap_or(self.names.len());
        }
        found
    }
}

impl Tiles {
    pub fn add(&mut self, map: Map) {
        self.version += 1;
        if let Some(kinds) = map.kinds {
            let stems = |s: &str| map_words(&fold(s)).iter().map(|w| stem_phrase(w)).collect();
            self.files.clear();
            self.kinds = kinds
                .into_iter()
                .map(|k| Ready {
                    words: stems(&k.label),
                    group_words: stems(&k.group_label),
                    label: k.label,
                    group: k.group,
                    rank: k.rank,
                })
                .collect();
        }
        self.files.retain(|f| f.number != map.file);
        if !map.rows.is_empty() {
            self.files.push(File::new(map.file, map.rows));
        }
    }

    pub fn wanted(&self, text: &str) -> Wanted {
        let plain = map_words(&fold(&near_phrase(text).0));
        let plain: Vec<_> = plain.into_iter().filter(|w| !is_filler(w)).collect();
        let tokens: HashSet<String> = plain
            .iter()
            .map(|w| stem_phrase(w))
            .flat_map(|w| ALIASES.get(&w).map_or_else(|| vec![w], |alias| map_words(alias)))
            .collect();
        let (mut found, mut exact, mut whole) = (vec![], false, false);
        if !tokens.is_empty() {
            for (i, k) in self.kinds.iter().enumerate() {
                let fits = |words: &[String]| {
                    tokens.iter().all(|t| words.iter().any(|w| w == t || (t.len() >= 3 && w.starts_with(t))))
                };
                if fits(&k.words) || fits(&k.group_words) {
                    let typed = k.words.iter().all(|w| tokens.contains(w));
                    exact |= k.rank < 5 && k.words.len() == tokens.len() && typed;
                    whole |=
                        tokens.iter().all(|t| k.words.contains(t)) || tokens.iter().all(|t| k.group_words.contains(t));
                    found.push((i, k.rank < 5 || typed));
                }
            }
        }
        let kinds = found.into_iter().filter_map(|(i, keep)| (!exact || keep).then_some(i)).collect();
        Wanted { plain, kinds, whole }
    }

    /// Up to 6 of a kind within 10 km and up to 5 by name; in a `view`, up to 40 of each in it.
    pub fn search(&self, wanted: &Wanted, from: Place, view: Option<Box4>) -> Matches {
        let mut out = Matches::default();
        if wanted.plain.is_empty() {
            return out;
        }
        let by_name: Vec<Vec<usize>> = self.files.iter().map(|f| f.named(&wanted.plain)).collect();
        let spelled = |f: &File, i: &usize| wanted.plain.iter().all(|w| words(f.name(*i)).any(|word| word == w));
        let is_name = !wanted.whole && self.files.iter().zip(&by_name).any(|(f, l)| l.iter().any(|i| spelled(f, i)));
        let mut of_kind = vec![false; self.kinds.len()];
        for &k in wanted.kinds.iter().filter(|_| !is_name) {
            of_kind[k] = true;
        }
        let asked = || self.kinds.iter().zip(&of_kind).filter(|(_, on)| **on).map(|(k, _)| k);
        let toilets = asked().next().is_some() && asked().all(|k| k.group == "toilets");
        let customers = toilets && asked().all(|k| k.label == "Customer toilet");
        let enough = wanted.plain.iter().map(String::len).sum::<usize>() >= 3;
        let any_kind = of_kind.contains(&true);

        let (mut kinds, mut names) = (Vec::new(), Vec::new());
        for (n, (f, named)) in self.files.iter().zip(&by_name).enumerate() {
            let mut see = |i: usize, has_name: bool| {
                let r = &f.rows[i];
                let Some(kind) = self.kinds.get(r.kind) else { return };
                if view.is_some_and(|b| !inside(r.at, b))
                    || kind.group == "toilets"
                        && !matches!(&*r.access, "" | "permissive")
                        && !(customers && r.access == "customers")
                {
                    return;
                }
                let km = dist_km(from, r.at);
                if of_kind[r.kind] {
                    if view.is_some() || km <= 10. {
                        kinds.push((km, n, i));
                    }
                } else if has_name
                    && enough
                    && !is_silent(&kind.group, &kind.label)
                    && (r.address.is_empty() || !fold(&r.address).starts_with(f.name(i)))
                {
                    names.push((!f.name(i).starts_with(&*wanted.plain[0]), km, n, i));
                }
            };
            if any_kind {
                let mut next = named.iter().peekable();
                for i in 0..f.rows.len() {
                    let has_name = next.next_if_eq(&&i).is_some();
                    if has_name || of_kind.get(f.rows[i].kind) == Some(&true) {
                        see(i, has_name);
                    }
                }
            } else {
                named.iter().for_each(|&i| see(i, true));
            }
        }
        kinds.sort_by(|a, b| a.0.total_cmp(&b.0));
        names.sort_by(|a, b| a.0.cmp(&b.0).then(a.1.total_cmp(&b.1)));
        let limit = |few| if view.is_some() { 40 } else { few };
        out.kinds = kinds.iter().take(limit(6)).map(|&(_, n, i)| self.hit(n, i)).collect();
        out.names = names.iter().take(limit(5)).map(|&(.., n, i)| self.hit(n, i)).collect();
        if toilets {
            let is_toilet = |r: &&Spot| self.kinds.get(r.kind).is_some_and(|k| k.group == "toilets");
            out.toilets = self.files.iter().flat_map(|f| &f.rows).filter(is_toilet).map(|r| r.at).collect();
        }
        out
    }

    fn hit(&self, n: usize, i: usize) -> Arc<Hit> {
        let (f, r) = (&self.files[n], &self.files[n].rows[i]);
        let kind = &self.kinds[r.kind];
        let name = if r.name.is_empty() { &kind.label } else { &r.name };
        let found = Found {
            name: name.clone(),
            kind: Is::Place,
            at: Some(r.at),
            detail: r.address.clone(),
            category: kind.label.clone(),
            icon: kind.group.clone(),
            hours: r.hours.clone(),
            ..Found::default()
        };
        Arc::new(Hit::of_map(f.number, i, found, fold(name)))
    }
}

fn is_filler(word: &str) -> bool {
    matches!(
        word,
        "closest"
            | "nearest"
            | "near"
            | "nearby"
            | "me"
            | "next"
            | "the"
            | "a"
            | "an"
            | "find"
            | "where"
            | "is"
            | "around"
            | "here"
            | "my"
            | "nachste"
            | "nachster"
            | "nachstes"
            | "nachsten"
            | "in"
            | "der"
            | "die"
            | "das"
            | "nahe"
            | "wo"
            | "ist"
            | "ein"
            | "eine"
            | "mir"
            | "bei"
            | "plus"
            | "proche"
            | "le"
            | "la"
    )
}
/// Where they are and what they see.
#[derive(Clone, Copy, Debug)]
pub struct At {
    pub center: Place,
    pub view: Option<Box4>,
    pub gps: Option<Place>,
    pub start: Option<Place>,
}
impl Default for At {
    fn default() -> Self {
        Self { center: Place { lat: 46.948, lon: 7.4474 }, view: None, gps: None, start: None }
    }
}
impl At {
    pub fn new(q: &Now) -> Self {
        let view = q.view.as_deref().and_then(|v| v.try_into().ok());
        Self { center: q.center.unwrap_or(Self::default().center), view, gps: q.gps, start: q.start }
    }
    pub fn sees(&self, p: Option<Place>) -> bool {
        self.view.is_none_or(|b| p.is_some_and(|p| inside(p, b)))
    }
    /// The start of their trip or where they are if that is in view, else the middle of the map.
    /// And how far around the middle places are looked for (km): to the corner of the view, 1 to 10.
    pub fn frame(&self, destination: bool) -> (Place, f64) {
        let c = self.center;
        let start = self.start.filter(|&p| destination && self.view.is_some_and(|b| inside(p, b)));
        let gps = self.gps.filter(|&p| self.view.map_or_else(|| dist_km(p, c) < 5., |b| inside(p, b)));
        let km = self.view.map(|[_, _, e, n]| ((e - c.lon) * 76.).hypot((n - c.lat) * 111.).clamp(1., 10.));
        (start.or(gps).unwrap_or(c), km.unwrap_or(1.5))
    }
}
/// A box of so many km around a point.
pub fn around(p: Place, km: f64) -> Box4 {
    let h = km / 111.32;
    let w = h / p.lat.to_radians().cos().max(0.01);
    [p.lon - w, p.lat - h, p.lon + w, p.lat + h]
}
pub fn clip(a: Box4, b: Box4) -> Box4 {
    [a[0].max(b[0]), a[1].max(b[1]), a[2].min(b[2]), a[3].min(b[3])]
}
