//! How names and what was read are made comparable. What was read is never corrected by a dictionary, only folded.

use kante_core::util::text::normalize;

/// The words of a text in small letters without accents, abbreviations written out: "9Wankdorf Bhf." is "9", "wankdorf", "bahnhof".
pub fn words(text: &str) -> Vec<String> {
    let mut out = Vec::new();
    for w in normalize(text).split(|c: char| !c.is_ascii_alphanumeric()).filter(|w| !w.is_empty()) {
        // a route number that touches the name
        let digits = w.bytes().take_while(u8::is_ascii_digit).count();
        let glued =
            (1..=3).contains(&digits) && w.len() >= digits + 3 && w[digits..].bytes().all(|b| b.is_ascii_lowercase());
        let (number, word) = w.split_at(if glued { digits } else { 0 });
        if glued {
            out.push(number.to_owned());
        }
        match word {
            "bhf" | "bf" | "bahnhf" => out.push("bahnhof".into()),
            "hbf" | "hb" => out.push("hauptbahnhof".into()),
            "str" => out.push("strasse".into()),
            "pl" => out.push("platz".into()),
            "stn" => out.push("station".into()),
            w if w.len() > 4 && w.ends_with("bhf") => {
                out.push(w[..w.len() - 3].to_owned());
                out.push("bahnhof".into());
            }
            w if w.len() > 5 && w.ends_with("str") => out.push(format!("{w}asse")),
            w => out.push(w.to_owned()),
        }
    }
    out
}

/// Words that many stops share: on their own they name none.
const GENERIC: [&str; 22] = [
    "bahnhof",
    "hauptbahnhof",
    "station",
    "gare",
    "stazione",
    "staziun",
    "post",
    "posta",
    "dorf",
    "zentrum",
    "centre",
    "centro",
    "nord",
    "sud",
    "ost",
    "west",
    "bhf",
    "sbb",
    "cff",
    "ffs",
    "bus",
    "tram",
];
const SIDES: [&str; 8] = ["nord", "sud", "west", "ouest", "ovest", "ost", "est", "mitte"];
/// "Bahnhof Ost" is not "Bahnhof West", however alike they look.
pub fn side(words: &[String]) -> Option<&'static str> {
    SIDES.into_iter().find(|s| words.iter().any(|w| w == s))
}
/// The same for words a reader may have written together: "InterlakenOst".
pub fn side_read(words: &[String]) -> Option<&'static str> {
    side(words).or_else(|| SIDES.into_iter().find(|s| words.last().is_some_and(|w| w.ends_with(s))))
}

/// Whether a word can name a stop on its own.
pub fn says_much(word: &str) -> bool {
    word.len() >= 4 && !GENERIC.contains(&word)
}

/// A line's number as displays write them: one to three digits, up to two letters before and one after ("s7", "10", "10e").
pub fn is_route(word: &str) -> bool {
    let b = word.as_bytes();
    let before = b.iter().take(2).take_while(|c| c.is_ascii_lowercase()).count();
    let digits = b[before..].iter().take_while(|c| c.is_ascii_digit()).count();
    (1..=3).contains(&digits)
        && match &b[before + digits..] {
            [] => true,
            [c] => c.is_ascii_lowercase(),
            _ => false,
        }
}

/// A line's name without its kind: "Bus 10" and "10" are one line, "S 7" is "s7".
pub fn line_key(line: &str) -> String {
    let all = words(line).concat();
    for kind in ["bus", "tram", "nfb", "nft", "b", "t"] {
        if let Some(rest) = all.strip_prefix(kind) {
            if rest.starts_with(|c: char| c.is_ascii_digit()) && is_route(rest) {
                return rest.to_owned();
            }
        }
    }
    all
}

/// What a wrong letter costs, in halves of a letter.
#[derive(Clone, Copy, PartialEq)]
pub enum Print {
    /// Printed letters: every wrong one counts.
    Paper,
    /// A display of lamps: letters that look alike there count half, those of the same shape nothing.
    Lamps,
}

const fn lamps() -> [[u8; 128]; 128] {
    const HALF: &[u8] = b"aoceftbhhnuvvwuwmwmneoco";
    const NONE: &[u8] = b"o0i1l1ils5b8z2g6";
    let mut t = [[2u8; 128]; 128];
    let mut i = 0;
    while i < 128 {
        t[i][i] = 0;
        i += 1;
    }
    let mut set = 0;
    while set < 2 {
        let (pairs, cost) = if set == 0 { (HALF, 1) } else { (NONE, 0) };
        let mut i = 0;
        while i < pairs.len() {
            let (a, b) = (pairs[i] as usize, pairs[i + 1] as usize);
            t[a][b] = cost;
            t[b][a] = cost;
            i += 2;
        }
        set += 1;
    }
    t
}
static LAMPS: [[u8; 128]; 128] = lamps();

/// Which letters a text has, those of the same shape on lamps as one.
fn letters(text: &[u8]) -> u64 {
    text.iter().fold(0, |all, c| {
        let c = match c {
            b'0' => b'o',
            b'1' | b'l' => b'i',
            b'5' => b's',
            b'8' => b'b',
            b'2' => b'z',
            b'6' => b'g',
            c => *c,
        };
        all | 1 << (c % 64)
    })
}

/// The longest text compared; no name of a stop is half as long.
const LONGEST: usize = 127;

/// How alike two texts of [`words`] are: 1 is the same, 0 has nothing in common (the letters to change, by the longer one's length).
pub fn alike(a: &str, b: &str, print: Print) -> f64 {
    alike_above(a, b, print, 0.0)
}

/// The same, or 0 as soon as it cannot be more than `at_least`: most texts have little in common, and that shows early.
pub fn alike_above(a: &str, b: &str, print: Print, at_least: f64) -> f64 {
    let (a, b) = (a.as_bytes(), b.as_bytes());
    if a == b {
        return 1.0;
    }
    if a.is_empty() || b.is_empty() || a.len() > LONGEST || b.len() > LONGEST {
        return 0.0;
    }
    // (in halves of a letter)
    let most = ((1.0 - at_least) * (2 * a.len().max(b.len())) as f64).ceil();
    let (in_a, in_b) = (letters(a), letters(b));
    // (each letter the other one does not have costs at least a half)
    let missing = (in_a & !in_b).count_ones().max((in_b & !in_a).count_ones());
    let missing = if print == Print::Paper { 2 * missing } else { missing };
    if f64::from(missing) > most || (2 * a.len().abs_diff(b.len())) as f64 > most {
        return 0.0;
    }
    let mut row = [0u16; LONGEST + 1];
    for (j, r) in row.iter_mut().enumerate() {
        *r = 2 * j as u16;
    }
    for (i, &x) in a.iter().enumerate() {
        let mut corner = row[0];
        row[0] = 2 * (i as u16 + 1);
        let mut least = row[0];
        for (j, &y) in b.iter().enumerate() {
            let change = match print {
                Print::Paper => 2 * u8::from(x != y),
                Print::Lamps => LAMPS[(x & 127) as usize][(y & 127) as usize],
            };
            let best = (row[j].min(row[j + 1]) + 2).min(corner + u16::from(change));
            corner = std::mem::replace(&mut row[j + 1], best);
            least = least.min(best);
        }
        if f64::from(least) > most {
            return 0.0;
        }
    }
    1.0 - f64::from(row[b.len()]) / (2 * a.len().max(b.len())) as f64
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn words_and_lines() {
        assert_eq!(words("9Wankdorf Bhf"), ["9", "wankdorf", "bahnhof"]);
        assert_eq!(words("BernBhf"), ["bern", "bahnhof"]);
        assert_eq!(words("Bahnhofstr. Ost"), ["bahnhofstrasse", "ost"]);
        assert_eq!(words("Zürich,  Hauptbahnhof! "), ["zurich", "hauptbahnhof"]);
        assert_eq!(words("Weißenbachstraße"), ["weissenbachstrasse"]);
        assert_eq!(words("σtpg Genève"), ["tpg", "geneve"]);
        assert_eq!(
            ["Bus 10", "T 9", "S 7", "Tram", "NFB10", "BT"].map(line_key),
            ["10", "9", "s7", "tram", "10", "bt"]
        );
        assert!(["n1", "10e", "9", "s7", "ir15"].iter().all(|w| is_route(w)));
        assert!(!["wabern", "1234", "", "abc1", "10ab"].iter().any(|w| is_route(w)));
    }

    #[test]
    fn letters_of_lamps() {
        assert_eq!(alike("saali", "soali", Print::Lamps), 0.9);
        assert_eq!(alike("saali", "soali", Print::Paper), 0.8);
        assert_eq!(alike("b0ll", "boll", Print::Lamps), 1.0);
        assert_eq!(alike("bern", "", Print::Lamps), 0.0);
        assert_eq!(alike_above("saali", "soali", Print::Lamps, 0.89), 0.9);
        assert_eq!(alike_above("wabern", "ostring", Print::Lamps, 0.7), 0.0);
        assert_eq!(alike(&"x".repeat(500), &"x".repeat(499), Print::Paper), 0.0);
    }
}
