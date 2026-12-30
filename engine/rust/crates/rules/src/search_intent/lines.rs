//! The contents of the search field are local. Ask the vehicle index for
//! a window only when the whole text can name a line.
use super::{fold, json, Deserialize, LazyLock, Serialize, Value};
use kante_line::{unpad, Line};
use std::collections::{HashMap, HashSet};

const LIMIT: usize = 4;
static ROUTE: LazyLock<regex::Regex> =
    LazyLock::new(|| regex::Regex::new(r"^(?:([a-z-]+)\.?\s+)?([a-z-]*?)\s*-?\s*([0-9]{1,4}[a-z]?)$").unwrap());

#[derive(Serialize, Deserialize)]
pub struct Query {
    mode: Option<String>,
    cat: String,
    num: String,
}

fn parse(text: &str) -> Option<Query> {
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
    Some(Query { mode: mode.map(str::to_owned), cat: cat.into(), num: unpad(num).into() })
}

#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Row {
    #[serde(flatten)]
    line: Line,
    point: Option<[f64; 2]>,
    trip: String,
    date: String,
    sign: String,
}

fn plain(text: &str) -> String {
    fold(text).chars().filter(char::is_ascii_alphanumeric).collect()
}

impl Query {
    fn matches(&self, row: &Row) -> bool {
        let line = &row.line;
        let mode = match line.mode {
            1 | 8 => "rail",
            2 | 4 => "tram",
            3 | 10 => "bus",
            5 => "boat",
            _ => "",
        };
        if self.mode.as_deref().is_some_and(|m| m != mode) {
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

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum Request {
    Parse(String),
    Matches { q: Query, row: Row },
    Groups { q: Query, from: [f64; 2], rows: Vec<Row> },
    Windows([f64; 2]),
}

impl Request {
    pub fn answer(self) -> Value {
        match self {
            Self::Parse(text) => json!(parse(&text)),
            Self::Matches { q, row } => json!(q.matches(&row)),
            Self::Windows([x, y]) => {
                let boxes = [[0.06, 0.04], [0.3, 0.2]].map(|[dx, dy]| [x - dx, y - dy, x + dx, y + dy]);
                json!({"boxes":boxes,"limit":LIMIT,"delay":200,"refresh":60000,"cache":20000})
            }
            Self::Groups { q, from, rows } => groups(&q, from, &rows),
        }
    }
}

fn groups(q: &Query, [x, y]: [f64; 2], rows: &[Row]) -> Value {
    let mut matches = Vec::new();
    for (i, row) in rows.iter().enumerate() {
        let Some([u, v]) = row.point else { continue };
        if q.matches(row) {
            let km = crate::geo::dist_km([y, x].into(), [v, u].into());
            matches.push((i, km));
        }
    }
    matches.sort_by(|a, b| a.1.total_cmp(&b.1));
    let mut index = HashMap::new();
    let mut seen = HashSet::new();
    let mut ordered: Vec<(f64, Vec<usize>)> = Vec::new();
    for (i, km) in matches {
        let row = &rows[i];
        let key = row.line.key();
        if !row.trip.is_empty() && !seen.insert((key.clone(), &row.trip, &row.date)) {
            continue;
        }
        let pos = *index.entry(key).or_insert_with(|| {
            ordered.push((km, Vec::new()));
            ordered.len() - 1
        });
        ordered[pos].1.push(i);
    }
    Value::Array(
        ordered
            .into_iter()
            .take(LIMIT)
            .map(|(km, ids)| {
                let mut signs: Vec<(&str, usize)> = vec![];
                for &i in &ids {
                    let sign = rows[i].sign.trim();
                    if sign.is_empty() {
                        continue;
                    }
                    if let Some(count) = signs.iter_mut().find(|(s, _)| *s == sign) {
                        count.1 += 1;
                    } else {
                        signs.push((sign, 1))
                    }
                }
                signs.sort_by_key(|s| std::cmp::Reverse(s.1));
                let heads = signs.into_iter().take(2).map(|s| s.0).collect::<Vec<_>>();
                json!({"indices":ids,"nearestKm":km,"headsigns":heads})
            })
            .collect(),
    )
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn route_words_and_house_numbers() {
        for name in ["T9", "Tram 009", "Straßenbahn 9", "tramway9"] {
            assert_eq!(json!(parse(name)), json!({"mode":"tram","cat":"","num":"9"}));
        }
        for name in ["3011", "Kramgasse 9", "9 to Bern", "Bus", "Bern S1"] {
            assert!(parse(name).is_none());
        }
        assert_eq!(json!(parse("IC-08")), json!({"mode":null,"cat":"ic","num":"8"}));
        assert_eq!(json!(parse("S-Bahn 3")), json!({"mode":"rail","cat":"","num":"3"}));
    }
    #[test]
    fn route_matches_keep_operator_and_direction() {
        let row = |key: &str, lon, trip: &str, sign: &str| Row {
            line: Line { operator: key.into(), category: "T".into(), mode: 2, name: "9".into(), ..Default::default() },
            trip: trip.into(),
            sign: sign.into(),
            point: Some([lon, 47.]),
            ..Row::default()
        };
        let rows = [
            row("x", 7.2, "1", "Wabern"),
            row("x", 7.01, "2", "Wankdorf"),
            row("x", 7.1, "1", "Wabern"),
            row("y", 7., "4", "Bümpliz"),
            row("x", 7.12, "3", "Wabern"),
        ];
        let g = groups(&parse("9").unwrap(), [7., 47.], &rows);
        assert_eq!(g[0]["indices"], json!([3]));
        assert_eq!(g[1]["indices"], json!([1, 2, 4]));
        assert_eq!(g[1]["headsigns"], json!(["Wabern", "Wankdorf"]));
        let train = Row {
            line: Line { category: "S".into(), name: "S9".into(), mode: 1, ..Default::default() },
            ..Row::default()
        };
        assert!(!parse("9").unwrap().matches(&train));
        assert!(parse("Zug 9").unwrap().matches(&train));
    }
}
