//! What the traveller does at a station, as a host tells it, and what that is by the levels there.
use super::standing::{Standing, SCALE};
use crate::camera::mercator;
use kante_station::architecture::levels::guide::{self, Here, Part};
use serde::Deserialize;

/// The step of a journey that is followed or looked at.
#[derive(Deserialize)]
pub struct Play {
    /// Another one: what was chosen by hand is over.
    step: String,
    /// They are on it; else it is only looked at.
    followed: bool,
    /// The lines of the walk; of a ride, those of the walk to it.
    #[serde(default)]
    walk: Vec<Line>,
    /// How far along the walk they are, metres.
    #[serde(default)]
    metres: f64,
    /// They board here.
    #[serde(default)]
    ride: Option<Ride>,
}
#[derive(Deserialize)]
struct Line {
    /// Longitude and latitude.
    line: Vec<[f64; 2]>,
    /// The level at each place, by the numbers of the signs.
    #[serde(default)]
    levels: Option<Vec<Option<f64>>>,
    /// The station whose model they are by, if they are not by the signs.
    #[serde(default)]
    of: Option<String>,
}
#[derive(Deserialize)]
struct Ride {
    /// "train", "tram"…, as the models have it.
    mode: Option<String>,
    #[serde(default)]
    platform: String,
    at: [f64; 2],
}
#[derive(Deserialize)]
pub struct Indoor {
    /// The level the phone's sensors are sure of.
    pub level: f64,
    /// It is that of their place on the station's own ways, which has waited long enough itself.
    #[serde(default)]
    pub matched: bool,
}

impl Play {
    /// `None`: nothing of it is at this station.
    pub fn at(&self, s: &Standing) -> Option<guide::Play> {
        let line = |l: &Line| Part {
            line: l.line.iter().map(|p| s.metres(mercator(p[0], p[1]))).collect(),
            levels: l.levels.clone(),
            levels_of: l.of.clone(),
        };
        let parts: Vec<_> = self.walk.iter().map(line).collect();
        let inside = self.walk.iter().flat_map(|l| &l.line).map(|p| s.holds(mercator(p[0], p[1])));
        let signs = s.scene.numbers.as_ref().map(|n| (n, SCALE));
        let walk = Here::new(&parts, &inside.collect::<Vec<_>>(), &s.scene.key, signs);
        let play = guide::Play {
            step: self.step.clone(),
            followed: self.followed,
            walk: None,
            metres: self.metres,
            level: None,
        };
        let Some(ride) = &self.ride else { return Some(guide::Play { walk: Some(walk?), ..play }) };
        let at = mercator(ride.at[0], ride.at[1]);
        if !s.holds(at) {
            return None;
        }
        let end = walk.and_then(|w| w.end);
        let level = s.scene.standing.board(ride.mode.as_deref(), &ride.platform, s.metres(at), end)?;
        Some(guide::Play { level: Some(level), ..play })
    }
}
