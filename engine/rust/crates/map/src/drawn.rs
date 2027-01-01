//! Pictures the map asks for that swisstopo's sprite has not: the mouth of a tunnel; and for the dark map, where its own
//! are white all over, the rings of the towns and the plates of the roads, light lines on dark ground.
const LINE: [u8; 3] = [0xbd; 3];
const GROUND: [u8; 3] = [0x15; 3];
const PLATE: [u8; 3] = [0x76; 3];

/// On the light map, and on the dark one.
pub const TUNNELS: [&str; 2] = ["tunnel_light", "tunnel_dark"];

/// Width and height in points, and the shapes from the lowest to the uppermost.
struct Drawn {
    size: [f32; 2],
    shapes: Vec<Shape>,
}
enum Shape {
    Disc(f32, [u8; 3]),
    /// Inset, radius of the corners.
    Box(f32, f32, [u8; 3]),
    /// A tunnel's mouth, and the road into it.
    Arch([u8; 3]),
    Road([u8; 3]),
}
impl Shape {
    /// How far a place is outside its edge, points from the picture's middle; and its colour.
    fn far(&self, [x, y]: [f32; 2], half: [f32; 2]) -> (f32, [u8; 3]) {
        let x = x.abs();
        match *self {
            Self::Disc(radius, c) => (x.hypot(y) - radius, c),
            Self::Box(inset, round, c) => {
                let [a, b] = [x - half[0] + inset + round, y.abs() - half[1] + inset + round];
                (a.max(0.).hypot(b.max(0.)) + a.max(b).min(0.) - round, c)
            }
            Self::Arch(c) => ((x.hypot((y + 0.5).min(0.)) - 5.8).max(y - 5.), c),
            Self::Road(c) => ((x - 1. - (y + 0.2) * 0.3).max(y - 5.).max(-0.2 - y), c),
        }
    }
}

/// As the style names it; the number is a disc's diameter, or how many letters a road's plate has room for.
fn drawn(name: &str) -> Option<Drawn> {
    if let Some(is_dark) = TUNNELS.iter().position(|t| *t == name) {
        let [ground, ring, arch] = [[0xff, 0xcd, 0x76], [0x21, 0x4a, 0xa0]][is_dark].map(|c| [c; 3]);
        let shapes = vec![Shape::Disc(10.6, ring), Shape::Disc(9.4, ground), Shape::Arch(arch), Shape::Road(ground)];
        return Some(Drawn { size: [22.; 2], shapes });
    }
    let name = name.strip_prefix("dark|")?;
    let n: f32 = name.rsplit('_').next()?.parse().ok()?;
    if name.starts_with("box_") {
        let shapes = vec![Shape::Box(0.25, 2.5, PLATE), Shape::Box(1.25, 1.5, GROUND)];
        return Some(Drawn { size: [6. + 6. * n, 15.], shapes });
    }
    let discs: &[(f32, bool)] = match name {
        _ if name.starts_with("circle_circle_") => &[(0., true), (2.5, false), (5., true), (7.5, false)],
        _ if name.starts_with("dot_circle_") => &[(0., true), (2.5, false), (5.5, true)],
        _ if name.starts_with("circle_") => &[(0., true), (2.5, false)],
        _ if name.starts_with("dot_") => &[(0., true)],
        _ => return None,
    };
    let disc = |(less, line): &(f32, bool)| Shape::Disc((n - less) / 2., if *line { LINE } else { GROUND });
    Some(Drawn { size: [n + 2.; 2], shapes: discs.iter().map(disc).collect() })
}

pub fn names() -> impl Iterator<Item = String> {
    let discs = ["dot", "circle", "dot_circle", "circle_circle"];
    let discs = discs.into_iter().flat_map(|k| [3, 4, 6, 8, 10, 12].map(|n| format!("{k}_dark_grey_{n}")));
    let dark = discs.chain((1..=12).map(|n| format!("box_white_grey_casing_{n}")));
    dark.map(|n| format!("dark|{n}")).chain(TUNNELS.map(String::from))
}

/// Its width and height in pixels, and those, premultiplied.
pub fn picture(name: &str, ratio: f32) -> Option<([usize; 2], Vec<[u8; 4]>)> {
    let d = drawn(name)?;
    let [w, h] = d.size.map(|s| (s * ratio).ceil() as usize);
    let half = d.size.map(|s| s / 2.);
    let pixel = |i: usize| {
        let at = [(i % w) as f32, (i / w) as f32].map(|v| (v + 0.5) / ratio);
        let at = [at[0] - half[0], at[1] - half[1]];
        d.shapes.iter().fold([0.; 4], |under: [f32; 4], shape| {
            let (far, colour) = shape.far(at, half);
            let share = (0.5 - far * ratio).clamp(0., 1.);
            let over = |i: usize| if i < 3 { f32::from(colour[i]) } else { 255. };
            [0, 1, 2, 3].map(|i| under[i] + (over(i) - under[i]) * share)
        })
    };
    Some(([w, h], (0..w * h).map(|i| pixel(i).map(|v| v.round() as u8)).collect()))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_ring_is_light_outside_and_dark_inside() {
        let ([w, h], p) = picture("dark|circle_dark_grey_12", 2.).unwrap();
        assert_eq!([w, h], [28, 28]);
        assert_eq!((p[0], p[14 * 28 + 14]), ([0; 4], [0x15, 0x15, 0x15, 255]));
        assert_eq!(p[14 * 28 + 3], [0xbd, 0xbd, 0xbd, 255]);
        let ([w, h], p) = picture("dark|box_white_grey_casing_2", 2.).unwrap();
        assert_eq!([w, h], [36, 30]);
        assert_eq!((p[0], p[15 * 36 + 1]), ([0; 4], [0x76, 0x76, 0x76, 255]));
        let ([w, _], p) = picture(TUNNELS[0], 2.).unwrap();
        let at = |x: usize, y: usize| p[y * w + x][0];
        assert_eq!([at(22, 4), at(22, 14), at(22, 30), at(12, 30)], [0xff, 0x76, 0xff, 0x76]);
        assert!(names().all(|n| picture(&n, 2.).is_some()));
    }
}
