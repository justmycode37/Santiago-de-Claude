//! "Bus 10", "S1": the lines of that name on their way nearby. Vehicles are asked for only where the whole text can name a line.
use super::wire::{Box4, LineRow};
use crate::geo::{dist_m, Place};
use crate::search_intent::fold;
use kante_line::{unpad, Line};
use serde::Deserialize;
use std::collections::HashSet;
use std::sync::LazyLock;

const LIMIT: usize = 4;
static ROUTE: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^(?:([a-z-]+)\.?\s+)?([a-z-]*?)\s*-?\s*([0-9]{1,4}[a-z]?)$").unwrap());

#[derive(Clone, Debug, PartialEq)]
pub struct Query {
    mode: Option<&'static str>,
    cat: String,
    num: String,
}

pub fn parse(text: &str) -> Option<Query> {
    if text.encode_utf16().count() > 48 {
        return None;
    }
    let text = fold(text);
    let parts = ROUTE.captures(&text)?;
    let before = parts.get(1).map(|m| m.as_str());
    let mut cat = &parts[2];
    let num = &parts[3];
    let word = before.unwrap_or(cat);
    let mut mode = match word {
        "tram" | "tramway" | "strassenbahn" | "trambahn" => Some("tram"),
        "bus" | "autobus" | "postauto" | "car" | "postbus" => Some("bus"),
        "train" | "zug" | "s-bahn" | "sbahn" | "bahn" | "treno" => Some("rail"),
        "boat" | "ship" | "schiff" | "bateau" | "battello" => Some("boat"),
        _ => None,
    };
    let known =
        mode.is_some() || matches!(word, "line" | "linie" | "ligne" | "linea" | "nr" | "no" | "number" | "nummer");
    if before.is_some() && !known {
        if !cat.is_empty() {
            return None;
        }
        cat = word;
    } else if before.is_none() && known {
        cat = "";
    }
    if cat.len() > 4 || cat.contains('-') {
        return None;
    }
    if let Some(letter) = match cat {
        "t" => Some("tram"),
        "b" => Some("bus"),
        _ => None,
    } {
        if mode.is_none() || mode == Some(letter) {
            mode = Some(letter);
            cat = "";
        }
    }
    if cat.is_empty() && mode.is_none() && num.len() > 3 {
        return None;
    }
    Some(Query { mode, cat: cat.into(), num: unpad(num).into() })
}

/// A vehicle on its way, and the line as the engine has it.
#[cfg_attr(feature = "bindings", derive(schemars::JsonSchema))]
#[derive(Clone, Default, Deserialize)]
#[serde(default)]
pub struct Vehicle {
    pub mode: i32,
    pub category: String,
    pub name: String,
    pub operator: String,
    pub at: Option<Place>,
    pub trip: String,
    pub date: String,
    pub sign: String,
}

fn plain(text: &str) -> String {
    fold(text).chars().filter(char::is_ascii_alphanumeric).collect()
}

impl Query {
    fn matches(&self, line: &Line) -> bool {
        let mode = match line.mode {
            1 | 8 => "rail",
            2 | 4 => "tram",
            3 | 10 => "bus",
            5 => "boat",
            _ => "",
        };
        if self.mode.is_some_and(|m| m != mode) {
            return false;
        }
        let shown = line.show();
        let cat = plain(&shown.category);
        let name = plain(&line.name);
        let displayed = plain(&shown.number);
        let number = unpad(if displayed.is_empty() { &name } else { &displayed });
        if self.cat.is_empty() {
            number == self.num
                && (name == self.num
                    || self.mode.is_some()
                    || matches!(cat.as_str(), "" | "b" | "t" | "bus" | "tram" | "nfb" | "nft"))
        } else {
            (cat == self.cat && number == self.num) || name == format!("{}{}", self.cat, self.num)
        }
    }
}

/// Where to look: nearby, then around the region. To a hundredth of a degree, so that the same part of the map is asked for once.
pub fn windows(p: Place) -> [Box4; 2] {
    [(0.06, 0.04), (0.3, 0.2)]
        .map(|(x, y)| [p.lon - x, p.lat - y, p.lon + x, p.lat + y].map(|n: f64| (n * 100.).round() / 100.))
}

/// The lines that the text names, the nearest first, each with its vehicles.
pub fn groups(q: &Query, from: Place, ask: u64, vehicles: &[Vehicle]) -> Vec<LineRow> {
    let mut near = Vec::new();
    for (i, v) in vehicles.iter().enumerate() {
        let Some(at) = v.at else { continue };
        let line = Line {
            mode: v.mode,
            category: v.category.clone(),
            name: v.name.clone(),
            operator: v.operator.clone(),
            ..Line::default()
        };
        if q.matches(&line) {
            near.push((dist_m(from, at), i, line.key()));
        }
    }
    near.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut seen = HashSet::new();
    let mut rows: Vec<(String, LineRow)> = Vec::new();
    for (metres, i, key) in near {
        let v = &vehicles[i];
        if !v.trip.is_empty() && !seen.insert((key.clone(), &v.trip, &v.date)) {
            continue;
        }
        match rows.iter_mut().find(|(k, _)| *k == key) {
            Some((_, row)) => row.vehicles.push(i),
            None => rows.push((key, LineRow { ask, vehicles: vec![i], signs: vec![], metres })),
        }
    }
    rows.truncate(LIMIT);
    for (_, row) in &mut rows {
        let mut signs: Vec<(&str, usize)> = vec![];
        for sign in row.vehicles.iter().map(|&i| vehicles[i].sign.trim()).filter(|s| !s.is_empty()) {
            match signs.iter_mut().find(|(s, _)| *s == sign) {
                Some((_, n)) => *n += 1,
                None => signs.push((sign, 1)),
            }
        }
        signs.sort_by_key(|s| std::cmp::Reverse(s.1));
        row.signs = signs.into_iter().take(2).map(|s| s.0.to_owned()).collect();
    }
    rows.into_iter().map(|(_, row)| row).collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn query(mode: Option<&'static str>, cat: &str, num: &str) -> Option<Query> {
        Some(Query { mode, cat: cat.into(), num: num.into() })
    }

    #[test]
    fn route_words_and_house_numbers() {
        for name in ["T9", "Tram 009", "Straßenbahn 9", "tramway9"] {
            assert_eq!(parse(name), query(Some("tram"), "", "9"));
        }
        for name in ["3011", "Kramgasse 9", "9 to Bern", "Bus", "Bern S1"] {
            assert!(parse(name).is_none());
        }
        assert_eq!(parse("IC-08"), query(None, "ic", "8"));
        assert_eq!(parse("S-Bahn 3"), query(Some("rail"), "", "3"));
    }

    #[test]
    fn route_matches_keep_operator_and_direction() {
        let row = |key: &str, lon, trip: &str, sign: &str| Vehicle {
            operator: key.into(),
            category: "T".into(),
            mode: 2,
            name: "9".into(),
            trip: trip.into(),
            sign: sign.into(),
            at: Some(Place { lon, lat: 47. }),
            ..Vehicle::default()
        };
        let vehicles = [
            row("x", 7.2, "1", "Wabern"),
            row("x", 7.01, "2", "Wankdorf"),
            row("x", 7.1, "1", "Wabern"),
            row("y", 7., "4", "Bümpliz"),
            row("x", 7.12, "3", "Wabern"),
        ];
        let g = groups(&parse("9").unwrap(), Place { lon: 7., lat: 47. }, 5, &vehicles);
        assert_eq!(g[0].vehicles, [3]);
        assert_eq!(g[1].vehicles, [1, 2, 4]);
        assert_eq!(g[1].signs, ["Wabern", "Wankdorf"]);
        let train = Line { category: "S".into(), name: "S9".into(), mode: 1, ..Default::default() };
        assert!(!parse("9").unwrap().matches(&train));
        assert!(parse("Zug 9").unwrap().matches(&train));
    }

    #[test]
    fn which_lines_a_text_means() {
        let line = |mode, category: &str, name: &str| Line {
            mode,
            category: category.into(),
            name: name.into(),
            operator: "X".into(),
            ..Line::default()
        };
        let (rail, tram, bus) = (1, 2, 3);
        for (text, line, yes) in [
            ("9", line(tram, "T", "9"), true),
            ("9", line(bus, "B", "9"), true),
            ("9", line(rail, "IR", "IR9"), false),
            ("Tram 9", line(tram, "T", "9"), true),
            ("Tram 9", line(bus, "B", "9"), false),
            ("bus12", line(bus, "B", "12"), true),
            ("Linie 10", line(bus, "B", "10"), true),
            ("s 1", line(rail, "S", "S1"), true),
            ("S1", line(rail, "S", "S9"), false),
            ("ic8", line(rail, "IC", "IC8"), true),
            ("IR 8", line(rail, "IC", "IC8"), false),
            ("Bus N1", line(bus, "B", "N1"), true),
            ("1", line(bus, "B", "N1"), false),
            ("1", line(bus, "N", "N1"), false),
        ] {
            assert_eq!(parse(text).unwrap().matches(&line), yes, "{text} / {}", line.name);
        }
    }
}
