//! The official line colours table, including direction-specific entries and operator aliases.
use super::*;
use std::{collections::HashMap, sync::LazyLock};

type Table = HashMap<String, HashMap<String, String>>;
static COLORS: LazyLock<Table> =
    LazyLock::new(|| serde_json::from_str(include_str!("line-colors.json")).expect("line colours"));
const VBZ: &str = "verkehrsbetriebe zürich";
const VBZ_INFO: &str = "verkehrsbetriebe zürich info+";
const VBG: &str = "verkehrsbetriebe glattal";

const WHITE: u32 = 0xffffff;
const INK: u32 = 0x14161a;
const NIGHT: u32 = 0x16191e;
const LIGHT: u32 = 0xf2f3f5;

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Paint {
    #[serde(flatten)]
    pub line: Line,
    pub refs: Option<Vec<String>>,
    pub kind: String,
    pub to: String,
    pub bg: Option<u32>,
    pub text: Option<u32>,
    /// An explicit operator table, e.g. when checking a proposed livery.
    pub table: Option<Table>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Debug)]
#[serde(rename_all = "camelCase")]
pub struct Palette {
    pub bg: u32,
    pub fg: u32,
    pub line: u32,
    pub dark_line: u32,
    pub edge: Option<u32>,
    pub dark_edge: Option<u32>,
}
fn channels(c: u32) -> [f64; 3] {
    [16, 8, 0].map(|s| f64::from((c >> s) & 255u32))
}
pub fn contrast(a: u32, b: u32) -> f64 {
    let light = |c| {
        let [r, g, b] =
            channels(c)
                .map(|v| v / 255.)
                .map(|v| if v <= 0.03928 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) });
        0.2126 * r + 0.7152 * g + 0.0722 * b + 0.05
    };
    let (a, b) = (light(a), light(b));
    a.max(b) / a.min(b)
}
fn mix(a: u32, b: u32, t: f64) -> u32 {
    channels(a).into_iter().zip(channels(b)).fold(0, |n, (a, b)| n << 8 | (a + (b - a) * t).round() as u32)
}
fn on_ground(c: u32, fg: u32, ground: u32, to: u32, enough: f64, target: f64) -> u32 {
    if contrast(c, ground) >= enough {
        return c;
    }
    let [r, g, b] = channels(c);
    if r.max(g).max(b) - r.min(g).min(b) < 30. {
        return if contrast(fg, ground) >= 3. { fg } else { to };
    }
    (1..10).map(|i| mix(c, to, f64::from(i) / 10.)).find(|v| contrast(*v, ground) >= target).unwrap_or(to)
}
fn ground(dark: bool) -> u32 {
    if dark {
        0x333333
    } else {
        WHITE
    }
}
/// A line's colour where it has to stand out: the outline of a badge with more contrast.
pub fn outline(color: u32, fg: u32, dark: bool) -> u32 {
    on_ground(color, fg, ground(dark), if dark { LIGHT } else { INK }, 3., 3.)
}
/// Round a badge that would not stand out by itself; nothing: it does.
pub fn strong_edge(bg: u32, color: u32, fg: u32, dark: bool) -> Option<u32> {
    (contrast(bg, ground(dark)) < 3.).then(|| outline(color, fg, dark))
}
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Debug)]
pub struct RouteEdges {
    pub light: Option<u32>,
    pub dark: Option<u32>,
}

/// The subtle map style only outlines lines that disappear into the ground.
pub(super) fn route(color: u32, subtle: bool) -> RouteEdges {
    if subtle {
        RouteEdges {
            light: (contrast(color, WHITE) < 3.).then(|| mix(color, 0, 0.28)),
            dark: (contrast(color, 0x151515) < 2.).then(|| mix(color, WHITE, 1.45 - 1.)),
        }
    } else {
        RouteEdges {
            light: Some(if contrast(color, WHITE) >= 3. { WHITE } else { 0x151c26 }),
            dark: Some(if contrast(color, 0x10151e) >= 3. { 0x10151e } else { 0xf5f7fc }),
        }
    }
}

/// Round a badge on the map: paper, or its text's colour where the badge is as light.
pub fn rim(bg: u32, fg: u32, extra: bool, dark: bool) -> u32 {
    let plain = if dark { 0x0b0d10 } else { WHITE };
    if extra {
        0xffd34b
    } else if contrast(bg, plain) < 1.25 {
        fg
    } else {
        plain
    }
}

pub fn colors(bg: u32, text: Option<u32>) -> Palette {
    let fg = text.into_iter().chain([WHITE, INK]).find(|v| contrast(bg, *v) >= 4.5).unwrap_or(0);
    Palette {
        bg,
        fg,
        line: on_ground(bg, fg, WHITE, INK, 1.25, 1.45),
        dark_line: on_ground(bg, fg, NIGHT, LIGHT, 2., 2.6),
        edge: (contrast(bg, WHITE) < 1.25).then(|| mix(bg, fg, 0.45)),
        dark_edge: (contrast(bg, NIGHT) < 1.6).then(|| mix(bg, fg, 0.45)),
    }
}
fn hex(s: &str) -> Option<u32> {
    (s.len() == 6).then(|| u32::from_str_radix(s, 16).ok()).flatten()
}
impl Paint {
    pub fn resolve(&self) -> Palette {
        if let Some(bg) = self.bg {
            return colors(bg, self.text);
        }
        let table = self.table.as_ref().unwrap_or(&COLORS);
        let op = self.line.operator.trim().to_lowercase();
        let of = |op: &str, key: &str| table.get(op)?.get(key).map(String::as_str);
        let shown = self.line.show();
        let cat = shown.category.as_str();
        let numbered = shown.number.chars().any(char::is_alphanumeric);
        let refs;
        let keys: &[String] = if let Some(refs) = &self.refs {
            refs.as_slice()
        } else if !long(cat) && numbered {
            refs = [format!("{cat}{}", shown.number), shown.number.clone()];
            &refs
        } else {
            &[]
        };
        let zurich = || {
            if ![VBZ, VBZ_INFO, VBG].contains(&op.as_str()) {
                return None;
            }
            let r = reference(keys.first()?);
            let raw = r.strip_prefix("TRAM").or_else(|| r.strip_prefix('T')).or_else(|| r.strip_prefix('M'))?;
            if raw.is_empty() || !raw.bytes().all(|c| c.is_ascii_digit()) {
                return None;
            }
            let n = unpad(raw);
            let current = if n == "12" { VBG } else { VBZ };
            match () {
                _ if n == "6" && op != VBG => Some("D89D3E"),
                _ if op == current => of(VBZ_INFO, n),
                _ if op == VBZ_INFO => of(current, n),
                _ => None,
            }
        };
        let entry = zurich().or_else(|| keys.iter().find_map(|r| of(&op, &reference(r))));
        let selected = entry
            .and_then(|value| {
                if !value.contains('@') {
                    return Some(value);
                }
                value
                    .split('|')
                    .filter_map(|row| row.split_once('@'))
                    .find(|(_, places)| {
                        places.split(';').any(|place| !place.is_empty() && self.to.split(" | ").any(|end| end == place))
                    })
                    .map(|(color, _)| color)
            })
            .or_else(|| of(&op, "*"));
        if let Some(raw) = selected {
            let mut parts = raw.split_whitespace();
            if let Some(bg) = parts.next().and_then(hex) {
                return colors(bg, parts.next().and_then(hex));
            }
        }
        match self.kind.as_str() {
            "calm" => {
                Palette { bg: 0x176b87, fg: WHITE, line: 0x176b87, dark_line: 0x65b5ce, edge: None, dark_edge: None }
            }
            "sbb" => colors(0xeb0000, None),
            "" if long(cat) || regional(cat) || (shown.mode == LineMode::Train && !numbered) => colors(0xeb0000, None),
            _ => colors(0x5b6370, None),
        }
    }
}
