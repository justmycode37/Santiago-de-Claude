use serde::{Deserialize, Serialize};

/// The limits on a measured walk from answer::said. A missing missedOverS
/// with known spare means the published change still stands.
#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Limits {
    pub spare_s: Option<f64>,
    pub tight_over_s: Option<f64>,
    pub missed_over_s: Option<f64>,
}

#[derive(Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Change {
    /// Seconds between rides, excluding planned stays, after any observed delay.
    pub room_s: f64,
    pub walk_s: f64,
    pub stay_s: f64,
    pub later_s: f64,
    pub margin_s: f64,
    pub seen: bool,
    pub said: Option<Limits>,
}

#[derive(Serialize, Debug, PartialEq)]
#[serde(rename_all = "camelCase")]
pub struct Timing {
    pub spare: f64,
    pub level: &'static str,
    pub stands: bool,
}

impl Change {
    pub fn timing(&self) -> Timing {
        let spare = self.room_s - self.walk_s;
        let stands = !self.seen
            && match &self.said {
                None => self.room_s + self.stay_s >= 0.,
                Some(c) => {
                    self.room_s >= 0.
                        && c.missed_over_s.is_none()
                        && c.spare_s.is_some_and(|s| self.later_s <= s.max(0.))
                }
            };
        // A live departure can precede its assessment. The distance between the two
        // limits still gives the required margin (zero at a place), even if both moved.
        let tight = match &self.said {
            Some(Limits { missed_over_s: Some(last), tight_over_s: Some(limit), .. }) => spare < last - limit,
            Some(Limits { tight_over_s: Some(limit), .. }) => self.walk_s + self.later_s > *limit,
            _ => spare < 120.,
        };
        let level = if !stands && (self.room_s < 0. || spare < 0.) {
            "missed"
        } else if tight || spare < self.margin_s {
            "tight"
        } else {
            "ok"
        };
        Timing { spare, level, stands }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn zurich_hb_41_42_to_14() {
        let mut change = Change {
            room_s: 180.,
            walk_s: 191.,
            said: Some(Limits { spare_s: Some(0.), tight_over_s: Some(60.), missed_over_s: None }),
            ..Default::default()
        };
        assert_eq!(change.timing(), Timing { spare: -11., level: "tight", stands: true });
        change.seen = true;
        assert_eq!(change.timing().level, "missed");
        change.seen = false;
        change.said.as_mut().unwrap().missed_over_s = Some(180.); // moved platform
        assert_eq!(change.timing().level, "missed");
        change.walk_s = 180.;
        assert_eq!(change.timing().level, "tight");
        change.walk_s = 60.;
        assert_eq!(change.timing().level, "ok");
    }
    #[test]
    fn live_times_can_overtake_the_last_assessment() {
        let mut change = Change {
            room_s: -20.,
            walk_s: 12.,
            said: Some(Limits { spare_s: Some(0.), ..Default::default() }),
            ..Default::default()
        };
        assert_eq!(change.timing().level, "missed");
        change.room_s = 500.;
        change.said.as_mut().unwrap().missed_over_s = Some(35.);
        change.walk_s = 80.;
        assert_eq!(change.timing().level, "ok");
    }

    #[test]
    fn an_earlier_departure_reduces_both_limits_before_refresh() {
        let mut change = Change {
            room_s: 60.,
            walk_s: 100.,
            said: Some(Limits { spare_s: Some(200.), tight_over_s: Some(180.), missed_over_s: Some(300.) }),
            ..Default::default()
        };
        assert_eq!(change.timing().level, "missed");
        change.room_s = 150.;
        assert_eq!(change.timing().level, "tight");
        change.room_s = 220.;
        assert_eq!(change.timing().level, "ok");
        // For a stop at a place the engine sets both limits to the same value.
        change.said.as_mut().unwrap().tight_over_s = Some(300.);
        change.room_s = 100.;
        assert_eq!(change.timing().level, "ok");
    }

    #[test]
    fn place_and_late_observation() {
        let mut change = Change {
            room_s: 100.,
            walk_s: 100.,
            said: Some(Limits { spare_s: Some(20.), tight_over_s: Some(100.), missed_over_s: Some(100.) }),
            ..Default::default()
        };
        assert_eq!(change.timing().level, "ok");
        change.said.as_mut().unwrap().missed_over_s = None;
        change.room_s = 80.;
        change.later_s = 20.;
        assert_eq!(change.timing().level, "tight");
        change.later_s = 21.;
        assert_eq!(change.timing().level, "missed");
    }
}
