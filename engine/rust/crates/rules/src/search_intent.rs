//! What the user typed. Preserve the spelling used in engine requests and the search field.
//! Fold only for comparisons. None of the questions below needs a network or a loaded map.
mod lines;
mod workflow;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::LazyLock;
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};
pub(super) use workflow::{inside, km};

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Flow(Box<workflow::Event>),
    Lines(Box<lines::Request>),
    Fold(String),
    Map {
        text: String,
        kinds: Vec<(String, String, u8)>,
    },
    Narrow {
        text: String,
        previous: String,
        names: Vec<String>,
    },
    FoldMany(Vec<String>),
    Words(String),
    Index {
        label: String,
        words: Vec<String>,
    },
    Stem(String),
    Parse(String),
    Near(String),
    Open(String),
    Category {
        text: String,
        #[serde(default)]
        whole: bool,
    },
    Suggestions(String),
    Around(String),
    Fill {
        title: String,
        address: bool,
        typed: String,
    },
    Town(String),
    Street {
        text: String,
        street: String,
        place: Option<String>,
    },
    Fit {
        text: String,
        names: Vec<String>,
    },
    Hours(u8),
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Flow(event) => event.answer(),
            Self::Lines(request) => request.answer(),
            Self::Map { text, kinds } => map_kinds(&text, &kinds),
            Self::Narrow { text, previous, names } => {
                let q = fold(&text);
                let was = fold(&previous);
                if !q.starts_with(&was) {
                    return Value::Null;
                }
                let mut fitting = 0;
                let mut keep = Vec::new();
                let current = words(&q).collect::<Vec<_>>();
                let before = words(&was).collect::<Vec<_>>();
                for (i, name) in names.iter().enumerate() {
                    let name = fold(name);
                    let fits = |query: &[&str]| query.iter().all(|q| words(&name).any(|w| w.starts_with(q)));
                    let matched = fits(&current);
                    fitting += usize::from(matched);
                    // Retain fuzzy matches that never matched the previous text word for word.
                    if matched || !fits(&before) {
                        keep.push(i);
                    }
                }
                json!({"fitting":fitting,"keep":keep})
            }
            Self::Fold(text) => json!(fold(&text)),
            Self::FoldMany(values) => json!(values.iter().map(|s| fold(s)).collect::<Vec<_>>()),
            Self::Index { label, words } => {
                let words = words.iter().map(|w| fold(w)).collect::<Vec<_>>();
                let stems = words.iter().chain([&label]).map(|w| stem_phrase(w)).collect::<Vec<_>>();
                json!({"label":fold(&label),"words":words,"stems":stems})
            }
            Self::Words(text) => json!(words(&fold(&text)).collect::<Vec<_>>()),
            Self::Stem(text) => json!(stem_phrase(&text)),
            Self::Parse(text) => crate::json(parse(&text)),
            Self::Near(text) => {
                let (stripped, near) = near_phrase(&text);
                json!({"text":stripped, "near":near, "plain":plain(&stripped)})
            }
            Self::Open(text) => {
                let (q, open) = split_open(&text);
                json!({"text":q,"open":open})
            }
            Self::Category { text, whole } => crate::json(category(&text, whole)),
            Self::Suggestions(text) => json!(matches(&text, false).into_iter().map(|c| &c.label).collect::<Vec<_>>()),
            Self::Around(text) => json!(around(&text)),
            Self::Fill { title, address, typed } => json!(fill(&title, address, &typed)),
            Self::Town(detail) => json!(town(&detail)),
            Self::Street { text, street, place } => {
                let t = norm(&text);
                let st = norm(&street).to_lowercase();
                let lower = t.to_lowercase();
                let rest = lower.strip_prefix(&st).filter(|_| !st.is_empty());
                match place {
                    None => json!(rest.is_some()),
                    Some(place) if rest.is_some_and(number_only) => json!(format!("{t} {place}")),
                    Some(_) => json!(text),
                }
            }
            Self::Fit { text, names } => {
                let q = fold(&text);
                let tokens = words(&q).collect::<Vec<_>>();
                json!(names.iter().map(|name| fit(&fold(name), &q, &tokens)).collect::<Vec<_>>())
            }
            Self::Hours(hour) => json!(match hour {
                5..10 =>
                    ["cafes", "bakeries", "supermarkets", "restaurants", "pharmacies", "parks", "hotels", "museums"],
                10..15 => ["restaurants", "cafes", "supermarkets", "museums", "parks", "pharmacies", "hotels", "bars"],
                15..21 => ["restaurants", "supermarkets", "bars", "cafes", "hotels", "pharmacies", "gyms", "museums"],
                _ => ["bars", "restaurants", "hotels", "atms", "pharmacies", "supermarkets", "cafes", "parks"],
            }),
        }
    }
}

pub(super) fn norm(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

pub(super) fn fold(s: &str) -> String {
    // Keep marks in scripts where they are part of the word, e.g. Hindi and Thai.
    let text: String = s.to_lowercase().nfd().filter(|c| !('\u{300}'..='\u{36f}').contains(c)).collect();
    norm(&text.replace('ß', "ss"))
}

pub(super) fn words(s: &str) -> impl Iterator<Item = &str> {
    s.split(|c: char| !c.is_alphanumeric() && !is_combining_mark(c)).filter(|w| !w.is_empty())
}

pub(super) fn stem_phrase(text: &str) -> String {
    fold(text)
        .split_whitespace()
        .map(|w| {
            if w.len() > 4 && w.ends_with("ies") {
                format!("{}y", &w[..w.len() - 3])
            } else if w.len() > 3 && w.ends_with('s') && !w.ends_with("ss") {
                w[..w.len() - 1].to_owned()
            } else {
                w.to_owned()
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// The words that the map's kinds of place are known by, besides their own.
pub(super) static ALIASES: LazyLock<HashMap<String, String>> = LazyLock::new(|| {
    let raw: HashMap<&str, &str> =
        serde_json::from_str(include_str!("../../../../../shared/search-aliases.json")).unwrap();
    raw.into_iter().map(|(k, v)| (stem_phrase(k), stem_phrase(v))).collect()
});
pub(super) fn map_words(s: &str) -> Vec<String> {
    s.split(|c: char| !c.is_ascii_alphanumeric()).filter(|w| !w.is_empty()).map(str::to_owned).collect()
}

fn map_kinds(text: &str, kinds: &[(String, String, u8)]) -> Value {
    use std::collections::HashSet;
    let q = fold(&near_phrase(text).0);
    let split = map_words;
    let plain = split(&q)
        .into_iter()
        .filter(|w| {
            !matches!(
                w.as_str(),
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
        })
        .collect::<Vec<_>>();
    let tokens = plain
        .iter()
        .map(|w| stem_phrase(w))
        .flat_map(|w| if let Some(alias) = ALIASES.get(&w) { split(alias) } else { vec![w] })
        .collect::<HashSet<_>>();
    let mut matches = vec![];
    let mut exact = false;
    let mut whole = false;
    let label_words = |s: &str| split(&fold(s)).into_iter().map(|w| stem_phrase(&w)).collect::<Vec<_>>();
    if !tokens.is_empty() {
        for (i, (label, group, rank)) in kinds.iter().enumerate() {
            let label = label_words(label);
            let group = label_words(group);
            let fits = |words: &[String]| {
                tokens.iter().all(|t| words.iter().any(|w| w == t || (t.len() >= 3 && w.starts_with(t))))
            };
            if fits(&label) || fits(&group) {
                let typed = label.iter().all(|w| tokens.contains(w));
                exact |= *rank < 5 && label.len() == tokens.len() && typed;
                whole |= tokens.iter().all(|t| label.contains(t)) || tokens.iter().all(|t| group.contains(t));
                matches.push((i, *rank < 5 || typed));
            }
        }
    }
    let cats = matches.into_iter().filter_map(|(i, keep)| (!exact || keep).then_some(i)).collect::<Vec<_>>();
    json!({"plain":plain,"cats":cats,"whole":whole})
}

pub(super) fn fit(name: &str, text: &str, query: &[&str]) -> u8 {
    let local = name.rsplit(", ").next().unwrap_or(name);
    if text.is_empty() {
        3
    } else if name == text || local == text {
        0
    } else if name.starts_with(text) || local.starts_with(text) {
        1
    } else if !query.is_empty() && query.iter().all(|q| words(name).any(|w| w.starts_with(q))) {
        2
    } else {
        3
    }
}

pub(super) fn split_open(text: &str) -> (String, bool) {
    let q = fold(text);
    let parts = q.split_whitespace().collect::<Vec<_>>();
    for i in 0..parts.len() {
        let n = match &parts[i..] {
            ["open", "right", "now", ..] => 3,
            ["ouvert", "en", "ce", "moment", ..] => 4,
            ["open" | "opened", "now", ..]
            | ["jetzt", "offen" | "geoffnet", ..]
            | ["offen" | "geoffnet", "jetzt", ..]
            | ["ouvert", "maintenant", ..]
            | ["aperto", "ora" | "adesso", ..] => 2,
            ["geoffnet" | "offen" | "ouvert" | "aperto"] => 1,
            _ => continue,
        };
        if n == parts.len() {
            break;
        }
        return ([&parts[..i], &parts[i + n..]].concat().join(" "), true);
    }
    (text.to_owned(), false)
}

fn phrase_len(words: &[&str], phrases: &[&str], suffix: bool) -> usize {
    for phrase in phrases {
        let n = phrase.split_whitespace().count();
        if n <= words.len()
            && phrase
                .split_whitespace()
                .eq(if suffix { &words[words.len() - n..] } else { &words[..n] }.iter().copied())
        {
            return n;
        }
    }
    0
}

pub(super) fn near_phrase(text: &str) -> (String, bool) {
    let folded = fold(text);
    let words = folded.split_whitespace().collect::<Vec<_>>();
    let suffix = phrase_len(
        &words,
        &[
            "near me",
            "near here",
            "nearby",
            "near by",
            "around me",
            "around here",
            "close by",
            "close to me",
            "hier in der nahe",
            "in der nahe",
            "in meiner nahe",
            "in der umgebung",
            "um mich",
            "hier",
            "pres de moi",
            "pres d'ici",
            "a proximite",
            "autour de moi",
            "le plus proche",
            "la plus proche",
            "les plus proches",
            "vicino a me",
            "qui vicino",
            "nelle vicinanze",
            "piu vicino",
            "piu vicina",
            "piu vicini",
            "piu vicine",
            "vicino",
        ],
        true,
    );
    let end = if suffix == words.len() { words.len() } else { words.len() - suffix };
    let mut start = phrase_len(
        &words[..end],
        &[
            "find",
            "show",
            "where is",
            "where are",
            "wo ist",
            "wo sind",
            "wo gibt es",
            "ou est",
            "ou sont",
            "dove",
            "dov'e",
            "cerca",
        ],
        false,
    );
    start += phrase_len(
        &words[start..end],
        &[
            "the", "a", "an", "some", "any", "der", "die", "das", "ein", "eine", "einen", "le", "la", "les", "un",
            "une", "des", "il", "lo", "gli", "uno", "una",
        ],
        false,
    );
    let prefix = phrase_len(
        &words[start..end],
        &[
            "closest",
            "nearest",
            "next",
            "nachste",
            "nachster",
            "nachstes",
            "nachsten",
            "naechste",
            "naechster",
            "naechstes",
            "naechsten",
            "naheste",
            "nahester",
            "nahestes",
            "nahesten",
            "plus proche",
            "piu vicino",
            "piu vicina",
            "piu vicini",
            "piu vicine",
        ],
        false,
    );
    start = if prefix > 0 && start + prefix < end { start + prefix } else { 0 };
    let stripped = text.split_whitespace().take(end).skip(start).collect::<Vec<_>>().join(" ");
    (stripped, start > 0 || end < words.len())
}

pub(super) fn plain(text: &str) -> String {
    let q = fold(text);
    match q.split_once(' ') {
        Some((
            "the" | "a" | "an" | "some" | "any" | "ein" | "eine" | "einen" | "un" | "une" | "des" | "uno" | "una",
            rest,
        )) => rest.to_owned(),
        _ => q,
    }
}

#[derive(Deserialize, Serialize)]
pub(super) struct Category {
    pub label: String,
    pub tags: Vec<String>,
    pub names: Option<String>,
    #[serde(skip_serializing)]
    words: Vec<String>,
    #[serde(default, skip_serializing)]
    aliases: Vec<String>,
}

pub(super) static CATEGORIES: LazyLock<Vec<Category>> = LazyLock::new(|| {
    let mut list: Vec<Category> =
        serde_json::from_str(include_str!("../../../../../shared/search-categories.json")).unwrap();
    for c in &mut list {
        c.words.push(c.label.clone());
        for w in c.words.iter_mut().chain(&mut c.aliases) {
            *w = fold(w);
        }
    }
    list
});

// Exact dictionary words win over a prefix or a secondary alias. A chain alone remains a name.
pub(super) fn matches(text: &str, whole: bool) -> Vec<&'static Category> {
    let (stripped, near) = near_phrase(&split_open(text).0);
    let q = plain(&stripped);
    let brand = matches!(q.as_str(), "migros" | "coop" | "denner" | "aldi" | "lidl" | "spar" | "volg" | "eth" | "epfl");
    if q.len() < 2 || (brand && !near) {
        return vec![];
    }
    let mut list = Vec::new();
    for c in CATEGORIES.iter() {
        if c.words.contains(&q) {
            list.push((0, c));
        } else if c.aliases.contains(&q) {
            list.push((1, c));
        } else if !whole
            && !brand
            && q.chars().count() >= 4
            && c.words.iter().chain(&c.aliases).any(|w| w.starts_with(&q))
        {
            list.push((2, c));
        }
    }
    list.sort_by_key(|x| x.0);
    list.into_iter().map(|(_, c)| c).collect()
}

pub(super) fn category(text: &str, whole: bool) -> Option<&'static Category> {
    matches(text, whole).into_iter().next()
}

pub(super) fn around(text: &str) -> Option<(&'static str, String)> {
    let text = split_open(text).0;
    let q = fold(&text);
    let parts = q.split_whitespace().collect::<Vec<_>>();
    for i in 1..parts.len() {
        let n = phrase_len(
            &parts[i..],
            &[
                "in der nahe von",
                "in",
                "near",
                "around",
                "bei",
                "beim",
                "nahe",
                "pres de",
                "vers",
                "a cote de",
                "vicino a",
                "presso",
            ],
            false,
        );
        if n == 0 {
            continue;
        }
        let what = category(&parts[..i].join(" "), true)?;
        let place = text.split_whitespace().skip(i + n).collect::<Vec<_>>().join(" ");
        return (place.chars().count() >= 2 && !near_phrase(&text).1).then_some((&what.label, place));
    }
    None
}

fn digits(s: &str) -> impl Iterator<Item = &str> {
    s.split(|c: char| !c.is_ascii_digit()).filter(|s| !s.is_empty())
}

pub(super) fn number_only(s: &str) -> bool {
    let s = s.trim();
    let rest = s.trim_start_matches(|c: char| c.is_ascii_digit());
    !s.is_empty() && rest.len() < s.len() && (rest.is_empty() || matches!(rest.trim().as_bytes(), [b'a'..=b'z']))
}

fn house(s: &str) -> Option<(&str, &str)> {
    // Search backwards, so a number within a street name (Rue du 31-Décembre) stays with the street.
    for (i, _) in s.rmatch_indices(' ') {
        let (street, number) = (&s[..i], &s[i + 1..]);
        if !number.starts_with(|c: char| c.is_ascii_digit()) {
            continue;
        }
        let mut parts = number.split(['.', '/', ',', '-']);
        let first = parts.next()?.trim();
        let rest = first.trim_start_matches(|c: char| c.is_ascii_digit());
        if !(rest.is_empty()
            || matches!(rest.as_bytes(), [b'a'..=b'z' | b'A'..=b'Z'])
            || matches!(rest.trim().to_ascii_lowercase().as_str(), "bis" | "ter" | "quater"))
        {
            continue;
        }
        if parts.all(|part| {
            let rest = part.trim().trim_start_matches(|c: char| c.is_ascii_digit());
            rest.is_empty() || matches!(rest.as_bytes(), [b'a'..=b'z' | b'A'..=b'Z'])
        }) && street.chars().any(char::is_alphabetic)
        {
            return Some((street, number));
        }
    }
    None
}

pub(super) fn fill(title: &str, address: bool, typed: &str) -> String {
    let name = norm(title);
    if name.is_empty() {
        return typed.to_owned();
    }
    if let Some((street, _)) = house(&name).filter(|(s, _)| address && s.chars().count() >= 2) {
        let mut numbers = digits(street);
        if digits(typed).all(|n| numbers.next().is_some_and(|part| part.starts_with(n))) {
            return format!("{street} ");
        }
    }
    format!("{name} ")
}

fn zip_code(s: &str) -> bool {
    s.len() == 4 && s.bytes().all(|n| n.is_ascii_digit())
}

pub(super) fn town(detail: &str) -> Option<String> {
    norm(detail)
        .split('·')
        .map(str::trim)
        .find(|s| s.split_once(' ').is_some_and(|(code, town)| zip_code(code) && !town.is_empty()))
        .map(str::to_owned)
}

fn address(s: &str) -> (Option<&str>, Option<&str>) {
    let mut street = s;
    let mut postcode = None;
    for (i, word) in s.match_indices(|c: char| c.is_ascii_digit()) {
        if word == "0" || (i > 0 && !s[..i].ends_with([' ', ','])) {
            continue;
        }
        let (code, town) = s[i..].split_once(' ').unwrap_or((&s[i..], ""));
        if zip_code(code) && town.chars().all(|c| c.is_alphabetic() || " .'-".contains(c)) {
            street = s[..i].trim_end_matches([' ', ',']);
            postcode = Some(code);
            break;
        }
    }
    (house(street).filter(|(st, _)| st.chars().count() >= 3).map(|(_, num)| num), postcode)
}

fn platform_ref(s: &str, named: bool) -> bool {
    match s.to_ascii_lowercase().as_bytes() {
        [b'a'..=b'z'] | [b'0'..=b'9'] | [b'0'..=b'9', b'0'..=b'9'] => true,
        [b'0'..=b'9', b'a'..=b'z'] | [b'0'..=b'9', b'0'..=b'9', b'a'..=b'z'] => named,
        _ => false,
    }
}

fn platform(s: &str) -> Option<(&str, &str, bool)> {
    let (before, last) = s.rsplit_once([' ', ','])?;
    let before = before.trim_end_matches([' ', ',']);
    let bare = platform_ref(last, false) && before.chars().count() >= 3;
    let (base, word, reference) = if platform_ref(last, true) {
        let (base, word) = before.rsplit_once([' ', ',']).unwrap_or(("", before));
        (base, word, last)
    } else {
        (before, last, "")
    };
    for key in kante_ways::identity::PLATFORM_WORDS {
        let Some(prefix) = word.get(..key.len()) else { continue };
        if !prefix.eq_ignore_ascii_case(key) {
            continue;
        }
        let sign = if reference.is_empty() {
            &word[key.len()..]
        } else if word.len() == key.len() {
            reference
        } else {
            continue;
        };
        if !platform_ref(sign, true) {
            continue;
        }
        let mut stop = base.trim_end_matches([' ', ',']);
        if let Some((name, mode)) = stop.rsplit_once([' ', ',']) {
            if matches!(mode.to_ascii_lowercase().as_str(), "bus" | "train" | "tram") {
                stop = name.trim_end_matches([' ', ',']);
            }
        }
        if !stop.is_empty() {
            return Some((stop, sign, true));
        }
    }
    bare.then_some((before, last, false))
}

fn without_stops(text: &str) -> String {
    let mut out = String::new();
    let mut rest = text;
    while let Some(start) = rest.find(char::is_alphanumeric) {
        out.push_str(&rest[..start]);
        rest = &rest[start..];
        let n = rest.find(|c: char| !c.is_alphanumeric() && !is_combining_mark(c)).unwrap_or(rest.len());
        let token = fold(&rest[..n]);
        let next = &rest[n..];
        let pair = match token.as_str() {
            "bus" | "tram" => " stop",
            "train" | "railway" => " station",
            "arret" => " de bus",
            _ => "",
        };
        if !pair.is_empty()
            && next.get(..pair.len()).is_some_and(|s| s.eq_ignore_ascii_case(pair))
            && !next[pair.len()..].starts_with(char::is_alphanumeric)
        {
            rest = &next[pair.len()..];
        } else {
            if !matches!(
                token.as_str(),
                "busstop"
                    | "tramstop"
                    | "trainstation"
                    | "stop"
                    | "station"
                    | "bushaltestelle"
                    | "tramhaltestelle"
                    | "haltestelle"
                    | "arret"
                    | "fermata"
            ) {
                out.push_str(&rest[..n]);
            }
            rest = next;
        }
    }
    out.push_str(rest);
    norm(&out)
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Intent {
    pub asks: Vec<String>,
    pub stop_asked: bool,
    pub platform: Option<String>,
    pub house_number: Option<String>,
    postcode: Option<String>,
}

pub(super) fn parse(text: &str) -> Intent {
    let (q, _) = near_phrase(&split_open(text).0);
    let platform = platform(&q);
    let named = platform.filter(|p| p.2);
    let plain = without_stops(named.map_or(&q, |p| p.0));
    let stop_asked = !plain.is_empty() && plain != q;
    let (number, postcode) = address(&q);
    let mut asks = vec![if stop_asked { plain } else { q.clone() }];
    if let Some((stop, _, false)) = platform {
        asks.push(stop.to_owned());
    }
    Intent {
        asks,
        stop_asked,
        platform: platform.map(|p| p.1.to_owned()),
        house_number: number.filter(|_| named.is_none()).map(str::to_owned),
        postcode: postcode.map(str::to_owned),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ask(q: Value) -> Value {
        let result: Value = serde_json::from_str(&crate::answer(&json!({"search-intent":q}).to_string())).unwrap();
        assert!(result["wrong"].is_null(), "{result}");
        result["is"].clone()
    }

    #[test]
    fn asks_keep_spelling_and_bare_platforms_also_search_the_whole_name() {
        for (text, name, platform) in [
            ("Bern Gleis 7", "Bern", "7"),
            ("Lugano, bin.2a", "Lugano", "2a"),
            ("Zytglogge Bus Kante B", "Zytglogge", "B"),
            ("Lausanne voie 70", "Lausanne", "70"),
        ] {
            let intent = ask(json!({"parse":text}));
            assert_eq!(intent["asks"], json!([name]));
            assert_eq!(intent["platform"], platform);
            assert_eq!(intent["stopAsked"], true);
            assert_eq!(intent["houseNumber"], Value::Null);
        }
        assert_eq!(ask(json!({"parse":"Bern 7"}))["asks"], json!(["Bern 7", "Bern"]));
        assert_eq!(ask(json!({"parse":"Arrêt de bus Église"}))["asks"], json!(["Église"]));
        assert_eq!(parse("Haltestelle Rössliplatz").asks, ["Rössliplatz"]);
        assert_eq!(parse("Train station").asks, ["Train station"]);
        assert!(!parse("Stationsweg").stop_asked);
    }

    #[test]
    fn nearby_categories_open_hours_and_place_names() {
        for q in
            ["nächste Apotheke", "farmacia qui vicino", "pharmacie près de moi", "Find the closest pharmacy open now"]
        {
            assert_eq!(ask(json!({"category":{"text":q}}))["label"], "Pharmacies");
        }
        assert_eq!(ask(json!({"around":"Restaurants in Zürich"})), json!(["Restaurants", "Zürich"]));
        assert_eq!(ask(json!({"around":"Muri bei Bern"})), Value::Null);
        assert_eq!(ask(json!({"category":{"text":"Migros"}})), Value::Null);
        assert_eq!(ask(json!({"category":{"text":"Migros in der Nähe"}}))["label"], "Supermarkets");
        assert_eq!(ask(json!({"category":{"text":"Restau","whole":true}})), Value::Null);
        assert_eq!(ask(json!({"category":{"text":"Restau"}}))["label"], "Restaurants");
        assert_eq!(ask(json!({"suggestions":"apoth"})), json!(["Pharmacies"]));
        assert_eq!(ask(json!({"open":"Apotheke jetzt geöffnet"})), json!({"text":"apotheke","open":true}));
        assert_eq!(ask(json!({"open":"Offen"})), json!({"text":"Offen","open":false}));
        assert_eq!(ask(json!({"near":"Closest Café near me"})), json!({"text":"Café","plain":"cafe","near":true}));
    }

    #[test]
    fn numbers_in_the_street_and_the_town_of_a_filled_address() {
        let address = parse("Bahnhofstrasse 10, 8001 Zürich");
        assert_eq!(address.postcode.as_deref(), Some("8001"));
        assert_eq!(address.house_number.as_deref(), Some("10"));
        assert_eq!(parse("Rue du 1 Mai").house_number, None);
        for n in ["12", "12a", "12 bis", "12quater", "12a-c", "7-9", "2/4/6", "29,31", "3.1"] {
            assert_eq!(fill(&format!("Rue du 31-Décembre {n}"), true, "rue du 3"), "Rue du 31-Décembre ");
        }
        assert_eq!(fill("Rue du 31-Décembre 5", true, "Rue du 31-Décembre 3"), "Rue du 31-Décembre 5 ");
        assert_eq!(ask(json!({"town":"Address · 8001 Zürich"})), "8001 Zürich");
        assert_eq!(
            ask(json!({"street":{"street":"Bahnhofstrasse ","text":"bahnhofstrasse 10 b","place":"8001 Zürich"}})),
            "bahnhofstrasse 10 b 8001 Zürich"
        );
        assert_eq!(
            ask(json!({"street":{"street":"Bahnhofstrasse","text":"Bahnhofstrasse 10 Bern","place":"8001 Zürich"}})),
            "Bahnhofstrasse 10 Bern"
        );
    }

    #[test]
    fn folding_keeps_script_marks_and_fits_whole_names_first() {
        assert_eq!(ask(json!({"words":"  Zürich Straße  नमस्ते  東京 "})), json!(["zurich", "strasse", "नमस्ते", "東京"]));
        assert_eq!(
            ask(json!({"fit":{"text":"bern","names":["Bern","Thun, Bern","Bern West","HB Bern","Basel"]}})),
            json!([0, 0, 1, 2, 3])
        );
        assert_eq!(
            ask(json!({"index":{"label":"Cafés","words":["Café"]}})),
            json!({"label":"cafes","words":["cafe"],"stems":["cafe","cafe"]})
        );
    }
}
