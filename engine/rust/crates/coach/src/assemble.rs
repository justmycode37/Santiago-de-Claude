//! All parts of one vehicle in space: x to the east, y to the north, z up, metres.
use super::*;

type Point = [f64; 3];

fn sum(a: Point, b: Point, k: f64) -> Point {
    [a[0] + b[0] * k, a[1] + b[1] * k, a[2] + b[2] * k]
}
fn long(v: Point) -> f64 {
    v[0].hypot(v[1]).hypot(v[2])
}

/// Where one lies and what is known of its heights.
pub struct Lie<'a> {
    pub mode: i32,
    pub make: &'a Make,
    /// The rear and the front of each part, the rear one first.
    pub cars: &'a [[[f64; 2]; 2]],
    /// Which of them are there.
    pub seen: [usize; 2],
    /// How high they stand, as far as that is known; `None`: on a map that lies flat.
    pub seas: Option<&'a [[Option<f64>; 2]]>,
    /// The heights are those of the floor under its rope, true to size.
    pub roped: bool,
    /// Whether it goes uphill: as it did a moment ago, and as a survey of its track has it.
    pub before: Option<bool>,
    pub survey: Option<bool>,
    /// How many times as wide as it is it is drawn.
    pub wider: f64,
    /// With its doors.
    pub doors: bool,
}

/// One part as it is drawn.
#[derive(Clone, Debug, PartialEq)]
pub struct Coach {
    pub part: usize,
    /// The middle of its floor at its rear and at its front.
    pub rear: Point,
    pub front: Point,
    pub width: f64,
    pub height: f64,
    pub flags: u32,
    /// Its model, by its number in the list of cars; -1: a plain shape.
    pub car: i64,
    /// Metres from its front to the next part, if one can walk on into that; 0: nothing joins them.
    pub link: f64,
    pub joint: Option<Joint>,
    /// Metres from its rear.
    pub doors: Vec<f64>,
}
/// The rubber between two parts. It moves with them: its rear is told from the front of the one, its front from the rear
/// of the next.
#[derive(Clone, Debug, PartialEq)]
pub struct Joint {
    pub rear: Point,
    pub front: Point,
    pub width: f64,
    pub height: f64,
}
/// From the roof of a plain cabin to its rope: a model has one of its own.
#[derive(Clone, Debug, PartialEq)]
pub struct Bar {
    pub rear: Point,
    pub front: Point,
    pub width: f64,
    pub height: f64,
}
#[derive(Clone, Debug, Default, PartialEq)]
pub struct Stood {
    pub coaches: Vec<Coach>,
    pub bar: Option<Bar>,
    /// How high each part stands, also of those that are not seen, where that is known.
    pub seas: Vec<[Option<f64>; 2]>,
    /// Whether it goes uphill, of one that is built for its slope: for the next time.
    pub up: Option<bool>,
}

/// Metres it reaches into each of the two it joins, so that nothing opens in a bend.
const OVERLAP: f64 = 0.3;

impl Lie<'_> {
    pub fn stand(&self) -> Stood {
        let m = self.make;
        let arm = if self.roped { m.arm } else { 0. };
        // (from further away it is drawn higher: its floor comes down, not its rope up)
        let down = arm * (taller(self.wider) - 1.);
        let seas: Vec<_> = (0..self.cars.len())
            .map(|i| {
                let [a, b] = self.seas.and_then(|s| s.get(i)).copied().unwrap_or_default();
                let Some(z) = a.zip(b) else { return [a, b] };
                m.level([z.0 - down, z.1 - down]).map(Some)
            })
            .collect();
        let up = m.faces_up.then(|| {
            let part = self.seen[0];
            let was = self.before.or(self.survey).unwrap_or(true);
            let known = seas.get(part).and_then(|[a, b]| Some([(*a)?, (*b)?]));
            match known.zip(m.parts.get(part)) {
                Some((z, &length)) => climbs(z, length, was),
                None => self.survey.unwrap_or(was),
            }
        });
        let coaches = self.coaches(&seas, up.unwrap_or(true));
        let bar = coaches.first().filter(|c| arm * taller(self.wider) > c.height).map(|c| {
            let way = sum(c.front, c.rear, -1.);
            let middle = sum(sum(c.rear, way, 0.5), [0., 0., c.height], 1.);
            let half = 0.08 / long(way).max(0.001);
            Bar {
                rear: sum(middle, way, -half),
                front: sum(middle, way, half),
                width: 0.16,
                height: arm * taller(self.wider) - c.height,
            }
        });
        Stood { coaches, bar, seas, up }
    }

    /// One whose way is not known: a round mark.
    pub fn disc(mode: i32, make: &Make, at: [f64; 2], sea: f64, wider: f64) -> Coach {
        let r = make.width() * wider * 0.8;
        Coach {
            part: 0,
            rear: [at[0] - r, at[1], sea],
            front: [at[0] + r, at[1], sea],
            width: 2. * r,
            height: plain(mode).high,
            flags: DISC,
            car: -1,
            link: 0.,
            joint: None,
            doors: vec![],
        }
    }

    /// Those that are seen. Where the land is not known one is as high as the nearest end of which that is.
    fn coaches(&self, seas: &[[Option<f64>; 2]], up: bool) -> Vec<Coach> {
        let m = self.make;
        let [from, to] = self.seen;
        let to = to.min(self.cars.len());
        let ends: Vec<Option<f64>> = seas.iter().flatten().copied().collect();
        let sea = |i: usize| {
            if self.seas.is_none() {
                return Some(0.);
            }
            let near = |d: usize| i.checked_sub(d).and_then(|j| ends[j]).or_else(|| *ends.get(i + d)?);
            (0..ends.len()).find_map(near)
        };
        let mut start = m.parts.iter().take(from).sum::<f64>() + m.gap * from as f64;
        let mut coaches = vec![];
        for i in from..to {
            let (Some(a), Some(b)) = (sea(2 * i), sea(2 * i + 1)) else { return vec![] };
            let [p, q] = self.cars[i];
            let size = m.size(self.mode, i, self.wider);
            let length = m.parts.get(i).copied().unwrap_or_default();
            let flag = |is: bool, bit: u32| if is { bit } else { 0 };
            let [rear_cab, front_cab] = m.cab(i, [from, to]);
            let doors = m.doors.iter().filter(|d| self.doors && (start..=start + length).contains(d));
            coaches.push(Coach {
                part: i,
                rear: [p[0], p[1], a],
                front: [q[0], q[1], b],
                width: size.width,
                height: size.height,
                flags: flag(front_cab, CAB_FRONT)
                    | flag(rear_cab, CAB_REAR)
                    | flag(i == from, TAIL)
                    | flag(m.is_turned(i, up), TURNED)
                    | flag(m.hangs, HANGS),
                car: m.looks.get(i).map_or(-1, |l| l.car),
                link: 0.,
                joint: None,
                doors: doors.map(|d| d - start).collect(),
            });
            start += length + m.gap;
        }
        close_up(&mut coaches);
        self.join(&mut coaches);
        coaches
    }

    fn join(&self, coaches: &mut [Coach]) {
        for k in 1..coaches.len() {
            let (one, next) = (&coaches[k - 1], &coaches[k]);
            if !self.make.is_joined(one.part) {
                continue;
            }
            let way = sum(next.rear, one.front, -1.);
            let link = long(way);
            if link >= APART {
                continue;
            }
            let [a, b] = [one, next].map(|c| self.section(c));
            let (width, low, high) = (a[0].min(b[0]), a[1].max(b[1]), a[2].min(b[2]));
            // (parts that touch have no way between them)
            let way = if link > 0.05 { way } else { sum(one.front, one.rear, -1.) };
            let reach = OVERLAP / long(way).max(0.001);
            let joint = (width > 0. && high > low).then(|| Joint {
                rear: sum([0., 0., low], way, -reach),
                front: sum([0., 0., low], way, reach),
                width,
                height: high - low,
            });
            (coaches[k - 1].link, coaches[k - 1].joint) = (link, joint)
        }
    }
    /// How wide what joins it to the next one is, and from which height to which, as large as it is drawn.
    fn section(&self, c: &Coach) -> [f64; 3] {
        match self.make.looks.get(c.part).and_then(|l| l.join) {
            Some([width, low, high]) => [width * self.wider, low * taller(self.wider), high * taller(self.wider)],
            None => [0.72 * c.width, 0.08 * c.height, 0.84 * c.height],
        }
    }
}

/// The parts are laid by the map, on which a way up a mountain is shorter than it is: each gets the length it has there
/// along its slope, and so do the gaps, and all close up towards the middle one. So nothing is drawn out by a slope. A gap
/// is as steep as the parts it joins: where the ground has a step, the next part still stands on its own height.
fn close_up(c: &mut [Coach]) {
    if c.is_empty() {
        return;
    }
    let flat = |v: Point| {
        let l = long(v);
        sum([0.; 3], v, if l > 0. { v[0].hypot(v[1]) / l } else { 1. })
    };
    let way = |c: &Coach| sum(c.front, c.rear, -1.);
    // Metres up for each one along.
    let steep = |c: &Coach| way(c)[2] / way(c)[0].hypot(way(c)[1]).max(0.001);
    let gap = |v: Point, one: &Coach, next: &Coach| {
        let along = v[0].hypot(v[1]);
        let (a, b) = (steep(one) * along, steep(next) * along);
        let up = v[2].max(a.min(b)).min(a.max(b));
        sum(flat([v[0], v[1], up]), [0., 0., v[2] - up], 1.)
    };
    let k = c.len() / 2;
    let middle = sum(c[k].rear, way(&c[k]), 0.5);
    let own = flat(way(&c[k]));
    let (mut behind, mut ahead) = (c[k].rear, c[k].front);
    (c[k].rear, c[k].front) = (sum(middle, own, -0.5), sum(middle, own, 0.5));
    for i in k + 1..c.len() {
        let rear = sum(c[i - 1].front, gap(sum(c[i].rear, ahead, -1.), &c[i - 1], &c[i]), 1.);
        let own = flat(way(&c[i]));
        ahead = c[i].front;
        (c[i].rear, c[i].front) = (rear, sum(rear, own, 1.));
    }
    for i in (0..k).rev() {
        let front = sum(c[i + 1].rear, gap(sum(behind, c[i].front, -1.), &c[i], &c[i + 1]), -1.);
        let own = flat(way(&c[i]));
        behind = c[i].rear;
        (c[i].rear, c[i].front) = (sum(front, own, -1.), front);
    }
}
