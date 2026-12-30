//! Read outside links and shared text locally. A host supplies its published addresses,
//! never a redirect or an address taken from the incoming message.
use crate::json;
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::LazyLock;

mod address;
mod place;
#[cfg(test)]
mod tests;

const MAX_FIELD: usize = 4_000;
const MAX_QUERY: usize = 120;
const MAX_PAGE: usize = MAX_FIELD * 9 * 3 + 256;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Link(Url),
    Hash {
        hash: String,
        #[serde(default)]
        search: String,
        #[serde(default)]
        asset: bool,
    },
    Fragment(Url),
    Preview {
        url: String,
        server: String,
    },
    Embedded {
        text: String,
        site: String,
        server: String,
    },
    Fields {
        hash: String,
        search: String,
    },
    WithoutShare(String),
    Place(Fields),
    Position {
        hash: String,
        home: bool,
        work: bool,
    },
    Resolve {
        fields: Fields,
        expanded: Option<String>,
        site: String,
        server: String,
    },
    ShortMap(String),
    Decode(String),
    Label(String),
}

impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Link(url) => json(url.read()),
            Self::Hash { hash, search, asset } => json(link(hash.strip_prefix('#').unwrap_or(&hash), &search, asset)),
            Self::Fragment(url) => json(url.fragment()),
            Self::Preview { url, server } => json(preview(&url, &server)),
            Self::Embedded { text, site, server } => json(embedded(&text, &site, &server)),
            Self::Fields { hash, search } => json(fields(hash.strip_prefix('#').unwrap_or(&hash), &search)),
            Self::WithoutShare(search) => json(without_share(&search)),
            Self::Place(fields) => json(place::read(&fields.clean())),
            Self::Position { hash, home, work } => {
                json(match link(hash.strip_prefix('#').unwrap_or(&hash), "", false) {
                    Some(Link::Home) => home,
                    Some(Link::Work) => work,
                    Some(Link::Departures | Link::Recent { .. } | Link::Saved { .. }) => true,
                    _ => false,
                })
            }
            Self::Resolve { fields, site, server, expanded } => resolve(fields.clean(), &site, &server, expanded),
            Self::ShortMap(text) => json(short_map(&text)),
            Self::Decode(s) => json(decode(&s)),
            Self::Label(s) => json(place::tidy(&s)),
        }
    }
}

#[derive(Default, Deserialize, Serialize)]
pub struct Fields {
    title: Option<String>,
    text: Option<String>,
    url: Option<String>,
}

#[derive(Deserialize)]
pub struct Url {
    url: String,
    site: String,
    server: String,
    #[serde(default)]
    custom: bool,
    #[serde(default)]
    asset: bool,
}

#[derive(Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
enum Link {
    Home,
    Work,
    Departures,
    Board {
        id: String,
    },
    Recent {
        id: String,
    },
    Saved {
        id: String,
    },
    SavedJourney {
        id: String,
    },
    Search {
        id: String,
    },
    Share {
        fields: Fields,
    },
    Journey {
        id: String,
    },
    Hikes,
    Hike {
        id: String,
    },
    Event {
        id: String,
    },
    SkiDay {
        id: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        day: Option<String>,
    },
    Settings {
        id: &'static str,
    },
}

fn bounded(s: &str, limit: usize) -> &str {
    &s[..s.char_indices().nth(limit).map_or(s.len(), |(i, _)| i)]
}

// Decode each adjacent run of escaped bytes independently. For free text an invalid
// run stays visible. IDs require valid UTF-8 and complete escapes.
fn unescape(s: &str, form: bool, strict: bool) -> Option<String> {
    let mut out = String::with_capacity(s.len());
    let mut rest = s;
    let mut bytes = Vec::new();
    while let Some(i) = rest.find(['%', '+']) {
        out.push_str(&rest[..i]);
        rest = &rest[i..];
        if rest.starts_with('+') {
            out.push(if form { ' ' } else { '+' });
            rest = &rest[1..];
            continue;
        }
        let start = rest;
        bytes.clear();
        while rest.starts_with('%') {
            let Some(hex) = rest.get(1..3).filter(|s| s.bytes().all(|b| b.is_ascii_hexdigit())) else { break };
            bytes.push(u8::from_str_radix(hex, 16).ok()?);
            rest = &rest[3..];
        }
        if bytes.is_empty() {
            if strict {
                return None;
            }
            out.push('%');
            rest = &rest[1..];
        } else {
            match std::str::from_utf8(&bytes) {
                Ok(text) => out.push_str(text),
                Err(_) if strict => return None,
                Err(_) => out.push_str(&start[..start.len() - rest.len()]),
            }
        }
    }
    out.push_str(rest);
    Some(out)
}

fn decode(s: &str) -> String {
    unescape(s, true, false).unwrap_or_default()
}

fn pairs(raw: &str) -> impl Iterator<Item = (String, String)> + '_ {
    bounded(raw, MAX_PAGE).split('&').filter(|x| !x.is_empty()).map(|pair| {
        let (k, v) = pair.split_once('=').unwrap_or((pair, ""));
        (decode(k), decode(v))
    })
}

fn fields(hash: &str, search: &str) -> Option<Fields> {
    let direct = hash == "go=share" || hash.starts_with("go=share&");
    let raw = if direct { hash } else { search.strip_prefix('?').unwrap_or(search) };
    let mut out = Fields::default();
    let mut found = direct;
    for (key, value) in pairs(raw) {
        let field = match key.as_str() {
            "title" => &mut out.title,
            "text" => &mut out.text,
            "url" => &mut out.url,
            _ => continue,
        };
        found = true;
        field.get_or_insert_with(|| bounded(&value, MAX_FIELD).to_owned());
    }
    found.then_some(out)
}

fn without_share(search: &str) -> String {
    if search.len() > MAX_PAGE {
        return String::new();
    }
    let mut kept = form_urlencoded::Serializer::new(String::new());
    let mut consumed = false;
    for (k, v) in pairs(search.strip_prefix('?').unwrap_or(search)) {
        if matches!(k.as_str(), "text" | "url" | "title") {
            consumed = true;
        } else {
            kept.append_pair(&k, &v);
        }
    }
    if !consumed {
        return search.to_owned();
    }
    let kept = kept.finish();
    if kept.is_empty() {
        kept
    } else {
        format!("?{kept}")
    }
}

fn key(s: &str) -> bool {
    s.len() >= 6 && s.bytes().all(|b| b.is_ascii_alphanumeric())
}

fn preview<'a>(url: &'a str, server: &str) -> Option<&'a str> {
    if url.len() > MAX_PAGE || server.is_empty() {
        return None;
    }
    let path = url.strip_prefix(server)?.strip_prefix("/j/")?;
    let (path, hash) = path.split_once('#').unwrap_or((path, ""));
    let id = path.split('?').next()?;
    if !key(id) {
        return None;
    }
    if hash.is_empty() {
        Some(id)
    } else {
        key(hash).then_some(hash)
    }
}

/// Compare raw authorities and paths before any decoding. User info, escaped hosts,
/// nonstandard ports and normalized paths must never gain access to app actions.
fn published(base: &str, site: &str) -> bool {
    let Some((scheme, rest)) = base.split_once("://") else { return false };
    let Some((host, path)) = site.strip_prefix("https://").and_then(|s| s.split_once('/')) else { return false };
    let (authority, given) = rest.split_once('/').unwrap_or((rest, ""));
    let path = path.trim_end_matches('/');
    scheme.eq_ignore_ascii_case("https")
        && authority.strip_suffix(":443").unwrap_or(authority).eq_ignore_ascii_case(host)
        && given.strip_prefix(path).is_some_and(|tail| matches!(tail, "" | "/" | "/index.html"))
}

impl Url {
    fn parts(&self) -> Option<(&str, &str)> {
        let raw = self.url.as_str();
        if raw.len() > MAX_PAGE || raw.chars().any(|c| c.is_whitespace() || c.is_control() || c == '\\') {
            return None;
        }
        let (page, hash) = raw.split_once('#').unwrap_or((raw, ""));
        let (base, search) = page.split_once('?').unwrap_or((page, ""));
        let custom = self.custom && base.split_once(':').is_some_and(|(s, _)| s.eq_ignore_ascii_case("santiago"));
        (custom || published(base, &self.site)).then_some((hash, search))
    }

    fn fragment(&self) -> Option<&str> {
        preview(&self.url, &self.server).or_else(|| self.parts().map(|p| p.0))
    }

    fn read(&self) -> Option<Link> {
        if self.url.get(..4).is_some_and(|s| s.eq_ignore_ascii_case("geo:")) {
            return Some(Link::Share {
                fields: Fields { text: Some(bounded(&self.url, MAX_FIELD).to_owned()), ..Fields::default() },
            });
        }
        if let Some(id) = preview(&self.url, &self.server) {
            return Some(Link::Journey { id: id.to_owned() });
        }
        let (hash, search) = self.parts()?;
        link(hash, search, self.asset)
    }
}

fn tokens(text: &str) -> impl Iterator<Item = &str> {
    static TOKEN: LazyLock<Regex> = LazyLock::new(|| Regex::new(r#"(?i)https?://[^\s<>"]+"#).unwrap());
    TOKEN
        .find_iter(bounded(text, MAX_FIELD))
        .map(|token| token.as_str().trim_end_matches(['.', ',', ';', ':', '!', '?', ')', '\'', '"', ']']))
}

/// A shortener may see its own URL only. The HTTP adapter rechecks each URI
/// against the network client's interpretation before following a redirect.
fn short_map(text: &str) -> Option<&str> {
    static SHORT: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"^(?i:https://)(?:(?i:maps\.app\.goo\.gl)(?::443)?/|(?i:goo\.gl)(?::443)?/maps/)",
            r"[A-Za-z0-9_-]+/?(?:[?#].*)?$"
        ))
        .unwrap()
    });
    tokens(text).find(|token| SHORT.is_match(token))
}

fn resolve(mut outer: Fields, site: &str, server: &str, expanded: Option<String>) -> Value {
    let mut inner = None;
    for field in [&outer.text, &outer.url].into_iter().flatten() {
        match embedded(field, site, server) {
            Some(Link::Journey { .. }) => return Value::Null,
            Some(Link::Share { fields }) if inner.is_none() => inner = Some(fields.clean()),
            _ => (),
        }
    }
    // Never resolve short links inside another share target.
    let parsed = place::read(inner.as_ref().unwrap_or(&outer));
    let expand = outer
        .text
        .as_deref()
        .filter(|_| inner.is_none() && parsed.as_ref().is_none_or(|p| p.at.is_none()))
        .and_then(short_map);
    let Some(url) = expanded.filter(|_| expand.is_some()) else {
        return resolution(parsed, expand);
    };
    // Give a resolved pin priority even when the message fills the field.
    outer.text = Some(format!("{url}\n{}", outer.text.unwrap_or_default()));
    resolution(place::read(&outer.clean()).or(parsed), None)
}

fn resolution(place: Option<place::Place>, expand: Option<&str>) -> Value {
    let inside =
        place.as_ref().and_then(|p| p.at).is_none_or(|[lon, lat]| lat > 45.7 && lat < 47.9 && lon > 5.8 && lon < 10.6);
    serde_json::json!({"place": place, "expand": expand, "inside": inside})
}

fn embedded(text: &str, site: &str, server: &str) -> Option<Link> {
    let mut share = None;
    for url in tokens(text) {
        let target = Url { url: url.into(), site: site.into(), server: server.into(), custom: false, asset: true };
        match target.read() {
            journey @ Some(Link::Journey { .. }) => return journey,
            place @ Some(Link::Share { .. }) if share.is_none() => share = place,
            _ => (),
        }
    }
    share
}

fn shortcut(hash: &str) -> Option<Link> {
    let (action, parameter) = hash.split_once('&').unwrap_or((hash, ""));
    match hash {
        "home" => return Some(Link::Home),
        "work" => return Some(Link::Work),
        "departures" => return Some(Link::Departures),
        "search" => return Some(Link::Search { id: String::new() }),
        _ => (),
    }
    if action == "search" {
        let q = unescape(parameter.strip_prefix("q=")?, true, true)?;
        return Some(Link::Search { id: bounded(q.trim(), MAX_QUERY).to_owned() });
    }
    let id = parameter.strip_prefix("id=")?.to_owned();
    let local = !id.is_empty() && id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit());
    match action {
        "board" if id.len() == 7 && id.bytes().all(|b| b.is_ascii_digit()) => Some(Link::Board { id }),
        "recent" if local && id.len() <= 16 => Some(Link::Recent { id }),
        "saved" if local && id.len() <= 40 => Some(Link::Saved { id }),
        "journey" if (1..=40).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-') => {
            Some(Link::SavedJourney { id })
        }
        _ => None,
    }
}

fn page_id(raw: &str) -> Option<String> {
    let id = unescape(raw, false, true)?;
    (!id.is_empty() && id.chars().count() <= 200 && !id.chars().any(char::is_control)).then_some(id)
}

fn safe_id(id: &str) -> bool {
    id.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

fn link(hash: &str, search: &str, asset: bool) -> Option<Link> {
    if hash.len() > MAX_PAGE {
        return None;
    }
    if let Some(action) = hash.strip_prefix("go=") {
        if action != "share" && !action.starts_with("share&") {
            return shortcut(action);
        }
    }
    if hash == "settings" || hash.starts_with("settings/") {
        let id = match hash {
            "settings/language" => "language",
            "settings/addons" => "addons",
            "settings/privacy" if !asset => "privacy",
            "settings" => "first",
            _ if asset => return None,
            _ => "first",
        };
        return Some(Link::Settings { id });
    }
    if hash == "hikes" {
        return Some(Link::Hikes);
    }
    if asset && hash.len() > 360 && ["event/", "hike/", "skiday/"].iter().any(|p| hash.starts_with(p)) {
        return None;
    }
    // Some clients use the id as an asset key. Only admit the exact local file naming conventions there.
    if let Some(raw) = hash.strip_prefix("event/") {
        let id = page_id(raw)?;
        if asset && (id.len() > 100 || !id.as_bytes()[0].is_ascii_alphanumeric() || !safe_id(&id)) {
            return None;
        }
        return Some(Link::Event { id });
    }
    if let Some(raw) = hash.strip_prefix("hike/") {
        let id = page_id(raw)?;
        if asset {
            let suffix = id.strip_prefix("s:").or_else(|| id.strip_prefix("g:"))?;
            if !(1..=80).contains(&suffix.len()) || !safe_id(suffix) {
                return None;
            }
        }
        return Some(Link::Hike { id });
    }
    if let Some(raw) = hash.strip_prefix("skiday/") {
        let mut parts = raw.split('/');
        let id = page_id(parts.next()?)?;
        if asset
            && (id.len() > 150
                || !id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || matches!(b, b'-' | b'_')))
        {
            return None;
        }
        let day = parts.next();
        if let Some(d) = day {
            if parts.next().is_some()
                || d.len() != 10
                || d.as_bytes()[4] != b'-'
                || d.as_bytes()[7] != b'-'
                || chrono::NaiveDate::parse_from_str(d, "%Y-%m-%d").is_err()
            {
                return None;
            }
        }
        return Some(Link::SkiDay { id, day: day.map(str::to_owned) });
    }
    if hash.starts_with("r=") || key(hash) {
        return Some(Link::Journey { id: hash.into() });
    }
    fields(hash, search).map(|fields| Link::Share { fields })
}
