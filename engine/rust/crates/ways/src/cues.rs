//! The same steps supply the signs on the floors and the first-person preview.
//! Compile the thresholds once so a camera can sample the line at frame rate.
use crate::numbers::{level_number, Level};
use serde::{Deserialize, Serialize};

#[derive(Deserialize)]
pub struct Cues {
    /// The floors of the station from the lowest up.
    #[serde(default)]
    pub floors: Vec<Level>,
    pub steps: Vec<Step>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Step {
    pub kind: String,
    #[serde(default)]
    pub at: f64,
    pub level: f64,
    pub to_level: f64,
    pub turn: Option<String>,
}
/// What the signs say at a step.
#[derive(Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Cue {
    /// The step that is announced there: itself if it is a stair, a lift and so on, or the next change of floor.
    pub next: Option<usize>,
    pub changes: bool,
    pub level_change: bool,
    /// On the signs of its floor, and of the one it leads to.
    pub number: f64,
    pub to_number: f64,
    begin: f64,
    pub cue_until: Option<f64>,
}

impl Cues {
    fn floor(&self, level: f64) -> f64 {
        // At a tie choose the floor farther from street level.
        self.floors
            .iter()
            .map(|l| l.id)
            .min_by(|a, b| (a - level).abs().total_cmp(&(b - level).abs()).then_with(|| b.abs().total_cmp(&a.abs())))
            .unwrap_or_else(|| level.round())
    }

    pub fn answer(&self) -> Vec<Cue> {
        let mut next = None;
        let mut cues = Vec::with_capacity(self.steps.len());
        for (i, s) in self.steps.iter().enumerate().rev() {
            let connector = !matches!(s.kind.as_str(), "walk" | "arrive");
            let level_change = self.floor(s.level) != self.floor(s.to_level);
            let changes = connector && level_change;
            if changes {
                next = Some(i);
            }
            let sign = if connector { Some(i) } else { next };
            let turns = s.turn.as_deref().is_some_and(|turn| turn != "straight");
            let cue = connector || (i > 0 && (s.kind == "arrive" || turns));
            cues.push(Cue {
                next: sign,
                changes,
                level_change,
                number: level_number(&self.floors, s.level),
                to_number: level_number(&self.floors, s.to_level),
                begin: s.at - 1e-6,
                cue_until: cue.then_some(s.at + 0.5),
            });
        }
        cues.reverse();
        cues
    }
}

/// Metres as they are said of what is ahead; nothing where it is right here.
pub fn beacon(ahead: f64) -> Option<i64> {
    let unit = if ahead < 100. { 5. } else { 10. };
    (ahead > 4.).then(|| ((ahead / unit + 0.5).floor() * unit) as i64)
}
