//! The levels of the station the map is near, one of them at a time, open above and seen through the land (docs/map-engine.md,
//! "Levels"). Which station that is, which of its levels is shown and what is written there is decided here; the rules for it and
//! the shapes are in crates/station/src/architecture/levels. A host has the buttons, and says what a journey does there.
mod open;
mod play;
mod signs;
mod standing;
use crate::along::Along;
use crate::build::What;
use crate::camera::{mercator, TileId};
use crate::cut::metres_round;
use crate::layers::{Frame, Layer};
use crate::world::{ramp, Pass, Stage, World};
use glam::DVec2;
use kante_station::architecture::levels::guide::{self, Shown, State};
use kante_station::architecture::levels::place::Near;
pub(crate) use open::Open;
use play::{Indoor, Play};
use serde::Deserialize;
use serde_json::json;
use signs::Signs;
pub(crate) use standing::{read, Looked};
use standing::{Pit, Programs, Standing};

const PLACES: &str = "app:stations3d/places.json";
/// Metres beside a station within which it is looked for.
const ROOM: f64 = 120.;
/// So many are kept to come back to, with the one that is open.
const KEPT: usize = 2;

/// What the host says, each on a channel of its own.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Update {
    /// They can be looked at (`levels`).
    On(bool),
    /// One was chosen (`levels.choice`).
    Choice(Option<Choice>),
    /// What the traveller does here (`levels.play`).
    Play(Option<Box<Play>>),
    /// What the phone's sensors say (`levels.indoor`).
    Indoor(Option<Indoor>),
}
#[derive(Deserialize)]
struct Choice {
    station: String,
    /// `None`: the station as it is seen from outside.
    level: Option<f64>,
}

/// A station with levels to choose from: `[key, name, longitude, latitude, metres it reaches]`.
#[derive(Deserialize)]
struct Place(String, String, f64, f64, f64);
impl Place {
    /// Its files: the model and the solid, or the pack its plan is in.
    fn files(&self) -> Vec<String> {
        match self.0.strip_prefix("rail-") {
            Some(uic) => vec![format!("app:stations3d/layouts/{}.json", uic.get(..5).unwrap_or(uic))],
            None => [".js", ".solid.js"].map(|end| format!("app:stations3d/{}{end}", self.0)).into(),
        }
    }
    /// A small one fills the picture as well as a large one.
    fn zoom(&self) -> f64 {
        (17.6 - (self.4 / 110.).max(1.).log2()).clamp(16.3, 17.6)
    }
}

#[derive(Default)]
pub struct Levels {
    is_on: bool,
    places: Option<Vec<Place>>,
    /// Those there are, the last to be used at the end; and by their numbers in `places` those that have no levels, or whose
    /// files are not there.
    ready: Vec<Standing>,
    none: Vec<usize>,
    /// The one whose files are on their way.
    coming: Option<usize>,
    /// The one whose levels can be chosen.
    near: Option<usize>,
    /// A level that was chosen before its station was there.
    choice: Option<Choice>,
    play: Option<Box<Play>>,
    /// What that is at the station of this number.
    here: Option<(usize, Option<guide::Play>)>,
    indoor: Option<Indoor>,
    guide: State,
    shown: Shown,
    pit: Pit,
    signs: Signs,
    programs: Option<Programs>,
    now: f64,
}

/// A number in `places` as what the job is for.
fn id(n: usize) -> TileId {
    TileId { z: 0, x: n as u32, y: 0 }
}

impl Levels {
    fn standing(&self, n: Option<usize>) -> Option<&Standing> {
        self.ready.iter().find(|s| Some(s.n) == n)
    }
    /// The station a place is at.
    fn nearest(&self, p: DVec2) -> Option<usize> {
        let metres = metres_round(p);
        let far = |(n, at): (usize, &Place)| (p.distance(mercator(at.2, at.3)) * metres / (at.4 + ROOM), n);
        let all = self.places.iter().flatten().enumerate().map(far);
        all.filter(|(far, _)| *far < 1.).min_by(|a, b| a.0.total_cmp(&b.0)).map(|(_, n)| n)
    }

    /// Which station the map is at now.
    fn look(&mut self, world: &mut World) {
        let (at, zoom) = (world.eye.camera.middle, world.eye.camera.zoom);
        let away = |n: Option<usize>| self.standing(n).map(|s| s.away(at));
        let there = self.nearest(at);
        let other = there.filter(|n| Some(*n) != self.near);
        let now = Near { zoom, standing: away(self.near), other: away(other) }.shown();
        self.coming = None;
        if !self.is_on || !(now.stays || now.comes) {
            self.near = None;
        }
        if self.is_on && self.places.is_none() {
            world.ask(PLACES.into());
        }
        if !self.is_on || !now.asks {
            return;
        }
        let Some(n) = other.filter(|n| !self.none.contains(n)) else { return };
        let Some(at) = self.ready.iter().position(|s| s.n == n) else {
            let place = &self.places.as_ref().expect("it is one of them")[n];
            let addresses = place.files();
            self.coming = Some(n);
            world.makes.push((What::Levels, id(n), addresses, Some(place.0.clone().into_bytes())));
            return;
        };
        if now.comes {
            // (the last to be used is the last to go)
            let own = self.ready.remove(at);
            self.ready.push(own);
            (self.near, self.guide) = (Some(n), State::default());
        }
    }

    /// Which of its levels is shown.
    fn follow(&mut self) {
        let near = self.near;
        let Some(s) = self.ready.iter().find(|s| Some(s.n) == near) else {
            self.shown = Shown::default();
            return;
        };
        if self.here.as_ref().is_none_or(|h| h.0 != s.n) {
            self.here = Some((s.n, self.play.as_ref().and_then(|p| p.at(s))));
        }
        let play = self.here.as_ref().and_then(|h| h.1.as_ref());
        let floors: Vec<_> = s.scene.floors.iter().map(|f| f.id).collect();
        let indoor = self.indoor.as_ref().map(|i| (i.level, i.matched));
        self.shown = self.guide.follow(&floors, play, indoor, self.now);
        if let Some(c) = self.choice.take_if(|c| c.station == s.scene.key) {
            self.shown = Shown { here: self.shown.here, ..self.guide.choose(c.level) };
        }
        self.pit.wanted = self.shown.level.and_then(|l| floors.iter().position(|f| *f == l));
    }

    fn state(&self) -> String {
        let key = |n: usize| self.places.as_ref().and_then(|p| Some(&p.get(n)?.0));
        let station = self.standing(self.near).map(|s| {
            let floors = s.scene.floors.iter().rev();
            let floors: Vec<_> = floors.map(|f| json!({"id": f.id, "tag": f.tag, "name": f.name})).collect();
            json!({"key": s.scene.key, "name": s.scene.name, "sources": s.scene.sources, "floors": floors})
        });
        let Shown { level, here, by_hand, .. } = self.shown;
        let none: Vec<_> = self.none.iter().filter_map(|n| key(*n)).collect();
        json!({"station": station, "level": level, "here": here, "byHand": by_hand, "none": none,
            "coming": self.coming.and_then(key)})
        .to_string()
    }
    fn places(&self) -> Option<String> {
        let row = |p: &Place| json!({"key": p.0, "name": p.1, "at": [p.2, p.3], "zoom": p.zoom()});
        Some(json!(self.places.as_ref()?.iter().map(row).collect::<Vec<_>>()).to_string())
    }
}

impl Layer for Levels {
    fn update(&mut self, json: &str) -> bool {
        match serde_json::from_str(json) {
            Ok(Update::On(is_on)) => self.is_on = is_on,
            Ok(Update::Choice(choice)) => self.choice = choice,
            Ok(Update::Play(play)) => (self.play, self.here) = (play, None),
            Ok(Update::Indoor(indoor)) => self.indoor = indoor,
            Err(_) => return false,
        }
        true
    }
    fn along(&self, along: &mut Along) {
        along.is_deep = self.shown.level.is_some();
    }
    fn draw(&mut self, frame: &mut Frame<'_>) -> bool {
        let Some((n, floor)) = self.pit.shown() else {
            self.signs = Signs::default();
            return false;
        };
        let Some(s) = self.ready.iter().find(|s| s.n == n) else { return false };
        frame.hide_stops(&s.scene.stops);
        frame.scene.open = self.pit.open(s, &frame.eye);
        self.signs.draw(s, floor, &self.pit, frame)
    }
    /// (its signs are the journey's to tell: `Frame::scene`)
    fn hit(&self, _: DVec2) -> Option<String> {
        None
    }
    /// - `state`: the station whose levels can be chosen, the uppermost first, the one that is shown and the one the traveller is
    ///   on; the station whose levels are on their way, and those that have none
    /// - `places`: all stations that have levels, and how near the map goes to them
    fn tell(&self, part: &str) -> Option<String> {
        match part {
            "state" => Some(self.state()),
            "places" => self.places(),
            _ => None,
        }
    }

    fn file(&mut self, address: &str, file: Option<&[u8]>, _: f64) {
        if address == PLACES {
            self.places = Some(file.and_then(|f| serde_json::from_slice(f).ok()).unwrap_or_default());
        }
    }
    fn made(&mut self, what: What, id: TileId, file: Option<&[u8]>, stage: &Stage, _: f64) {
        let n = id.x as usize;
        if what != What::Levels || self.ready.iter().any(|s| s.n == n) {
            return;
        }
        let Some(s) = file.and_then(|f| Standing::new(n, f, stage)) else {
            self.none.push(n);
            return;
        };
        self.ready.push(s);
        let is_used = |s: &Standing| Some(s.n) == self.near || Some(s.n) == self.pit.station() || s.n == n;
        while let Some(i) = self.ready.iter().position(|s| !is_used(s)).filter(|_| self.ready.len() > KEPT) {
            self.ready.remove(i);
        }
    }

    fn stand(&mut self, world: &mut World<'_>) -> bool {
        self.now = world.now;
        self.look(world);
        self.follow();
        if self.near.is_none() && self.pit.station().is_none() {
            return false;
        }
        // (flat, all of it lies on the ground: its order is that of its heights)
        let lift =
            if world.eye.has_land() { ramp(world.eye.camera.pitch, crate::world::PITCHES).max(0.02) } else { 0.02 };
        let moves = self.pit.stand(&mut self.ready, self.near, lift, world);
        if self.programs.is_none() && self.pit.is_open() {
            self.programs = Some(Programs::new(world.stage));
        }
        moves
    }
    fn solid(&self, pass: &mut Pass<'_, '_>) {
        if let (Some(p), Some(s)) = (&self.programs, self.standing(self.pit.station())) {
            self.pit.solid(p, s, pass);
        }
    }
    fn over(&self, pass: &mut Pass<'_, '_>) {
        if let (Some(p), Some(s)) = (&self.programs, self.standing(self.pit.station())) {
            self.pit.over(p, s, pass);
        }
    }
    fn trim(&mut self) {
        let (near, open) = (self.near, self.pit.station());
        self.ready.retain(|s| Some(s.n) == near || Some(s.n) == open);
    }
}

#[cfg(test)]
mod tests;
