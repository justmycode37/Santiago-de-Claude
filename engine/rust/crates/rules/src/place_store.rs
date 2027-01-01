//! Local v1 saved places and search history. Hosts supply the clock, fresh ids and localized
//! display text, and commit only successful edits. What a file holds that is not a sound record of
//! today's format is discarded: it is not shown, and the next edit writes the file without it.
use crate::geo::{dist_m, Place as Point};
use crate::search_intent::{fold, words};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;

pub(super) const MAX_FAVS: usize = 30;
pub(super) const MAX_HISTORY: usize = 40;
const KEEP_NEWEST: usize = 8;
pub(super) const HALF_LIFE: f64 = 30. * 86_400_000.;
const REPEAT: f64 = 900_000.;
const FREQUENT: f64 = 1.5;
type Names = HashMap<String, String>;

#[derive(Deserialize)]
pub struct Question(Request);

#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
enum Request {
    Subtitle(String),
    Clean {
        p: Value,
        saved: bool,
    },
    Same {
        a: Value,
        b: Value,
        #[serde(default)]
        names: Names,
    },
    Score {
        t: f64,
        s: f64,
        now: f64,
    },
    Select {
        rows: Vec<Row>,
        text: Option<String>,
        now: Option<f64>,
        limit: usize,
    },
    Saved {
        raw: Value,
        #[serde(default)]
        names: Names,
        #[serde(flatten)]
        op: SavedOp,
    },
    History {
        raw: Value,
        #[serde(default)]
        enabled: bool,
        #[serde(default)]
        names: Names,
        #[serde(flatten)]
        op: HistoryOp,
    },
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "kebab-case")]
enum SavedOp {
    List,
    Find { p: Value },
    Save { id: String, role: Role, p: Value, now: f64, name: Option<String> },
    Rename { id: String, name: String },
    Retitle { p: Value, title: String },
    Icon { id: String, icon: String },
    Order { ids: Vec<String> },
    Remove { id: String },
    Restore { entry: Value },
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "kebab-case")]
enum HistoryOp {
    List,
    Record { id: String, item: Value, now: f64, pending: Option<Value> },
    Remove { id: String },
    Forget { p: Value },
    Restore { gone: Vec<Value>, at: Option<usize> },
}

impl Question {
    pub fn answer(self) -> Value {
        match self.0 {
            Request::Subtitle(s) => json!(subtitle(&s)),
            Request::Clean { p, saved } => json!(Place::read(p, saved)),
            Request::Same { a, b, names } => {
                // Some route endpoints consist only of a station id.
                let same = match (engine_id(&a), engine_id(&b)) {
                    (Some(x), Some(y)) => x == y,
                    _ => Place::identity(&a).zip(Place::identity(&b)).is_some_and(|(a, b)| a.same(&b, &names)),
                };
                json!(same)
            }
            Request::Score { t, s, now } => json!(score(t, s, now)),
            Request::Select { rows, text, now, limit } => json!(select(rows, text, now, limit)),
            Request::Saved { raw, names, op } => saved(raw, &names, op).unwrap_or(Value::Null),
            Request::History { raw, enabled, names, op } => history(raw, enabled, &names, op).unwrap_or(Value::Null),
        }
    }
}

// The display text is local to the host. Return indices so matches keep the host's complete rows.
#[derive(Deserialize)]
struct Row {
    #[serde(default)]
    title: String,
    #[serde(default)]
    s: f64,
    #[serde(default)]
    t: f64,
}

fn select(rows: Vec<Row>, text: Option<String>, now: Option<f64>, limit: usize) -> Vec<usize> {
    let typed = fold(text.as_deref().unwrap_or_default());
    let query: Vec<_> = words(&typed).collect();
    if text.is_some() && query.is_empty() {
        return vec![];
    }
    let weight = |i: usize| score(rows[i].t, rows[i].s, now.unwrap_or_default());
    let mut indices: Vec<_> = (0..rows.len())
        .filter(|&i| {
            if text.is_none() {
                return weight(i) >= FREQUENT;
            }
            let title = fold(&rows[i].title);
            query.iter().all(|prefix| words(&title).any(|w| w.starts_with(prefix)))
        })
        .collect();
    if now.is_some() {
        indices.sort_by(|&a, &b| weight(b).total_cmp(&weight(a)).then_with(|| rows[b].t.total_cmp(&rows[a].t)));
    }
    indices.truncate(limit);
    indices
}

fn subtitle(s: &str) -> String {
    fn distance(s: &str) -> bool {
        let Some(n) = s.strip_suffix('m') else { return false };
        let n = n.strip_suffix('k').unwrap_or(n).trim_end();
        let digits = |v: &str| !v.is_empty() && v.bytes().all(|c| c.is_ascii_digit());
        digits(n) || n.split_once(['.', ',']).is_some_and(|(a, b)| digits(a) && digits(b))
    }
    s.split(" · ")
        .map(str::trim)
        .filter(|s| {
            let part = s.to_ascii_lowercase();
            !s.is_empty()
                && !s.starts_with('★')
                && !distance(&part)
                && !matches!(
                    part.split_whitespace().collect::<Vec<_>>().as_slice(),
                    ["open" | "closed"] | ["open" | "closed", "now"]
                )
        })
        .collect::<Vec<_>>()
        .join(" · ")
}

fn text(v: &Value, max: usize) -> Option<String> {
    v.as_str().filter(|s| !s.trim().is_empty() && s.chars().count() <= max).map(str::to_owned)
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Store<T> {
    v: u8,
    items: T,
}

/// The sound records of a file, in its order. A missing key is sent as JSON null.
fn read<T: serde::de::DeserializeOwned>(raw: &Value, fits: impl Fn(&[T], &T) -> bool) -> Vec<T> {
    let store = raw.as_str().and_then(|s| serde_json::from_str::<Store<Vec<Value>>>(s).ok()).filter(|s| s.v == 1);
    let mut items = vec![];
    for item in store.into_iter().flat_map(|s| s.items) {
        if let Some(item) = serde_json::from_value(item).ok().filter(|item| fits(&items, item)) {
            items.push(item);
        }
    }
    items
}

/// Whether every record fits those before it.
fn sound<T>(items: &[T], fits: impl Fn(&[T], &T) -> bool) -> bool {
    items.iter().enumerate().all(|(i, item)| fits(&items[..i], item))
}

fn reply<T: Serialize>(items: &[T], edit: bool) -> Option<Value> {
    let mut result = json!({"items":items});
    if edit {
        // An edit always carries the storage operation. Null removes an empty file.
        result["raw"] = if items.is_empty() {
            Value::Null
        } else {
            Value::String(serde_json::to_string(&Store { v: 1, items }).ok()?)
        };
    }
    Some(result)
}

fn valid_text(s: &str, max: usize) -> bool {
    !s.trim().is_empty() && s.chars().count() <= max
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Place {
    title: String,
    sub: String,
    kind: String,
    origin: String,
    ll: [f64; 2],
    #[serde(skip_serializing_if = "Option::is_none")]
    kante_id: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    own_name: Option<Value>,
}

fn engine_id(v: &Value) -> Option<String> {
    text(&v["kanteId"], 80)
}

impl Place {
    // Also used for incomplete search hits and route endpoints. Keep comparison coordinates unrounded.
    fn identity(v: &Value) -> Option<Self> {
        let [x, y] = serde_json::from_value::<[f64; 2]>(v["ll"].clone()).ok()?;
        if x.abs() > 180. || y.abs() > 90. {
            return None;
        }
        Some(Self {
            title: v["title"].as_str()?.into(),
            sub: String::new(),
            kind: String::new(),
            origin: v["origin"].as_str().unwrap_or_default().into(),
            ll: [x, y],
            kante_id: engine_id(v),
            own_name: v.get("ownName").filter(|n| n.is_object()).cloned(),
        })
    }

    fn valid(&self, saved: bool) -> bool {
        valid_text(&self.title, 160)
            && valid_text(&self.kind, 20)
            && self.kind.bytes().all(|c| c.is_ascii_lowercase())
            && (matches!(self.origin.as_str(), "address" | "gazetteer" | "zipcode" | "gg25" | "kante" | "place")
                || saved && self.origin == "pin")
            && self.ll[0].abs() <= 180.
            && self.ll[1].abs() <= 90.
            && self.sub.chars().count() <= 160
            && self.kante_id.as_ref().is_none_or(|s| valid_text(s, 80))
            && self.own_name.as_ref().is_none_or(Value::is_object)
    }

    fn clean(&mut self) {
        self.ll = self.ll.map(|n| (n * 1e5).round() / 1e5);
        self.sub = subtitle(&self.sub);
        if self.sub.chars().count() > 160 {
            self.sub.clear();
        }
    }

    fn read(v: Value, saved: bool) -> Option<Self> {
        let mut p: Self = serde_json::from_value(v).ok()?;
        p.clean();
        p.valid(saved).then_some(p)
    }

    fn distance(&self, b: &Self) -> f64 {
        let point = |p: &Self| Point { lon: p.ll[0], lat: p.ll[1] };
        dist_m(point(self), point(b))
    }

    fn shown<'a>(&'a self, names: &'a Names) -> &'a str {
        self.own_name.as_ref().and_then(|_| names.get(&self.title)).unwrap_or(&self.title)
    }

    fn same_title(&self, b: &Self, a_title: &str, b_title: &str) -> bool {
        if let (Some(x), Some(y)) = (&self.kante_id, &b.kante_id) {
            return x == y;
        }
        self.distance(b) < if self.origin == "address" || b.origin == "address" { 30. } else { 150. }
            && fold(a_title) == fold(b_title)
    }

    fn kept(&self, b: &Self) -> bool {
        self.same_title(b, &self.title, &b.title)
    }

    fn same(&self, b: &Self, names: &Names) -> bool {
        if self.own_name.is_some() && b.own_name.is_some() {
            return self.kept(b);
        }
        self.same_title(b, self.shown(names), b.shown(names))
    }

    fn keep_id(&mut self, old: &Self) {
        if self.kante_id.is_none() {
            self.kante_id.clone_from(&old.kante_id);
        }
    }
}

#[derive(Deserialize, Serialize, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
#[serde(rename_all = "lowercase")]
enum Role {
    Home,
    Work,
    Fav,
}

#[derive(Deserialize, Serialize)]
#[serde(deny_unknown_fields)]
struct Saved {
    id: String,
    role: Role,
    p: Place,
    t: f64,
    #[serde(skip_serializing_if = "Option::is_none")]
    name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    star: Option<f64>,
    #[serde(skip_serializing_if = "Option::is_none")]
    icon: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pos: Option<u64>,
}

fn icon_valid(icon: &str) -> bool {
    matches!(
        icon,
        "star.fill"
            | "heart.fill"
            | "person.fill"
            | "figure.2.and.child.holdinghands"
            | "graduationcap.fill"
            | "book.fill"
            | "cross.fill"
            | "dumbbell.fill"
            | "figure.pool.swim"
            | "fork.knife"
            | "cup.and.saucer.fill"
            | "cart.fill"
            | "bag.fill"
            | "music.note"
            | "leaf.fill"
            | "mountain.2.fill"
            | "tram.fill"
            | "bus.fill"
            | "airplane"
            | "bed.double.fill"
            | "pawprint.fill"
            | "flag.fill"
    )
}

impl Saved {
    fn valid(&self) -> bool {
        valid_text(&self.id, 40)
            && self.p.valid(true)
            && self.t > 0.
            && self.name.as_ref().is_none_or(|s| valid_text(s, 60))
            && self.star.is_none_or(|t| self.role != Role::Fav && t > 0.)
            && self.icon.as_deref().is_none_or(icon_valid)
            && self.pos.is_none_or(|n| n <= 10_000)
    }

    fn unassign(&mut self) -> bool {
        let Some(t) = self.star.take() else { return false };
        self.t = t;
        self.role = Role::Fav;
        true
    }

    fn rename(&mut self, name: &str, names: &Names) {
        let n: String = name.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(60).collect();
        self.name = (!n.is_empty() && n != self.p.shown(names)).then_some(n);
    }
}

fn sort_saved(items: &mut [Saved]) {
    items.sort_by(|a, b| {
        (a.role, a.pos.unwrap_or(u64::MAX)).cmp(&(b.role, b.pos.unwrap_or(u64::MAX))).then_with(|| a.t.total_cmp(&b.t))
    });
}

fn saved_fits(before: &[Saved], e: &Saved) -> bool {
    // Up to two more stars may reappear from underneath Home and Work.
    e.valid()
        && (e.role != Role::Fav || before.iter().filter(|x| x.role == Role::Fav).count() < MAX_FAVS + 2)
        && !before.iter().any(|x| x.id == e.id || (e.role != Role::Fav && x.role == e.role) || x.p.kept(&e.p))
}

fn saved(raw: Value, names: &Names, op: SavedOp) -> Option<Value> {
    let mut items = read(&raw, saved_fits);
    sort_saved(&mut items);
    let full = |items: &[Saved]| items.iter().filter(|e| e.role == Role::Fav).count() >= MAX_FAVS;
    let find = |items: &[Saved], p: &Place, here: bool| {
        let near = |x: &Saved| !here || x.p.distance(p) < 2.;
        items
            .iter()
            .position(|x| near(x) && x.p.kept(p))
            .or_else(|| items.iter().position(|x| near(x) && x.p.same(p, names)))
    };
    match op {
        SavedOp::List => return reply(&items, false),
        SavedOp::Find { p } => {
            let p = Place::identity(&p)?;
            let i = find(&items, &p, false).or_else(|| {
                items.iter().position(|x| x.name.as_ref().is_some_and(|name| x.p.same_title(&p, name, p.shown(names))))
            })?;
            return Some(json!(items[i]));
        }
        SavedOp::Save { id, role, p, now, name } => {
            if id.trim().is_empty() || id.chars().count() > 40 || items.iter().any(|e| e.id == id) || now <= 0. {
                return None;
            }
            let p = Place::read(p, true)?;
            let was = find(&items, &p, false);
            if role == Role::Fav && (was.is_some() || full(&items)) {
                return None;
            }
            let mut e = Saved { id, role, p, t: now, name: None, star: None, icon: None, pos: None };
            if let Some(i) = was {
                let old = items.remove(i);
                e.p.keep_id(&old.p);
                e.star = if old.role == Role::Fav { Some(old.t) } else { old.star };
                if e.star.is_some() {
                    e.name = old.name;
                    e.icon = old.icon;
                    e.pos = old.pos;
                }
            }
            if let Some(name) = name {
                e.rename(&name, names);
            }
            if role != Role::Fav {
                items.retain_mut(|x| x.role != role || x.unassign());
            }
            items.push(e);
        }
        SavedOp::Rename { id, name } => items.iter_mut().find(|x| x.id == id)?.rename(&name, names),
        SavedOp::Retitle { p, title } => {
            let i = find(&items, &Place::identity(&p)?, true)?;
            if title.trim().is_empty() || title.chars().count() > 160 {
                return None;
            }
            items[i].p.title = title;
            items[i].p.own_name = None;
            if items.iter().enumerate().any(|(j, x)| i != j && x.p.kept(&items[i].p)) {
                return None;
            }
        }
        SavedOp::Icon { id, icon } => {
            if !icon_valid(&icon) {
                return None;
            }
            items.iter_mut().find(|x| x.id == id)?.icon = (icon != "star.fill").then_some(icon);
        }
        SavedOp::Order { ids } => {
            for x in &mut items {
                if x.role == Role::Fav {
                    x.pos = ids.iter().position(|id| *id == x.id).map(|i| i as u64).filter(|&n| n <= 10_000);
                }
            }
        }
        SavedOp::Remove { id } => items.retain_mut(|x| x.id != id || x.unassign()),
        SavedOp::Restore { entry } => {
            let e: Saved = serde_json::from_value(entry).ok()?;
            // Only the star revealed by removing this role may be replaced by Undo.
            items.retain(|x| !(x.id == e.id && x.role == Role::Fav && e.star == Some(x.t) && x.p.kept(&e.p)));
            if items.iter().any(|x| x.id == e.id || x.p.kept(&e.p) || (e.role != Role::Fav && x.role == e.role))
                || (e.role == Role::Fav && full(&items))
            {
                return None;
            }
            items.push(e);
        }
    }
    if !sound(&items, saved_fits) {
        return None;
    }
    sort_saved(&mut items);
    reply(&items, true)
}

#[derive(Deserialize, Serialize)]
#[serde(tag = "k", deny_unknown_fields)]
enum Item {
    #[serde(rename = "p")]
    Place { p: Place },
    #[serde(rename = "c")]
    Category {
        key: String,
        label: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        query: Option<String>,
    },
    #[serde(rename = "j")]
    Trip { from: Place, to: Place },
}

impl Item {
    fn valid(&self, names: &Names) -> bool {
        match self {
            Self::Place { p } => p.valid(false),
            Self::Category { key, label, query } => {
                valid_text(key, 80) && valid_text(label, 160) && query.as_ref().is_none_or(|q| valid_text(q, 160))
            }
            Self::Trip { from, to } => from.valid(false) && to.valid(false) && !from.same(to, names),
        }
    }

    fn clean(&mut self) {
        match self {
            Self::Place { p } => p.clean(),
            Self::Trip { from, to } => {
                from.clean();
                to.clean();
            }
            Self::Category { .. } => (),
        }
    }

    fn same(&self, b: &Self, names: &Names) -> bool {
        match (self, b) {
            (Self::Place { p }, Self::Place { p: q }) => p.same(q, names),
            (Self::Category { key, .. }, Self::Category { key: k, .. }) => key == k,
            (Self::Trip { from, to }, Self::Trip { from: a, to: b }) => from.same(a, names) && to.same(b, names),
            _ => false,
        }
    }

    fn keep_ids(&mut self, old: &Self) {
        match (self, old) {
            (Self::Place { p }, Self::Place { p: q }) => p.keep_id(q),
            (Self::Trip { from, to }, Self::Trip { from: a, to: b }) => {
                from.keep_id(a);
                to.keep_id(b);
            }
            _ => (),
        }
    }

    fn mentions(&self, p: &Place, names: &Names) -> bool {
        // Now groups nearby places into the same card, including trips in either direction.
        let here = |q: &Place| p.same(q, names) || p.distance(q) < 150.;
        match self {
            Self::Place { p } => here(p),
            Self::Trip { from, to } => here(from) || here(to),
            Self::Category { .. } => false,
        }
    }
}

#[derive(Deserialize, Serialize)]
struct Entry {
    id: String,
    t: f64,
    s: f64,
    #[serde(flatten)]
    item: Item,
}

pub(super) fn score(t: f64, s: f64, now: f64) -> f64 {
    s * (-(now - t).max(0.) / HALF_LIFE).exp2()
}

fn history_fits(before: &[Entry], e: &Entry) -> bool {
    // Stored identity never depends on this session's display language.
    let kept = Names::new();
    before.len() < MAX_HISTORY
        && valid_text(&e.id, 40)
        && e.t > 0.
        && e.s > 0.
        && e.s <= 1000.
        && e.item.valid(&kept)
        && !before.iter().any(|x| x.id == e.id || x.item.same(&e.item, &kept))
}

fn retain_history(items: &mut Vec<Entry>, now: f64) {
    items.sort_by(|a, b| b.t.total_cmp(&a.t));
    if items.len() <= MAX_HISTORY {
        return;
    }
    let weight = |e: &Entry| score(e.t, e.s, now);
    items[KEEP_NEWEST..].sort_by(|a, b| weight(b).total_cmp(&weight(a)));
    items.truncate(MAX_HISTORY);
    items.sort_by(|a, b| b.t.total_cmp(&a.t));
}

fn history(raw: Value, enabled: bool, names: &Names, op: HistoryOp) -> Option<Value> {
    let mut items = read(&raw, history_fits);
    items.sort_by(|a, b| b.t.total_cmp(&a.t));
    let kept = Names::new();
    let edit = !matches!(op, HistoryOp::List);
    let mut gone = vec![];
    let mut replaced = false;
    match op {
        HistoryOp::List => (),
        HistoryOp::Record { id, item, now, pending } => {
            if !enabled || now <= 0. {
                return None;
            }
            let mut item: Item = serde_json::from_value(item).ok()?;
            item.clean();
            if !item.valid(names) {
                return None;
            }
            if let Some(pending) = pending {
                let pending: Entry = serde_json::from_value(pending).ok()?;
                replaced = pending.item.same(&item, names);
            }
            let hit = items
                .iter()
                .position(|x| x.item.same(&item, &kept))
                .or_else(|| items.iter().position(|x| x.item.same(&item, names)));
            let entry = if let Some(i) = hit {
                let old = items.remove(i);
                item.keep_ids(&old.item);
                let more = if now - old.t < REPEAT { 0. } else { 1. };
                Entry { id: old.id, t: now.max(old.t), s: (score(old.t, old.s, now) + more).min(1000.), item }
            } else {
                if id.trim().is_empty() || id.chars().count() > 40 || items.iter().any(|x| x.id == id) {
                    return None;
                }
                Entry { id, t: now, s: 1., item }
            };
            items.insert(0, entry);
            retain_history(&mut items, now);
        }
        HistoryOp::Remove { id } => {
            if let Some(i) = items.iter().position(|x| x.id == id) {
                gone.push(items.remove(i));
            }
        }
        HistoryOp::Forget { p } => {
            let p = Place::identity(&p)?;
            (gone, items) = items.into_iter().partition(|e| e.item.mentions(&p, names));
        }
        HistoryOp::Restore { gone, at } => {
            if !enabled {
                return None;
            }
            // Searches made since the removal always win, including when the history is full.
            let before = items.len();
            for row in gone {
                let e: Entry = serde_json::from_value(row).ok()?;
                if items.len() == MAX_HISTORY {
                    break;
                }
                if !items.iter().any(|x| x.id == e.id || x.item.same(&e.item, &kept)) {
                    items.insert(at.unwrap_or(items.len()).min(items.len()), e);
                }
            }
            if items.len() == before {
                return None;
            }
            items.sort_by(|a, b| b.t.total_cmp(&a.t));
        }
    }
    if edit && !sound(&items, history_fits) {
        return None;
    }
    let mut result = reply(&items, edit)?;
    result["gone"] = json!(gone);
    result["replaced"] = json!(replaced);
    Some(result)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(input: Value) -> Value {
        let output: Value = serde_json::from_str(&crate::answer(&json!({"place-store": input}).to_string())).unwrap();
        assert!(output.get("is").is_some(), "{output}");
        output["is"].clone()
    }

    fn place(title: &str, lon: f64) -> Value {
        json!({"ll":[lon,46.], "title":title, "origin":"kante","kind":"station","sub":""})
    }

    fn change(domain: &str, items: &Value, mut op: Value) -> Value {
        op["raw"] = json!(json!({"v":1, "items":items}).to_string());
        let result = ask(json!({domain:op}));
        if domain == "saved" && op["op"] != "find" {
            result["items"].clone()
        } else {
            result
        }
    }

    fn save(items: &Value, id: &str, role: &str, p: &Value, now: u32) -> Value {
        change("saved", items, json!({"op":"save","role":role,"id":id,"p":p,"now":now}))
    }

    fn record(items: &Value, id: &str, item: &Value, now: u32) -> Value {
        change("history", items, json!({"op":"record","id":id,"item":item,"now":now,"enabled":true}))["items"].clone()
    }

    #[test]
    fn normalize_new_places_and_discard_what_is_no_record() {
        let apple = json!({"title":"Café", "ll":[7.45123456,46.947654321], "kind":"cafe","origin":"place",
            "sub":" Café · 120 m · ★ 4.5 · OPEN  now · 1,2 km · Closed · Bärenplatz ", "kanteId":"pl:1",
            "ownName":{"kind":{"word":"Café"}}});
        let p = ask(json!({"clean":{"p":apple,"saved":false}}));
        assert_eq!(
            p,
            json!({"title":"Café","ll":[7.45123,46.94765],"origin":"place","kind":"cafe",
            "sub":"Café · Bärenplatz","kanteId":"pl:1","ownName":{"kind":{"word":"Café"}}})
        );
        for (key, value) in [
            ("ll", json!([181., 46.])),
            ("ll", json!([7.])),
            ("origin", json!("gps")),
            ("kind", json!("<bad>")),
            ("title", json!("x".repeat(161))),
        ] {
            let mut bad = p.clone();
            bad[key] = value;
            assert!(ask(json!({"clean":{"p":bad,"saved":true}})).is_null());
        }
        let first = ask(json!({"saved":{"raw":null,"op":"save","id":"a","role":"fav","now":1,"p":p}}));
        let raw = first["raw"].as_str().unwrap();
        assert_eq!(serde_json::from_str::<Value>(raw).unwrap(), json!({"v":1,"items":first["items"]}));
        assert_eq!(ask(json!({"saved":{"raw":raw,"op":"list"}})), json!({"items":first["items"]}));
        let removed = ask(json!({"saved":{"raw":raw,"op":"remove","id":"a"}}));
        assert_eq!(removed, json!({"items":[],"raw":null}));
        for raw in
            ["", "{", "null", "[]", "{}", r#"{"items":[]}"#, r#"{"v":2,"items":[]}"#, r#"{"v":1,"items":[],"extra":1}"#]
        {
            assert_eq!(ask(json!({"saved":{"op":"list","raw":raw}})), json!({"items":[]}));
            assert_eq!(ask(json!({"saved":{"op":"save","raw":raw,"p":p,"role":"fav","id":"a","now":1}})), first);
            let emptied = ask(json!({"history":{"op":"remove","raw":raw,"id":"a"}}));
            assert_eq!(emptied, json!({"items":[],"gone":[],"replaced":false,"raw":null}));
        }
        let good = &first["items"][0];
        for bad in [
            Value::Null,
            good.clone(),
            json!({"id":"z","role":"work","p":p,"t":-1}),
            json!({"id":"z","role":"work","p":{"title":"Home","ll":[7.,46.]},"t":1}),
            // Up to build 19.1 the iPhone app kept `lat`, `lon` and `kanteID`.
            json!({"id":"z","role":"work","t":1,"p":{"title":"Home","sub":"","kind":"station","origin":"kante",
                "lat":46.,"lon":7.,"kanteID":"st:1"}}),
            json!({"id":"z","role":"work","p":place("Home",8.)}),
            json!({"id":"z","role":"fav","p":place("Home",8.),"t":1,"icon":"??"}),
        ] {
            for rows in [json!([good, bad]), json!([bad, good])] {
                assert_eq!(change("saved", &rows, json!({"op":"list"})), json!([good]), "{bad}");
                let more = save(&rows, "new", "home", &place("New", 9.), 2);
                assert_eq!(more.as_array().unwrap().len(), 2, "{bad}");
                assert_eq!(more[1], *good);
            }
        }
        for field in ["kind", "origin", "sub", "ll"] {
            let mut sparse = p.clone();
            sparse.as_object_mut().unwrap().remove(field);
            assert!(save(&json!([]), "x", "fav", &sparse, 1).is_null());
        }
        let mut old = p.clone();
        old["kanteID"] = json!("st:1");
        assert!(save(&json!([]), "x", "fav", &old, 1).is_null());
    }

    #[test]
    fn identity_and_localized_names() {
        let mut a = place("Zürich HB", 7.);
        let mut b = place("  ZURICH  Hb", 7.001);
        let same = |a: &Value, b: &Value| ask(json!({"same":{"a":a,"b":b}})) == true;
        assert!(same(&a, &b));
        b["origin"] = json!("address");
        assert!(!same(&a, &b));
        a["kanteId"] = json!("st:1");
        b["kanteId"] = json!("st:1");
        assert!(same(&a, &b));
        assert!(same(&a, &json!({"kanteId":"st:1"})));
        assert!(!same(&a, &json!({"kanteID":"st:1"})));
        b["kanteId"] = json!("st:2");
        assert!(!same(&a, &b));
        let mut a = place("Memorial", 7.);
        let mut b = place("Monument", 7.);
        a["ownName"] = json!({"kind":{"word":"Memorial"}});
        b["ownName"] = json!({"kind":{"word":"Monument"}});
        let names = json!({"Memorial":"Denkmal","Monument":"Denkmal"});
        assert_eq!(ask(json!({"same":{"a":a,"b":b,"names":names}})), false);
        let named = place("Denkmal", 7.);
        let items = save(&save(&save(&json!([]), "a", "fav", &a, 1), "b", "fav", &b, 2), "c", "fav", &named, 3);
        assert_eq!(change("saved", &items, json!({"op":"find","p":named,"names":names}))["id"], "c");
        for (text, want) in [
            ("दिल्", json!([0])),
            ("ते", json!([])),
            ("กรุง", json!([1])),
            ("เทพ", json!([])),
            ("ベル", json!([2])),
            ("ルン", json!([])),
        ] {
            assert_eq!(
                ask(
                    json!({"select":{"text":text,"limit":4,"rows":[{"title":"नमस्ते दिल्ली"},{"title":"กรุงเทพ"},{"title":"ベルン"}]}})
                ),
                want
            );
        }
    }

    #[test]
    fn star_survives_role_moves_and_undo() {
        let a = place("Café", 7.);
        let mut items = save(&json!([]), "a", "fav", &a, 2);
        assert!(save(&items, "b", "fav", &a, 3).is_null());
        items = save(&items, "b", "fav", &place("Zoo", 8.), 3);
        for op in [
            json!({"op":"rename","id":"a","name":" Anna   B "}),
            json!({"op":"icon","id":"a","icon":"heart.fill"}),
            json!({"op":"order","ids":["b","a"]}),
        ] {
            items = change("saved", &items, op);
        }
        assert_eq!(change("saved", &items, json!({"op":"find","p":place("Anna B",7.)}))["id"], "a");
        let moved = save(&save(&items, "h", "home", &a, 4), "w", "work", &a, 5);
        let removed = change("saved", &moved, json!({"op":"remove","id":"w"}));
        assert_eq!(removed[1], json!({"id":"w","role":"fav","name":"Anna B","icon":"heart.fill","pos":1,"t":2.,"p":a}));
        let restore = json!({"op":"restore","entry":moved[0]});
        assert_eq!(change("saved", &removed, restore.clone()), moved);
        let other = save(&removed, "x", "work", &place("Office", 9.), 6);
        assert!(change("saved", &other, restore).is_null());
        let mut pin = place("Dropped pin", 7.);
        pin["origin"] = json!("pin");
        let home = save(&json!([]), "h", "home", &pin, 1);
        assert_eq!(change("saved", &home, json!({"op":"retitle","p":pin,"title":"Hof"}))[0]["p"]["title"], "Hof");
        pin["ll"][0] = json!(7.0001);
        assert!(change("saved", &home, json!({"op":"retitle","p":pin,"title":"Hof"})).is_null());
        assert!(record(&json!([]), "p", &json!({"k":"p","p":pin}), 1).is_null());
    }

    #[test]
    fn history_repeat_decay_keep_station_ids_and_undo() {
        let mut trip = json!({"k":"j","from":place("Bern",7.),"to":place("Thun",8.)});
        let plain = trip.clone();
        trip["from"]["kanteId"] = json!("st:1");
        trip["to"]["kanteId"] = json!("st:2");
        let first = record(&json!([]), "trip", &trip, 1000);
        let again = record(&first, "new", &plain, 1100);
        assert_eq!(again[0]["id"], "trip");
        assert_eq!(again[0]["from"]["kanteId"], "st:1");
        assert_eq!(again[0]["to"]["kanteId"], "st:2");
        assert!(again[0]["s"].as_f64().unwrap() < 1.);
        let later = record(&again, "new", &plain, 901100);
        assert!(later[0]["s"].as_f64().unwrap() > 1.99);
        assert_eq!(record(&later, "new", &plain, 42), later);
        assert_eq!(score(10., 2., 10. + HALF_LIFE), 1.);
        let p = place("Thun", 8.);
        let rows = record(&later, "p", &json!({"k":"p","p":p}), 901200);
        let removed = change("history", &rows, json!({"op":"forget","p":p}));
        assert_eq!(removed["gone"], rows);
        assert_eq!(removed["items"], json!([]));
        assert_eq!(removed.get("raw"), Some(&Value::Null));
        let new = record(&json!([]), "again", &plain, 901300);
        let restored = change("history", &new, json!({"op":"restore","gone":rows,"enabled":true}));
        assert_eq!(restored["items"].as_array().unwrap().len(), 2);
        assert_eq!(restored["items"][0]["id"], "again");
        for op in
            [json!({"op":"restore","gone":rows,"enabled":false}), json!({"op":"record","item":trip,"id":"x","now":42})]
        {
            assert!(change("history", &new, op).is_null());
        }
    }

    #[test]
    fn history_discards_incomplete_and_repeated_rows() {
        let good = json!({"k":"c","id":"a","t":5.,"s":2.,"key":"wc","label":"Toilets","query":"wc"});
        for bad in [
            Value::Null,
            good.clone(),
            json!({"k":"c","id":"b","t":5,"s":"NaN","key":"water","label":"Water"}),
            json!({"k":"c","id":"b","t":5,"key":"water","label":"Water"}),
            json!({"k":"c","id":"b","s":2,"key":"water","label":"Water"}),
            json!({"k":"p","id":"b","t":1,"s":1,"p":{"title":"Bern","ll":[7.,46.],"kanteId":"st:1"}}),
            json!({"k":"c","id":"b","t":1,"s":1,"key":"water","label":"Water","unknown":1}),
        ] {
            for rows in [json!([good, bad]), json!([bad, good])] {
                assert_eq!(change("history", &rows, json!({"op":"list"}))["items"], json!([good]), "{bad}");
                let more = record(&rows, "new", &json!({"k":"c","key":"bar","label":"Bar"}), 10);
                assert_eq!(more.as_array().unwrap().len(), 2, "{bad}");
                assert_eq!(more[1], good);
            }
        }
        let rows = json!([good]);
        assert_eq!(ask(json!({"select":{"rows":rows,"now":10,"limit":2}})), json!([0]));
        assert_eq!(ask(json!({"select":{"rows":rows,"now":HALF_LIFE+10.,"limit":2}})), json!([]));
    }

    #[test]
    fn retention_preserves_recent_and_frequent_rows() {
        let rows: Vec<_> = (0..40)
            .map(|i| {
                json!({"k":"c","key":i.to_string(),"label":"Label","id":i.to_string(),
            "t":i+1,"s":if i<32 {10} else {1}})
            })
            .collect();
        let items = record(&json!(rows), "new", &json!({"k":"c","key":"more","label":"More","query":"type"}), 50);
        assert_eq!(items.as_array().unwrap().len(), 40);
        assert_eq!(items[0]["query"], "type");
        assert_eq!(items[39]["label"], "Label");
        assert!(items.as_array().unwrap().iter().all(|e| e["id"] != "32"));
        let rows: Vec<_> =
            (1..=30).map(|i| json!({"id":i.to_string(),"role":"fav","t":i,"p":place(&i.to_string(),7.)})).collect();
        let full = json!(rows);
        assert!(save(&full, "x", "fav", &place("X", 8.), 31).is_null());
        let moved = save(&full, "h", "home", &place("1", 7.), 32);
        let full = save(&moved, "x", "fav", &place("X", 8.), 33);
        assert_eq!(save(&full, "y", "home", &place("Y", 9.), 34).as_array().unwrap().len(), 32);
    }
}
