//! Geo URIs, map links and text. No URL is opened while reading a pin or search.
use super::{address, bounded, decode, Fields, MAX_FIELD, MAX_QUERY};
use regex::{Captures, Regex};
use serde::Serialize;
use std::sync::LazyLock;

#[derive(Serialize)]
pub(super) struct Place {
    /// GeoJSON order, as used by the map.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub at: Option<[f64; 2]>,
    #[serde(skip_serializing_if = "Option::is_none")]
    name: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    q: Option<String>,
}

impl Place {
    fn pin(at: [f64; 2], name: Option<String>) -> Self {
        Self { at: Some(at), name, q: None }
    }

    fn query(q: String, name: Option<String>) -> Self {
        Self { name: name.filter(|n| n != &q), q: Some(q), at: None }
    }
}

static CONTROL: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"[\x00-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f\u202a-\u202e\u2066-\u2069\ufeff]").unwrap());
static UNSAFE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^(?:[a-z][a-z0-9+.-]*://|(?:intent|android-app|android\.resource|javascript|data|file|content|mailto|tel|sms|market|blob|about):)").unwrap()
});
static LABEL: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r"(?i)^(?:(?:my |current |live |shared )?location|dropped pin|pin|(?:mein )?standort|",
        r"ort|adresse|address|position|lieu|emplacement|posizione|indirizzo|luogo|coordinates|",
        r"koordinaten|treffpunkt|meeting point|here|hier|map|karte|link)\s*(?::\s*|$)"
    ))
    .unwrap()
});
static COUNTRY: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)(?:^|,)\s*(?:Switzerland|Schweiz|Suisse|Svizzera|Svizra|CH)\s*$").unwrap());
static LINKS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?i)https?://\S+|geo:[^\s?]*(?:\?[^\n]*)?").unwrap());

fn unsupported(s: &str) -> bool {
    UNSAFE.is_match(s)
        && !s.get(..7).is_some_and(|x| x.eq_ignore_ascii_case("http://"))
        && !s.get(..8).is_some_and(|x| x.eq_ignore_ascii_case("https://"))
}

impl Fields {
    pub(super) fn clean(self) -> Self {
        fn field(s: String) -> String {
            CONTROL
                .replace_all(bounded(&s, MAX_FIELD), " ")
                .split(['\r', '\n'])
                .filter(|line| {
                    let line = line.trim_start();
                    !unsupported(line) && !unsupported(&LABEL.replace(line, ""))
                })
                .collect::<Vec<_>>()
                .join("\n")
                .trim()
                .to_owned()
        }
        Self { title: self.title.map(field), text: self.text.map(field), url: self.url.map(field) }
    }
}

pub(super) fn tidy(s: &str) -> String {
    let text = CONTROL.replace_all(s, " ").split_whitespace().collect::<Vec<_>>().join(" ");
    let tail = [' ', ':', ';', ',', '–', '-'];
    let local = COUNTRY.replace(text.trim_end_matches(tail), "");
    bounded(local.trim(), MAX_QUERY).trim_end_matches(tail).to_owned()
}

fn safe_text(s: &str) -> Option<String> {
    let s = s.trim();
    if UNSAFE.is_match(s) || LINKS.is_match(s) {
        return None;
    }
    let text = tidy(s);
    (!text.is_empty() && !UNSAFE.is_match(&text)).then_some(text)
}

fn point(lat: f64, lon: f64) -> Option<[f64; 2]> {
    (lat.abs() <= 90. && lon.abs() <= 180. && (lat != 0. || lon != 0.)).then_some([lon, lat])
}

fn coords(m: &Captures) -> Option<[f64; 2]> {
    point(m[1].parse().ok()?, m[2].parse().ok()?)
}

const NUM: &str = r"(-?[0-9]{1,3}(?:\.[0-9]+)?)";
const DEC: &str = r"(-?[0-9]{1,3}\.[0-9]+)";
const END: &str = r"(?:\s*(?:$|[,&#/;?(]))";

fn geo(all: &str, label: Option<&String>) -> Option<Place> {
    static GEO: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(&format!(r"(?i)geo:{NUM},{NUM}[^?\s]*(?:\?([^\n]*))?")).unwrap());
    static PIN: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(&format!(r"^{NUM}\s*,\s*{NUM}\s*(?:\((.*)\))?$")).unwrap());
    let geo = GEO.captures(all)?;
    let query = geo
        .get(3)
        .and_then(|m| m.as_str().split('&').find_map(|kv| kv.strip_prefix("q=")))
        .map(decode)
        .unwrap_or_default();
    if let Some(pin) = PIN.captures(query.trim()) {
        if let Some(at) = coords(&pin) {
            return Some(Place::pin(at, pin.get(3).and_then(|m| safe_text(m.as_str())).or_else(|| label.cloned())));
        }
    }
    let text = safe_text(&query);
    match coords(&geo) {
        Some(at) => Some(Place::pin(at, text.or_else(|| label.cloned()))),
        None => Some(Place::query(text?, None)),
    }
}

fn map(raw: &str) -> Option<([f64; 2], Option<String>)> {
    static PINS: LazyLock<[Regex; 4]> = LazyLock::new(|| {
        let query = r"(?i)[?&](?:q|ll|query|destination|daddr|center|coordinate|pin)=(?:loc:\s*)?";
        [
            format!(r"!3d{DEC}!4d{DEC}(?:$|[^0-9.])"),
            format!(r"{query}{DEC}(?:\s*,\s*|\s+){DEC}{END}"),
            format!(r"(?i)[?&]m?lat={DEC}&m?(?:lon|lng)={DEC}{END}"),
            format!(r"(?i)#map=[0-9]{{1,2}}(?:\.[0-9]+)?/{DEC}/{DEC}{END}"),
        ]
        .map(|s| Regex::new(&s).unwrap())
    });
    static VIEW: LazyLock<Regex> = LazyLock::new(|| Regex::new(&format!(r"@{DEC},\s*{DEC}{END}")).unwrap());
    static NAMES: LazyLock<[Regex; 3]> = LazyLock::new(|| {
        [r"(?i)[?&]name=([^&#\s]+)", r"(?i)/maps/place/([^/@?#\s]+)", r"(?i)[?&](?:q|query)=([^&#\s]+)"]
            .map(|s| Regex::new(s).unwrap())
    });
    static NUMBER: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[0-9]\.[0-9]").unwrap());
    let raw = raw.trim_end_matches(['.', ',', ';', ':', '!', '?', '"', '\'']);
    let link = decode(raw);
    let at = PINS.iter().find_map(|p| coords(&p.captures(&link)?)).or_else(|| {
        if link.to_ascii_lowercase().contains("/maps/search/") {
            return None;
        }
        coords(&VIEW.captures(&link)?)
    })?;
    let name = NAMES.iter().find_map(|p| {
        safe_text(&decode(&p.captures(raw)?[1])).filter(|s| s.chars().any(char::is_alphabetic) && !NUMBER.is_match(s))
    });
    Some((at, name))
}

static DMS: LazyLock<Regex> = LazyLock::new(|| {
    let part = r#"\s*([0-9]{1,2})['′’‘]\s*([0-9]{1,2}(?:\.[0-9]+)?)(?:["″”“]|['’]{2})?\s*"#;
    Regex::new(&format!(r"(?i)([0-9]{{1,2}})°{part}([NS])[\s,]+([0-9]{{1,3}})°{part}([EW])")).unwrap()
});

fn degrees(d: &Captures, i: usize) -> Option<f64> {
    let a = d[i].parse::<f64>().ok()?;
    let m = d[i + 1].parse::<f64>().ok()?;
    let s = d[i + 2].parse::<f64>().ok()?;
    let sign = if matches!(&d[i + 3], "S" | "s" | "W" | "w") { -1. } else { 1. };
    (m < 60. && s < 60.).then_some(sign * (a + m / 60. + s / 3600.))
}

fn prose(all: &str) -> Option<[f64; 2]> {
    static PAIR: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?:^|[^0-9.])(-?[0-9]{1,2}\.[0-9]{3,})\s*[,;]\s*(-?[0-9]{1,3}\.[0-9]{3,})(?:$|[^0-9.])").unwrap()
    });
    if let Some(at) = PAIR.captures(&LINKS.replace_all(all, " ")).and_then(|m| coords(&m)) {
        return Some(at);
    }
    let d = DMS.captures(all)?;
    point(degrees(&d, 1)?, degrees(&d, 5)?)
}

fn link_query(text: &str) -> Option<String> {
    static QUERY: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)[?&](?:q|query|destination|daddr|address)=([^&#\s]+)|/maps/search/([^/@?#\s]+)").unwrap()
    });
    LINKS.find_iter(text).find_map(|m| {
        if m.as_str().get(..4)?.eq_ignore_ascii_case("geo:") {
            return None;
        }
        let c = QUERY.captures(m.as_str())?;
        safe_text(&decode(c.get(1).or_else(|| c.get(2))?.as_str()))
    })
}

pub(super) fn read(fields: &Fields) -> Option<Place> {
    let text = fields.text.as_deref().unwrap_or_default();
    let url = fields.url.as_deref().unwrap_or_default();
    let title = fields.title.as_deref().unwrap_or_default();
    let all = [text, url, title].join("\n");
    let lines = LINKS
        .replace_all(&format!("{text}\n{title}"), " ")
        .lines()
        .map(|s| LABEL.replace(&tidy(s), "").into_owned())
        .filter(|s| s.chars().any(char::is_alphabetic) && !DMS.is_match(s) && !unsupported(s))
        .collect::<Vec<_>>();
    let (address, name) = address::find(&lines);
    let label = name.as_ref().or(address.as_ref());
    if let Some(p) = geo(&all, label) {
        return Some(p);
    }
    if let Some((at, map_name)) = LINKS.find_iter(&all).find_map(|m| map(m.as_str())) {
        return Some(Place::pin(at, name.or(map_name).or(address)));
    }
    if let Some(at) = prose(&all) {
        return Some(Place::pin(at, label.cloned()));
    }
    if let Some(q) = address.or_else(|| link_query(url)).or_else(|| link_query(&all)) {
        return Some(Place::query(q, name));
    }
    Some(Place::query(name?, None))
}
