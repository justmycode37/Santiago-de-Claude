//! Generated `kante.v1` protobuf wire types and string mappings for engine enums.

#[allow(clippy::all, clippy::pedantic)]
mod generated { include!(concat!(env!("OUT_DIR"), "/kante.v1.rs")); }
pub use generated::*;

impl Coord {
    pub fn lat(self) -> f64 { f64::from(self.lat_e7) / 1e7 }
    pub fn lon(self) -> f64 { f64::from(self.lon_e7) / 1e7 }
}

const MODES: &[(Mode, &str)] = &[
    (Mode::Rail, "rail"), (Mode::Tram, "tram"), (Mode::Bus, "bus"), (Mode::Metro, "metro"),
    (Mode::Boat, "boat"), (Mode::Funicular, "funicular"), (Mode::Cableway, "cableway"),
    (Mode::Rack, "rack"), (Mode::Lift, "lift"), (Mode::OnDemand, "ondemand"), (Mode::Other, "other"),
];

pub fn mode(word: &str) -> Mode { MODES.iter().find_map(|&(m, w)| (w == word).then_some(m)).unwrap_or(Mode::Unspecified) }

pub fn mode_word(m: Mode) -> Option<&'static str> { MODES.iter().find_map(|&(k, w)| (k == m).then_some(w)) }

pub fn precision(word: &str) -> QuayPrecision {
    match word { "edge" => QuayPrecision::Edge, "edge-at-station" => QuayPrecision::EdgeAtStation, "station" => QuayPrecision::Station, _ => QuayPrecision::Unspecified }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_mode_has_its_word() {
        for &(m, _) in MODES { assert_eq!(mode(mode_word(m).unwrap()), m); }
        assert_eq!((mode_word(Mode::Unspecified), mode("train")), (None, Mode::Unspecified));
        assert_eq!((precision("edge-at-station"), precision("")), (QuayPrecision::EdgeAtStation, QuayPrecision::Unspecified));
    }
}
