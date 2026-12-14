//! Where a region is, exactly: the territory of its countries, as rings of the national border.
//!
//! A region's box ([`super::Region::bounds`]) overlaps its neighbours', a stop's registry id says who numbers the
//! stop (the Swiss registry numbers thousands of stops abroad, coaches' stops have no registry id at all), and a
//! stop's feed says who publishes it. None of them says on whose ground the stop stands; the border does. A region
//! that needs to know ([`super::Region::inland`]) carries it: a file beside the region's list, made by
//! `kante/scripts/territory.py` from the national survey's data (Switzerland and Liechtenstein: swisstopo's
//! swissBOUNDARIES3D, every vertex of it; Büsingen and Campione d'Italia are holes in Switzerland's ring).
//!
//! The file, little-endian: `"KTERR1\0\0"`, `u32` countries; per country its ISO code (2 bytes, lowercase) and
//! `u16` rings; per ring `u32` points and the points (`i32` latitude, `i32` longitude, degrees × 1e7; not closed).
//! A point is in a country when it is inside an odd number of its rings.

use crate::geo::LatLon;
use std::sync::OnceLock;

const MAGIC: &[u8; 8] = b"KTERR1\0\0";
/// Bands of latitude a country's edges are sorted into, so that a point is tested against the few that pass its own.
const BANDS: usize = 4096;

/// A region's territory, read from its file when first asked.
pub struct Territory {
    raw: &'static [u8],
    countries: OnceLock<Vec<Country>>,
}

struct Country {
    code: [u8; 2],
    /// South, west, north, east: degrees × 1e7.
    bounds: [i32; 4],
    /// Per band of latitude (`BANDS` of them from south to north): its edges are `edges[off[b]..off[b + 1]]`.
    off: Vec<u32>,
    /// (lat, lon) of both ends, degrees.
    edges: Vec<[f64; 4]>,
}

impl Territory {
    pub const fn new(raw: &'static [u8]) -> Territory {
        Territory { raw, countries: OnceLock::new() }
    }

    fn countries(&self) -> &[Country] {
        self.countries.get_or_init(|| parse(self.raw).expect("the checked-in territory file parses (a test holds it to that)"))
    }

    /// The country `p` stands in ("ch", "li"), `None` outside all of the territory's.
    pub fn country(&self, p: LatLon) -> Option<[u8; 2]> {
        if p.is_none() {
            return None;
        }
        self.countries().iter().find(|c| c.contains(p)).map(|c| c.code)
    }

    pub fn contains(&self, p: LatLon) -> bool {
        self.country(p).is_some()
    }

    /// Its countries' codes, in the file's order.
    pub fn codes(&self) -> Vec<[u8; 2]> {
        self.countries().iter().map(|c| c.code).collect()
    }
}

impl std::fmt::Debug for Territory {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Territory({} bytes)", self.raw.len())
    }
}

impl Country {
    fn band(&self, lat: i32) -> usize {
        let span = (self.bounds[2] as i64 - self.bounds[0] as i64).max(1);
        (((lat as i64 - self.bounds[0] as i64) * BANDS as i64 / span).clamp(0, BANDS as i64 - 1)) as usize
    }

    fn contains(&self, p: LatLon) -> bool {
        let [s, w, n, e] = self.bounds;
        if p.lat < s || p.lat > n || p.lon < w || p.lon > e {
            return false;
        }
        let (lat, lon) = (p.lat_deg(), p.lon_deg());
        let b = self.band(p.lat);
        let mut inside = false;
        for &[alat, alon, blat, blon] in &self.edges[self.off[b] as usize..self.off[b + 1] as usize] {
            // (even-odd: the edges a ray to the east crosses; an end on the ray's latitude counts for the edge above)
            if (alat > lat) != (blat > lat) && lon < alon + (lat - alat) / (blat - alat) * (blon - alon) {
                inside = !inside;
            }
        }
        inside
    }
}

fn parse(raw: &[u8]) -> Result<Vec<Country>, String> {
    let mut at = 0usize;
    let mut take = |n: usize| -> Result<&[u8], String> {
        let s = raw.get(at..at + n).ok_or_else(|| format!("cut short at byte {at}"))?;
        at += n;
        Ok(s)
    };
    if take(8)? != MAGIC {
        return Err("not a territory file".to_string());
    }
    let n_countries = u32::from_le_bytes(take(4)?.try_into().expect("4 bytes"));
    let mut out = Vec::new();
    for _ in 0..n_countries {
        let head = take(4)?;
        let (code, n_rings) = ([head[0], head[1]], u16::from_le_bytes([head[2], head[3]]));
        if !code.iter().all(u8::is_ascii_lowercase) || n_rings == 0 {
            return Err(format!("country {:?} with {n_rings} rings", String::from_utf8_lossy(&code)));
        }
        let mut rings: Vec<Vec<(i32, i32)>> = Vec::new();
        for _ in 0..n_rings {
            let n = u32::from_le_bytes(take(4)?.try_into().expect("4 bytes")) as usize;
            if n < 3 {
                return Err(format!("a ring of {n} points"));
            }
            let pts = take(8 * n)?;
            rings.push(pts.chunks_exact(8).map(|c| (i32::from_le_bytes(c[..4].try_into().expect("4 bytes")), i32::from_le_bytes(c[4..].try_into().expect("4 bytes")))).collect());
        }
        let all = || rings.iter().flatten();
        let bounds = [
            all().map(|p| p.0).min().expect("a point"),
            all().map(|p| p.1).min().expect("a point"),
            all().map(|p| p.0).max().expect("a point"),
            all().map(|p| p.1).max().expect("a point"),
        ];
        let mut c = Country { code, bounds, off: vec![0; BANDS + 1], edges: Vec::new() };
        // every edge into every band its latitudes span
        let mut banded: Vec<(u32, [f64; 4])> = Vec::new();
        for ring in &rings {
            for (i, &a) in ring.iter().enumerate() {
                let b = ring[(i + 1) % ring.len()];
                if a.0 == b.0 {
                    continue; // along the ray: crosses nothing
                }
                let edge = [a.0 as f64 * 1e-7, a.1 as f64 * 1e-7, b.0 as f64 * 1e-7, b.1 as f64 * 1e-7];
                for band in c.band(a.0.min(b.0))..=c.band(a.0.max(b.0)) {
                    banded.push((band as u32, edge));
                }
            }
        }
        banded.sort_by_key(|e| e.0);
        for &(band, _) in &banded {
            c.off[band as usize + 1] += 1;
        }
        for b in 0..BANDS {
            c.off[b + 1] += c.off[b];
        }
        c.edges = banded.into_iter().map(|e| e.1).collect();
        out.push(c);
    }
    if at != raw.len() {
        return Err(format!("{} bytes after the last country", raw.len() - at));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::region::CH;

    fn country(lat: f64, lon: f64) -> Option<&'static str> {
        let t = CH.inland.expect("Switzerland keeps the rides inside it for its own feeds");
        t.country(LatLon::from_deg(lat, lon)).map(|c| if &c == b"ch" { "ch" } else if &c == b"li" { "li" } else { "?" })
    }

    #[test]
    fn the_file_parses_and_names_the_regions_countries() {
        let t = CH.inland.expect("a territory");
        let codes: Vec<String> = t.codes().iter().map(|c| String::from_utf8_lossy(c).into_owned()).collect();
        assert_eq!(codes, CH.countries);
        assert!(parse(&t.raw[..t.raw.len() - 1]).is_err());
        assert!(parse(b"KTERR1\0\0\x01\0\0\0").is_err());
    }

    /// On whose ground the stops at the border stand.
    #[test]
    fn stops_at_the_border() {
        // inside Switzerland
        assert_eq!(country(46.9480, 7.4474), Some("ch")); // Bern
        assert_eq!(country(47.380855, 8.537436), Some("ch")); // the coaches' "Zurich Bus Station" (no registry id)
        assert_eq!(country(47.545929, 7.588816), Some("ch")); // "Basel SBB (Meret Oppenheim-Street)"
        assert_eq!(country(47.567309, 7.606916), Some("ch")); // Basel Badischer Bahnhof: German railway, Swiss ground
        assert_eq!(country(47.581254, 7.592148), Some("ch")); // Basel, Kleinhüningen
        assert_eq!(country(47.652550, 9.169077), Some("ch")); // Kreuzlingen
        assert_eq!(country(47.654892, 9.173335), Some("ch")); // Kreuzlingen, Hauptzoll: 54 m from Konstanz
        assert_eq!(country(47.698284, 8.632756), Some("ch")); // Schaffhausen
        assert_eq!(country(47.745627, 8.702169), Some("ch")); // Thayngen
        assert_eq!(country(47.541610, 7.948842), Some("ch")); // Stein-Säckingen
        assert_eq!(country(45.832170, 9.031446), Some("ch")); // Chiasso
        assert_eq!(country(46.053252, 6.949879), Some("ch")); // Le Châtelard-Frontière
        assert_eq!(country(46.232723, 6.112038), Some("ch")); // Genève-Aéroport
        // Liechtenstein, the region's other country
        assert_eq!(country(47.139365, 9.511041), Some("li")); // the coaches' "Vaduz (Rheinparkstadion)", 160 m from the Rhine
        assert_eq!(country(47.168292, 9.507796), Some("li")); // Schaan-Vaduz (an Austrian number, 8101243)
        assert_eq!(country(47.168414, 9.478637), Some("ch")); // Buchs SG, across the Rhine
        // outside
        assert_eq!(country(47.658752, 9.177315), None); // Konstanz
        assert_eq!(country(47.696150, 8.687697), None); // Büsingen am Hochrhein: Germany, with Switzerland all round
        assert_eq!(country(45.969394, 8.970603), None); // Campione d'Italia
        assert_eq!(country(46.215819, 10.165677), None); // Tirano: a Swiss number (ch:1:sloid:9369), Italian ground
        assert_eq!(country(47.654886, 8.575372), None); // Jestetten: a Swiss number, German ground
        assert_eq!(country(47.5990, 7.5320), None); // EuroAirport: France
        assert_eq!(country(47.593965, 7.608416), None); // Weil am Rhein
        assert_eq!(country(47.621371, 8.219522), None); // Waldshut
        assert_eq!(country(47.240979, 9.604104), None); // Feldkirch
        assert_eq!(country(47.503003, 9.739624), None); // Bregenz
        assert_eq!(country(46.199344, 6.236401), None); // Annemasse
        assert_eq!(country(48.1400, 11.5580), None); // München
        assert_eq!(t_none(), None);
    }

    fn t_none() -> Option<[u8; 2]> {
        CH.inland.expect("a territory").country(LatLon::NONE)
    }
}
