//! What reading swisstopo's downloads needs: their coordinates (LV95) and their CSV (`;`-separated, a field with a
//! `;` or `"` in it quoted, `""` for a quote inside).

use crate::geo::LatLon;

/// Swiss LV95 (E, N) → WGS84, swisstopo's approximate formulas (about 1 m).
pub fn lv95_to_wgs84(e: f64, n: f64) -> LatLon {
    let (y, x) = ((e - 2_600_000.0) / 1e6, (n - 1_200_000.0) / 1e6);
    let lon = 2.6779094 + 4.728982 * y + 0.791484 * y * x + 0.1306 * y * x * x - 0.0436 * y * y * y;
    let lat = 16.9023892 + 3.238272 * x - 0.270978 * y * y - 0.002528 * x * x - 0.0447 * y * y * x - 0.0140 * x * x * x;
    LatLon::from_deg(lat * 100.0 / 36.0, lon * 100.0 / 36.0)
}

/// Switzerland in LV95 metres.
pub const LV95_E: std::ops::RangeInclusive<f64> = 2_480_000.0..=2_840_000.0;
pub const LV95_N: std::ops::RangeInclusive<f64> = 1_070_000.0..=1_300_000.0;

/// The fields of one CSV line into `out` (cleared first). A quoted field loses its quotes; one that is not closed
/// runs to the end of the line.
pub fn split_csv(line: &str, sep: u8, out: &mut Vec<String>) {
    out.clear();
    let b = line.trim_end_matches(['\r', '\n']).as_bytes();
    let mut i = 0;
    loop {
        let mut f: Vec<u8> = Vec::new();
        if b.get(i) == Some(&b'"') {
            i += 1;
            while i < b.len() {
                if b[i] == b'"' {
                    if b.get(i + 1) == Some(&b'"') {
                        f.push(b'"');
                        i += 2;
                        continue;
                    }
                    i += 1;
                    break;
                }
                f.push(b[i]);
                i += 1;
            }
            // (anything between the closing quote and the separator is kept as it is)
            while i < b.len() && b[i] != sep {
                f.push(b[i]);
                i += 1;
            }
        } else {
            while i < b.len() && b[i] != sep {
                f.push(b[i]);
                i += 1;
            }
        }
        out.push(String::from_utf8(f).unwrap_or_else(|e| String::from_utf8_lossy(e.as_bytes()).into_owned()));
        if i >= b.len() {
            break;
        }
        i += 1; // the separator
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn csv_quotes() {
        let mut v = Vec::new();
        split_csv("a;\"Restaurationsbetrieb \"\"Tegia Bar\"\"\";;\"x;y\";z\r\n", b';', &mut v);
        assert_eq!(v, ["a", "Restaurationsbetrieb \"Tegia Bar\"", "", "x;y", "z"]);
        split_csv("", b';', &mut v);
        assert_eq!(v, [""]);
        split_csv("a;", b';', &mut v);
        assert_eq!(v, ["a", ""]);
    }

    #[test]
    fn lv95() {
        // Grellingerstrasse 31, Basel (the register's first row): the same as tools' Python formula gave
        let p = lv95_to_wgs84(2_612_677.919, 1_266_615.227);
        assert!(p.dist_m(&LatLon::from_deg(47.550133, 7.607052)) < 0.5, "{p:?}");
    }
}
