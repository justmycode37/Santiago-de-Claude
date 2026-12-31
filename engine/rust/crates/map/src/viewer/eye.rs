//! Where one looks at a station from: an eye and what it looks at, in metres of the scene (x to the east, y up, z to the
//! south, from its middle). The engine's camera is the same said otherwise: the middle of the scene lies on the equator of
//! its world, where a metre is a metre, and the ground is as high as what one looks at.
use crate::land::ROUND;
use crate::Camera;
use glam::{DVec2, DVec3};
use kante_station::architecture::viewer::camera::Frame;
use std::f64::consts::{PI, TAU};

/// The middle of the scene in the engine's world.
pub const MIDDLE: DVec2 = DVec2::splat(0.5);
/// Degrees the lens takes in upwards (`Camera`).
const LENS: f64 = 36.8699;
/// Metres to what one looks at, in the least and at the most.
pub const DISTANCES: [f64; 2] = [15., 1600.];
/// Degrees from straight above.
pub const PITCHES: [f64; 2] = [4., 84.8];

#[derive(Clone, Copy, Debug, PartialEq)]
pub struct View {
    pub eye: DVec3,
    pub target: DVec3,
}

impl Default for View {
    fn default() -> Self {
        Self { eye: DVec3::new(0., 200., 200.), target: DVec3::ZERO }
    }
}

/// How a scene is to be framed: degrees from above and round it (`None`: across the line the points make), how far that may be
/// turned for a nearer view, and the air round it.
#[derive(Clone, Copy)]
pub struct Aim {
    pub elev: f64,
    pub around: Option<f64>,
    pub most: f64,
    pub pad: f64,
}

pub fn wrap(a: f64) -> f64 {
    PI - (PI - a).rem_euclid(TAU)
}
/// Slow at both ends.
pub fn ease(k: f64) -> f64 {
    if k < 0.5 {
        2. * k * k
    } else {
        1. - (2. - 2. * k).powi(2) / 2.
    }
}
fn metres_of(camera: &Camera, zoom: f64) -> f64 {
    camera.far() * ROUND / (crate::camera::WORLD * zoom.exp2())
}
/// The zoom from which the middle is so many metres away.
pub fn zoom_at(camera: &Camera, metres: f64) -> f64 {
    (camera.far() * ROUND / (crate::camera::WORLD * metres)).log2()
}

impl View {
    /// - `yaw`: radians, 0 looks north, clockwise. `down`: radians below the horizon that one looks
    pub fn new(target: DVec3, metres: f64, yaw: f64, down: f64) -> Self {
        let back = DVec3::new(-yaw.sin() * down.cos(), down.sin(), yaw.cos() * down.cos());
        Self { eye: target + back * metres, target }
    }
    pub fn distance(&self) -> f64 {
        self.eye.distance(self.target)
    }
    pub fn yaw(&self) -> f64 {
        let d = self.target - self.eye;
        d.x.atan2(-d.z)
    }
    pub fn down(&self) -> f64 {
        let d = self.eye - self.target;
        d.y.atan2(d.x.hypot(d.z))
    }
    /// Part of the way to another one: round and in, not through a floor.
    pub fn towards(&self, o: &Self, k: f64) -> Self {
        if k >= 1. {
            return *o;
        }
        let (a, b) = (self.distance().max(0.01).ln(), o.distance().max(0.01).ln());
        Self::new(
            self.target.lerp(o.target, k),
            (a + (b - a) * k).exp(),
            self.yaw() + wrap(o.yaw() - self.yaw()) * k,
            self.down() + (o.down() - self.down()) * k,
        )
    }

    /// Shows all the points, as near as they fit into what is free of the picture.
    pub fn frame(points: &[DVec3], aim: Aim, camera: &Camera) -> Self {
        let ([left, top, right, bottom], size) = (camera.covered, camera.size);
        // (of the picture's half, from the middle of what is free: that is where the lens looks)
        let y = ((size.y - top - bottom) / size.y).max(0.3);
        let x = 0.9 * ((size.x - left - right) / size.x).max(0.3);
        let frame = Frame {
            points: points.iter().map(|p| p.to_array()).collect(),
            elev: aim.elev,
            az: aim.around,
            most: aim.most,
            pad: aim.pad,
            fov: LENS,
            aspect: size.x / size.y,
            viewport: [-x, x, -y, y],
            room: 25.,
        };
        let best = if points.is_empty() { None } else { frame.best() };
        let [eye, target] = best.map_or([DVec3::new(0., 60., 60.), DVec3::ZERO], |b| b.map(DVec3::from_array));
        Self { eye, target }
    }

    /// What the engine's camera looks at.
    pub fn of(camera: &Camera, height: f64) -> Self {
        let at = (camera.middle - MIDDLE) * ROUND;
        let down = (90. - camera.pitch).to_radians();
        Self::new(DVec3::new(at.x, height, at.y), metres_of(camera, camera.zoom), camera.bearing.to_radians(), down)
    }
    pub fn put(&self, camera: &mut Camera, height: &mut f64) {
        camera.middle = MIDDLE + DVec2::new(self.target.x, self.target.z) / ROUND;
        camera.zoom = zoom_at(camera, self.distance().max(0.1));
        camera.bearing = self.yaw().to_degrees();
        camera.pitch = 90. - self.down().to_degrees();
        *height = self.target.y;
    }
}
