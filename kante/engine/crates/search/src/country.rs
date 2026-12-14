//! The country a query names ("steg liechtenstein", "bern schweiz") and the country a result is in.
//!
//! A regional extract supplies the country of its places. The Swiss extract also covers Liechtenstein.
//! Stations can be in a different country from the feed which lists them, so prefer their IFOPT prefix.

use crate::text;
use kante_core::LatLon;
use std::sync::OnceLock;

#[derive(Clone, Copy, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub enum Country {
    Switzerland,
    Liechtenstein,
    Germany,
    Austria,
}

/// What people type for each country, in the languages of the two (and English). Not the abbreviations ("CH",
/// "FL", "LI"), which are also parts of names and addresses.
const WORDS: &[(&str, Country)] = &[
    ("deutschland", Country::Germany),
    ("germany", Country::Germany),
    ("allemagne", Country::Germany),
    ("germania", Country::Germany),
    ("tudestga", Country::Germany),
    ("osterreich", Country::Austria),
    ("austria", Country::Austria),
    ("autriche", Country::Austria),
    ("schweiz", Country::Switzerland),
    ("suisse", Country::Switzerland),
    ("svizzera", Country::Switzerland),
    ("svizra", Country::Switzerland),
    ("switzerland", Country::Switzerland),
    ("liechtenstein", Country::Liechtenstein),
    ("furstentum", Country::Liechtenstein),
];

fn words() -> &'static [(String, Country)] {
    static W: OnceLock<Vec<(String, Country)>> = OnceLock::new();
    W.get_or_init(|| {
        WORDS
            .iter()
            .map(|(w, c)| {
                let mut s = String::new();
                text::fold_word(w, &mut s);
                (s, *c)
            })
            .collect()
    })
}

/// The country the canonical query token `tok` names: the whole word, or — for the word still being typed (`last`)
/// — its first five letters or more ("liecht").
pub fn named(tok: &str, last: bool) -> Option<Country> {
    words()
        .iter()
        .find(|(w, _)| w == tok || (last && tok.len() >= 5 && w.starts_with(tok)))
        .map(|(_, c)| *c)
}

/// Liechtenstein's border (OpenStreetMap's, simplified to about 100 m: the Rhine keeps the Swiss villages along it
/// farther away than that), (lat, lon).
const LI_BORDER: &[(f64, f64)] = &[
    (47.0633, 9.4717), (47.0518, 9.4758), (47.0546, 9.4769), (47.0561, 9.4823), (47.0525, 9.4819), (47.0491, 9.4858),
    (47.0562, 9.4913), (47.0542, 9.4995), (47.0571, 9.5000), (47.0568, 9.5121), (47.0601, 9.5165), (47.0651, 9.5398),
    (47.0588, 9.5516), (47.0503, 9.5545), (47.0484, 9.5589), (47.0528, 9.5729), (47.0527, 9.5822), (47.0590, 9.5998),
    (47.0618, 9.6035), (47.0608, 9.6071), (47.0645, 9.6117), (47.0668, 9.6111), (47.0695, 9.6134), (47.0752, 9.6105),
    (47.0794, 9.6115), (47.0781, 9.6187), (47.0825, 9.6235), (47.0834, 9.6335), (47.0962, 9.6357), (47.1012, 9.6344),
    (47.1055, 9.6282), (47.1075, 9.6285), (47.1080, 9.6230), (47.1105, 9.6208), (47.1146, 9.6246), (47.1191, 9.6252),
    (47.1281, 9.6350), (47.1326, 9.6247), (47.1385, 9.6250), (47.1414, 9.6226), (47.1459, 9.6258), (47.1471, 9.6233),
    (47.1516, 9.6207), (47.1475, 9.6140), (47.1492, 9.6053), (47.1568, 9.6002), (47.1588, 9.6009), (47.1629, 9.5967),
    (47.1711, 9.5794), (47.1695, 9.5727), (47.1703, 9.5646), (47.1732, 9.5673), (47.1756, 9.5731), (47.1781, 9.5743),
    (47.1908, 9.5726), (47.1958, 9.5803), (47.2000, 9.5811), (47.2053, 9.5849), (47.2089, 9.5785), (47.2137, 9.5756),
    (47.2198, 9.5685), (47.2241, 9.5585), (47.2225, 9.5554), (47.2238, 9.5554), (47.2237, 9.5518), (47.2419, 9.5672),
    (47.2505, 9.5595), (47.2613, 9.5395), (47.2651, 9.5398), (47.2660, 9.5364), (47.2706, 9.5307), (47.2625, 9.5301),
    (47.2440, 9.5205), (47.2202, 9.5016), (47.2113, 9.4996), (47.1965, 9.4898), (47.1814, 9.4858), (47.1630, 9.4913),
    (47.1498, 9.4997), (47.1424, 9.5072), (47.1320, 9.5118), (47.1055, 9.5189), (47.0966, 9.5193), (47.0856, 9.5135),
    (47.0738, 9.4923), (47.0670, 9.4751),
];

/// Is `p` in Liechtenstein?
pub fn in_liechtenstein(p: LatLon) -> bool {
    let (lat, lon) = (p.lat_deg(), p.lon_deg());
    if !(47.04..=47.28).contains(&lat) || !(9.47..=9.64).contains(&lon) {
        return false;
    }
    // even-odd rule
    let mut inside = false;
    let n = LI_BORDER.len();
    for i in 0..n {
        let (a, b) = (LI_BORDER[i], LI_BORDER[(i + 1) % n]);
        if (a.0 > lat) != (b.0 > lat) && lon < a.1 + (lat - a.0) / (b.0 - a.0) * (b.1 - a.1) {
            inside = !inside;
        }
    }
    inside
}

const STATION_CODES: &[&str] = &["", "ch", "li", "de", "at"];

pub fn station_bits(code: &str) -> u16 {
    (STATION_CODES.iter().position(|&c| c == code).unwrap_or(0) as u16) << 8
}

impl Country {
    /// Its ISO 3166-1 alpha-2 code, lowercase: what `kante_core::region` names countries by.
    pub fn code(self) -> &'static str {
        match self {
            Country::Switzerland => "ch",
            Country::Liechtenstein => "li",
            Country::Germany => "de",
            Country::Austria => "at",
        }
    }
}

pub(crate) fn from_code(code: &str) -> Option<Country> {
    match code {
        "at" | "AT" => Some(Country::Austria),
        "de" | "DE" => Some(Country::Germany),
        "li" | "LI" => Some(Country::Liechtenstein),
        "ch" | "CH" => Some(Country::Switzerland),
        _ => None,
    }
}

pub fn region(region: Option<Country>, station: Option<(u16, &str)>, p: LatLon) -> Option<Country> {
    // The Austrian railway's UIC series 81 includes Schaan-Vaduz and
    // other stations physically in Liechtenstein.
    if in_liechtenstein(p) {
        return Some(Country::Liechtenstein);
    }
    let code = station.and_then(|(bits, id)| match bits >> 8 {
        0 => id.split_once(':').map(|(prefix, _)| prefix),
        i => STATION_CODES.get(i as usize).copied(),
    });
    code.and_then(from_code).or(region)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn points_and_words() {
        let ll = LatLon::from_deg;
        assert!(in_liechtenstein(ll(47.1394, 9.5228))); // Vaduz
        assert!(in_liechtenstein(ll(47.2126, 9.5233))); // Eschen
        assert!(in_liechtenstein(ll(47.1126, 9.5767))); // Steg
        assert!(!in_liechtenstein(ll(47.1690, 9.4780))); // Buchs SG, across the Rhine
        assert!(!in_liechtenstein(ll(47.2372, 9.5983))); // Feldkirch
        assert!(!in_liechtenstein(ll(47.0430, 9.4430))); // Sargans
        assert!(!in_liechtenstein(ll(46.9480, 7.4474))); // Bern
        assert_eq!(region(None, None, ll(47.1394, 9.5228)), Some(Country::Liechtenstein));
        assert_eq!(region(None, None, ll(47.52, 9.74)), None);
        assert_eq!(named("liechtenstein", false), Some(Country::Liechtenstein));
        assert_eq!(named("liecht", true), Some(Country::Liechtenstein));
        assert_eq!(named("liecht", false), None);
        assert_eq!(named("schweiz", false), Some(Country::Switzerland));
        assert_eq!(named("schwe", false), None);
        assert_eq!(named("bern", true), None);
        assert_eq!(
            region(None, Some((station_bits("at"), "Parent8101243")), ll(47.168292, 9.5077959)),
            Some(Country::Liechtenstein)
        );
        assert_eq!(region(None, Some((station_bits("de"), "Parent8014584")), ll(47.61, 7.66)), Some(Country::Germany));
    }
}
