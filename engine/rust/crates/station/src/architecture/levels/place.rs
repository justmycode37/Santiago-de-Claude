//! Where a station and its tracks lie on the land, when a map is at it, and on which level one boards there.
use super::plan::Model;
use super::*;

#[derive(Serialize, Deserialize, Clone, Debug)]
pub struct Rail {
    pub line: Vec<[f64; 2]>,
    pub up: f64,
    pub floor: usize,
}
/// From where a track ends straight on to where the land is closed again: the station's plan ends before its pit does.
pub(super) fn lead_out(rails: &[Rail], is_open: impl Fn(usize, Point) -> bool) -> Vec<Rail> {
    let mut out = vec![];
    for r in rails {
        let ([first, second, ..], [.., before, last]) = (&r.line[..], &r.line[..]) else { continue };
        for (end, before) in [(*first, *second), (*last, *before)] {
            let (v, l) = (sub(end, before), len(sub(end, before)));
            if l == 0. || !is_open(r.floor, end) {
                continue;
            }
            let at = |d: usize| add(end, v, d as f64 / l);
            if let Some(d) = (5..=200).step_by(5).find(|&d| !is_open(r.floor, at(d))) {
                out.push(Rail { line: vec![end, at(d)], up: r.up, floor: r.floor });
            }
        }
    }
    out
}

/// The middle of those that lie closest together.
fn most(mut s: Vec<f64>) -> Option<f64> {
    s.sort_by(f64::total_cmp);
    let half = s.len().div_ceil(2);
    let from = (0..=s.len() - half).min_by(|&a, &b| {
        let wide = |i: usize| s.get(i + half - 1).map_or(0., |v| v - s[i]);
        wide(a).total_cmp(&wide(b))
    })?;
    s.get(from + half / 2).copied()
}
/// How high above the sea a station's level 0 is. The model only knows how far apart its floors are: its tracks over
/// the ground lie on the land; without any, its doors to the street do.
#[derive(Deserialize)]
pub struct Sea {
    /// As the scene has it: a measured street is as it is.
    pub street: Option<f64>,
    /// How high places of its tracks and its doors are over level 0, and above the sea (None: not known yet).
    pub tracks: Vec<(f64, Option<f64>)>,
    pub doors: Vec<(f64, Option<f64>)>,
    /// The tracks' heights are those of surveyed rails: a rail's head lies a hand's breadth over its bed.
    #[serde(default)]
    pub heads: bool,
}
impl Sea {
    /// None: nobody knows yet.
    pub fn height(self) -> Option<f64> {
        let at = |some: Vec<(f64, Option<f64>)>, less: f64| -> Vec<f64> {
            some.into_iter().filter_map(|(up, h)| Some(h? - up - less)).collect()
        };
        self.street.or_else(|| {
            let rails = at(self.tracks, if self.heads { 0.2 } else { 0. });
            // (a station under another has land over it: only heights many agree on count)
            most(if rails.len() >= 5 { rails } else { at(self.doors, 0.) })
        })
    }
}

/// Which station a map is at. Distances are metres from the middle of the map to the box round the station's grid.
#[derive(Deserialize)]
pub struct Near {
    pub zoom: f64,
    /// Of the station whose levels can be chosen now.
    #[serde(default)]
    pub standing: Option<f64>,
    /// Of another one that is ready.
    #[serde(default)]
    pub other: Option<f64>,
}
#[derive(Serialize)]
pub struct Nearby {
    /// The station the map is over is to be made ready.
    pub asks: bool,
    /// The one whose levels can be chosen goes on to be there.
    pub stays: bool,
    /// The other one takes its place.
    pub comes: bool,
}
impl Near {
    pub fn shown(&self) -> Nearby {
        /// From this zoom on a station is asked for, from this one its levels can be chosen, and a little further away
        /// they still can.
        const ASKS: f64 = 15.5;
        const COMES: f64 = 16.;
        const GOES: f64 = 15.7;
        /// Metres the middle of the map may be beside the station, to come to it and to stay with it.
        const NEAR: f64 = 30.;
        const FAR: f64 = 120.;
        let standing = self.standing.filter(|&d| self.zoom >= GOES && d <= FAR);
        let comes = |&d: &f64| self.zoom >= COMES && d <= NEAR && standing.is_none_or(|s| s > d);
        let comes = self.other.as_ref().is_some_and(comes);
        Nearby { asks: self.zoom >= ASKS, stays: standing.is_some() && !comes, comes }
    }
}

/// Where everything stops in a station, as a host hands it back.
#[derive(Serialize, Deserialize, Clone, Debug, Default)]
pub struct Standing {
    /// The level of each platform trains stop at.
    platforms: Vec<(String, f64)>,
    /// Where everything else stops, a metro without a number too.
    pub others: Vec<(String, Point, f64)>,
}
impl Standing {
    pub(super) fn new(m: &Model, on: impl Fn(Point) -> Point) -> Self {
        Self {
            platforms: m.trains().map(|(s, platform)| (platform.into(), s.level)).collect(),
            others: m
                .stops
                .iter()
                .filter(|s| s.train().is_none())
                .map(|s| (s.mode.clone(), on(s.xy), s.level))
                .collect(),
        }
    }
    pub fn text(&self) -> Result<String, String> {
        serde_json::to_string(self).map_err(|e| e.to_string())
    }
    /// The level a ride is boarded or left at. A train's is that of its platform; is that not known, the one its walk has
    /// there, or that of all its trains. Any other's is that of the stop nearest to it, if one of its kind is there: on a
    /// bridge over the platforms, or the street in front of the doors. (They have a "1" and a "2" as well.)
    /// - `mode`: "train", "tram"…, as the models have it. `at`: in the map's metres round the station. `walk`: the level the
    ///   walk to it ends on
    ///
    /// Returns: nothing for a train's that nobody knows.
    pub fn board(&self, mode: Option<&str>, platform: &str, at: Point, walk: Option<f64>) -> Option<f64> {
        /// Metres a stop of the model may lie beside the timetable's.
        const BESIDE: f64 = 60.;
        let is_train = mode == Some("train");
        let all = self.platforms.first().filter(|f| self.platforms.iter().all(|p| p.1 == f.1)).map(|p| p.1);
        let own = self.platform(platform).or(walk).or(all).filter(|_| is_train);
        if own.is_some() {
            return own;
        }
        let mut near: Vec<_> = self.others.iter().map(|o| (len(sub(o.1, at)), o)).filter(|o| o.0 < BESIDE).collect();
        near.sort_by(|a, b| a.0.total_cmp(&b.0));
        let best = near.iter().find(|o| Some(o.1 .0.as_str()) == mode).or(near.first());
        best.map(|o| o.1 .2).or((!is_train).then_some(0.))
    }
    /// The level of a platform: "41", "41/42", "7 AB".
    fn platform(&self, label: &str) -> Option<f64> {
        let of = |label: &str| self.platforms.iter().find(|p| p.0 == label).map(|p| p.1);
        of(label).or_else(|| of(&kante_ways::platform_key(label)))
    }
}
/// `Standing::board`.
#[derive(Deserialize)]
pub(super) struct Board {
    /// `standing` of the scene.
    standing: String,
    /// "train", "tram"…, as the models have it.
    #[serde(default)]
    mode: Option<String>,
    #[serde(default)]
    platform: String,
    /// In the map's metres round the station.
    at: Point,
    /// The level the walk to it ends on.
    #[serde(default)]
    walk: Option<f64>,
}
impl Board {
    pub fn level(&self) -> Result<Option<f64>, String> {
        let s: Standing = serde_json::from_str(&self.standing).map_err(|e| e.to_string())?;
        Ok(s.board(self.mode.as_deref(), &self.platform, self.at, self.walk))
    }
}
