//! Where the map is looked at from. Places are Mercator's, x and y from 0 to 1; what is seen of them is in points from the
//! top left. The same lens as MapLibre's, so that a zoom means the same as before.
use glam::{DMat4, DVec2, DVec3, DVec4};
use std::f64::consts::PI;

/// Points of the whole world's side at zoom 0.
pub const WORLD: f64 = 512.;
/// Radians the picture is high.
const LENS: f64 = 0.6435011087932844;

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Camera {
    /// The place in the middle of the free part.
    pub middle: DVec2,
    pub zoom: f64,
    /// Degrees: which way is up, from the north clockwise; how far it is tilted.
    pub bearing: f64,
    pub pitch: f64,
    /// Points.
    pub size: DVec2,
    /// What lies over the map at its edges: left, top, right, bottom.
    pub covered: [f64; 4],
}

pub fn mercator(lon: f64, lat: f64) -> DVec2 {
    let lat = lat.clamp(-85.051129, 85.051129).to_radians();
    DVec2::new((lon + 180.) / 360., (1. - (lat.tan() + 1. / lat.cos()).ln() / PI) / 2.)
}
pub fn lon_lat(p: DVec2) -> [f64; 2] {
    [p.x * 360. - 180., (PI * (1. - 2. * p.y)).sinh().atan().to_degrees()]
}

impl Camera {
    pub fn is_valid(&self) -> bool {
        self.middle.is_finite() && self.zoom.is_finite() && self.bearing.is_finite() && self.pitch.is_finite()
    }
    /// The same with a view: longitude, latitude, zoom, bearing, pitch. What is no number stays as it is, and the pitch
    /// becomes what `lies` says for the zoom.
    pub fn with(&self, view: [f64; 5], lies: impl Fn(f64) -> f64) -> Self {
        let [lon, lat, zoom, bearing, pitch] = view;
        let or = |v: f64, or: f64| if v.is_finite() { v } else { or };
        let there = mercator(lon, lat);
        let zoom = or(zoom, self.zoom);
        Self {
            middle: if there.is_finite() { there } else { self.middle },
            zoom,
            bearing: or(bearing, self.bearing),
            pitch: if pitch.is_finite() { pitch } else { lies(zoom) },
            ..*self
        }
    }
    /// Points of the world's side.
    pub fn world(&self) -> f64 {
        WORLD * self.zoom.exp2()
    }
    /// From the eye to the middle, points.
    pub fn far(&self) -> f64 {
        self.size.y / 2. / (LENS / 2.).tan()
    }
    /// To the nearest there can be; what is nearer is cut off.
    pub fn nearest(&self) -> f64 {
        self.size.y / 50.
    }
    /// Where the middle is on the screen.
    pub fn centre(&self) -> DVec2 {
        let [left, top, right, bottom] = self.covered;
        self.size / 2. + DVec2::new(left - right, top - bottom) / 2.
    }

    /// From points of the world round the middle (y to the south, z up) to the clip space.
    pub fn clip(&self) -> DMat4 {
        let far = self.far();
        // (up to where the ground is looked at, however flat)
        let lens = DMat4::perspective_rh(LENS, self.size.x / self.size.y, self.nearest(), far * 100.);
        let off = (self.centre() - self.size / 2.) / self.size * 2.;
        let moved = DMat4::from_translation(DVec3::new(off.x, -off.y, 0.));
        moved
            * lens
            * DMat4::from_scale(DVec3::new(1., -1., 1.))
            * DMat4::from_translation(DVec3::new(0., 0., -far))
            * DMat4::from_rotation_x(self.pitch.to_radians())
            * DMat4::from_rotation_z(-self.bearing.to_radians())
    }

    /// Points of the screen, and how far away it is (1: as the middle); `None` behind the eye.
    pub fn see(&self, clip: &DMat4, p: DVec2) -> Option<(DVec2, f64)> {
        self.on_screen(clip, ((p - self.middle) * self.world()).extend(0.))
    }
    /// The same of a point of the world round the middle, points.
    pub fn on_screen(&self, clip: &DMat4, p: DVec3) -> Option<(DVec2, f64)> {
        let at = *clip * p.extend(1.);
        let share = at.w / self.far();
        (share > 0.02)
            .then(|| (DVec2::new((at.x / at.w + 1.) / 2. * self.size.x, (1. - at.y / at.w) / 2. * self.size.y), share))
    }

    /// The place under a point of the screen; over the horizon `None`.
    pub fn place(&self, at: DVec2) -> Option<DVec2> {
        self.ground(&self.clip().inverse(), at, 0.).map(|p| self.middle + p / self.world())
    }

    /// The ground under a point of the screen, points of the world round the middle.
    pub(crate) fn ground(&self, back: &DMat4, at: DVec2, up: f64) -> Option<DVec2> {
        let on = |depth: f64| {
            let p = *back * DVec4::new(at.x / self.size.x * 2. - 1., 1. - at.y / self.size.y * 2., depth, 1.);
            p.truncate() / p.w
        };
        let (near, far) = (on(0.), on(0.9));
        let t = (near.z - up) / (near.z - far.z);
        (t > 0. && t.is_finite()).then(|| (near + (far - near) * t).truncate())
    }

    /// Moves the map so that `place` is seen at `at`.
    pub fn hold(&mut self, place: DVec2, at: DVec2) {
        if let Some(now) = self.place(at) {
            self.middle += place - now;
        }
    }

    /// What is left free by `edges` (left, top, right, bottom): its corners in the north-west and south-east of the screen.
    /// Where they leave nothing, the middle between them.
    pub fn free(&self, edges: [f64; 4]) -> [DVec2; 2] {
        let [left, top, right, bottom] = edges;
        let (low, high) = (DVec2::new(left, top), self.size - DVec2::new(right, bottom));
        let middle = ((low + high) / 2.).clamp(DVec2::ZERO, self.size.max(DVec2::ZERO));
        [low.min(middle), high.max(middle)]
    }

    /// The camera that shows all `places` between `edges`, as near as that goes but no nearer than `nearest`. It is
    /// turned as this one, and tilted as `lies` says for its zoom. `None`: there are none.
    pub fn fit(&self, places: &[DVec2], edges: [f64; 4], nearest: f64, lies: impl Fn(f64) -> f64) -> Option<Self> {
        let (low, high) = around(places.iter().copied().filter(|p| p.is_finite()))?;
        let [from, to] = self.free(edges);
        let (room, aim) = ((to - from).max(DVec2::ONE), (from + to) / 2.);
        let mut c = Self { middle: (low + high) / 2., zoom: nearest, ..*self };
        // Each round moves and enlarges it by what is wrong in its picture. On the flat map the second one is exact;
        // tilted, what is further away is smaller, and a few more are needed.
        for _ in 0..12 {
            c.pitch = lies(c.zoom);
            let clip = c.clip();
            let Some(seen) = places.iter().map(|p| c.see(&clip, *p).map(|s| s.0)).collect::<Option<Vec<_>>>() else {
                c.zoom -= 1.;
                continue;
            };
            let (a, b) = around(seen.into_iter())?;
            let least = room / (b - a).max(DVec2::splat(1e-6));
            let zoom = (c.zoom + least.min_element().log2().clamp(-4., 4.)).min(nearest);
            let Some(place) = c.place((a + b) / 2.) else {
                c.zoom -= 1.;
                continue;
            };
            let is_done = (zoom - c.zoom).abs() < 1e-4 && ((a + b) / 2. - aim).length() < 0.05;
            c.zoom = zoom;
            c.pitch = lies(zoom);
            c.hold(place, aim);
            if is_done {
                break;
            }
        }
        c.is_valid().then_some(c)
    }

    /// The same view with other edges covered: what is seen stays where it is, and another place becomes the middle.
    pub fn recentred(&self, covered: [f64; 4]) -> Self {
        let mut c = Self { covered, ..*self };
        if let Some(middle) = self.place(c.centre()) {
            c.middle = middle;
        }
        c
    }

    /// West, south, east and north of all ground in sight, degrees.
    pub fn bounds(&self) -> [f64; 4] {
        let (low, high) = around(self.sight().into_iter()).unwrap_or((self.middle, self.middle));
        let ([west, north], [east, south]) = (lon_lat(low), lon_lat(high));
        [west, south, east, north]
    }

    /// Where it is looked from: points of the world round the middle.
    pub fn eye(&self) -> DVec3 {
        let (lean, turn, far) = (self.pitch.to_radians(), self.bearing.to_radians(), self.far());
        (DVec2::new(-turn.sin(), turn.cos()) * far * lean.sin()).extend(far * lean.cos())
    }

    /// The corners of the ground in sight, at most `REACH` as far as the middle. - `up`: points above the plane
    fn sight_at(&self, up: f64) -> [DVec2; 4] {
        let back = self.clip().inverse();
        let (w, h) = (self.size.x, self.size.y);
        // The first line from the top that still meets the ground near enough.
        let near =
            |x: f64, y: f64| self.ground(&back, DVec2::new(x, y), up).filter(|p| p.length() < self.far() * REACH);
        let (mut low, mut high) = (0., h);
        let top = if near(0., 0.).is_some() && near(w, 0.).is_some() {
            0.
        } else {
            for _ in 0..20 {
                let y = (low + high) / 2.;
                if near(0., y).is_some() && near(w, y).is_some() {
                    high = y
                } else {
                    low = y
                }
            }
            high
        };
        [(0., top), (w, top), (w, h), (0., h)]
            .map(|(x, y)| self.middle + self.ground(&back, DVec2::new(x, y), up).unwrap_or_default() / self.world())
    }

    pub fn sight(&self) -> [DVec2; 4] {
        self.sight_at(0.)
    }

    /// The tiles in sight, the nearest to the middle first: as deep as the zoom says, less far away.
    pub fn tiles(&self, deepest: u8) -> Vec<TileId> {
        self.tiles_between(deepest, [0.; 2])
    }
    /// The same where the ground lies between two heights, points above the plane.
    pub fn tiles_between(&self, deepest: u8, heights: [f64; 2]) -> Vec<TileId> {
        let mut sights = vec![self.sight_at(0.)];
        sights.extend(heights.into_iter().filter(|h| *h != 0.).map(|h| self.sight_at(h)));
        let wanted = self.zoom.floor().clamp(0., f64::from(deepest)) as u8;
        let far = self.far() / self.world();
        let eye = self.eye() / self.world() + self.middle.extend(0.);
        let mut out = vec![];
        let mut open = vec![TileId { z: 0, x: 0, y: 0 }];
        while let Some(t) = open.pop() {
            let (low, side) = t.square();
            if !sights.iter().any(|s| meets(s, low, side)) {
                continue;
            }
            let near = DVec2::new(eye.x.clamp(low.x, low.x + side), eye.y.clamp(low.y, low.y + side)).extend(0.);
            let away = (near - eye).length() / far;
            // Twice as far away a tile of one level less is as sharp; a little later than that, or the switch is seen.
            let depth = (self.zoom - (away / 1.5).max(1.).log2()).floor();
            if t.z >= wanted || (self.pitch > 0. && f64::from(t.z) >= depth) {
                out.push(t);
            } else {
                open.extend(t.children());
            }
        }
        let from_middle = |t: &TileId| {
            let (low, side) = t.square();
            (low + side / 2. - self.middle).length_squared()
        };
        out.sort_by(|a, b| from_middle(a).total_cmp(&from_middle(b)));
        out
    }
}
/// The corners of the box round points.
fn around(mut points: impl Iterator<Item = DVec2>) -> Option<(DVec2, DVec2)> {
    let first = points.next()?;
    Some(points.fold((first, first), |(a, b), p| (a.min(p), b.max(p))))
}

/// How far away ground is drawn, in distances to the middle.
const REACH: f64 = 6.;

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, serde::Serialize, serde::Deserialize)]
pub struct TileId {
    pub z: u8,
    pub x: u32,
    pub y: u32,
}

impl TileId {
    /// The one of a level that a place of the world is in.
    pub fn at(p: DVec2, z: u8) -> Self {
        let p = (p * f64::from(z).exp2()).max(DVec2::ZERO);
        Self { z, x: p.x as u32, y: p.y as u32 }
    }
    /// Its corner in the north-west, and its side.
    pub fn square(self) -> (DVec2, f64) {
        let side = f64::from(self.z).exp2().recip();
        (DVec2::new(f64::from(self.x), f64::from(self.y)) * side, side)
    }
    pub fn children(self) -> [Self; 4] {
        [(0, 0), (1, 0), (0, 1), (1, 1)].map(|(i, j)| Self { z: self.z + 1, x: self.x * 2 + i, y: self.y * 2 + j })
    }
    pub fn parent(self) -> Option<Self> {
        Some(Self { z: self.z.checked_sub(1)?, x: self.x / 2, y: self.y / 2 })
    }
    /// Itself, or what it is a part of at a level.
    pub fn up_to(self, level: u8) -> Self {
        let up = self.z.saturating_sub(level);
        Self { z: self.z - up, x: self.x >> up, y: self.y >> up }
    }
    pub fn is_in(self, o: Self) -> bool {
        self.z >= o.z && (self.x >> (self.z - o.z), self.y >> (self.z - o.z)) == (o.x, o.y)
    }
}

/// Whether a square and the four corners in sight have ground in common.
fn meets(sight: &[DVec2; 4], low: DVec2, side: f64) -> bool {
    let square = [low, low + DVec2::new(side, 0.), low + DVec2::splat(side), low + DVec2::new(0., side)];
    let apart = |axis: DVec2| {
        let span =
            |p: &[DVec2; 4]| p.iter().map(|p| p.dot(axis)).fold((f64::MAX, f64::MIN), |(a, b), v| (a.min(v), b.max(v)));
        let (a, b) = (span(sight), span(&square));
        a.1 <= b.0 || b.1 <= a.0
    };
    let edges = (0..4).map(|i| (sight[(i + 1) % 4] - sight[i]).perp());
    !edges.chain([DVec2::X, DVec2::Y]).any(apart)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn bern() -> Camera {
        Camera {
            middle: mercator(7.4474, 46.948),
            zoom: 14.3,
            bearing: 0.,
            pitch: 0.,
            size: DVec2::new(390., 844.),
            covered: [0.; 4],
        }
    }

    #[test]
    fn a_place_is_found_where_it_is_seen() {
        for (bearing, pitch, covered) in [(0., 0., [0.; 4]), (70., 45., [0., 40., 0., 300.]), (-130., 60., [0.; 4])] {
            let c = Camera { bearing, pitch, covered, ..bern() };
            let clip = c.clip();
            let (middle, share) = c.see(&clip, c.middle).unwrap();
            assert!((middle - c.centre()).length() < 1e-6 && (share - 1.).abs() < 1e-9);
            for at in [DVec2::new(30., 500.), DVec2::new(380., 830.)] {
                let there = c.place(at).unwrap();
                assert!((c.see(&clip, there).unwrap().0 - at).length() < 1e-4);
            }
        }
        // North is up, and east on the right.
        let c = bern();
        let (north, _) = c.see(&c.clip(), mercator(7.4474, 46.95)).unwrap();
        let (east, _) = c.see(&c.clip(), mercator(7.45, 46.948)).unwrap();
        assert!(north.y < c.centre().y && east.x > c.centre().x);
        let turned = Camera { bearing: 90., ..c };
        let (east, _) = turned.see(&turned.clip(), mercator(7.45, 46.948)).unwrap();
        assert!(east.y < c.centre().y - 1. && (east.x - c.centre().x).abs() < 1e-6);
    }

    #[test]
    fn a_point_of_the_world_is_a_point_of_the_screen() {
        let c = bern();
        let (a, _) = c.see(&c.clip(), c.middle + DVec2::new(100. / c.world(), 0.)).unwrap();
        assert!((a.x - c.centre().x - 100.).abs() < 1e-6);
    }

    #[test]
    fn the_tiles_cover_the_picture_once() {
        for (bearing, pitch) in [(0., 0.), (33., 0.), (33., 60.)] {
            let c = Camera { bearing, pitch, zoom: 13.2, ..bern() };
            let tiles = c.tiles(14);
            assert!(tiles.len() < 40, "{}", tiles.len());
            for (i, j) in (0..40).flat_map(|i| (0..80).map(move |j| (i, j))) {
                let Some(p) = c.place(DVec2::new(f64::from(i) * 10. + 1., f64::from(j) * 10. + 40.)) else { continue };
                if (p - c.middle).length() * c.world() > c.far() * REACH * 0.7 {
                    continue;
                }
                let over = tiles.iter().filter(|t| {
                    let (low, side) = t.square();
                    p.cmpge(low).all() && p.cmplt(low + side).all()
                });
                assert_eq!(over.count(), 1);
            }
        }
        assert!(bern().tiles(14).iter().all(|t| t.z == 14));
    }

    #[test]
    fn what_is_fitted_fills_the_free_part_however_the_map_lies() {
        let places = [mercator(7.43, 46.94), mercator(7.47, 46.95), mercator(7.45, 46.97)];
        for (bearing, pitch) in [(0., 0.), (40., 0.), (0., 45.), (-120., 60.)] {
            for covered in [[0.; 4], [10., 90., 0., 320.]] {
                let c = Camera { bearing, covered, ..bern() };
                let edges = [32., 120., 84., 340.];
                let f = c.fit(&places, edges, 18., |_| pitch).unwrap();
                let clip = f.clip();
                let seen = places.map(|p| f.see(&clip, p).unwrap().0);
                let (a, b) = around(seen.into_iter()).unwrap();
                let [low, high] = f.free(edges);
                assert!(a.cmpge(low - 0.2).all() && b.cmple(high + 0.2).all(), "{a} {b} in {low} {high}");
                let room = (high - low) - (b - a);
                assert!(room.min_element() < 0.5, "it could be nearer: {room}");
                assert!(((a + b) / 2. - (low + high) / 2.).length() < 0.2);
                assert_eq!((f.bearing, f.pitch), (bearing, pitch));
            }
        }
    }

    #[test]
    fn one_place_is_fitted_no_nearer_than_allowed_and_nothing_is_not() {
        let f = bern().fit(&[mercator(8., 47.)], [0., 0., 0., 400.], 16., |z| z).unwrap();
        assert_eq!((f.zoom, f.pitch), (16., 16.));
        assert!((f.see(&f.clip(), mercator(8., 47.)).unwrap().0 - DVec2::new(195., 222.)).length() < 0.1);
        assert!(bern().fit(&[], [0.; 4], 16., |_| 0.).is_none());
        // Edges that leave no room do not turn it round.
        assert!(bern().fit(&[mercator(8., 47.)], [0., 500., 0., 500.], 16., |_| 0.).is_some());
    }

    #[test]
    fn another_edge_covered_leaves_the_picture_where_it_is() {
        let c = Camera { covered: [0., 80., 0., 300.], bearing: 30., ..bern() };
        let to = c.recentred([0.; 4]);
        let place = c.place(DVec2::new(100., 200.)).unwrap();
        assert!((to.see(&to.clip(), place).unwrap().0 - DVec2::new(100., 200.)).length() < 1e-6);
        assert_eq!(to.covered, [0.; 4]);
    }

    #[test]
    fn bounds_hold_all_corners() {
        let c = Camera { bearing: 45., pitch: 30., ..bern() };
        let [west, south, east, north] = c.bounds();
        for at in [DVec2::ZERO, DVec2::new(390., 0.), DVec2::new(0., 844.), c.size] {
            let [lon, lat] = lon_lat(c.place(at).unwrap());
            assert!(lon >= west - 1e-9 && lon <= east + 1e-9 && lat >= south - 1e-9 && lat <= north + 1e-9);
        }
    }

    #[test]
    fn a_place_stays_under_the_finger() {
        let mut c = Camera { pitch: 50., bearing: 20., ..bern() };
        let (at, to) = (DVec2::new(100., 600.), DVec2::new(250., 500.));
        let place = c.place(at).unwrap();
        c.zoom += 0.7;
        c.hold(place, to);
        assert!((c.see(&c.clip(), place).unwrap().0 - to).length() < 1e-4);
    }
}
