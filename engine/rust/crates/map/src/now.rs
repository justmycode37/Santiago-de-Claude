//! The map as it was after a frame, in numbers: what a host asks of the camera, it can ask of them, on any thread and
//! without the map. So no platform has projections, fits or thresholds of its own.
use crate::aim::Goal;
use crate::camera::{lon_lat, mercator, Camera};
use crate::map::Map;
use crate::touch::{Tilt, Touch};
use glam::DVec2;

/// How far the map has got.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u8)]
pub enum State {
    /// It has no surface.
    Waits,
    /// It draws, and there is more to come.
    Draws,
    /// All that is in sight is drawn as it stays.
    Whole,
    /// It draws what it has. Files of what is in sight cannot be had now; they are asked for again.
    HeldUp,
    /// The graphics chip was taken away, or something went wrong. With the next frame it begins again, and keeps all it was told.
    Lost,
    /// It cannot be drawn here. It is tried again when it is shown on a surface once more.
    Failed,
}

pub const MOVES: u8 = 1;
pub const HELD: u8 = 2;
pub const FOLLOWS: u8 = 4;

/// Points from the top left, degrees, seconds. (All of it is one kind of number, so that it crosses into every language.)
#[repr(C)]
#[derive(Clone, Copy, Debug, Default, PartialEq, bytemuck::Pod, bytemuck::Zeroable)]
pub struct Now {
    pub lon: f64,
    pub lat: f64,
    pub zoom: f64,
    pub bearing: f64,
    pub pitch: f64,
    pub width: f64,
    pub height: f64,
    /// What covers the map at its edges.
    pub left: f64,
    pub top: f64,
    pub right: f64,
    pub bottom: f64,
    /// Metres above the sea of the ground the camera turns about; 0 while the map is flat.
    pub elevation: f64,
    /// How it was chosen to lie from near, 0: flat; and from which zoom on it lies so.
    pub tilt: f64,
    pub tilt_from: f64,
    /// `State`.
    pub state: f64,
    /// `MOVES`: the camera does, or a hand has it; `HELD`: a hand has it; `FOLLOWS`: it goes along with something.
    pub flags: f64,
    /// When the next frame has to come though nothing moves and nobody touches the map; 0: none has to.
    pub due: f64,
}

impl Now {
    pub fn of(camera: &Camera, touch: &Touch, state: State) -> Self {
        let [lon, lat] = lon_lat(camera.middle);
        let [left, top, right, bottom] = camera.covered;
        let tilt = touch.chosen();
        let flag = |on: bool, bit: u8| if on { bit } else { 0 };
        let flags = flag(touch.is_moving(), MOVES) | flag(touch.is_held(), HELD) | flag(touch.is_following(), FOLLOWS);
        Self {
            lon,
            lat,
            zoom: camera.zoom,
            bearing: camera.bearing,
            pitch: camera.pitch,
            width: camera.size.x,
            height: camera.size.y,
            left,
            top,
            right,
            bottom,
            elevation: 0.,
            tilt: tilt.map_or(0., |t| t.chosen),
            tilt_from: tilt.map_or(0., |t| t.from),
            state: f64::from(state as u8),
            flags: f64::from(flags),
            due: touch.due().unwrap_or(0.),
        }
    }
    pub fn of_map(map: &Map, state: State) -> Self {
        Self { elevation: map.elevation(), due: map.due().unwrap_or(0.), ..Self::of(&map.camera, &map.touch, state) }
    }

    fn camera(&self) -> Camera {
        Camera {
            middle: mercator(self.lon, self.lat),
            zoom: self.zoom,
            bearing: self.bearing,
            pitch: self.pitch,
            size: DVec2::new(self.width, self.height).max(DVec2::ONE),
            covered: [self.left, self.top, self.right, self.bottom],
        }
    }

    /// The pitch it is chosen to have at a zoom.
    pub fn lies(&self, zoom: f64) -> f64 {
        if self.tilt > 0. {
            Tilt { chosen: self.tilt, from: self.tilt_from }.at(zoom)
        } else {
            0.
        }
    }
    /// Where a place is on the screen; `None` behind the eye. On the land `Map::spot` knows it exactly.
    pub fn spot(&self, lon: f64, lat: f64) -> Option<DVec2> {
        let c = self.camera();
        c.see(&c.clip(), mercator(lon, lat)).map(|s| s.0)
    }
    /// Longitude and latitude at a point of the screen; over the horizon `None`.
    pub fn place(&self, at: DVec2) -> Option<[f64; 2]> {
        self.camera().place(at).map(lon_lat)
    }
    /// West, south, east and north of all ground in sight.
    pub fn bounds(&self) -> [f64; 4] {
        self.camera().bounds()
    }
    /// Whether all places (longitude, latitude) are in the part that `edges` (left, top, right, bottom) leave free.
    pub fn shows(&self, places: &[[f64; 2]], edges: [f64; 4]) -> bool {
        let c = self.camera();
        let (clip, [low, high]) = (c.clip(), c.free(edges));
        places
            .iter()
            .all(|p| c.see(&clip, mercator(p[0], p[1])).is_some_and(|(s, _)| s.cmpge(low).all() && s.cmple(high).all()))
    }
    /// Whether the places a search has found, the best first, have to be fitted: the first is under what covers the
    /// edges, or none of the first five is seen.
    pub fn misses(&self, places: &[[f64; 2]], edges: [f64; 4]) -> bool {
        let Some(first) = places.first() else { return false };
        let is_seen = |p: &[f64; 2], edges| self.shows(std::slice::from_ref(p), edges);
        is_seen(first, [0.; 4]) && !is_seen(first, edges) || !places.iter().take(5).any(|p| is_seen(p, edges))
    }
    /// To show all places so far `apart` from what is `covered` (`Touch::show`) would change nothing worth a move: from
    /// north, and tilted as it was chosen to lie, they are seen already, about as large as they could be.
    pub fn holds(&self, places: &[[f64; 2]], covered: [f64; 4], apart: [f64; 4], nearest: f64) -> bool {
        let goal =
            Goal::Places { places: places.iter().map(|p| mercator(p[0], p[1])).collect(), apart, nearest, bearing: 0. };
        let is_plain = (self.pitch - self.lies(self.zoom)).abs() < 1. && self.bearing.abs() < 1.;
        let best = || goal.with(&self.camera(), covered, |z| self.lies(z));
        is_plain
            && self.shows(places, covered.map(|c| c + WELL))
            && best().is_some_and(|b| b.zoom - self.zoom <= LARGER)
    }
    /// The view that shows all places between `edges`, no nearer than `nearest`, tilted as it was chosen to lie there:
    /// longitude, latitude, zoom, bearing, pitch. `None`: there are no places.
    pub fn fit(&self, places: &[[f64; 2]], edges: [f64; 4], nearest: f64, bearing: f64) -> Option<[f64; 5]> {
        let places: Vec<DVec2> = places.iter().map(|p| mercator(p[0], p[1])).collect();
        let c = Camera { bearing, ..self.camera() }.fit(&places, edges, nearest, |z| self.lies(z))?;
        let [lon, lat] = lon_lat(c.middle);
        Some([lon, lat, c.zoom, c.bearing, c.pitch])
    }
}

/// Points at the edges that stay free of what is seen well, and steps of zoom that would make it little larger.
const WELL: f64 = 16.;
const LARGER: f64 = 0.6;

#[cfg(test)]
mod tests {
    use super::*;

    fn now() -> Now {
        let size = DVec2::new(390., 844.);
        let c = Camera { middle: mercator(7.44, 46.95), zoom: 15., bearing: 30., pitch: 45., size, covered: [0.; 4] };
        let (c, mut touch) = Map::begin(c);
        touch.set_tilt(Some(Tilt::default()));
        Now::of(&c, &touch, State::Draws)
    }

    #[test]
    fn it_answers_what_the_map_would() {
        let n = now();
        assert_eq!((n.state, n.due, size_of::<Now>()), (1., 0., 17 * 8));
        assert!(n.spot(7.44, 46.95).unwrap().distance(DVec2::new(195., 422.)) < 1e-6);
        let there = n.place(DVec2::new(100., 700.)).unwrap();
        assert!(n.spot(there[0], there[1]).unwrap().distance(DVec2::new(100., 700.)) < 1e-3);
        let [west, south, east, north] = n.bounds();
        assert!(west < there[0] && there[0] < east && south < there[1] && there[1] < north);
        assert_eq!((n.lies(15.), n.lies(10.)), (45., 0.));
    }

    #[test]
    fn what_is_seen_well_needs_no_move() {
        let size = DVec2::new(402., 874.);
        let mut c =
            Camera { middle: DVec2::ZERO, zoom: 9., bearing: 0., pitch: 0., size, covered: [0., 74., 0., 300.] };
        let ends = [[7.40, 46.94], [7.48, 46.96]];
        let goal = |places: &[[f64; 2]]| {
            let places = places.iter().map(|p| mercator(p[0], p[1])).collect();
            Goal::Places { places, apart: [38.; 4], nearest: 17., bearing: 0. }
        };
        c = goal(&ends).with(&c, c.covered, |_| 0.).unwrap();
        let holds = |c: Camera, places: &[[f64; 2]]| {
            Now::of(&c, &Touch::default(), State::Whole).holds(places, c.covered, [38.; 4], 17.)
        };
        assert!(holds(c, &ends));
        assert!(holds(c, &[[7.396, 46.935], [7.48, 46.965]]), "a way that goes round a little");
        assert!(
            !holds(c, &[[7.34, 46.94], [7.48, 46.96]]) && !holds(c, &[[7.40, 46.80], [7.48, 46.96]]),
            "out of sight"
        );
        assert!(!holds(Camera { zoom: c.zoom - 1., ..c }, &ends), "much too small");
        assert!(!holds(Camera { bearing: 20., ..c }, &ends) && !holds(Camera { pitch: 45., ..c }, &ends));
        // Tilted as it was chosen to lie there it is no other view, however much that is.
        let mut tilted = Touch::default();
        tilted.set_tilt(Some(Tilt { chosen: 30., from: 9. }));
        let near = [[7.43, 46.948], [7.45, 46.952]];
        let c = goal(&near).with(&c, c.covered, |z| tilted.lies(z)).unwrap();
        let lies = |c: &Camera| Now::of(c, &tilted, State::Whole).holds(&near, c.covered, [38.; 4], 17.);
        assert!(c.pitch > 20. && lies(&c) && !lies(&Camera { pitch: 0., ..c }));
        // Both ends at one place: as near as it goes.
        let here = [[7.4, 46.9], [7.4, 46.9]];
        assert!(holds(goal(&here).with(&c, c.covered, |_| 0.).unwrap(), &here));
    }

    #[test]
    fn found_places_are_fitted_when_the_first_is_covered_or_none_is_seen() {
        let n = Now { bearing: 0., pitch: 0., ..now() };
        let at = |x: f64, y: f64| n.place(DVec2::new(x, y)).unwrap();
        let (free, covered, away) = (at(200., 300.), at(200., 800.), at(2000., 300.));
        let edges = [0., 0., 0., 400.];
        assert!(!n.misses(&[], edges) && !n.misses(&[free, away], edges));
        assert!(n.misses(&[covered, free], edges));
        assert!(!n.misses(&[away, away, away, away, free], edges));
        assert!(n.misses(&[away, away, away, away, away, free], edges));
    }

    #[test]
    fn what_it_fits_it_shows_and_far_away_it_lies_flat() {
        let n = now();
        let places = [[7.44, 46.95], [8.54, 47.38]];
        let edges = [20., 100., 20., 400.];
        assert!(!n.shows(&places, edges));
        let [lon, lat, zoom, bearing, pitch] = n.fit(&places, edges, 16., 0.).unwrap();
        assert!(zoom < 10. && (bearing, pitch) == (0., 0.));
        let there = Now { lon, lat, zoom, bearing, pitch, ..n };
        assert!(there.shows(&places, edges.map(|e| e - 1.)));
        assert!(n.fit(&[], edges, 16., 0.).is_none());
    }
}
