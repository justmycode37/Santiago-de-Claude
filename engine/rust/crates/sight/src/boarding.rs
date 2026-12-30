//! Permission to label a vehicle belongs to the current board and all runs with the same display.
use crate::display::Shows;
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Run {
    planned: bool,
    pickup: bool,
    departs: bool,
    serves_to: Option<bool>,
    #[serde(default)]
    live: bool,
    eta_s: Option<f64>,
    state: Option<String>,
}

#[derive(Default, Deserialize)]
pub(super) struct Boarding {
    at: Option<f64>,
    complete: bool,
    #[serde(default)]
    unavailable: bool,
    #[serde(default)]
    through: bool,
    // The wanted ride is display zero. Board runs follow in display order.
    runs: Vec<Run>,
    #[serde(skip)]
    pub blocked: Option<&'static str>,
}

impl Boarding {
    pub fn prepare(&mut self, displays: &[Option<String>], wanted: Option<usize>) {
        let own = displays.first().and_then(Option::as_ref);
        let same: Vec<_> = self
            .runs
            .iter()
            .zip(displays.iter().skip(1))
            .filter_map(|(run, name)| (name.as_ref() == own).then_some(run))
            .collect();
        self.blocked = if self.at.is_none() {
            Some("no_board")
        } else if !self.complete {
            Some("board_incomplete")
        } else if self.unavailable {
            Some("ride_unavailable")
        } else if wanted != Some(0) || own.is_none() || same.is_empty() || self.runs.len() + 1 != displays.len() {
            Some("no_such_run_due")
        } else if same.iter().any(|r| !r.departs || !r.pickup) {
            Some("a_run_cannot_be_boarded_here")
        } else if same.iter().any(|r| r.serves_to == Some(false)) {
            Some("a_run_skips_your_stop")
        } else if same.iter().any(|r| !r.planned && (self.through || r.serves_to.is_none())) {
            // A through ride continues beyond the trip ID that servesTo can check.
            Some("stop_served_unknown")
        } else {
            None
        }
    }

    pub fn verdict(&self, shows: &Shows, frames: usize, now: f64) -> (&'static str, &'static str) {
        let Some(at) = self.at else {
            return ("neutral", "no_board");
        };
        if !(0.0..=40.).contains(&(now - at)) {
            return ("neutral", "board_stale");
        }
        if matches!(shows, Shows::One(one) if one.wanted) {
            return match self.blocked {
                Some(why) => ("neutral", why),
                None => ("green", "display_matches"),
            };
        }
        if frames < 2 {
            // No listed departure ends at this intermediate stop. One frame cannot even name it.
            return (if matches!(shows, Shows::EndsBefore(_)) { "none" } else { "neutral" }, "one_frame_only");
        }
        match shows {
            Shows::OutOfService => ("red", "out_of_service"),
            Shows::EndsBefore(_) => ("red", "display_short_turn_before_alighting"),
            Shows::One(one) if one.ends_before.is_some() => ("red", "display_short_turn_before_alighting"),
            Shows::One(_) | Shows::NotWanted(_) => ("red", "display_matches_other_departure"),
            _ => ("none", "no_read"),
        }
    }

    // Arrival times only order the alternative names, never change identity or boarding permission.
    pub fn rank(&self, group: &[usize], now: f64) -> u8 {
        let Some(at) = self.at else { return 3 };
        group
            .iter()
            .filter_map(|i| self.runs.get(i.checked_sub(1)?))
            .map(|run| {
                let Some(eta) = run.eta_s.filter(|_| run.live) else { return 3 };
                let eta = eta - (now - at);
                if run.state.as_deref() == Some("at-stop") {
                    10
                } else if run.state.as_deref() == Some("departed") || eta < -60. {
                    if eta > -120. {
                        3
                    } else {
                        1
                    }
                } else if eta <= 60. {
                    9
                } else if eta <= 180. {
                    6
                } else if eta <= 300. {
                    3
                } else {
                    1
                }
            })
            .max()
            .unwrap_or(3)
    }
}
