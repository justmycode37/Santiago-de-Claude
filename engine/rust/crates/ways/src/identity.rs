//! The identities printed on a platform sign and in the Swiss stop register.
//! Keep the label for display separate from the comparison key and the sector
//! selection (a different sector can require a new walk on the same platform).

pub const PLATFORM_WORDS: &[&str] = &[
    "Gleis",
    "Gl.",
    "Gl",
    "Kante",
    "Steig",
    "Bussteig",
    "Steg",
    "Perron",
    "Plattform",
    "Quai",
    "Voie",
    "V.",
    "Binario",
    "Bin.",
    "Corsia",
    "Pontile",
    "Platform",
    "Track",
    "Bay",
    "Pier",
    "Edge",
    "Débarcadère",
    "Debarcadere",
];

fn after_word<'a>(text: &'a str, words: &[&str]) -> Option<&'a str> {
    for word in words {
        if text.get(..word.len()).is_some_and(|s| {
            s.eq_ignore_ascii_case(word) || (!word.is_ascii() && s.to_lowercase() == word.to_lowercase())
        }) {
            let tail = &text[word.len()..];
            let rest = tail.trim_start();
            // Allow Gl12 and KanteH, but keep names such as Glacier and Bayonne.
            if tail == rest && !word.ends_with('.') && rest.starts_with(char::is_alphabetic) && rest.chars().count() > 1
            {
                return None;
            }
            return Some(rest);
        }
    }
    None
}

fn without_word<'a>(text: &'a str, words: &[&str]) -> &'a str {
    let text = text.trim();
    // A bare name (Steg, Kante) is itself an edge.
    after_word(text, words).filter(|rest| rest.chars().any(|c| c.is_ascii_alphanumeric())).unwrap_or(text)
}

pub fn prefixed(text: &str) -> bool {
    after_word(text.trim(), PLATFORM_WORDS).is_some()
}

/// A sign may cover several tracks. A sector range on one track still
/// identifies only that track.
pub fn sign_keys(text: &str) -> Vec<String> {
    let (label, _) = split_platform(text);
    label.split(['/', '–', '—', '-']).map(platform_key).filter(|s| !s.is_empty()).collect()
}

pub fn platform_groups(refs: &[String]) -> Vec<(String, Vec<usize>)> {
    let mut groups = std::collections::BTreeMap::<_, Vec<_>>::new();
    for (index, label) in refs.iter().enumerate() {
        let key = platform_key(label);
        if !key.is_empty() {
            groups.entry(key).or_default().push(index);
        }
    }
    let mut groups: Vec<_> = groups.into_iter().collect();
    groups.sort_by_key(|(k, _)| k.parse::<u64>().unwrap_or(u64::MAX));
    groups
}

fn sector_label(text: &str) -> &str {
    without_word(
        text,
        &[
            "Sektoren", "Sektor", "Sekt.", "Sectors", "Sector", "Secteurs", "Secteur", "Settori", "Settore", "Sect.",
            "Sect", "Sec.",
        ],
    )
}

pub fn sector_key(text: &str) -> String {
    let label = sector_label(text);
    let suffix = label.trim_start_matches(|c: char| c.is_ascii_digit()).trim_start();
    if (1..=2).contains(&suffix.len()) && suffix.bytes().all(|b| b.is_ascii_alphabetic()) {
        suffix.to_ascii_uppercase()
    } else {
        label.to_uppercase()
    }
}

pub fn sectors(text: &str) -> String {
    let text = sector_label(text);
    let simple = text.replace(char::is_whitespace, "").replace(['–', '—'], "-").to_ascii_uppercase();
    if simple.len() > 1 && simple.bytes().all(|c| c.is_ascii_alphabetic()) {
        return format!("{}–{}", &simple[..1], &simple[simple.len() - 1..]);
    }
    match simple.as_bytes() {
        [a, b'-', b] if a.is_ascii_alphabetic() && b.is_ascii_alphabetic() => format!("{}–{}", *a as char, *b as char),
        [a] if a.is_ascii_alphabetic() => simple,
        _ => text.to_owned(),
    }
}

pub(crate) fn includes(spec: &str, name: &str) -> bool {
    let s = sector_label(spec).to_ascii_uppercase();
    let chars: Vec<_> = s.chars().filter(|c| !c.is_whitespace() && !matches!(c, ',' | '/')).collect();
    let key = sector_key(name);
    let Some(c) = key.chars().next().filter(|_| key.len() == 1) else { return false };
    match chars.as_slice() {
        [a, '-' | '–' | '—', b] => a.min(b) <= &c && &c <= a.max(b),
        _ => chars.iter().all(char::is_ascii_uppercase) && chars.contains(&c),
    }
}

/// The second part is the raw sector selection, so a list such as AC
/// still selects only those two marks even if displayed compactly.
pub fn split_platform(text: &str) -> (&str, &str) {
    let label = without_word(text, PLATFORM_WORDS);
    let n = label.bytes().take_while(u8::is_ascii_digit).count();
    let tail = sector_label(&label[n..]);
    if n > 0
        && tail.bytes().any(|c| c.is_ascii_alphabetic())
        && tail
            .chars()
            .all(|c| c.is_ascii_alphabetic() || c.is_whitespace() || matches!(c, '-' | '–' | '—' | ',' | '/'))
    {
        (&label[..n], tail)
    } else {
        (label, "")
    }
}

pub fn platform_key(text: &str) -> String {
    let (label, _) = split_platform(text);
    let n = label.bytes().take_while(u8::is_ascii_digit).count();
    if n > 0 {
        label[..n].into()
    } else {
        label.to_uppercase().chars().filter(char::is_ascii_alphanumeric).collect()
    }
}

// A shared island (41/42) routes via the first track in the graph,
// but a new assignment to just 41 still changes the boarding advice.
fn assignment(text: &str) -> String {
    let (label, _) = split_platform(text);
    if label.starts_with(|c: char| c.is_ascii_digit()) && label.contains('/') {
        label.replace(char::is_whitespace, "").to_uppercase()
    } else {
        platform_key(text)
    }
}

pub fn same_platform(a: &str, b: &str) -> bool {
    let first = assignment(a);
    !first.is_empty() && first == assignment(b)
}

pub fn platform_changed(was: &str, now: &str) -> bool {
    let (before, after) = (assignment(was), assignment(now));
    !before.is_empty() && !after.is_empty() && before != after
}

pub fn ticket_number(text: &str) -> Option<&str> {
    let id = if text.len() == 8 { text.strip_prefix('0')? } else { text };
    (id.len() == 7 && id.bytes().all(|b| b.is_ascii_digit())).then_some(id)
}

const SWISS: u32 = 8_500_000;

pub fn station_uic(id: &str) -> Option<String> {
    let id = id.trim();
    let id = id.strip_prefix("st:").unwrap_or(id);
    let (head, tail) = id.split_once(':').unwrap_or((id, ""));
    if let Some(uic) = ticket_number(head) {
        return (tail.is_empty() && !id.contains(':') || uic.starts_with("85") && valid_suffix(tail))
            .then(|| uic.into());
    }
    let parent = id.starts_with("Parent");
    let code = id.strip_prefix("Parent").unwrap_or(id).strip_prefix("ch:1:sloid:")?;
    let station = match code.split_once(':') {
        Some((station, rest)) if !parent && valid_suffix(rest) => station,
        Some(_) => return None,
        None => code,
    };
    if station.len() > 5 || !station.bytes().all(|c| c.is_ascii_digit()) {
        return None;
    }
    let number = station.parse::<u32>().ok()?;
    (number > 0).then(|| (SWISS + number).to_string())
}

fn valid_suffix(s: &str) -> bool {
    s.split(':').all(|part| !part.is_empty() && part.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-'))
}

/// The parent station is tried first. Only a local unknown-station result
/// warrants trying the second spelling.
pub fn station_ids(uic: &str) -> Vec<String> {
    let Some(n) = ticket_number(uic.trim())
        .and_then(|s| s.parse::<u32>().ok())
        .filter(|n| (SWISS + 1..SWISS + 100_000).contains(n))
    else {
        return vec![];
    };
    // ATLAS gives the SZU platforms their own number. They remain
    // distinct in the model, but the timetable lists them under Zürich HB.
    let code = if n == 8_503_088 { 3000 } else { n - SWISS };
    vec![format!("st:Parentch:1:sloid:{code}"), format!("st:ch:1:sloid:{code}")]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn platform_names_and_sectors() {
        for word in PLATFORM_WORDS {
            assert_eq!(platform_key(&format!(" {word} 7A–D ")), "7", "{word}");
        }
        for (raw, key) in [
            ("Gl.12", "12"),
            ("GL12", "12"),
            ("Kante h", "H"),
            ("K 1", "K1"),
            ("Steg", "STEG"),
            ("Kante", "KANTE"),
            ("Quai", "QUAI"),
            ("Gleis", "GLEIS"),
            ("Pier B", "B"),
            ("DÉBARCADÈRE 2", "2"),
            ("Bayonne", "BAYONNE"),
            ("Glacier", "GLACIER"),
            ("KanteH", "H"),
            ("0", "0"),
            ("–", ""),
            ("", ""),
            (" 41 / 42 ", "41"),
        ] {
            assert_eq!(platform_key(raw), key, "{raw}");
        }
        for raw in ["Platform 7", "TRACK 7A", "Voie 7 Secteur B", "7 Sektoren A-D", "bin. 7 settori A–D"] {
            assert!(!platform_changed(raw, "7"), "{raw}");
        }
        assert!(platform_changed("41/42", "41"));
        assert!(!same_platform("41/42", "41"));
        assert!(!same_platform("–", ""));
        assert!(same_platform("Track 7", "Platform 7B"));
        assert_eq!(sign_keys("Track 41/42"), ["41", "42"]);
        assert_eq!(sign_keys("Voie 7A–D"), ["7"]);
        assert!(prefixed("Débarcadère 2"));
        assert!(!prefixed("Glacier"));
        assert!(!platform_changed("7", "–"));
        assert_eq!(split_platform("Track 7 Sector b"), ("7", "b"));
        assert_eq!(split_platform("K 1"), ("K 1", ""));
        assert_eq!(sectors("a—c"), "A–C");
        assert_eq!(sectors("A,B"), "A,B");
        assert!(includes("settori D–A", "7B"));
        assert!(includes("secteurs A/C", "Secteur C"));
        assert!(!includes("AC", "B"));
    }

    #[test]
    fn station_is_not_the_last_number_of_the_quay() {
        let ids = station_ids("8507000");
        assert_eq!(ids, ["st:Parentch:1:sloid:7000", "st:ch:1:sloid:7000"]);
        for id in ["8507000", "08507000", "st:8507000", "8507000:0:7", "ch:1:sloid:7000:3:12", &ids[0], &ids[1]] {
            assert_eq!(station_uic(id).as_deref(), Some("8507000"), "{id}");
        }
        for id in [
            "st:Parentch:1:sloid:7000:1",
            "st:Parentfr:1:sloid:7",
            "ch:1:sloid:100000",
            "ch:1:sloid:0",
            "ch:1:sloid:7:",
            "8507000oops",
            "garbage:8507000",
            "st:other",
            "-7",
            "",
        ] {
            assert_eq!(station_uic(id), None, "{id}");
        }
        assert_eq!(station_uic("8700001").as_deref(), Some("8700001"));
        for id in ["8700001", "8500000", "8507000.5", "+8507000"] {
            assert!(station_ids(id).is_empty());
        }
    }
}
