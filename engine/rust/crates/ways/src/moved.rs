//! Has a walk's endpoint changed since it was routed? Even sectors can move
//! the endpoint, though they don't make it a different platform in said.rs.
use serde::{Deserialize, Serialize};

/// A different sector or a more accurate position can invalidate directions
/// without being evidence that the passenger must change platforms.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "camelCase")]
pub enum Revision {
    Same,
    Refresh,
    Platform,
}

#[derive(Default, Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct Quay {
    pub label: String,
    pub station_id: String,
    pub id: String,
    pub sloid: String,
    pub sectors: String,
    pub level: Option<f64>,
    /// Only actual edge positions, in degrees. A station centre says nothing.
    pub pos: Option<[f64; 2]>,
}

impl Quay {
    pub fn revision(&self, was: &Self) -> Revision {
        if crate::identity::platform_changed(&was.label, &self.label) {
            Revision::Platform
        } else if self.moved_from(was) {
            Revision::Refresh
        } else {
            Revision::Same
        }
    }

    fn moved_from(&self, was: &Self) -> bool {
        let differs = |a: &str, b: &str| !a.trim().is_empty() && !b.trim().is_empty() && a != b;
        if self.label != was.label
            || differs(&self.id, &was.id)
            || differs(&self.sloid, &was.sloid)
            || differs(&self.station_id, &was.station_id)
            || differs(&self.sectors, &was.sectors)
            || self.level.zip(was.level).is_some_and(|(a, b)| a != b)
        {
            return true;
        }
        let Some(([lat, lon], [old_lat, old_lon])) = self.pos.zip(was.pos) else { return false };
        111_320. * (lat - old_lat).hypot((lon - old_lon) * lat.to_radians().cos()) > 3.
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn same_station_coordinates_do_not_prove_a_platform_is_unchanged() {
        let quay = |label: &str| Quay { label: label.into(), pos: Some([47., 8.]), ..Default::default() };
        for (was, now, expected) in [
            ("6", "6", Revision::Same),
            ("6A", "6 CD", Revision::Refresh),
            ("6 A–D", "6", Revision::Refresh),
            ("6", "", Revision::Refresh),
            ("", "6", Revision::Refresh),
            ("6A", "8A", Revision::Platform),
            ("A", "B", Revision::Platform),
            ("41/42", "41", Revision::Platform),
        ] {
            assert_eq!(quay(now).revision(&quay(was)), expected, "{was} to {now}");
        }
    }

    #[test]
    fn different_platform_or_bay() {
        let before = Quay { label: "14".into(), pos: Some([47., 8.]), ..Default::default() };
        let mut now = Quay { label: "14".into(), pos: Some([47.00001, 8.]), ..Default::default() };
        assert!(!now.moved_from(&before));
        now.label = "13".into();
        assert!(now.moved_from(&before));
        now.label = "14".into();
        now.pos = Some([47.0001, 8.]);
        assert!(now.moved_from(&before));
    }
}
