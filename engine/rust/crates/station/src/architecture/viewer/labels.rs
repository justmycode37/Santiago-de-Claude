//! Which names are shown over a station, and where. An app styles, translates and measures them; how much each matters,
//! how many there is room for, from how far one is of use and what hides it is the same everywhere.
use super::*;
use std::sync::Arc;

/// What the traveller must see: it stays in any case, and moves up over what is there already.
const REQUIRED: f64 = 99.;
/// Nearer to the traveller than this, a name in first person is of use; one that is only shown close up, halfway.
const FAR: f64 = 90.;

#[derive(Deserialize)]
pub struct Labels {
    pub view: View,
    pub items: Vec<Item>,
}
/// Everything is in the coordinates of the app's own scene: x to the east, y up, z to the south.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct View {
    /// From the scene to the clip space, by columns.
    pub matrix: [f64; 16],
    pub size: Point,
    /// Units of `size` to a point of the screen.
    #[serde(default = "one")]
    pub scale: f64,
    /// What controls cover at the top and at the bottom.
    #[serde(default)]
    pub inset: Point,
    /// Other controls: left, top, right, bottom.
    #[serde(default)]
    pub covered: Vec<[f64; 4]>,
    /// Points to keep to the sides; a label moves in for that.
    pub margin: Option<f64>,
    /// From the camera to what it looks at, from above.
    #[serde(default)]
    pub distance: f64,
    /// First person.
    pub eye: Option<Eye>,
    /// Nothing over this height is drawn.
    pub top: Option<f64>,
    /// The heights of the lowest and highest floor at hand.
    pub floors: Option<Point>,
    /// The scene is cut open here: a stretch in plan, its radius and the height over which it is open.
    #[serde(default)]
    pub cut: Vec<[f64; 6]>,
    /// Somebody on the next change of floor, who takes its name along.
    pub rider: Option<V>,
    /// A way is shown, or only a step of it, or somebody walks it.
    #[serde(default)]
    pub route: bool,
    #[serde(default)]
    pub step: bool,
    #[serde(default)]
    pub playing: bool,
    /// Only what is around the way.
    #[serde(default)]
    pub focused: bool,
    /// The view is of one train, whose coaches one picks.
    #[serde(default)]
    pub train: bool,
}
fn one() -> f64 {
    1.
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Eye {
    pub at: V,
    /// The height of the floor it is on.
    pub floor: f64,
    pub station: Option<Handle>,
    /// What stands on the floors, where the station itself is not at hand.
    #[serde(skip)]
    pub sight: Option<Arc<Sight>>,
    #[serde(default)]
    pub route: way::Route,
    /// The place of the station in the middle of the scene.
    #[serde(default)]
    pub centre: Point,
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Item {
    /// As the scene names it, or: start, end, step, next (change of floor), coach, vehicle, stops, board, picked.
    pub kind: String,
    /// Where its foot is.
    pub at: V,
    /// The height of its floor.
    pub floor: f64,
    #[serde(default)]
    pub priority: f64,
    #[serde(default)]
    pub near: f64,
    pub room: Option<usize>,
    #[serde(default)]
    pub aside: bool,
    /// The traveller's own: the platform they go to, their coach, the vehicle to get on.
    #[serde(default)]
    pub chosen: bool,
    /// Its size in the view. A label without one is asked for once it is needed.
    pub size: Option<Point>,
}
#[derive(Serialize)]
pub struct Placed {
    /// Labels that need their size first. Then nothing is placed yet.
    pub measure: Vec<usize>,
    /// Index, the middle of the foot, by how much that moved, and how much the label matters.
    pub placed: Vec<(usize, f64, f64, f64, f64, f64)>,
}

impl Item {
    fn rank(&self) -> f64 {
        match (&*self.kind, self.chosen) {
            ("start" | "end", _) => 100.,
            ("next" | "board" | "picked", _) => REQUIRED,
            ("coach", true) => 96.,
            ("platform", true) => 95.,
            ("vehicle", true) => 93.,
            ("stops", _) => 92.,
            ("vehicle", false) => 91.,
            ("sector", true) => 86.,
            ("step", _) => 80.,
            ("coach", false) => 34.,
            _ => self.priority,
        }
    }
    fn near(&self) -> f64 {
        match (&*self.kind, self.chosen) {
            ("coach", false) => 190.,
            (_, true) => 0.,
            _ => self.near,
        }
    }
    fn is_end(&self) -> bool {
        matches!(&*self.kind, "start" | "end")
    }
}
impl Eye {
    fn sees(&self, item: &Item, at: V) -> bool {
        let far = if item.near() > 0. { FAR / 2. } else { FAR };
        (item.floor - self.floor).abs() <= 2.8 && norm(diff(at, self.at)) <= far && !self.is_hidden(item, at)
    }
    /// A label within 80 cm of a wall is on it, a room does not hide its own name, and one sees over railings.
    fn is_hidden(&self, item: &Item, at: V) -> bool {
        let plan = |p: V| [p[0] + self.centre[0], self.centre[1] - p[2]];
        let (from, to) = (plan(self.at), plan(at));
        let d = sub(to, from);
        let l = len(d);
        let ab = [from, add(from, d, 1. - 0.8 / l)];
        let asked = || self.station.as_ref().map(|s| s.sight(&self.route));
        let Some(sight) = self.sight.clone().or_else(asked) else { return false };
        let floor = sight.iter().min_by(|a, b| (a.0 - self.floor).abs().total_cmp(&(b.0 - self.floor).abs()));
        l >= 1.
            && floor.into_iter().flat_map(|f| &f.1).any(|&(wall, tag)| {
                tag != -2 && !(tag >= 0 && item.room == usize::try_from(tag).ok()) && crossing(ab, wall)
            })
    }
}
impl View {
    /// How many labels, and how much they must matter.
    fn limits(&self) -> (usize, f64) {
        match self {
            Self { route: true, playing, eye, .. } if *playing || eye.is_some() => (4, 80.),
            Self { train: true, .. } => (24, 20.),
            Self { route: false, .. } => (12, 0.),
            Self { step: true, .. } => (6, 56.),
            _ => (8, 41.),
        }
    }
    fn project(&self, [x, y, z]: V) -> Option<Point> {
        let m = &self.matrix;
        let row = |i: usize| m[i] * x + m[i + 4] * y + m[i + 8] * z + m[i + 12];
        let w = row(3);
        (w > 0.3).then(|| [(row(0) / w + 1.) / 2. * self.size[0], (1. - row(1) / w) / 2. * self.size[1]])
    }
    fn is_cut(&self, [x, y, z]: V) -> bool {
        self.cut.iter().any(|&[a, b, u, v, r, top]| y > top && distance([x, z], [[a, b], [u, v]]) < r)
    }
    /// Where the foot of a label is in the view, if it is shown at all.
    fn foot(&self, item: &Item, at: V) -> Option<Point> {
        let (rank, floor) = (item.rank(), item.floor);
        let hidden = rank < self.limits().1
            || item.aside && self.focused
            || self.top.is_some_and(|top| floor > top)
            || rank < 80. && self.is_cut([at[0], at[1] - 2., at[2]])
            || (rank < REQUIRED || self.train)
                && self.floors.is_some_and(|[low, high]| {
                    // (the platforms under the floors at hand show where one goes)
                    floor > high + 0.05 || floor < low - 0.05 && (self.train || item.kind != "platform")
                })
            || match &self.eye {
                Some(eye) => item.kind == "level" || rank < REQUIRED && !eye.sees(item, at),
                None => item.near() > 0. && self.distance > item.near() * STRETCH,
            };
        let [x, y] = self.project(at).filter(|_| !hidden)?;
        let ([w, h], s, [top, bottom]) = (self.size, self.scale, self.inset);
        (x > -10. * s && x < w + 10. * s && y > top && y < h - bottom + 6. * s).then_some([x, y])
    }
    fn anchor(&self, item: &Item) -> V {
        self.rider.filter(|_| item.kind == "next").map_or(item.at, |p| plus(p, [0., 1., 0.], 3.4))
    }
    /// The marks of both ends in the view, which no lesser name covers.
    fn marks(&self, items: &[Item]) -> Vec<[f64; 4]> {
        let ends = items.iter().filter(|i| i.is_end() && self.eye.is_none() && self.top.is_none_or(|t| i.floor <= t));
        ends.filter_map(|i| {
            let [x, y, z] = i.at;
            let around = [[0., 0.], [1.1, 0.], [-1.1, 0.], [0., 1.1], [0., -1.1]];
            let foot = around.map(|[u, v]| self.project([x + u, i.floor, z + v]));
            let pad = 6. * self.scale;
            let mut b = foot
                .into_iter()
                .chain([self.project([x, y, z])])
                .try_fold([f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY], |b, p| {
                    p.map(|[x, y]| [b[0].min(x), b[1].min(y), b[2].max(x), b[3].max(y)])
                })?;
            for (v, by) in b.iter_mut().zip([-pad, -pad, pad, pad]) {
                *v += by
            }
            Some(b)
        })
        .collect()
    }
}
fn meet(a: &[f64; 4], b: &[f64; 4]) -> bool {
    a[0] < b[2] && a[2] > b[0] && a[1] < b[3] && a[3] > b[1]
}

impl Labels {
    pub fn place(&self) -> Placed {
        let Self { view, items } = self;
        // (a train names the sectors along itself)
        let own = items.iter().any(|i| i.kind == "sector" && i.chosen);
        let mut seen: Vec<_> = (items.iter().enumerate())
            .filter(|(_, l)| !(own && l.kind == "sector" && !l.chosen))
            .filter_map(|(i, l)| Some((i, l, view.foot(l, view.anchor(l))?)))
            .collect();
        let measure: Vec<_> = seen.iter().filter(|(_, l, _)| l.size.is_none()).map(|s| s.0).collect();
        if !measure.is_empty() {
            return Placed { measure, placed: vec![] };
        }
        seen.sort_by(|a, b| b.1.rank().total_cmp(&a.1.rank()));
        let (marks, most, s) = (view.marks(items), view.limits().0, view.scale);
        let mut boxes = Vec::<[f64; 4]>::new();
        let mut placed = vec![];
        for (i, l, foot) in seen {
            let ([w, h], rank) = (l.size.unwrap_or_default(), l.rank());
            let required = rank >= REQUIRED;
            if !required && boxes.len() >= most {
                continue;
            }
            let within = |x: f64| match view.margin.map(|m| w / 2. + m * s) {
                Some(half) if half * 2. > view.size[0] => view.size[0] / 2.,
                Some(half) => x.clamp(half, view.size[0] - half),
                None => x,
            };
            let around = |[x, y]: Point| [x - w / 2. - 4. * s, y - h - 3. * s, x + w / 2. + 4. * s, y + 3. * s];
            let free = |b: &[f64; 4]| {
                !view.covered.iter().any(|c| meet(b, c))
                    && (required
                        || b[1] >= 0.
                            && b[3] <= view.size[1] + 9. * s
                            && !marks.iter().any(|m| rank < 85. && meet(b, m)))
            };
            let mut at = [within(foot[0]), foot[1]];
            let mut fits = false;
            for attempt in 0..=4 {
                let over = boxes.iter().find(|b| meet(&around(at), b));
                let Some(b) = over.filter(|_| attempt < 4 && (required || matches!(&*l.kind, "vehicle" | "stops")))
                else {
                    fits = (over.is_none() || required) && free(&around(at));
                    break;
                };
                at[1] = b[1] - 3.5 * s;
            }
            if !fits && l.is_end() {
                // Beside or under its mark, when controls cover the place over it.
                let [x, _, z] = l.at;
                let spots = [2.2, 0.3].into_iter().filter_map(|up| Some((up, view.project([x, l.floor + up, z])?)));
                let spots = spots.flat_map(|(up, [x, y])| {
                    let (side, level) = (w / 2. + 12. * s, y + h / 2.);
                    [[x, if up > 1. { y } else { y + h + 6. * s }], [x + side, level], [x - side, level]]
                });
                let clear = |&[x, y]: &Point| {
                    let b = around([x, y]);
                    x == within(x) && b[3] < view.size[1] && free(&b) && !boxes.iter().any(|o| meet(&b, o))
                };
                if let Some(p) = spots.into_iter().find(clear) {
                    (at, fits) = (p, true)
                }
            }
            if fits {
                boxes.push(around(at));
                placed.push((i, at[0], at[1], at[0] - foot[0], at[1] - foot[1], rank));
            }
        }
        Placed { measure, placed }
    }
}

#[cfg(test)]
pub(super) mod tests {
    use super::*;

    /// Seen from straight above: 10 units a metre, the origin in the middle of 1000 by 1000.
    fn answer(view: Value, items: Vec<Value>) -> Value {
        let mut all = json!({
            "matrix": [0.02, 0, 0, 0, 0, 0, 0, 0, 0, -0.02, 0, 0, 0, 0, 0, 1], "size": [1000, 1000]});
        all.as_object_mut().unwrap().extend(view.as_object().unwrap().clone());
        let out = prepare(json!({"labels": {"view": all, "items": items}}).to_string().as_bytes());
        let n = u32::from_le_bytes(out[..4].try_into().unwrap()) as usize;
        let is: Value = serde_json::from_slice(&out[4..4 + n]).unwrap();
        assert!(is.get("wrong").is_none(), "{is}");
        is
    }
    pub fn place(view: Value, items: Vec<Value>) -> Vec<(usize, f64, f64, f64, f64, f64)> {
        let is = answer(view, items);
        assert_eq!(is["measure"], json!([]));
        serde_json::from_value(is["placed"].clone()).unwrap()
    }
    fn item(kind: &str, x: f64, z: f64, more: Value) -> Value {
        let mut l = json!({"kind": kind, "at": [x, 0, z], "floor": 0, "size": [60, 20]});
        l.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
        l
    }
    fn shown(view: Value, items: &[Value]) -> Vec<usize> {
        place(view, items.to_vec()).iter().map(|l| l.0).collect()
    }

    #[test]
    fn what_matters_most_stays_and_nothing_lies_over_another() {
        let all = [
            item("place", 0., 0., json!({"priority": 55})),
            item("platform", 0., 0.5, json!({"priority": 70})),
            item("platform", 0., 1., json!({"priority": 70, "chosen": true})),
            item("shop", 20., 0., json!({"priority": 15, "near": 110})),
        ];
        assert_eq!(shown(json!({}), &all), [2, 3]);
        // With a way its own names come first, and shops have no room.
        assert_eq!(shown(json!({"route": true}), &all), [2]);
        assert_eq!(shown(json!({"distance": 243}), &all), [2]);
        let end = item("end", 0., 1., json!({}));
        let both = place(json!({"route": true}), [&all[..], &[end]].concat());
        assert_eq!(both.iter().map(|l| l.0).collect::<Vec<_>>(), [4]);
        // What is said now moves up over what is there.
        let now = [item("end", 0., 0., json!({})), item("next", 0., 0., json!({}))];
        let both = place(json!({"route": true, "step": true}), now.to_vec());
        assert_eq!((both[0].4, both[1].4), (0., -26.5));
    }

    #[test]
    fn there_is_room_for_so_many() {
        let many: Vec<_> = (0..40)
            .map(|i| item("platform", (i % 8) as f64 * 10. - 35., (i / 8) as f64 * 5., json!({"priority": 70})))
            .collect();
        for (view, n) in [
            (json!({}), 12),
            (json!({"route": true}), 8),
            (json!({"route": true, "step": true}), 6),
            (json!({"route": true, "step": true, "playing": true}), 0),
            (json!({"train": true}), 24),
        ] {
            assert_eq!(shown(view.clone(), &many).len(), n, "{view}");
        }
        let steps: Vec<_> = many.iter().map(|l| item("step", v(l, 0), v(l, 2), json!({}))).collect();
        assert_eq!(shown(json!({"route": true, "playing": true}), &steps).len(), 4);
        fn v(l: &Value, i: usize) -> f64 {
            l["at"][i].as_f64().unwrap()
        }
    }

    #[test]
    fn controls_and_edges_are_kept_free() {
        let name = [item("platform", 49., 0., json!({"priority": 70}))];
        let at = |view| place(view, name.to_vec());
        assert_eq!(at(json!({}))[0].1, 990.);
        assert_eq!((at(json!({"margin": 8}))[0].1, at(json!({"margin": 8}))[0].3), (962., -28.));
        assert_eq!(at(json!({"margin": 8, "scale": 2}))[0].1, 954.);
        assert!(at(json!({"covered": [[900, 400, 1000, 600]]})).is_empty());
        assert!(at(json!({"inset": [501, 0]})).is_empty());
        // The end of the way finds another place by its mark.
        let end = [item("end", 0., 0., json!({"at": [0, 5, 0]}))];
        assert_eq!(place(json!({"route": true}), end.to_vec())[0].2, 500.);
        let beside = place(json!({"route": true, "covered": [[450, 470, 550, 499]]}), end.to_vec());
        assert_eq!((beside[0].1, beside[0].2), (500., 526.));
        // Lesser names keep off it.
        let place_there = item("place", 0., -0.9, json!({"priority": 55, "size": [4, 4]}));
        assert_eq!(shown(json!({"route": true}), &[end[0].clone(), place_there]), [0]);
    }

    #[test]
    fn only_floors_at_hand_have_names() {
        let on = |kind: &str, x: f64, floor: f64| {
            item(kind, x, 0., json!({"at": [x, floor, 0], "floor": floor, "priority": 70}))
        };
        let all = [
            on("place", -30., 5.),
            on("place", -10., 0.),
            on("place", 10., -5.),
            on("platform", 30., -5.),
            on("end", 0., 5.),
        ];
        let of = |view| {
            let mut is = shown(view, &all);
            is.sort_unstable();
            is
        };
        assert_eq!(of(json!({})), [0, 1, 2, 3, 4]);
        assert_eq!(of(json!({"floors": [0, 0]})), [1, 3, 4]);
        assert_eq!(of(json!({"floors": [0, 0], "train": true})), [1]);
        assert_eq!(of(json!({"top": 3})), [1, 2, 3]);
        assert_eq!(of(json!({"cut": [[-10, 0, 10, 0, 3, -8]]})), [0, 3, 4]);
        let aside = [item("place", 0., 0., json!({"priority": 55, "aside": true}))];
        assert_eq!((shown(json!({}), &aside).len(), shown(json!({"focused": true}), &aside).len()), (1, 0));
    }

    #[test]
    fn a_walker_sees_what_is_near_and_takes_the_next_lift_along() {
        let eye = json!({"eye": {"at": [0, 1.6, 0], "floor": 0}});
        let near = |x: f64, more: Value| {
            let mut all = json!({"priority": 70});
            all.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            item("facility", x, 0., all)
        };
        // (in this view 100 m have room)
        assert_eq!(shown(eye.clone(), &[near(44., json!({"near": 160})), near(-49., json!({"near": 160}))]), [0]);
        assert!(shown(eye.clone(), &[item("level", 5., 0., json!({"priority": 60}))]).is_empty());
        assert!(shown(eye.clone(), &[near(5., json!({"floor": 3}))]).is_empty());
        assert_eq!(shown(eye, &[near(5., json!({"kind": "end", "floor": 3}))]), [0]);
        let next = place(json!({"route": true, "rider": [10, 0, 10]}), vec![item("next", 0., 0., json!({}))]);
        assert_eq!((next[0].1, next[0].2), (600., 600.));
    }

    #[test]
    fn a_train_names_its_own_sectors_and_coaches() {
        let all = [
            item("sector", -40., 0., json!({"priority": 25, "near": 140})),
            item("sector", -20., 0., json!({"chosen": true})),
            item("coach", 0., 0., json!({})),
            item("picked", 20., 0., json!({})),
        ];
        assert_eq!(shown(json!({"train": true}), &all), [3, 1, 2]);
        assert_eq!(shown(json!({"route": true}), &all), [3, 1]);
        assert_eq!(shown(json!({}), &all[..1]), [0]);
    }

    #[test]
    fn a_size_is_asked_for_only_once_it_is_needed() {
        let mut all =
            vec![item("place", 0., 0., json!({"priority": 55})), item("shop", 20., 0., json!({"priority": 15}))];
        for l in &mut all {
            l.as_object_mut().unwrap().remove("size");
        }
        assert_eq!(answer(json!({"route": true}), all.clone())["measure"], json!([0]));
        assert_eq!(answer(json!({}), all)["measure"], json!([0, 1]));
    }
}
