//! Badges get first choice, destination signs use only the remaining room.
//! Keep the previous spot where possible so two moving trains do not swap.
use super::*;

#[derive(Default)]
pub(super) struct Room {
    along: f32,
    wanted: f32,
    share: f32,
    fits: bool,
    signed: bool,
}

pub(super) struct Sign<'a> {
    row: &'a Row,
    index: usize,
    marked: bool,
    /// True to size. From further away the badge is all there is of it, and is never left out.
    close: bool,
    spots: Vec<Vec2>,
    offset: f32,
    alpha: f32,
    scale: f32,
    size: Vec2,
    label: &'a str,
    destination: String,
    width: f32,
    previous: Option<Room>,
    badge: Rect,
    above: Option<Rect>,
}

impl<'a> Sign<'a> {
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        canvas: &mut impl Canvas,
        zoom: f64,
        row: &'a Row,
        index: usize,
        marked: bool,
        spots: Vec<Vec2>,
        lift: f32,
        alpha: f32,
        carried: bool,
        previous: Option<Room>,
    ) -> Self {
        let zoom = zoom as f32;
        let close = !row.marker && zoom >= 15.;
        let scale = if marked {
            1.
        } else if close {
            (0.85 + 0.15 * (zoom - 15.)).min(1.)
        } else {
            (1. - 0.3 * (15. - zoom)).max(0.6)
        };
        let label = if close || marked { row.look.label.as_str() } else { "" };
        let label_width = if label.is_empty() { 0. } else { canvas.measure(label, 14.)[0] + 4. };
        let size = Vec2::new(25. + label_width, 23.) * scale;
        let offset = if carried {
            16. + size.y / 2.
        } else if close {
            3. + lift + size.y / 2.
        } else {
            0.
        };
        let mut destination = String::new();
        let mut width = 0.;
        if (zoom >= 17. || marked && close) && !row.look.headsign.trim().is_empty() {
            destination = format!("→ {}", row.look.headsign.trim().chars().take(48).collect::<String>());
            width = canvas.measure(&destination, 11.)[0];
            if width > 160. {
                while width > 160. && destination.len() > 4 {
                    destination.pop();
                    width = canvas.measure(&destination, 11.)[0] + 9.;
                }
                destination.push('…');
            }
        }
        Self {
            row,
            index,
            marked,
            close,
            spots,
            offset,
            alpha,
            scale,
            size,
            label,
            destination,
            width,
            previous,
            badge: [0.; 4],
            above: None,
        }
    }
    fn at(&self, t: f32) -> Rect {
        let n = self.spots.len();
        let f = ((t + 0.5) * n as f32 - 0.5).clamp(0., (n - 1) as f32);
        let i = f.floor() as usize;
        let at = self.spots[i].lerp(self.spots[(i + 1).min(n - 1)], f.fract());
        rect(at - Vec2::Y * self.offset, self.size.x, self.size.y)
    }
    fn draw(&self, canvas: &mut impl Canvas, strong: bool) {
        let (dark, extra) = (canvas.dark(), self.row.look.extra);
        let [bg, fg, day, night] = self.row.look.colors;
        let (line, paper, text) = if dark { (night, 0x16191e, 0xe5e5e5) } else { (day, 0xffffff, 0x343b42) };
        let round = strong.then(|| kante_line::strong_edge(bg, line, fg, dark)).flatten();
        let line = if strong { kante_line::outline(line, fg, dark) } else { line };
        let ink = color(if self.row.look.live { fg } else { line }, self.alpha);
        let rim = round.unwrap_or_else(|| kante_line::rim(bg, fg, extra, dark));
        let edge = color(if self.row.look.live { rim } else { line }, self.alpha);
        let fill = color(if self.row.look.live { bg } else { paper }, self.alpha);
        let r = self.badge;
        let s = self.scale;
        let radius = if self.label.is_empty() { 11.5 * s } else { 6. * s };
        canvas.reserve(grow(r, 2.));
        canvas.pill(grow(r, 1.3 * s), radius + 1.3 * s, edge);
        canvas.pill(r, radius, fill);
        if extra {
            // Dashes follow the inset edge, also on monochrome maps.
            let [l, t, x, b] = grow(r, -2. * s);
            for y in [t, b] {
                let mut at = l + 4. * s;
                while at < x - 4. * s {
                    canvas.line(Vec2::new(at, y), Vec2::new(at + 2. * s, y), s, ink);
                    at += 4. * s
                }
            }
        }
        let mid = center(r);
        let icon = Vec2::new(r[0] + 12.5 * s, mid.y);
        glyph(canvas, self.row.mode, icon, s * 0.78, ink);
        if !self.label.is_empty() {
            canvas.text(mid + Vec2::new(11., 0.9) * s, self.label, 14. * s, ink, [0; 4], 0.)
        }
        if let Some(sign) = self.above {
            canvas.reserve(sign);
            canvas.text(center(sign), &self.destination, 11., color(text, self.alpha), color(paper, self.alpha), 2.)
        }
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) fn place(
    canvas: &mut impl Canvas,
    screen: Rect,
    mut signs: Vec<Sign<'_>>,
    history: &mut FxHashMap<String, History>,
    targets: &mut [Target],
    taken: &mut Vec<Rect>,
    strong: bool,
    dt: f32,
    pending: &mut bool,
) {
    signs.sort_by_key(|s| (!s.marked, !s.previous.as_ref().is_some_and(|h| h.fits), &s.row.id));
    for s in &mut signs {
        let fresh = s.previous.is_none();
        let mut h = s.previous.take().unwrap_or_default();
        let desired = if s.marked || !s.close {
            Some(0.)
        } else {
            [h.wanted, 0., 0.25, -0.25, 0.42, -0.42].into_iter().take(if s.spots.len() == 1 { 1 } else { 6 }).find(
                |&t| {
                    let b = s.at(t);
                    overlap(screen, b) && !taken.iter().any(|&r| overlap(grow(b, 1.), r))
                },
            )
        };
        h.fits = desired.is_some();
        h.wanted = desired.unwrap_or(h.wanted);
        let goal = f32::from(h.fits);
        if fresh || s.marked {
            h.along = h.wanted;
            h.share = goal;
        }
        h.along += (h.wanted - h.along) * (dt * 8.).min(1.);
        if (h.along - h.wanted).abs() < 0.01 {
            h.along = h.wanted
        }
        h.share += (goal - h.share).clamp(-dt / 0.2, dt / 0.2);
        *pending |= h.along != h.wanted || h.share != goal;
        s.alpha *= h.share;
        s.badge = s.at(h.along);
        if h.fits {
            taken.push(s.badge)
        }
        s.previous = Some(h);
    }
    for s in &mut signs {
        let h = s.previous.as_mut().unwrap();
        let at = Vec2::new(center(s.badge).x, s.badge[1] - 9.);
        let sign = rect(at, s.width + 4., 16.);
        let check = if h.signed { sign } else { [sign[0] - 10., sign[1] - 5., sign[2] + 10., sign[3]] };
        h.signed = h.fits && s.width > 0. && (s.marked || !taken.iter().any(|&b| overlap(check, b)));
        if h.signed {
            taken.push(sign);
            s.above = Some(sign)
        }
    }
    for (z, mut s) in signs.into_iter().rev().enumerate() {
        if s.alpha > 0. {
            s.draw(canvas, strong);
            let target = &mut targets[s.index];
            target.z = z + 1;
            target.badge = Some(s.badge);
            target.sign = s.above;
            target.bounds = if target.hulls.is_empty() { s.badge } else { union(target.bounds, s.badge) };
            if let Some(sign) = s.above {
                target.bounds = union(target.bounds, sign)
            }
        }
        history.get_mut(&s.row.id).unwrap().room = s.previous.take();
    }
}

fn glyph(c: &mut impl Canvas, mode: i32, at: Vec2, s: f32, ink: Ink) {
    let p = |x: f32, y: f32| at + Vec2::new(x - 12., y - 12.) * s;
    let mut path = |points: &[(f32, f32)]| {
        for pair in points.windows(2) {
            let [(x, y), (a, b)] = [pair[0], pair[1]];
            c.line(p(x, y), p(a, b), 1.9 * s, ink)
        }
    };
    match mode {
        5 => {
            path(&[(3., 17.), (2., 13.), (12., 9.), (22., 13.), (20., 18.), (4., 18.), (3., 17.)]);
            path(&[(6., 11.), (6., 6.), (18., 6.), (18., 11.)]);
            path(&[(12., 6.), (12., 2.)]);
            path(&[(4., 21.), (20., 21.)])
        }
        7 | 9 => {
            path(&[(1., 6.), (23., 2.)]);
            path(&[(12., 4.), (12., 8.)]);
            path(&[(6., 8.), (18., 8.), (21., 12.), (20., 20.), (4., 20.), (3., 12.), (6., 8.)]);
            path(&[(4., 15.), (20., 15.)]);
            path(&[(12., 8.), (12., 15.)])
        }
        6 => {
            path(&[(2., 22.), (22., 14.)]);
            path(&[(4., 18.), (4., 9.), (19., 3.), (19., 12.), (4., 18.)]);
            path(&[(11., 6.), (11., 15.)])
        }
        _ => {
            let tram = matches!(mode, 2 | 4);
            let bus = matches!(mode, 3 | 10 | 0 | 11);
            let t = if tram { 6. } else { 3. };
            path(&[(5., 18.), (5., t + 2.), (7., t), (17., t), (19., t + 2.), (19., 18.), (5., 18.)]);
            path(&[(5., 12.), (19., 12.)]);
            if tram {
                path(&[(9., 1.), (15., 1.), (11., 6.)])
            }
            if !bus {
                path(&[(12., t), (12., 12.)]);
                path(&[(8., 18.), (4., 22.)]);
                path(&[(16., 18.), (20., 22.)]);
                path(&[(6., 21.), (18., 21.)])
            } else {
                path(&[(7., 18.), (7., 21.)]);
                path(&[(17., 18.), (17., 21.)])
            }
            for x in [8., 16.] {
                c.pill(rect(p(x, 15.), 2.4 * s, 2.4 * s), s, ink)
            }
        }
    }
}
