//! A sign is local position evidence. Only the landmarks, floor-changing links and already
//! known departures of the open station are needed. Never infer a sector or a missing platform.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use unicode_normalization::UnicodeNormalization;

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "camelCase")]
pub enum Question {
    Normal {
        text: String,
    },
    Parse {
        text: String,
    },
    Score {
        text: String,
        name: String,
    },
    Match {
        text: Option<String>,
        parsed: Option<Reading>,
        station: u64,
        day: String,
        #[serde(default)]
        departures: Vec<Departure>,
    },
}

#[derive(Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Reading {
    text: String,
    words: Vec<String>,
    platforms: Vec<String>,
    ranges: Vec<(u8, u8)>,
    sectors: Vec<String>,
    exit: bool,
    arrows: bool,
    platform_word: bool,
    #[serde(default)]
    bare: bool,
}

#[derive(Clone, Copy, Deserialize)]
pub struct Point {
    pub x: f64,
    pub y: f64,
    pub li: i32,
}
/// What a sign can name, and where. Several places of one `group` are one thing.
#[derive(Deserialize)]
pub struct Landmark {
    pub kind: String,
    pub text: String,
    pub group: Option<String>,
    pub at: Point,
}
#[derive(Deserialize)]
pub struct Departure {
    platform: Option<String>,
    line: Option<String>,
    to: Option<String>,
}

fn normal(s: &str) -> String {
    let mut out = String::new();
    let mut gap = false;
    for c in s.nfkd().flat_map(char::to_lowercase) {
        let c = match c {
            '\u{300}'..='\u{36f}' => continue,
            '|' => 'l',
            'a'..='z' | '0'..='9' | '→' | '←' | '↑' | '↓' | '-' | '–' | '/' => c,
            _ => {
                gap = !out.is_empty();
                continue;
            }
        };
        if gap {
            out.push(' ');
            gap = false;
        }
        out.push(c);
    }
    out
}

fn number(w: &str) -> bool {
    (1..=2).contains(&w.len()) && w.bytes().all(|b| b.is_ascii_digit())
}
fn letter(w: &str) -> Option<u8> {
    match w.as_bytes() {
        [c @ b'a'..=b'h'] => Some(c.to_ascii_uppercase()),
        _ => None,
    }
}
fn add(list: &mut Vec<String>, word: &str) {
    if !list.iter().any(|w| w == word) {
        list.push(word.to_owned());
    }
}

fn parse(raw: &str) -> Reading {
    let text = normal(raw);
    let words: Vec<_> = text.split_whitespace().collect();
    let mut p = Reading {
        arrows: raw.contains(['→', '←', '↑', '↓']) || raw.contains("->") || raw.contains("<-"),
        ..Reading::default()
    };
    for (i, &w) in words.iter().enumerate() {
        let rest = &words[i + 1..];
        match w {
            "gleis" | "gleise" | "gl" | "voie" | "voies" | "binario" | "binari" | "bin" | "track" | "tracks"
            | "perron" | "quai" | "kante" | "platform" => {
                p.platform_word = true;
                let mut fields = rest.iter().copied().take(7).peekable();
                while let Some(item) = fields.next() {
                    if number(item) {
                        // OCR may leave the dash attached to either number, or to neither.
                        let end = fields.peek().and_then(|next| next.strip_prefix(['-', '–']));
                        if let Some(end) = end {
                            fields.next();
                            let end = if end.is_empty() { fields.next_if(|w| number(w)) } else { Some(end) };
                            if let Some(end) = end.filter(|w| number(w)) {
                                let (x, y) = (item.parse().unwrap(), end.parse().unwrap());
                                if x <= y {
                                    p.ranges.push((x, y));
                                }
                                continue;
                            }
                        }
                        add(&mut p.platforms, item);
                    } else if let Some((a, b)) = item.split_once(['-', '–', '/']) {
                        let b = if number(a) && b.is_empty() && !item.contains('/') {
                            fields.next_if(|w| number(w)).unwrap_or("")
                        } else {
                            b
                        };
                        if !number(a) || !number(b) {
                            if matches!(item, "-" | "–") {
                                continue;
                            }
                            break;
                        }
                        if item.contains('/') {
                            add(&mut p.platforms, a);
                            add(&mut p.platforms, b);
                        } else {
                            let (x, y) = (a.parse().unwrap(), b.parse().unwrap());
                            if x <= y {
                                p.ranges.push((x, y));
                            }
                        }
                    } else if w == "kante" && letter(item).is_some() {
                        add(&mut p.platforms, &item.to_ascii_uppercase());
                    } else if !matches!(item, "und" | "et" | "e" | "and") {
                        break;
                    }
                }
            }
            "sektor" | "sektoren" | "secteur" | "secteurs" | "settore" | "settori" | "sector" => {
                for &item in rest.iter().take(5) {
                    let (a, b) = item.split_once(['-', '–']).unwrap_or((item, item));
                    let (Some(first), Some(last)) = (letter(a), letter(b)) else { break };
                    for c in first..=last {
                        add(&mut p.sectors, &(c as char).to_string());
                    }
                }
            }
            "ausgang" | "ausgange" | "sortie" | "sorties" | "uscita" | "uscite" | "exit" | "zugang" | "acces" => {
                p.exit = true
            }
            _ => {}
        }
    }
    if !p.platform_word && words.len() <= 4 {
        let nums: Vec<_> = words.iter().filter(|s| number(s)).collect();
        if nums.len() == 1 && words.iter().any(|s| letter(s).is_some()) {
            p.bare = true;
            add(&mut p.platforms, nums[0]);
            for w in words.iter().filter(|s| letter(s).is_some()) {
                add(&mut p.sectors, &w.to_ascii_uppercase());
            }
        }
    }
    p.words = words.into_iter().map(String::from).collect();
    p.text = text;
    p
}

// Normalization leaves only BMP characters, so character distance also matches UTF-16 distance.
fn similarity(a: &str, b: &str) -> f64 {
    let n = a.chars().count();
    let m = b.chars().count();
    let longest = n.max(m);
    let budget = longest * 18 / 100;
    if n.abs_diff(m) > budget || longest == 0 {
        return 0.0;
    }
    let mut row: Vec<usize> = (0..=m).collect();
    for (i, x) in a.chars().enumerate() {
        let mut diagonal = row[0];
        row[0] = i + 1;
        let mut least = row[0];
        for (j, y) in b.chars().enumerate() {
            let next = (diagonal + usize::from(x != y)).min(1 + row[j].min(row[j + 1]));
            diagonal = row[j + 1];
            row[j + 1] = next;
            least = least.min(next);
        }
        if least > budget {
            return 0.0;
        }
    }
    if row[m] <= budget {
        1.0 - row[m] as f64 / longest as f64
    } else {
        0.0
    }
}

fn score(p: &Reading, name: &str) -> f64 {
    let mut short = String::new();
    let mut tail = name;
    while let Some((before, rest)) = tail.split_once('(') {
        let Some((_, after)) = rest.split_once(')') else { break };
        short.push_str(before);
        short.push(' ');
        tail = after;
    }
    let mut best: f64 = 0.0;
    short.push_str(tail);
    for raw in std::iter::once(name).chain((tail != name).then_some(short.as_str())) {
        let key = normal(raw);
        let size = key.chars().count();
        if size < 3 {
            continue;
        }
        let count = key.split_whitespace().count();
        for window in p.words.windows(count) {
            let part = window.join(" ");
            if part == key {
                return 1.0;
            }
            if size >= 5 {
                best = best.max(similarity(&part, &key));
            }
        }
    }
    best
}

impl Point {
    fn candidate(self, sigma: u8, label: &str) -> Value {
        json!({"x": self.x, "y":self.y, "li":self.li, "sigma":sigma, "w":1, "label":label})
    }
    fn distance(self, other: Point) -> f64 {
        (self.x - other.x).hypot(self.y - other.y)
    }
    // Project onto the entire stairs, escalator or elevator segment, including a vertical lift.
    fn access(self, [a, b]: [Point; 2]) -> Option<(f64, Point)> {
        if a.li == b.li || (self.li != a.li && self.li != b.li) {
            return None;
        }
        let (dx, dy) = (b.x - a.x, b.y - a.y);
        let len2 = dx * dx + dy * dy;
        let frac = if len2 == 0.0 { 0.0 } else { (((self.x - a.x) * dx + (self.y - a.y) * dy) / len2).clamp(0.0, 1.0) };
        let d = (a.x + frac * dx - self.x).hypot(a.y + frac * dy - self.y);
        (d <= 160.0).then_some((d, if a.li == self.li { b } else { a }))
    }
}

fn observations(p: &Reading, landmarks: &[Landmark], access: &[[Point; 2]], departures: &[Departure]) -> Vec<Value> {
    let mut platforms: BTreeMap<&str, Vec<Point>> = BTreeMap::new();
    let mut sectors = Vec::new();
    let mut named = Vec::new();
    for l in landmarks {
        match l.kind.as_str() {
            "platform" => platforms.entry(&l.text).or_default().push(l.at),
            "sector" => {
                let (r, letters) = l.text.split_once(':').unwrap_or((&l.text, ""));
                sectors.push((r, letters, l.at));
            }
            _ if !l.text.is_empty() => named.push(l),
            _ => {}
        }
    }
    let mut obs = Vec::new();
    let mut listed = Vec::new();
    for r in p.platforms.iter().cloned().chain(p.ranges.iter().flat_map(|&(a, b)| (a..=b).map(|n| n.to_string()))) {
        if platforms.contains_key(r.as_str()) {
            add(&mut listed, &r);
        }
    }
    if !listed.is_empty() && !p.arrows && p.ranges.is_empty() && listed.len() <= 2 {
        let mut candidates = Vec::new();
        let mut seen = BTreeSet::new();
        for r in &listed {
            let start = candidates.len();
            for &(platform, letters, at) in &sectors {
                if platform != r {
                    continue;
                }
                let matching: Vec<_> = p.sectors.iter().filter(|s| letters.contains(s.as_str())).collect();
                if !p.sectors.is_empty() && matching.is_empty() {
                    continue;
                }
                seen.extend(matching);
                let suffix = if letters.is_empty() { String::new() } else { format!(" sector {letters}") };
                candidates
                    .push(at.candidate(if p.sectors.is_empty() { 35 } else { 15 }, &format!("platform {r}{suffix}")));
            }
            if candidates.len() == start {
                candidates.extend(platforms[r.as_str()].iter().map(|at| at.candidate(40, &format!("platform {r}"))));
            }
        }
        let actual: Vec<_> = p.sectors.iter().filter(|s| seen.contains(*s)).cloned().collect();
        let mut label = format!("On platform {}", listed.join(" or "));
        if !actual.is_empty() {
            label.push_str(&format!(", sector {}", actual.join("")));
        }
        let strength = if actual.is_empty() { 0.75 } else { 0.9 } * if listed.len() == 1 { 1.0 } else { 0.7 };
        obs.push(json!({"kind":"platform","refs":listed,"sectors":actual,"label":label,"strength":strength,"candidates":candidates}));
    } else if !listed.is_empty() {
        let mut kept: Vec<Point> = Vec::new();
        let mut candidates = Vec::new();
        for r in &listed {
            for p in &platforms[r.as_str()] {
                let mut links: Vec<_> = access.iter().filter_map(|edge| p.access(*edge)).collect();
                links.sort_by(|a, b| a.0.total_cmp(&b.0));
                for (_, at) in links {
                    if kept.iter().any(|o| o.li == at.li && o.distance(at) < 40.0) {
                        continue;
                    }
                    kept.push(at);
                    candidates.push(at.candidate(25, &format!("way to platform {r}")));
                }
            }
        }
        if !candidates.is_empty() {
            let refs = if listed.len() > 3 {
                format!("{}–{}", listed[0], listed[listed.len() - 1])
            } else {
                listed.join(", ")
            };
            let suffix = if listed.len() > 1 { "s" } else { "" };
            let label = format!("Sign to platform{suffix} {refs}: near the way there");
            obs.push(json!({"kind":"direction","label":label,"refs":listed,"candidates":candidates,"strength":0.35}));
        }
    }
    // Group equivalent names without counting several sampled points of one place as different shops.
    named.sort_by_cached_key(|l| std::cmp::Reverse(l.text.encode_utf16().count()));
    let mut groups: BTreeMap<String, Vec<&Landmark>> = BTreeMap::new();
    let mut order = Vec::new();
    for l in named {
        let key = normal(&l.text);
        if key.chars().count() < 3 || key.bytes().all(|b| b.is_ascii_digit()) {
            continue;
        }
        let group = groups.entry(key.clone()).or_default();
        if group.is_empty() {
            order.push(key);
        }
        group.push(l);
    }
    for key in order {
        let items = &groups[&key];
        let l = items[0];
        let ratio = score(p, &l.text);
        if ratio == 0.0 {
            continue;
        }
        let (sigma, base, tag) = match l.kind.as_str() {
            "exit" if p.exit => (60, 0.3, "Sign to exit"),
            "exit" => (30, 0.5, "Exit"),
            "passage" => (40, 0.55, "Passage"),
            _ => (25, 0.5, "Shop/service"),
        };
        let mut seen = BTreeSet::new();
        let count = items.iter().filter(|l| l.group.as_ref().is_none_or(|g| seen.insert(g))).count();
        let mut label = format!("{tag} “{}”", l.text);
        if count > 1 {
            label.push_str(&format!(" ({count} places)"));
        }
        let candidates: Vec<_> = items.iter().map(|l| l.at.candidate(sigma, &l.text)).collect();
        obs.push(json!({"kind":l.kind, "name":l.text, "places":count, "exitWord":p.exit, "label":label,
            "strength":base * ratio / (count as f64).sqrt(), "candidates":candidates}));
    }
    // Unknown and conflicting platform assignments both veto departure-board evidence.
    let mut matches = departures.iter().filter(|d| {
        let line = normal(d.line.as_deref().unwrap_or_default());
        d.to.as_ref().is_some_and(|name| score(p, name) > 0.0) && p.text.contains(&line)
    });
    if let Some(first) = matches.next() {
        let platform = first.platform.as_deref().unwrap_or_default().trim();
        if let Some(points) = platforms.get(platform).filter(|_| {
            !platform.is_empty() && matches.all(|d| d.platform.as_deref().is_some_and(|r| r.trim() == platform))
        }) {
            let line = first.line.as_deref().unwrap_or_default();
            let name = first.to.as_deref().unwrap_or_default();
            let label = format!("Departure board: {line} to {name} → platform {platform}");
            let candidates: Vec<_> = points.iter().map(|p| p.candidate(45, "")).collect();
            obs.push(json!({"kind":"board","refs":[platform],"line":line,"name":name,"label":label,"strength":0.5,"candidates":candidates}));
        }
    }
    obs.sort_by(|a, b| b["strength"].as_f64().unwrap().total_cmp(&a["strength"].as_f64().unwrap()));
    obs
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Normal { text } => json!(normal(&text)),
            Self::Parse { text } => json!(parse(&text)),
            Self::Score { text, name } => json!(score(&parse(&text), &name)),
            Self::Match { text, parsed, station, day, departures } => {
                let p = parsed.unwrap_or_else(|| parse(text.as_deref().unwrap_or_default()));
                let obs = crate::ways::get(station).map_or_else(Vec::new, |m| {
                    let s = m.survey(&day);
                    observations(&p, &s.landmarks, &s.access, &departures)
                });
                let explain = if obs.is_empty() {
                    "Nothing on this sign matches this station".to_string()
                } else {
                    obs.iter().filter_map(|o| o["label"].as_str()).collect::<Vec<_>>().join(" · ")
                };
                json!({"parsed":p, "observations":obs, "explain":explain})
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn matched(text: &str, departures: Value) -> Value {
        let landmarks = json!([
            {"kind":"platform","text":"7","at":{"x":0,"y":0,"li":0}},
            {"kind":"sector","text":"7:AB","at":{"x":1,"y":0,"li":0}},
            {"kind":"platform","text":"8","at":{"x":10,"y":0,"li":0}},
            {"kind":"shop","text":"Kiosk","group":"a","at":{"x":30,"y":0,"li":1}},
            {"kind":"shop","text":"Kiosk","group":"a","at":{"x":31,"y":0,"li":1}},
            {"kind":"shop","text":"Kiosk","group":"b","at":{"x":40,"y":0,"li":1}},
            {"kind":"exit","text":"Station square","at":{"x":31,"y":0,"li":1}}
        ]);
        let access = json!([
            [{"x":10,"y":0,"li":0},{"x":12,"y":0,"li":1}],
            [{"x":26,"y":0,"li":0},{"x":15,"y":0,"li":1}],
            [{"x":240,"y":0,"li":0},{"x":300,"y":0,"li":1}],
            [{"x":27,"y":0,"li":0},{"x":15,"y":0,"li":2}]
        ]);
        let landmarks = Vec::<Landmark>::deserialize(landmarks).unwrap();
        let access = Vec::<[Point; 2]>::deserialize(access).unwrap();
        let departures = Vec::<Departure>::deserialize(departures).unwrap();
        json!(observations(&parse(text), &landmarks, &access, &departures))
    }

    #[test]
    fn languages_and_ranges() {
        assert_eq!(normal("Zürich HB — G|eis ３!"), "zurich hb gleis 3");
        for text in ["Voie 7 secteur A", "Gleis 7 Sektor A", "Binario 7 Settore A", "Track 7 sector A", "A 7"] {
            let p = parse(text);
            assert_eq!(p.platforms, ["7"]);
            assert_eq!(p.sectors, ["A"]);
        }
        assert_eq!(parse("Kante B").platforms, ["B"]);
        assert_eq!(parse("Voies 7/8").platforms, ["7", "8"]);
        for text in ["Gleise 1 – 8 →", "Gleise 1– 8", "Gleise 1 –8", "Gleise 1–8"] {
            let p = parse(text);
            assert_eq!(p.ranges, [(1, 8)], "{text}");
            assert!(p.platforms.is_empty());
        }
        assert_eq!(parse("Secteurs A-C").sectors, ["A", "B", "C"]);
        assert_eq!(score(&parse("Statlon square"), "Station square (north)"), 1.0 - 1.0 / 14.0);
        assert_eq!(score(&parse("kio"), "Kiosk"), 0.0);
    }

    #[test]
    fn unknown_sector_and_missing_platform_cannot_give_strong_evidence() {
        assert_eq!(matched("Gleis 9", json!([])), json!([]));
        let known = matched("7 B", json!([]));
        assert_eq!(known[0]["strength"], 0.9);
        assert_eq!(known[0]["candidates"][0]["sigma"], 15);
        let unknown = matched("Gleis 7 Sektor H", json!([]));
        assert_eq!(unknown[0]["strength"], 0.75);
        assert_eq!(unknown[0]["sectors"], json!([]));
        assert_eq!(unknown[0]["label"], "On platform 7");
        assert_eq!(unknown[0]["candidates"][0]["sigma"], 40);
    }

    #[test]
    fn groups_and_nearby_landings() {
        let obs = matched("Gleise 7–8 → Kiosk Ausgang Station square", json!([]));
        assert_eq!(obs[0]["kind"], "shop");
        assert_eq!(obs[0]["places"], 2);
        assert_eq!(obs[0]["strength"], 0.5 / 2.0_f64.sqrt());
        assert_eq!(obs[1]["label"], "Sign to platforms 7, 8: near the way there");
        assert_eq!(obs[1]["candidates"].as_array().unwrap().len(), 2);
        assert_eq!(obs[2]["strength"], 0.3);
        assert_eq!(obs[2]["candidates"][0]["sigma"], 60);
    }

    #[test]
    fn boards_require_a_unanimous_known_platform() {
        let board = |other: Value| {
            matched(
                "IC 8 Brig",
                json!([
                    {"line":"IC 8","to":"Brig","platform":"7"},
                    {"line":"IC 8","to":"Brig","platform":other}
                ]),
            )
        };
        assert_eq!(board(json!("7"))[0]["kind"], "board");
        for other in [json!("8"), json!("9"), Value::Null] {
            assert_eq!(board(other), json!([]));
        }
    }
}
