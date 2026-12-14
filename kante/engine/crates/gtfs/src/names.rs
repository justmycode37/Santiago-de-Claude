//! The name a station is shown by, where its feed's name leaves the town out (docs/dach/contracts.md, 1: "Names").
//!
//! DELFI takes its stops' names from the regions, and a third of them are written for people who know which town
//! they are in: Stuttgart's main station is "Hauptbahnhof", Hamburg has "Rathaus", nine towns have a stop "Ried".
//! The registry says which town a stop is in (zHV's municipality), so the shown name is "Stuttgart Hauptbahnhof":
//! **the town, a space, the name as written, unless the name says the town already** ([`says_town`]). Measured on
//! DELFI's 239,425 stations with a town: 157,269 names say it; 82,156 get it in front.

use crate::registry::Registry;
use kante_core::text::normalize;
use kante_core::LatLon;

/// Words after which a town's name is no longer the town's: "Frankfurt *am* Main", "Neustadt *an der* Weinstraße".
const SMALL: &[&str] = &["am", "an", "auf", "bei", "im", "in", "ob", "vor", "vorm", "zu", "zum", "zur", "unter", "über", "a", "b", "i", "v", "d"];

/// A name that begins with another town's name says a town when that town's stops lie this close (their middle) …
const OTHER_TOWN_M: f32 = 10_000.0;
/// … or this close, when it is a town of at least [`BIG_TOWN`] stops ("Berlin, Lichtenrader Chaussee" in
/// Schönefeld, "Leipzig/Halle Flughafen" in Schkeuditz).
const BIG_TOWN_M: f32 = 20_000.0;
const BIG_TOWN: u32 = 100;

/// The town of a station as the registry writes it, without what follows a comma: "Suhl, Stadt" is "Suhl"; "-" is
/// none.
pub(crate) fn town_name(municipality: &str) -> &str {
    let t = municipality.split(',').next().unwrap_or("").trim();
    if t.chars().any(|c| c.is_alphabetic()) {
        t
    } else {
        ""
    }
}

/// The town of a station whose key says it and whose feed has no registry: `at:49` is Vienna (the second field of
/// an Austrian id is the province, and Vienna is a province and a town; Wiener Linien's 4,138 stations there are
/// named for the Viennese: "Karlsplatz").
pub(crate) fn town_by_key(key: &str) -> &'static str {
    if key.starts_with("at:49:") {
        "Wien"
    } else {
        ""
    }
}

/// The words of a town's name that say the town, as written: "Frankfurt am Main" is "Frankfurt", "Bad Homburg v. d.
/// Höhe" is "Bad Homburg", "Neumarkt i.d. OPf." is "Neumarkt", "Schöneck/Vogtl." is "Schöneck", "Ellwangen
/// (Jagst)" is "Ellwangen"; "Hohe Börde" and "Villingen-Schwenningen" stay whole.
fn core(town: &str) -> Vec<String> {
    let t = town.split(',').next().unwrap_or("");
    // (what stands in brackets says where the town is, not what it is called)
    let mut plain = String::with_capacity(t.len());
    let mut depth = 0;
    for c in t.chars() {
        match c {
            '(' => depth += 1,
            ')' => depth = (depth - 1).max(0),
            c if depth == 0 => plain.push(c),
            _ => plain.push(' '),
        }
    }
    let plain = plain.split('/').next().unwrap_or("");
    let mut out: Vec<String> = Vec::new();
    for tok in plain.split_whitespace() {
        let low = tok.to_lowercase();
        let abbreviation = low.ends_with('.') && low.chars().count() <= 5 && low != "st.";
        if !out.is_empty() && (SMALL.contains(&low.as_str()) || abbreviation) {
            break;
        }
        out.push(tok.to_string());
    }
    out
}

/// A name as towns are looked for in it: [`normalize`]d, "sankt" written "st".
fn plain(s: &str) -> String {
    let n = normalize(s);
    n.split(' ').filter(|w| !w.is_empty()).map(|w| if w == "sankt" { "st" } else { w }).collect::<Vec<_>>().join(" ")
}

/// A town's name as [`Registry::towns_named`] is asked: its core, [`plain`].
pub(crate) fn town_phrase(town: &str) -> String {
    plain(&core(town).join(" "))
}

fn has_words(padded: &str, words: &str) -> bool {
    !words.is_empty() && padded.contains(&format!(" {words} "))
}

fn is_subsequence(a: &str, b: &str) -> bool {
    let mut it = b.chars();
    a.chars().all(|c| it.any(|x| x == c))
}

/// Whether a station's name says which town it is in, so that the town is not put in front of it:
///
/// - the town's name stands in it as whole words ("Stuttgart-Vaihingen", "Frankfurt (Main) Hbf" for Frankfurt am
///   Main; not "Stuttgarter Straße");
/// - or the last word of a town of several ("Homburg Bahnhof" in Bad Homburg), or one name of a town of two
///   ("Schwenningen Bahnhof" in Villingen-Schwenningen), of five letters or more;
/// - or an abbreviation of it with a full stop ("Sindelf. Mercedes-Benz", "Riedhof (b. Seubersd.)", "Lüd.,
///   Brügge" in Lüdenscheid), or its letters and a hyphen in front ("MA-Friedrichsfeld" in Mannheim);
/// - or it begins with the name of another town close by, which it is then named after: "Göttingen Siekanger" in
///   Rosdorf, "Halle (Saale), Brachwitzer Str." in Petersberg (`at`: where the station is; `reg`: the towns).
pub(crate) fn says_town(name: &str, town: &str, at: LatLon, reg: &dyn Registry) -> bool {
    let core = core(town);
    let phrase = plain(&core.join(" "));
    if phrase.is_empty() {
        return true;
    }
    let n = format!(" {} ", plain(name));
    if has_words(&n, &phrase) {
        return true;
    }
    let words: Vec<&str> = phrase.split(' ').collect();
    let mut parts: Vec<String> = Vec::new();
    if core.iter().any(|t| t.contains('-')) {
        parts = core.iter().flat_map(|t| t.split('-')).map(plain).filter(|p| !p.is_empty()).collect();
    }
    let long = |w: &str| w.chars().count() >= 5;
    if words.len() > 1 && long(words[words.len() - 1]) && has_words(&n, words[words.len() - 1]) {
        return true;
    }
    if parts.iter().any(|p| long(p) && has_words(&n, p)) {
        return true;
    }
    // abbreviations: letters and a full stop
    let all: Vec<&str> = words.iter().copied().chain(parts.iter().map(String::as_str)).collect();
    let chars: Vec<(usize, char)> = name.char_indices().collect();
    let mut i = 0;
    while i < chars.len() {
        if !chars[i].1.is_alphabetic() {
            i += 1;
            continue;
        }
        let from = i;
        while i < chars.len() && chars[i].1.is_alphabetic() {
            i += 1;
        }
        let stop = chars.get(i).map(|c| c.1);
        let run = &name[chars[from].0..chars.get(i).map_or(name.len(), |c| c.0)];
        let a = plain(run);
        let len = i - from;
        if stop == Some('.') && len >= 3 {
            let first = from == 0;
            if all.iter().any(|w| long(w) && a.len() < w.len() && (w.starts_with(&a) || (first && a.chars().next() == w.chars().next() && is_subsequence(&a, w)))) {
                return true;
            }
        }
        // the town's letters and a hyphen in front: "MA-Friedrichsfeld", "Hx-Godelheim", "RW-Wiedenbrück"
        if from == 0 && stop == Some('-') && (2..=3).contains(&len) && chars[0].1.is_uppercase() && chars.get(i + 1).is_some_and(|c| c.1.is_uppercase()) {
            let joined: String = phrase.chars().filter(|c| *c != ' ').collect();
            if a.chars().next() == joined.chars().next() && is_subsequence(&a, &joined) {
                return true;
            }
        }
    }
    // another town's name in front
    if !at.is_none() {
        let w: Vec<&str> = n.split(' ').filter(|w| !w.is_empty()).collect();
        for k in (1..=3usize.min(w.len())).rev() {
            let towns = reg.towns_named(&w[..k].join(" "));
            if !towns.is_empty() {
                return towns.iter().any(|&(middle, stops)| {
                    let d = middle.dist_m(&at);
                    d <= OTHER_TOWN_M || (d <= BIG_TOWN_M && stops >= BIG_TOWN)
                });
            }
        }
    }
    false
}

/// The name a station is shown by: `name` as its feed writes it, with `town` in front unless it says it.
/// `None`: as written.
///
/// `registered`: the registry's own name of the station, where the registry writes its names with the place in
/// front ([`Registry::names_say_place`]). Where the feed's name does not say the town and that one does, that one
/// is shown: Austria's sets write 215 of 34,519 stations otherwise than their register ("Altlenzing Starzing" in
/// Alt-Lenzing, "Unterstiftung Bundesstraße" in Bad Leonfelden, eight of Vienna's without "Wien"), and the
/// register's "Alt-Lenzing Starzing" reads better than "Alt-Lenzing Altlenzing Starzing".
pub(crate) fn shown(name: &str, town: &str, at: LatLon, reg: &dyn Registry, registered: Option<&str>) -> Option<String> {
    if town.is_empty() || name.is_empty() || says_town(name, town, at, reg) {
        return None;
    }
    match registered.map(str::trim) {
        Some(r) if !r.is_empty() && r != name && says_town(r, town, at, reg) => Some(r.to_string()),
        _ => Some(format!("{town} {name}")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::registry::{NoRegistry, Point};
    use kante_core::PosSource;

    /// Two towns: Göttingen (big) 3 km from the first place asked from, Berg (small) 17 km from it.
    struct Towns;
    impl Registry for Towns {
        fn source(&self) -> PosSource {
            PosSource::ZhvQuay
        }
        fn point(&self, _id: &str) -> Option<Point<'_>> {
            None
        }
        fn towns_named(&self, phrase: &str) -> Vec<(LatLon, u32)> {
            match phrase {
                "gottingen" => vec![(LatLon::from_deg(51.53, 9.93), 291)],
                "berlin" => vec![(LatLon::from_deg(51.40, 9.93), 3148)],
                "berg" => vec![(LatLon::from_deg(51.38, 9.93), 12), (LatLon::from_deg(48.0, 11.0), 30)],
                _ => Vec::new(),
            }
        }
        fn len(&self) -> usize {
            0
        }
    }

    #[test]
    fn cores() {
        for (town, c) in [
            ("Frankfurt am Main", "frankfurt"),
            ("Bad Homburg v. d. Höhe", "bad homburg"),
            ("Neumarkt i.d. OPf.", "neumarkt"),
            ("Schöneck/Vogtl.", "schoneck"),
            ("Ellwangen (Jagst)", "ellwangen"),
            ("Hohe Börde", "hohe borde"),
            ("Villingen-Schwenningen", "villingen schwenningen"),
            ("Leinefelde-Worbis, Stadt", "leinefelde worbis"),
            ("St. Georgen im Schwarzwald", "st georgen"),
            ("Sankt Augustin", "st augustin"),
            ("Rottenburg a.d. Laaber", "rottenburg"),
        ] {
            assert_eq!(town_phrase(town), c, "{town}");
        }
        assert_eq!((town_name("Suhl, Stadt"), town_name("-"), town_name(" Stuttgart ")), ("Suhl", "", "Stuttgart"));
        assert_eq!((town_by_key("at:49:1349"), town_by_key("at:43:5001")), ("Wien", ""));
    }

    #[test]
    fn the_town_in_a_name() {
        let at = LatLon::from_deg(51.53, 9.90);
        for (name, town, says) in [
            ("Hauptbahnhof", "Stuttgart", false),
            ("Stuttgart-Vaihingen", "Stuttgart", true),
            ("Stuttgarter Straße", "Stuttgart", false),
            ("Frankfurt (Main) Hbf", "Frankfurt am Main", true),
            ("Am Main", "Frankfurt am Main", false),
            ("Homburg Bahnhof", "Bad Homburg v. d. Höhe", true),
            ("Schwenningen Bahnhof", "Villingen-Schwenningen", true),
            ("Bergstraße", "Berg", false),
            ("Sindelf. Mercedes-Benz Hst. D", "Sindelfingen", true),
            ("Riedhof (b. Seubersd.)", "Seubersdorf i.d. OPf.", true),
            ("Lüd., Brügge", "Lüdenscheid", true),
            ("MA-Friedrichsfeld, Südbahnhof", "Mannheim", true),
            ("RW-Wiedenbrück, Hellingrottstraße", "Rheda-Wiedenbrück", true),
            ("S-Bahnhof", "Stuttgart", false),
            ("E-Werk", "Erlangen", false),
            ("Abzw. Gewerbegebiet", "Abtsgmünd", false),
            ("Kirchohsen, Hauptstraße", "Emmerthal", false),
            ("St. Georgen Bahnhof", "Sankt Georgen im Schwarzwald", true),
            // named after the town next door; after a big one further off; not after a village that far, nor
            // after a town of that name at the other end of the country
            ("Göttingen Siekanger", "Rosdorf", true),
            ("Berlin, Lichtenrader Chaussee", "Rosdorf", true),
            ("Berg, Siedlung", "Rosdorf", false),
        ] {
            assert_eq!(says_town(name, town, at, &Towns), says, "{name} in {town}");
        }
        assert_eq!(shown("Hauptbahnhof", "Stuttgart", at, &NoRegistry, None).as_deref(), Some("Stuttgart Hauptbahnhof"));
        assert_eq!(shown("Karlsplatz", "Wien", at, &NoRegistry, None).as_deref(), Some("Wien Karlsplatz"));
        assert_eq!(shown("Wien Hbf", "Wien", at, &NoRegistry, None), None);
        assert_eq!(shown("Dorf", "", at, &NoRegistry, None), None);
        // the registry's own name, where that says the place and the feed's does not
        assert_eq!(shown("Altlenzing Starzing", "Alt-Lenzing", at, &NoRegistry, Some("Alt-Lenzing Starzing")).as_deref(), Some("Alt-Lenzing Starzing"));
        assert_eq!(shown("Aßmayergasse", "Wien", at, &NoRegistry, Some("Wien Aßmayergasse")).as_deref(), Some("Wien Aßmayergasse"));
        assert_eq!(shown("Aßmayergasse", "Wien", at, &NoRegistry, Some("Aßmayergasse")).as_deref(), Some("Wien Aßmayergasse"));
        assert_eq!(shown("Wien Karlsplatz", "Wien", at, &NoRegistry, Some("Wien Karlsplatz U")), None);
    }
}
