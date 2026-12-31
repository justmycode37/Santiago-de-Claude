//! The same steps supply the signs on the floors and the first-person preview.
//! Compile the thresholds once so a camera can sample the line at frame rate.
use super::*;

#[derive(Deserialize)]
pub(crate) struct Cues {
    /// The floors of the station from the lowest up.
    #[serde(default)]
    floors: Vec<places::Level>,
    steps: Vec<Step>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Step {
    kind: String,
    #[serde(default)]
    at: f64,
    level: f64,
    to_level: f64,
    turn: Option<String>,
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

    pub(super) fn answer(&self) -> Value {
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
            cues.push(json!({
                "next":sign, "changes":changes, "levelChange":level_change,
                "number":places::level_number(&self.floors, s.level),
                "toNumber":places::level_number(&self.floors, s.to_level),
                "begin":s.at-1e-6, "cueUntil":cue.then_some(s.at+0.5)
            }));
        }
        cues.reverse();
        Value::Array(cues)
    }
}

pub(super) fn beacon(ahead: f64) -> Value {
    let unit = if ahead < 100. { 5. } else { 10. };
    json!((ahead > 4.).then(|| (round(ahead / unit) * unit) as i64))
}
