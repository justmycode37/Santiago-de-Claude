//! Independently clocked location observations. The blue area represents
//! reported horizontal accuracy, never the accuracy of a timetable estimate.
use super::*;

#[derive(Deserialize)]
pub(super) struct Fix {
    at: Place,
    alpha: f32,
    accuracy: Option<f64>,
    heading: Option<f64>,
}
impl Fix {
    pub fn draw(&self, sight: &impl Sight, canvas: &mut impl Canvas, view: &View, gps: bool) {
        let p = view.local(self.at, sight.height(self.at).unwrap_or_default());
        let Some((at, depth)) = view.project(p) else { return };
        let a = self.alpha.clamp(0., 1.);
        if a == 0. {
            return;
        }
        let blue = 0x0a84ff;
        if gps {
            if let Some(accuracy) = self.accuracy.filter(|v| (3.0..=5000.).contains(v)) {
                let mut points = vec![];
                for i in 0..48 {
                    let offset = DVec2::from_angle(i as f64 * std::f64::consts::TAU / 48.) * accuracy;
                    if let Some((point, _)) = view.project(p + offset.extend(0.)) {
                        points.push(point)
                    }
                }
                if points.len() == 48 {
                    canvas.polygon(&points, color(blue, 0.16 * a))
                }
            }
            canvas.pill(rect(at, 44., 44.), 22., color(blue, 0.2 * a));
            if let Some(heading) = self.heading {
                let v = DVec2::from_angle((heading - 90.).to_radians());
                if let Some((tip, _)) = view.project(p + (v * depth / view.scale).extend(0.)) {
                    let dir = (tip - at).normalize_or_zero();
                    for i in 0..12 {
                        let ray = |k: i32| at + dir.rotate(Vec2::from_angle((k as f32 - 6.) * 0.1)) * 32.;
                        canvas.tri([at, ray(i), ray(i + 1)], color(blue, 0.36 * a));
                    }
                }
            }
        }
        canvas.pill(rect(at, 20., 20.), 10., color(0xffffff, a));
        canvas.pill(rect(at, 15., 15.), 7.5, color(blue, a));
    }
}
