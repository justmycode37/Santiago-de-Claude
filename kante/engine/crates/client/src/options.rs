use kante_core::{HillsPref, StairsPref, WalkProfile};
use serde::Deserialize;

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
pub(crate) struct Options {
    pub arrive_by: bool,
    pub earlier: bool,
    pub window: Option<i32>,
    pub walk_speed: Option<f32>,
    pub max_walk_min: Option<i32>,
    pub transfer_margin_s: Option<i32>,
    pub max_transfers: Option<u8>,
    pub modes: Vec<u8>,
    pub stairs: u8,
    pub escalators: Option<bool>,
    pub wheelchair: bool,
    pub hills: u8,
    pub via: Vec<(String, i32)>,
    pub onboard: Option<(String, String, Option<u16>)>,
}
impl Options {
    pub fn limit(&self) -> i32 {
        self.max_walk_min.unwrap_or(15).clamp(1, 60) * 60
    }
    pub fn profile(&self) -> WalkProfile {
        let mut p = WalkProfile::normal(
            self.walk_speed
                .unwrap_or(kante_core::DEFAULT_SPEED_MPS)
                .clamp(0.3, 3.),
        );
        p.wheelchair = self.wheelchair;
        p.stairs = match self.stairs {
            _ if self.wheelchair => StairsPref::Never,
            3 => StairsPref::Never,
            2 => StairsPref::Avoid,
            _ => StairsPref::Ok,
        };
        p.escalators = self.escalators.unwrap_or(true) && !self.wheelchair;
        p.hills = match self.hills {
            1 => HillsPref::Ignore,
            3 => HillsPref::Avoid,
            _ => HillsPref::Normal,
        };
        p
    }
}
