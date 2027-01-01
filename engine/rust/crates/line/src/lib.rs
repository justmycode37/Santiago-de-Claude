//! Line identity, display names and operator liveries for a ride, live vehicle or departure.
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use unicode_normalization::UnicodeNormalization;

mod palette;
pub use palette::{colors, contrast, outline, rim, route, strong_edge, Paint, Palette, RouteEdges};

#[derive(Deserialize, Default)]
#[serde(default)]
pub struct Line {
    pub mode: i32,
    pub category: String,
    pub name: String,
    pub operator: String,
    /// Already-separated number from a saved badge, never strip its prefix again.
    pub number: Option<String>,
    /// Presence selects a departure board, even when no train number is available.
    pub board: Option<String>,
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Debug, Clone, Copy, Eq, PartialEq)]
#[serde(rename_all = "lowercase")]
pub enum LineMode {
    Train,
    Tram,
    Bus,
    Boat,
    Cable,
}
impl LineMode {
    /// As it is written everywhere.
    pub fn name(self) -> &'static str {
        match self {
            Self::Train => "train",
            Self::Tram => "tram",
            Self::Bus => "bus",
            Self::Boat => "boat",
            Self::Cable => "cable",
        }
    }
}

#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Serialize, Debug)]
pub struct Shown {
    pub category: String,
    pub number: String,
    pub name: String,
    pub label: String,
    pub mode: LineMode,
    pub key: String,
}

pub fn unpad(number: &str) -> &str {
    let digits = number.bytes().take_while(u8::is_ascii_digit).count();
    let zeros = number.bytes().take_while(|&v| v == b'0').count();
    &number[zeros.min(digits.saturating_sub(1))..]
}

pub fn reference(text: &str) -> String {
    unpad(&text.split_whitespace().collect::<String>().to_uppercase()).to_string()
}
fn plain(text: &str) -> String {
    text.to_lowercase().nfd().filter(char::is_ascii_alphanumeric).collect()
}

fn long(category: &str) -> bool {
    matches!(
        category,
        "IC" | "ICE" | "ICN" | "EC" | "IR" | "RJ" | "RJX" | "TGV" | "NJ" | "EN" | "PE" | "GEX" | "BEX" | "VAE" | "EXT"
    )
}
fn regional(c: &str) -> bool {
    matches!(c, "RE" | "IRE" | "RB" | "TER")
}

pub fn category_mode(cat: &str) -> LineMode {
    match cat {
        "S" | "SN" | "R" => LineMode::Train,
        "T" | "TRAM" | "M" => LineMode::Tram,
        "BAT" | "FAE" | "BAV" => LineMode::Boat,
        "FUN" | "PB" | "GB" | "SL" | "LB" | "ASC" => LineMode::Cable,
        _ if long(cat) || regional(cat) => LineMode::Train,
        _ => LineMode::Bus,
    }
}

pub fn mode(id: i32) -> Option<LineMode> {
    match id {
        1 | 8 => Some(LineMode::Train),
        2 | 4 => Some(LineMode::Tram),
        3 | 10 => Some(LineMode::Bus),
        5 => Some(LineMode::Boat),
        6 | 7 | 9 => Some(LineMode::Cable),
        _ => None,
    }
}

impl Line {
    /// A network may use the same reference on a bus and a tram, and a nearby
    /// operator may use that reference on a different route.
    pub fn key(&self) -> String {
        format!("{}|{}|{}|{}", self.mode, plain(&self.category), plain(&self.name), self.operator)
    }

    pub fn show(&self) -> Shown {
        let own = self.category.trim().to_uppercase();
        let says = category_mode(&own);
        let mode = if self.mode == 0 { says } else { mode(self.mode).unwrap_or(LineMode::Bus) };
        let category = if says == mode {
            own.as_str()
        } else {
            match mode {
                LineMode::Train => "R",
                LineMode::Tram => "T",
                LineMode::Boat => "BAT",
                LineMode::Cable => "FUN",
                _ => "B",
            }
        };
        let road = matches!(self.mode, 2 | 3 | 10);
        let raw = self.name.trim();
        let number = self.number.as_deref().map(str::trim).unwrap_or_else(|| {
            // Preserve the full road reference on departure boards, e.g. B20.
            if road && self.board.is_some() {
                return raw;
            }
            let rest =
                if category == own && raw.get(..own.len()).is_some_and(|prefix| prefix.eq_ignore_ascii_case(&own)) {
                    raw[own.len()..].trim()
                } else {
                    raw
                };
            if rest.is_empty() && !road {
                self.board.as_deref().unwrap_or_default().trim()
            } else {
                rest
            }
        });
        let n = unpad(number);
        let label = match category {
            _ if !number.chars().any(char::is_alphanumeric) || category.eq_ignore_ascii_case(number) => {
                category.to_owned()
            }
            "" | "T" | "TRAM" | "B" | "BUS" => n.to_owned(),
            "S" | "SN" => format!("{category}{n}"),
            _ => format!("{category} {n}"),
        };
        Shown {
            category: category.to_owned(),
            number: number.to_owned(),
            name: format!("{category} {number}").trim().to_owned(),
            label,
            mode,
            key: self.key(),
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Question {
    Show(Line),
    Mode(i32),
    Ref(String),
    Paint(Paint),
    Contrast([u32; 2]),
    Outline { color: u32, fg: u32, dark: bool },
    StrongEdge { bg: u32, color: u32, fg: u32, dark: bool },
    Route { color: u32, subtle: bool },
    Rim { bg: u32, fg: u32, extra: bool, dark: bool },
}
impl Question {
    pub fn answer(self) -> Value {
        match self {
            Self::Show(line) => json!(line.show()),
            Self::Mode(id) => json!(mode(id)),
            Self::Ref(s) => json!(reference(&s)),
            Self::Paint(p) => json!(p.resolve()),
            Self::Contrast([a, b]) => json!(contrast(a, b)),
            Self::Outline { color, fg, dark } => json!(palette::outline(color, fg, dark)),
            Self::StrongEdge { bg, color, fg, dark } => json!(palette::strong_edge(bg, color, fg, dark)),
            Self::Route { color, subtle } => json!(palette::route(color, subtle)),
            Self::Rim { bg, fg, extra, dark } => json!(palette::rim(bg, fg, extra, dark)),
        }
    }
}

#[cfg(test)]
mod tests;
