//! Swiss share sheets put the street number on either side, and often put
//! the town on its own line. A postcode outranks a number in a venue name.
use super::place::tidy;
use regex::{Captures, Regex};
use std::sync::LazyLock;

const HOUSE: &str = r"[0-9]{1,4}\s*[a-z]?(?:\s*(?:bis|ter))?(?:\s*[-/–]\s*[0-9]{1,4}\s*[a-z]?)?";
static STREET: LazyLock<Regex> = LazyLock::new(|| Regex::new(&format!(r"(?i)^\pL.*\pL{{3}}\.?\s+{HOUSE}$")).unwrap());
static FIRST: LazyLock<Regex> = LazyLock::new(|| {
    let road = concat!(
        r"rue|ruelle|place|pl\.|avenue|av\.|chemin|ch\.|route|rte\.?|boulevard|bd|quai|allée|",
        r"impasse|passage|promenade|sentier|via|viale|piazza|vicolo|strada"
    );
    Regex::new(&format!(r"(?i)(^|,\s*)({HOUSE})\s*,?\s+((?:{road})\s+[^,]*)")).unwrap()
});
static POST: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(?:^|[^\pL0-9.])((?:CH-)?[1-9][0-9]{3}\s+\pL)").unwrap());
static FLOOR: LazyLock<Regex> =
    LazyLock::new(|| Regex::new(r"(?i)^(?:Stock(?:werk)?|[EÉ]tage|Piano|Floor)\s+[0-9]+").unwrap());

struct Line {
    address: String,
    town: Option<String>,
    before: Option<String>,
    street: bool,
}

fn line(s: &str) -> Option<Line> {
    let normalized = FIRST.replace_all(s, |c: &Captures| format!("{}{} {}", &c[1], c[3].trim(), c[2].trim()));
    let parts: Vec<_> = normalized.split(',').map(str::trim).collect();
    let mut first = None;
    let mut town = None;
    let mut end = 0;
    let mut street = false;
    for (i, part) in parts.iter().enumerate() {
        let post = POST.captures(part).and_then(|c| c.get(1)).map(|m| m.start());
        let floor = town.is_some() && FLOOR.is_match(part);
        let road = !floor && (STREET.is_match(part) || post.is_some_and(|p| p > 0));
        if post.is_some() {
            town.get_or_insert(i);
        }
        if road || post.is_some() {
            first.get_or_insert(i);
            street |= road;
            end = i + 1;
        }
    }
    let first = first?;
    let start = if street { first } else { 0 };
    if town.is_none() {
        end = parts.len();
    }
    Some(Line {
        address: parts[start..end].join(", "),
        town: town.map(|i| parts[i..end].join(", ")),
        before: (start > 0).then(|| parts[..start].join(", ")),
        street,
    })
}

pub(super) fn find(lines: &[String]) -> (Option<String>, Option<String>) {
    let found: Vec<_> = lines.iter().map(|s| line(s)).collect();
    let town = found.iter().position(|l| l.as_ref().is_some_and(|l| l.town.is_some()));
    let street = |i: usize| found[i].as_ref().is_some_and(|l| l.street);
    let first = match town {
        Some(i) if i > 0 && !street(i) && street(i - 1) => Some(i - 1),
        Some(i) => Some(i),
        None => (0..found.len()).find(|&i| street(i)),
    };
    let chosen = first.and_then(|i| found[i].as_ref());
    let query = chosen.map(|line| {
        if let Some(town) = town.filter(|&i| Some(i) != first).and_then(|i| found[i].as_ref()?.town.as_ref()) {
            tidy(&format!("{}, {town}", line.address))
        } else {
            tidy(&line.address)
        }
    });
    let name = lines
        .iter()
        .enumerate()
        .find(|(i, _)| Some(*i) != first && found[*i].as_ref().is_none_or(|line| line.town.is_none()))
        .map(|(_, s)| s.clone())
        .or_else(|| chosen?.before.clone().filter(|s| !s.is_empty() && !s.chars().any(|c| c.is_ascii_digit())));
    (query, name)
}
