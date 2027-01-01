use super::*;
use crate::layers::Frame;
use kurbo::{BezPath, PathEl, Shape};
use std::sync::LazyLock;

type Colour = [u8; 4];
pub(crate) fn rgba(rgb: u32, alpha: f64) -> Colour {
    let [_, r, g, b] = rgb.to_be_bytes();
    [r, g, b, (alpha * 255.).round() as u8]
}
fn xy(p: DVec2) -> [f32; 2] {
    p.as_vec2().to_array()
}
pub(crate) fn stroke(f: &mut Frame<'_>, a: DVec2, b: DVec2, width: f64, c: Colour) {
    let n = (b - a).normalize_or_zero().perp() * (width / 2.);
    f.triangle([a - n, a + n, b + n].map(xy), c);
    f.triangle([b + n, b - n, a - n].map(xy), c);
}
pub(crate) fn disc(f: &mut Frame<'_>, p: DVec2, r: f64, c: Colour) {
    plate(f, p, DVec2::splat(r), r, c);
}
pub(crate) fn plate(f: &mut Frame<'_>, p: DVec2, half: DVec2, r: f64, c: Colour) {
    // (from the end of the last corner: the right side is a part of the outline too)
    let mut prev = p + half.with_y(r - half.y);
    let steps = if r <= 3. { 3 } else { 5 };
    for (i, d) in [DVec2::ONE, DVec2::new(-1., 1.), DVec2::NEG_ONE, DVec2::new(1., -1.)].iter().enumerate() {
        let corner = p + *d * (half - r);
        for j in 0..=steps {
            let q = corner + r * DVec2::from_angle((i as f64 + j as f64 / steps as f64) * std::f64::consts::FRAC_PI_2);
            if q.distance_squared(prev) > 1e-8 {
                f.triangle([p, prev, q].map(xy), c);
            }
            prev = q;
        }
    }
}

/// A line with round ends. Its stretches share their corners, so that nothing lies twice over a see-through one.
pub(super) fn ribbon(f: &mut Frame<'_>, points: &[(DVec2, f64)], colours: &[Colour], half: f64) {
    let way = |i: usize| (points[i + 1].0 - points[i].0).normalize_or_zero();
    let mut first = 0;
    for last in 1..points.len() {
        // (where a train turns round, or a way does, there is no shared corner)
        if last + 1 < points.len() && way(last - 1).dot(way(last)) > -0.2 {
            continue;
        }
        let side = |i: usize| {
            let (a, b) = (way(i.max(first + 1) - 1).perp(), way(i.min(last - 1)).perp());
            let middle = (a + b).normalize_or_zero();
            middle * (half * points[i].1 / middle.dot(a).max(0.75))
        };
        for i in first..last {
            let (a, b, m, n, c) = (points[i].0, points[i + 1].0, side(i), side(i + 1), colours[i]);
            if c[3] > 0 {
                f.triangle([a - m, a + m, b + n].map(xy), c);
                f.triangle([b + n, b - n, a - m].map(xy), c);
            }
        }
        for (i, d, c) in [(first, -way(first), colours[first]), (last, way(last - 1), colours[last - 1])] {
            let (p, r) = (points[i].0, half * points[i].1);
            let rim = |k: i32| p + r * DVec2::from_angle(f64::from(k) * std::f64::consts::FRAC_PI_6).rotate(d);
            for k in -3..3 {
                if c[3] > 0 {
                    f.triangle([p, rim(k), rim(k + 1)].map(xy), c);
                }
            }
        }
        first = last;
    }
}

/// A sign's strokes round its middle, from a drawing of 24 by 24.
pub(crate) type Art = Vec<(DVec2, DVec2)>;
type Paths = FxHashMap<String, Art>;
static GLYPHS: LazyLock<Paths> = LazyLock::new(|| {
    let paths: FxHashMap<String, String> =
        serde_json::from_str(include_str!("../../../../../../shared/map-glyphs.json")).unwrap();
    paths.into_iter().map(|(id, path)| (id, strokes(&BezPath::from_svg(&path).unwrap()))).collect()
});
fn strokes(path: &BezPath) -> Art {
    let mut lines = vec![];
    let mut first = DVec2::ZERO;
    let mut last = first;
    kurbo::flatten(path, 0.35, |el| {
        let p = match el {
            PathEl::MoveTo(q) => {
                first = DVec2::new(q.x, q.y) - 12.;
                last = first;
                return;
            }
            PathEl::LineTo(q) => DVec2::new(q.x, q.y) - 12.,
            PathEl::ClosePath => first,
            _ => return,
        };
        lines.push((last, p));
        last = p;
    });
    lines
}
/// A sign by its name in shared/map-glyphs.json, or as the paths and circles of an SVG.
pub(crate) fn art(key: &str) -> Art {
    if key.contains('<') {
        let mut lines = vec![];
        for tag in key.split('<').skip(1) {
            let value = |name: &str| {
                let (_, rest) = tag.split_once(&format!(" {name}=\""))?;
                rest.split_once('"').map(|v| v.0)
            };
            let number = |name| value(name).and_then(|v| v.parse::<f64>().ok());
            if let Some(path) = value("d").and_then(|d| BezPath::from_svg(d).ok()) {
                lines.extend(strokes(&path));
            } else if let (Some(x), Some(y), Some(r)) = (number("cx"), number("cy"), number("r")) {
                lines.extend(strokes(&kurbo::Circle::new((x, y), r).into_path(0.1)));
            }
        }
        return lines;
    }
    let id = key.split(['.', ':']).next().unwrap_or_default();
    let id = match id {
        "restaurant" | "food" => "fork",
        "toilet" | "toilets" => "wc",
        "water" => "drop",
        "shopping" | "shop" => "bag",
        "tram" | "rail" | "station" => "train",
        "cafe" => "cup",
        "bicycle" => "bike",
        "hotel" => "bed",
        "event" => "calendar",
        "bank" => "cash",
        "park" => "tree",
        _ => id,
    };
    GLYPHS.get(id).cloned().unwrap_or_default()
}
pub(crate) fn glyph(f: &mut Frame<'_>, p: DVec2, lines: &Art, r: f64, c: Colour) {
    if lines.is_empty() {
        disc(f, p, r * 0.32, c);
    }
    for &(a, b) in lines {
        let d = (b - a).normalize_or_zero() * 0.65;
        stroke(f, p + (a - d) * (r / 16.), p + (b + d) * (r / 16.), r / 7., c);
    }
}
/// The app's pin: a round head over the point it stands on.
fn drop(f: &mut Frame<'_>, tip: DVec2, head: DVec2, r: f64, c: Colour) {
    let side = DVec2::new(r * 0.86, r * 0.51);
    f.triangle([head + side, head + side * DVec2::new(-1., 1.), tip].map(xy), c);
    disc(f, head, r, c);
}

#[derive(Clone, Copy, Default, Serialize, Deserialize, Debug)]
pub(crate) struct Rect([f64; 4]);
impl Rect {
    pub(super) fn new(p: DVec2, h: DVec2) -> Self {
        Self([p.x - h.x, p.y - h.y, p.x + h.x, p.y + h.y])
    }
    pub(super) fn center(self) -> DVec2 {
        let [a, b, c, d] = self.0;
        DVec2::new(a + c, b + d) / 2.
    }
    fn half(self) -> DVec2 {
        let [a, b, c, d] = self.0;
        DVec2::new(c - a, d - b) / 2.
    }
    fn meets(self, b: Self) -> bool {
        ((self.center() - b.center()).abs() - (self.half() + b.half())).max_element() < 2.
    }
    pub(super) fn distance(self, p: DVec2) -> f64 {
        ((p - self.center()).abs() - self.half()).max(DVec2::ZERO).length()
    }
    fn inside(self, view: Self) -> bool {
        let [x, y, r, b] = self.0;
        let [l, t, w, h] = view.0;
        x >= l && y >= t && r <= w && b <= h
    }
}
#[derive(Clone, Copy)]
pub(super) enum Icon<'a> {
    /// An end of the trip; in outline where it begins or goes past.
    Pin(bool),
    /// A place looked for.
    Found(&'a Art),
    /// A place of a kind that is switched on, or so many events.
    Glyph(&'a Art, usize),
    Stop(bool, bool),
    Edge(&'a str),
    Ride(u32, bool, bool),
    Board(&'a str, &'a str),
    Level(bool, &'a str, &'a Art),
    Door,
    /// Only a name: another mark stands there, so wide from its middle.
    Name(f64),
}
pub(super) struct Mark<'a> {
    p: DVec2,
    icon: Icon<'a>,
    priority: u8,
    pub order: usize,
    pub selected: bool,
    pub scale: f64,
    pub alpha: f64,
    /// A railway station's.
    pub rail: bool,
    pub hit: Option<Hit>,
    pub tier: Tier,
    /// Which sign it has: many of the same kind need no word for it.
    pub glyph: &'a str,
    name: String,
    size: f32,
}
impl<'a> Mark<'a> {
    pub(super) fn new(p: DVec2, icon: Icon<'a>, priority: u8) -> Self {
        Self {
            p,
            icon,
            priority,
            order: 0,
            selected: false,
            scale: 1.,
            alpha: 1.,
            rail: false,
            hit: None,
            tier: Tier::Real,
            glyph: "",
            name: String::new(),
            size: 12.,
        }
    }
    pub(super) fn label(&mut self, name: &str, size: f32) {
        self.name = name.split_whitespace().collect::<Vec<_>>().join(" ");
        self.size = size;
    }
    /// An end of the trip or a place looked for: it stands over what drives by.
    fn is_pin(&self) -> bool {
        matches!(self.icon, Icon::Pin(_) | Icon::Found(_))
    }
    fn bounds(&self, v: &View<'_>, f: &mut Frame<'_>) -> Rect {
        let mut p = self.p;
        let z = v.zoom;
        let mut text = |s: &str, size| f64::from(f.measure(s, size)[0]);
        let h = match self.icon {
            Icon::Pin(_) => {
                p.y -= 15.;
                DVec2::new(12., 15.)
            }
            Icon::Found(_) => {
                p.y -= 19. * self.scale;
                DVec2::new(15.2, 19.) * self.scale
            }
            Icon::Glyph(..) => DVec2::splat(self.scale * 11.),
            Icon::Stop(rail, named) => DVec2::splat(if rail {
                if z >= 14. {
                    6.
                } else {
                    5.
                }
            } else if named {
                4.5
            } else {
                3.5
            }),
            Icon::Edge(s) => {
                let t = ((z - 17.) / 2.).clamp(0., 1.);
                let r = if s.is_empty() { 4. + 2. * t } else { 7. + 4. * t };
                DVec2::new(r.max(text(s, (r * 1.3) as f32) / 2. + r * 0.45), r)
            }
            Icon::Ride(_, end, _) => DVec2::splat(
                (if end { 6.5 } else { 4. }) + ((z - 9.) / 5.).clamp(0., 1.) + 0.5 * ((z - 14.) / 3.).clamp(0., 1.),
            ),
            Icon::Board(noun, s) => {
                p.y -= 21.;
                DVec2::new(((text(noun, 12.) + text(s, 17.)) / 2. + 12.).max(14.), 14.)
            }
            Icon::Level(_, s, _) => DVec2::new(text(s, 12.) / 2. + 19., 10.),
            Icon::Door => DVec2::splat(5.),
            Icon::Name(r) => DVec2::splat(r),
        };
        Rect::new(p, h)
    }
    fn paint(&self, f: &mut Frame<'_>, v: &View<'_>, rect: Rect) {
        let p = rect.center();
        let h = rect.half();
        let r = h.y;
        let col = |rgb| rgba(rgb, self.alpha);
        let paper = col(v.paper());
        let ink = col(v.ink());
        let accent = col(v.accent());
        let white = col(0xffffff);
        let thin = col(if v.dark { 0x555555 } else { 0xcccccc });
        let text = |f: &mut Frame<'_>, p, s, size, c| f.text(xy(p), s, size, c, [0; 4], 0.);
        let on_accent = col(if v.dark { 0x151515 } else { 0xffffff });
        if self.selected && !matches!(self.icon, Icon::Found(_)) {
            disc(f, p, r + 5., rgba(v.accent(), 0.28));
        }
        match self.icon {
            Icon::Name(_) => {}
            Icon::Pin(outline) => {
                let head = p - DVec2::Y * 3.;
                drop(f, self.p, head, 12., accent);
                if outline {
                    drop(f, self.p - DVec2::Y * 3.6, head, 10., paper);
                }
                disc(f, head, 4.5, if outline { accent } else { paper });
                if outline {
                    disc(f, head, 2.5, paper);
                }
            }
            Icon::Found(art) => {
                let head = DVec2::new(p.x, rect.0[1] + h.x);
                drop(f, self.p, head, h.x, accent);
                glyph(f, head, art, h.x, on_accent);
            }
            Icon::Glyph(art, count) => {
                disc(f, p, r, thin);
                disc(f, p, r - 1., if self.selected { accent } else { paper });
                glyph(f, p, art, r, if self.selected { on_accent } else { ink });
                if count > 1 {
                    let q = p + DVec2::new(r * 0.8, -r * 0.8);
                    disc(f, q, 7., accent);
                    text(f, q, &count.min(99).to_string(), 10., paper);
                }
            }
            Icon::Stop(true, _) => {
                plate(f, p, h, 2.5, paper);
                plate(f, p, h - 1.5, 1., accent);
            }
            Icon::Stop(false, _) | Icon::Edge("") | Icon::Door => {
                disc(f, p, r, paper);
                disc(f, p, r - 1.5, accent);
            }
            Icon::Edge(s) => {
                plate(f, p, h, r * 0.6, if self.selected { accent } else { thin });
                plate(f, p, h - if self.selected { 2. } else { 0.8 }, r * 0.5, paper);
                text(f, p, s, (r * 1.3) as f32, accent);
            }
            Icon::Ride(color, end, change) => {
                if change {
                    disc(f, p, 10., ink);
                    disc(f, p, 8., paper);
                }
                disc(f, p, r, col(color));
                disc(f, p, r - if end { 2.5 } else { 2. }, white);
            }
            Icon::Board(noun, label) => {
                plate(f, p, h, 6., paper);
                plate(f, p, h - 1., 5., col(0x151515));
                let shift = f64::from(f.measure(label, 17.)[0]);
                let noun_width = f64::from(f.measure(noun, 12.)[0]);
                text(f, p - DVec2::X * (shift / 2. + 3.), noun, 12., white);
                text(f, p + DVec2::X * (noun_width / 2. + 3.), label, 17., white);
            }
            Icon::Level(up, label, way) => {
                plate(f, p, h, 5., thin);
                plate(f, p, h - 1., 4., paper);
                let q = p - DVec2::X * (h.x - 22.);
                let dir = DVec2::Y * if up { -4. } else { 4. };
                stroke(f, q - dir, q + dir, 1.6, ink);
                for side in [-3., 3.] {
                    stroke(f, q + dir, q + DVec2::X * side, 1.5, ink);
                }
                glyph(f, q - DVec2::X * 12., way, 8., ink);
                text(f, p + DVec2::X * 11., label, 12., ink);
            }
        }
    }
}

pub(super) struct Scene<'a> {
    view: &'a View<'a>,
    pub marks: Vec<Mark<'a>>,
}
impl<'a> Scene<'a> {
    pub(super) fn new(view: &'a View<'a>) -> Self {
        Self { view, marks: vec![] }
    }
    pub(super) fn draw(mut self, f: &mut Frame<'_>, sides: &mut FxHashMap<String, usize>, avoid: &Avoid) -> Vec<Hit> {
        let v = self.view;
        self.marks.sort_by_key(|m| (m.priority, m.order));
        let mut taken = vec![];
        let mut shown = vec![];
        // A town's name stays where signs of the host come.
        let gives = |m: &Mark| m.priority == super::signs::PRIORITY && !m.selected;
        let hold = |f: &mut Frame<'_>, m: &Mark, r: Rect| {
            let r = r.0.map(|x| x as f32);
            if gives(m) {
                f.give(r);
            } else {
                f.reserve(r);
            }
        };
        let places: Vec<Rect> = f.places().iter().map(|r| Rect(*r)).collect();
        let free = |m: &Mark, r: &Rect| !gives(m) || !places.iter().any(|p| r.meets(*p));
        // Reserve icons first, then try each name on all four sides. Nothing
        // behind the sheet should block a visible name on its other side.
        let mut same = FxHashMap::default();
        for m in self.marks.iter().filter(|m| m.tier == Tier::Kind) {
            *same.entry(m.glyph).or_insert(0) += 1;
        }
        let [l, t, r, b]: [f64; 4] = std::array::from_fn(|i| v.camera.covered[i].max(avoid.edges[i]));
        let safe = Rect([l, t, v.camera.size.x - r, v.camera.size.y - b]);
        for mut m in self.marks {
            let rect = m.bounds(v, f);
            // Places of the map give way to each other; what was looked for is there unless it lies on another.
            let heart = Rect::new(rect.center(), rect.half() * if matches!(m.icon, Icon::Found(_)) { 0.5 } else { 1. });
            if matches!(m.icon, Icon::Glyph(..) | Icon::Found(_))
                && !m.selected
                && (taken.iter().any(|&x| heart.meets(x)) || !free(&m, &rect))
            {
                continue;
            }
            if let Some(hit) = &mut m.hit {
                (hit.rect, hit.selected) = (rect, m.selected);
            }
            taken.push(rect);
            hold(f, &m, rect);
            shown.push((m, rect));
        }
        for (m, rect) in shown.iter().rev() {
            let from = f.scene.quads.len();
            m.paint(f, v, *rect);
            if m.is_pin() {
                let pin = f.scene.quads.drain(from..);
                f.scene.top.extend(pin);
            }
        }
        let mut next = FxHashMap::default();
        // Names of their own come before words for a kind.
        let mut order: Vec<_> = (0..shown.len()).collect();
        order.sort_by_key(|&i| (shown[i].0.priority, shown[i].0.tier));
        for i in order {
            let (m, rect) = &mut shown[i];
            let crowded = m.tier == Tier::Kind && same.get(m.glyph).is_some_and(|&n| n > 2);
            if m.name.is_empty() || (crowded && !m.selected) {
                continue;
            }
            let id = m.hit.as_ref().map_or_else(|| m.name.clone(), |h| format!("{}:{}:{:?}", h.kind, h.id, h.edge));
            let (name, size) = wrap(f, &m.name, m.size);
            let h = size / 2. + 2.;
            let off = rect.half() + h + 2.;
            let sides_of = [DVec2::Y, DVec2::X, DVec2::NEG_X, DVec2::NEG_Y];
            let order = if matches!(m.icon, Icon::Stop(..)) { [1, 0, 2, 3] } else { [0, 1, 2, 3] };
            let fits = |side: usize| {
                let label = Rect::new(rect.center() + off * sides_of[side], h);
                (label.inside(safe) && !avoid.boxes.iter().any(|&x| label.meets(x))).then_some((side, label))
            };
            let candidates = || sides.get(&id).copied().into_iter().chain(order).filter_map(fits);
            let free = candidates().find(|(_, label)| !taken.iter().any(|&x| label.meets(x)) && free(m, label));
            // (what is chosen says its name, even over its neighbours)
            let Some((side, label)) = free.or_else(|| candidates().next().filter(|_| m.selected)) else { continue };
            let colour = if matches!(m.icon, Icon::Stop(..) | Icon::Edge(_)) {
                v.accent()
            } else if v.dark {
                0xffffff
            } else {
                0x151515
            };
            f.text(xy(label.center()), &name, m.size, rgba(colour, m.alpha), rgba(v.paper(), m.alpha * 0.9), 2.);
            if let Some(hit) = &mut m.hit {
                hit.label = Some(label);
            }
            if m.rail {
                f.reserve_name(label.0.map(|x| x as f32));
            }
            taken.push(label);
            hold(f, m, label);
            next.insert(id, side);
        }
        let hits = shown.into_iter().filter_map(|(m, _)| m.hit).collect();
        *sides = next;
        hits
    }
}

fn wrap(f: &mut Frame<'_>, s: &str, size: f32) -> (String, DVec2) {
    let mut name = s.chars().take(60).collect::<String>();
    if f.measure(&name, size)[0] > 140. {
        if let Some((middle, _)) = name.match_indices(' ').min_by_key(|(i, _)| i.abs_diff(name.len() / 2)) {
            name.replace_range(middle..=middle, "\n");
        }
        name = name
            .lines()
            .map(|line| {
                let mut t = line.to_string();
                while t.len() > 1 && f.measure(&t, size)[0] > 142. {
                    t.pop();
                }
                if t != line {
                    t.push('…');
                }
                t
            })
            .collect::<Vec<_>>()
            .join("\n");
    }
    let [w, h] = f.measure(&name, size);
    (name, DVec2::new(w.into(), h.into()))
}
