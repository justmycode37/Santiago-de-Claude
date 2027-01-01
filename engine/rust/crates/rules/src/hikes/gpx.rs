//! GPX files, 1.0 and 1.1. Read by hand in one pass, not as XML: files from watches and planners are cut off, use prefixes they never declare or name an
//! encoding they are not in, and each of those would lose the hike.
use super::trail::{km, sound_height, Point, Trail};
use crate::sports::area::is_place;
use crate::sports::wire::Ll;
use regex::{Captures, Regex};
use std::borrow::Cow;
use std::sync::LazyLock;

/// How much longer escaping may make a file; after that, what is to be escaped becomes a space (no name is that long).
const MAX_ESCAPED: usize = 1_000_000;
/// A name is looked for in so much of the file after its element begins.
const NAME_BYTES: usize = 20_000;

pub(super) struct Gpx {
    pub name: String,
    pub trail: Trail,
}

fn re(text: &str) -> Regex {
    Regex::new(text).expect("a fixed pattern")
}
static MARKUP: LazyLock<Regex> = LazyLock::new(|| re(r"(?s)<!--.*?(?:-->|$)|<!\[CDATA\[(.*?)(?:\]\]>|$)"));
static TAG: LazyLock<Regex> = LazyLock::new(|| {
    re(r"<(/?)(?:[A-Za-z0-9_.-]+:)?(gpx|metadata|wpt|trkseg|trkpt|trk|rtept|rte|ele)((?:[\s/][^<>]*)?)>")
});
static LAT: LazyLock<Regex> = LazyLock::new(|| re(r#"\slat\s*=\s*["']\s*([-+0-9.eE]+)\s*["']"#));
static LON: LazyLock<Regex> = LazyLock::new(|| re(r#"\slon\s*=\s*["']\s*([-+0-9.eE]+)\s*["']"#));
/// What has names of its own. An element that never ends stays.
static OTHERS: LazyLock<Regex> = LazyLock::new(|| {
    let p = "(?:[A-Za-z0-9_.-]+:)?";
    let one = |tag: &str| format!(r"<{p}{tag}(?:\s[^<>]*)?/>|<{p}{tag}(?:\s[^<>]*)?>.*?</{p}{tag}\s*>");
    re(&format!("(?s){}", ["author", "link", "extensions", "copyright"].map(one).join("|")))
});
static NAME: LazyLock<Regex> = LazyLock::new(|| {
    re(r"(?s)<(?:[A-Za-z0-9_.-]+:)?name(?:[\s/][^<>]*)?>(.*?)</(?:[A-Za-z0-9_.-]+:)?name\s*>")
});
static ENTITY: LazyLock<Regex> = LazyLock::new(|| re(r"&(?:#[xX]([0-9a-fA-F]+)|#([0-9]+)|(amp|lt|gt|quot|apos));"));

/// UTF-16 by its mark, else UTF-8 if it is that, whatever the file says; else Windows-1252, which holds Latin-1.
pub(super) fn decode(bytes: &[u8]) -> String {
    let wide = |b: &[u8], of: fn([u8; 2]) -> u16| {
        String::from_utf16_lossy(&b.chunks_exact(2).map(|x| of([x[0], x[1]])).collect::<Vec<_>>())
    };
    match bytes {
        [0xff, 0xfe, rest @ ..] => return wide(rest, u16::from_le_bytes),
        [0xfe, 0xff, rest @ ..] => return wide(rest, u16::from_be_bytes),
        _ => {}
    }
    if let Ok(s) = std::str::from_utf8(bytes) {
        return s.trim_start_matches('\u{feff}').into();
    }
    const HIGH: [char; 32] = [
        '€', '\u{81}', '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', '\u{8d}', 'Ž', '\u{8f}', '\u{90}', '‘',
        '’', '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', '\u{9d}', 'ž', 'Ÿ',
    ];
    bytes.iter().map(|&b| if (0x80..0xa0).contains(&b) { HIGH[usize::from(b) - 0x80] } else { char::from(b) }).collect()
}

/// Without comments, and with CDATA as escaped text.
pub(super) fn cleaned(text: &str) -> Cow<'_, str> {
    let mut escaped = 0;
    MARKUP.replace_all(text, |c: &Captures| {
        let Some(data) = c.get(1) else { return String::new() };
        let mut out = String::with_capacity(data.len());
        for ch in data.as_str().chars() {
            let entity = match ch {
                '&' => "&amp;",
                '<' => "&lt;",
                '>' => "&gt;",
                _ => {
                    out.push(ch);
                    continue;
                }
            };
            out.push_str(if escaped < MAX_ESCAPED { entity } else { " " });
            escaped += entity.len();
        }
        out
    })
}

fn number(s: &str) -> Option<f64> {
    let s = s.trim().replacen(',', ".", 1);
    let is_number = !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit() || b"+-.eE".contains(&b));
    s.parse().ok().filter(|v: &f64| is_number && v.is_finite())
}

/// The points of the tracks, or of the routes.
#[derive(Default)]
struct Reader<'a> {
    trail: Trail,
    /// The attributes of the point that is open, its height, and where the text of the height begins.
    open: Option<&'a str>,
    height: Option<f64>,
    from: Option<usize>,
    /// A new track, segment or route began since the last point, or inside one that has not ended.
    parted: bool,
    inside: bool,
}
impl<'a> Reader<'a> {
    fn add(&mut self, attributes: &str) {
        let of = |r: &Regex| number(r.captures(attributes)?.get(1)?.as_str());
        let (Some(lat), Some(lon)) = (of(&LAT), of(&LON)) else { return };
        let p = Point { ll: Ll([lon, lat]), height: self.height };
        if !is_place(p.ll) || (lat == 0. && lon == 0.) {
            return;
        }
        if let Some(last) = self.trail.points.last().filter(|_| self.parted) {
            self.trail.gap += km(last.ll, p.ll);
            self.trail.starts.push(self.trail.points.len());
        }
        self.parted = false;
        self.trail.points.push(p);
    }
    fn take(&mut self, text: &'a str, tag: &Tag<'a>, point: &str) {
        match tag.name {
            name if name == point && tag.closes => {
                if let Some(attributes) = self.open.take() {
                    self.add(attributes);
                }
                self.inside = false;
            }
            name if name == point => {
                // (one that never ended is no point)
                self.parted |= std::mem::take(&mut self.inside);
                (self.open, self.height, self.from) = (None, None, None);
                if tag.is_empty() {
                    self.add(tag.attributes);
                } else {
                    self.open = Some(tag.attributes);
                }
            }
            "trk" | "trkseg" | "rte" if !tag.closes => {
                if self.open.is_none() {
                    self.parted = true;
                } else {
                    self.inside = true;
                }
            }
            "ele" if self.open.is_some() && self.height.is_none() => {
                if let Some(from) = self.from.filter(|_| tag.closes) {
                    self.height = number(&text[from..tag.start]).and_then(sound_height);
                }
                self.from = (!tag.closes && !tag.is_empty()).then_some(tag.end);
            }
            _ => {}
        }
    }
}

struct Tag<'a> {
    name: &'a str,
    closes: bool,
    attributes: &'a str,
    start: usize,
    end: usize,
}
impl Tag<'_> {
    fn is_empty(&self) -> bool {
        self.attributes.ends_with('/')
    }
}

/// The elements a hike's name may be in, and where the first of each begins and the part with its name ends.
struct Names([(&'static str, Option<usize>, Option<usize>); 4]);
impl Names {
    fn take(&mut self, tag: &Tag) {
        for (of, start, end) in &mut self.0 {
            let Some(from) = *start else {
                if tag.name == *of && !tag.closes {
                    *start = Some(tag.start);
                }
                continue;
            };
            let ends = match *of {
                "trk" => matches!(tag.name, "trkseg" | "trkpt") || (tag.closes && tag.name == "trk"),
                "rte" => tag.name == "rtept" || (tag.closes && tag.name == "rte"),
                _ => tag.name != "ele" && (tag.closes || tag.name != "gpx"),
            };
            if ends && end.is_none() && tag.start > from {
                *end = Some(tag.start);
            }
        }
    }
    fn of(&self, text: &str, name: &str) -> Option<String> {
        let (_, start, end) = self.0.iter().find(|n| n.0 == name)?;
        let from = (*start)?;
        let end = end.unwrap_or(text.len()).min(from + NAME_BYTES);
        let part = String::from_utf8_lossy(&text.as_bytes()[from..end]);
        let own = OTHERS.replace_all(&part, "");
        let name = unescaped(NAME.captures(&own)?.get(1)?.as_str()).trim().to_string();
        (!name.is_empty()).then_some(name)
    }
}

/// The track of a file, or its route without one.
pub(super) fn read(text: &str) -> Option<Gpx> {
    let text = cleaned(text);
    let (mut tracks, mut routes) = (Reader::default(), Reader::default());
    let mut names = Names(["trk", "rte", "metadata", "gpx"].map(|n| (n, None, None)));
    for c in TAG.captures_iter(&text) {
        let (Some(all), Some(name), Some(attributes)) = (c.get(0), c.get(2), c.get(3)) else { continue };
        let tag = Tag {
            name: name.as_str(),
            closes: c.get(1).is_some_and(|s| !s.is_empty()),
            attributes: attributes.as_str(),
            start: all.start(),
            end: all.end(),
        };
        names.take(&tag);
        tracks.take(&text, &tag, "trkpt");
        routes.take(&text, &tag, "rtept");
    }
    let is_track = tracks.trail.points.len() >= 2;
    let trail = if is_track { tracks.trail } else { routes.trail };
    let own = if is_track { "trk" } else { "rte" };
    let name = [own, "metadata", "gpx"].iter().find_map(|n| names.of(&text, n)).unwrap_or_default();
    (trail.points.len() >= 2).then_some(Gpx { name, trail })
}

fn unescaped(s: &str) -> Cow<'_, str> {
    ENTITY.replace_all(s, |c: &Captures| {
        let code = |i: usize, radix: u32| char::from_u32(u32::from_str_radix(c.get(i)?.as_str(), radix).ok()?);
        let known = match c.get(3).map(|m| m.as_str()) {
            Some("amp") => Some('&'),
            Some("lt") => Some('<'),
            Some("gt") => Some('>'),
            Some("quot") => Some('"'),
            Some(_) => Some('\''),
            None => code(1, 16).or_else(|| code(2, 10)),
        };
        known.map_or_else(|| c[0].to_string(), String::from)
    })
}

/// One track with the points kept, and their heights where they have one. Each part is a segment of its own, so that the way between two of them does not
/// count as walked.
pub(super) fn write(name: &str, stretch: &str, trail: &Trail) -> String {
    let title = if stretch.is_empty() { name.into() } else { format!("{name} ({})", stretch.replace(" – ", " - ")) };
    // (control characters have no place in XML, not even escaped)
    let title: String = title.chars().filter(|c| *c >= ' ' && !matches!(c, '\u{fffe}' | '\u{ffff}')).collect();
    let title = title.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;");
    let mut out = format!(
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<gpx version=\"1.1\" creator=\"Santiago\" xmlns=\"http://www.topografix.com/GPX/1/1\">\n<trk><name>{title}</name>\n"
    );
    for part in trail.parts() {
        out.push_str("<trkseg>\n");
        for p in part {
            out.push_str(&format!("<trkpt lat=\"{:.6}\" lon=\"{:.6}\"", p.ll[1], p.ll[0]));
            out.push_str(&p.height.map_or("/>\n".into(), |h| format!("><ele>{h:.1}</ele></trkpt>\n")));
        }
        out.push_str("</trkseg>\n");
    }
    out + "</trk>\n</gpx>\n"
}

/// "Weg 3: Bern/Thun" → "Weg 3 Bern Thun.gpx"
pub(super) fn file_name(name: &str) -> String {
    let words = name.replace(|c: char| c.is_control() || "/\\:?*\"<>|".contains(c), " ");
    let words = words.split_whitespace().collect::<Vec<_>>().join(" ");
    let short: String = words.trim_start_matches('.').chars().take(60).collect();
    format!("{}.gpx", if short.trim().is_empty() { "Hike" } else { short.trim() })
}
