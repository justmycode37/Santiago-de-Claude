//! Playback: how long each step takes, where one is at any moment and where one looks.
use super::{mesh::unit, way::*, *};

/// Frames a second. Hosts interpolate linearly between them.
const RATE: f64 = 15.;
pub const FRAME: usize = 10;

#[derive(Deserialize)]
pub struct Path {
    pub route: Route,
    pub way: Option<Way>,
    pub pov: bool,
    /// Only the time at which one has come so far along the graph.
    pub seek: Option<f64>,
}
#[derive(Serialize, Clone)]
pub struct Piece {
    pub step: usize,
    pub start: f64,
    pub end: f64,
    /// Standing in a lift: one goes on looking the same way.
    pub ride: bool,
    /// When a jump to this step lets one see where it goes.
    pub jump: f64,
    pub first: usize,
    pub count: usize,
    #[serde(skip)]
    pub along: Vec<f64>,
}
impl Piece {
    fn seek(&self, along: f64) -> f64 {
        let j = self.along.partition_point(|&a| a < along - 1e-6);
        if j == 0 || self.count < 2 {
            return self.start;
        }
        let Some(&b) = self.along.get(j) else { return self.end };
        let a = self.along[j - 1];
        let k = (j - 1) as f64 + (along - a) / (b - a).max(1e-9);
        self.start + (self.end - self.start) * k / (self.count - 1) as f64
    }
}

/// When one has come so many metres along the graph.
pub fn seek(pieces: &[Piece], along: f64) -> f64 {
    let piece = pieces.iter().find(|p| p.along.last().is_some_and(|&a| a > along + 1e-6));
    piece.map_or(pieces.last().map_or(0., |p| p.end), |p| p.seek(along))
}

impl Path {
    pub fn play(&self) -> Option<Vec<u8>> {
        let (pieces, frames) = self.frames()?;
        if let Some(along) = self.seek {
            return Some(packet(json!(seek(&pieces, along)), &[]));
        }
        let data: Vec<u8> = frames.iter().flatten().flat_map(|&v| (v as f32).to_le_bytes()).collect();
        Some(packet(json!(pieces), &data))
    }
    /// The pieces of a playback, and of each frame: east, north, level, height, metres along the graph, heading (east,
    /// north), then the look in the scene.
    pub fn frames(&self) -> Option<(Vec<Piece>, Vec<[f64; FRAME]>)> {
        let mut pieces = Vec::<Piece>::new();
        let mut frames = Vec::<[f64; FRAME]>::new();
        for (step, s) in self.route.steps.iter().enumerate() {
            if s.kind == "arrive" || s.to <= s.from {
                continue;
            }
            let conn = s.kind != "walk";
            let ride = s.kind == "elevator";
            let (speed, least, most) = match (self.pov, conn) {
                (true, true) => (3.5, 3., 14.),
                (true, false) => (3.5, 1.5, 30.),
                (false, true) => (6., 2.5, 5.),
                (false, false) => (6., 1.2, 9.),
            };
            let start = pieces.last().map_or(0., |p| p.end);
            let end = start + (s.seconds / speed).clamp(least, most);
            let line = self.route.piece(self.way.as_ref(), s)?;
            let mut metres = vec![0.];
            for ab in line.windows(2) {
                metres.push(metres.last()? + norm(diff([ab[1][0], ab[1][1], ab[1][3]], [ab[0][0], ab[0][1], ab[0][3]])))
            }
            let total = *metres.last()?;
            let place = |m: f64| -> Row {
                let j = metres.partition_point(|&a| a < m).clamp(1, line.len() - 1);
                let k = ((m - metres[j - 1]) / (metres[j] - metres[j - 1]).max(1e-9)).clamp(0., 1.);
                std::array::from_fn(|i| mix(line[j - 1][i], line[j][i], k))
            };
            let first = frames.len();
            let count = ((end - start) * RATE).ceil() as usize + 1;
            for i in 0..count {
                let mut k = i as f64 / (count - 1) as f64;
                if conn {
                    k = k * k * (3. - 2. * k)
                }
                let m = k * total;
                let p = place(m);
                let (a, b) = (place(m - 0.6), place(m + 0.6));
                let u = if ride { [0.; 2] } else { unit([b[0] - a[0], b[1] - a[1]]) };
                let look = self.look(p, conn, ride).unwrap_or_default();
                frames.push([p[0], p[1], p[2], p[3], p[4], u[0], u[1], look[0], look[1], look[2]])
            }
            let along = frames[first..].iter().map(|f| f[4]).collect();
            let mut piece = Piece { step, start, end, ride, jump: start, first, count, along };
            if let Some(&at) = self.way.as_ref().and_then(|w| w.jump.get(step)) {
                piece.jump = piece.seek(at)
            }
            pieces.push(piece)
        }
        Some((pieces, frames))
    }

    /// From the eye to the point of the way that one looks at, in scene axes.
    fn look(&self, p: Row, conn: bool, ride: bool) -> Option<V> {
        let to = |q: Row| [q[0] - p[0], q[3] - p[3], p[1] - q[1]];
        if ride {
            // Where it goes on after the lift, level.
            let next = self.route.points.iter().filter(|q| q[4] >= p[4]).map(|&q| to(q));
            return next.map(|v| [v[0], 0., v[2]]).find(|v| norm(*v) > 1.);
        }
        let ahead = match &self.way {
            _ if conn => 2.5,
            Some(w) if !w.rows.is_empty() => {
                w.rows[w.rows.partition_point(|r| r[4] < p[4] - 1e-6).min(w.rows.len() - 1)][5]
            }
            _ => 7.,
        };
        Some(to(self.route.at(self.way.as_ref(), p[4] + ahead)?))
    }
}

/// Turns the view smoothly, at most 20 degrees up or down.
#[derive(Deserialize)]
pub struct Look {
    pub from: Option<V>,
    /// Without it the view turns at once.
    pub dt: Option<f64>,
    pub to: Option<V>,
    /// A line one may look along either way, as a platform.
    pub axis: Option<Point>,
}
impl Look {
    pub fn direction(&self) -> Option<V> {
        let axis = self.axis.map(|[x, y]| [x, 0., -y]).map(|a| {
            let back = self.from.is_some_and(|f| scalar(f, a) < 0.);
            a.map(|v| if back { -v } else { v })
        });
        let to = self.to.or(axis).filter(|v| v[0].hypot(v[2]) > 0.5).or(self.from)?;
        let from = self.from.unwrap_or(to);
        let k = self.dt.map_or(1., |dt| 1. - (-dt.max(0.) * 3.5).exp());
        let yaw = |v: V| v[2].atan2(v[0]);
        let pitch = |v: V| v[1].atan2(v[0].hypot(v[2]));
        let a = yaw(from) + wrap(yaw(to) - yaw(from)) * k;
        let most = PI / 9.;
        let b = mix(pitch(from), pitch(to).clamp(-most, most), k);
        Some([b.cos() * a.cos(), b.sin(), b.cos() * a.sin()])
    }
}
