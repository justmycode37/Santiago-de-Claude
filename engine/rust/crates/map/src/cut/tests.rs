use super::*;
use crate::houses::tests::{others, Town, ON};
use crate::layers::{Frame, Layer};
use crate::world::{Kind, Pass, Program, Solid, When, World};

/// Leaves out what it is told to.
#[derive(Default)]
struct Digs {
    holes: Option<Arc<Holes>>,
    /// Which level it was and which it is, how far it has gone over, and how high both are.
    level: Option<(usize, usize, f64, f64)>,
    masks: Option<Arc<Masks>>,
    behind: Option<(Program, Solid)>,
    at: Option<u32>,
}
/// Red a little under all of the land, or what is left out would look like the bare ground.
const RED: &str = "@group(0) @binding(1) var<uniform> clip: mat4x4f;
    @vertex fn v(@location(0) p: vec2f) -> @builtin(position) vec4f { return clip * vec4f(p, 499.5, 1.0); }
    @fragment fn f() -> @location(0) vec4f { return vec4f(1.0, 0.0, 0.0, 1.0); }";
const HERE: [f64; 2] = [20., 12.];

impl Layer for Digs {
    fn update(&mut self, json: &str) -> bool {
        let (place, holes, level): ([f64; 2], Vec<Vec<[f32; 2]>>, _) = serde_json::from_str(json).unwrap();
        self.holes = Some(Arc::new(Holes::new(place.into(), &holes)));
        self.level = level;
        true
    }
    fn draw(&mut self, _: &mut Frame<'_>) -> bool {
        false
    }
    fn hit(&self, _: DVec2) -> Option<String> {
        None
    }
    fn stand(&mut self, world: &mut World<'_>) -> bool {
        self.holes.iter().for_each(|h| world.leave(h));
        let place = world.eye.camera.middle;
        let at = world.stand(place, [DVec3::new(-9., -9., 490.), DVec3::new(9., 9., 510.)], 1., 1.);
        self.at = at;
        self.behind.get_or_insert_with(|| {
            let source = wgpu::ShaderSource::Wgsl(RED.into());
            let attributes = &wgpu::vertex_attr_array![0 => Float32x2];
            let step_mode = wgpu::VertexStepMode::Vertex;
            let corner = wgpu::VertexBufferLayout { array_stride: 8, step_mode, attributes };
            let shader = wgpu::ShaderModuleDescriptor { label: None, source };
            let entries = ["v", "f", "f"];
            let program =
                world.stage.program(Kind { name: "red", shader, entries, corner, when: When::Solid, has_image: false });
            let corners = [[-300f32, -300.], [900., -300.], [-300., 900.]];
            let solid = world.stage.solid(bytemuck::bytes_of(&corners), bytemuck::bytes_of(&[0u16, 1, 2, 0]), 3, &[]);
            (program, solid)
        });
        if let Some((was, now, share, top)) = self.level {
            let masks = self.masks.get_or_insert_with(|| {
                // (the first has all of its box but a rim, the second its northern half)
                let layer = |from: usize| -> Vec<u8> {
                    let is_in = |i: usize| (1..15).contains(&(i % 16)) && (from.max(1)..15).contains(&(i / 16));
                    (0..256).map(|i| if is_in(i) { 255 } else { 0 }).collect()
                };
                let [w, s] = HERE;
                let ends = [DVec2::new(-w, -s), DVec2::new(w, s) * 2.];
                Arc::new(Masks::new(world.stage, place, ends, [16; 2], vec![layer(0), layer(8)]))
            });
            world.open(Cut { masks: masks.clone(), was, now, share, tops: [top; 2], dim: 0., looked: None });
        }
        false
    }
    fn solid(&self, pass: &mut Pass<'_, '_>) {
        let (Some((program, solid)), Some(at)) = (&self.behind, self.at) else { return };
        pass.with(program);
        pass.at(at);
        pass.draw(solid);
    }
}

fn lean(town: &mut Town, pitch: f64) {
    town.map.touch.set_tilt(Some(crate::Tilt { chosen: pitch, from: 14. }));
    town.map.camera.pitch = pitch;
}
fn dug() -> Option<Town> {
    let mut town = Town::new()?;
    town.map.layers.push(("digs", Box::<Digs>::default()));
    Some(town)
}
fn tell(town: &mut Town, holes: &[Vec<[f32; 2]>], level: Option<(usize, usize, f64, f64)>) -> Vec<u8> {
    let place = town.map.camera.middle.to_array();
    assert!(town.map.update("digs", &serde_json::json!([place, holes, level]).to_string()));
    town.rest()
}
/// How many metres the land is left out for, seen from straight above it.
fn area(town: &Town, bare: &[u8], now: &[u8]) -> f64 {
    let c = &town.map.camera;
    others(bare, now) as f64 * (metres_round(c.middle) / c.world()).powi(2)
}

#[test]
fn a_hole_is_in_the_land_and_in_nothing_that_stands_on_it() {
    let Some(mut town) = dug() else { return };
    lean(&mut town, 1.);
    let bare = town.rest();
    let hole = |x: f32, y: f32| {
        let square = [[0., 0.], [15., 0.], [15., 10.], [0., 0.], [15., 10.], [0., 10.]];
        square.map(|[a, b]| [a + x, b + y]).to_vec()
    };
    let open = tell(&mut town, &[hole(-20., -15.), hole(5., 3.)], None);
    let left_out = area(&town, &bare, &open);
    assert!((left_out - 300.).abs() < 10., "{left_out} square metres");
    // (nothing is behind it, and the first lies in the south-west)
    let at = |x: usize, y: usize| &open[(y * 256 + x) * 4..][..4];
    let metre = town.map.camera.world() / metres_round(town.map.camera.middle);
    let pixel = |x: f64, y: f64| ((128. + x * metre) as usize, (128. - y * metre) as usize);
    let ((x, y), (x1, y1)) = (pixel(-12., -10.), pixel(-12., 10.));
    assert_ne!(at(x, y), &bare[..4]);
    assert_eq!(at(x1, y1), &bare[..4]);
    assert_eq!(others(&tell(&mut town, &[], None), &bare), 0);

    // Houses are not cut: where they stand over a hole they are as they were, but for the pixels at their edges.
    lean(&mut town, 50.);
    let houses = town.told(ON);
    let both = tell(&mut town, &[hole(-7., -5.)], None);
    town.told("{}");
    let holed = town.rest();
    let bare = tell(&mut town, &[], None);
    let alike = |i: usize, a: &[u8], b: &[u8]| a[i * 4..][..4] == b[i * 4..][..4];
    let (mut kept, mut cut) = (0, 0);
    for i in 0..bare.len() / 4 {
        if !alike(i, &houses, &bare) {
            kept += usize::from(alike(i, &both, &houses));
            cut += usize::from(!alike(i, &both, &houses));
        }
    }
    assert!(others(&holed, &bare) > 500 && kept > 2000 && cut * 200 < kept, "{kept} {cut}");
}

#[test]
fn one_looks_into_a_level_past_all_that_stands_over_it() {
    let Some(mut town) = dug() else { return };
    lean(&mut town, 1.);
    let bare = town.rest();
    let [w, s] = HERE;
    let first = tell(&mut town, &[], Some((0, 1, 1., 490.)));
    // (its box but a rim of one of 16 pixels, whose edge lies halfway between two)
    let whole = 4. * w * s * (14. / 16.) * (14. / 16.);
    let seen = area(&town, &bare, &first);
    assert!((seen - whole).abs() < whole * 0.08, "{seen} of {whole}");
    let second = tell(&mut town, &[], Some((1, 2, 1., 490.)));
    let half = area(&town, &bare, &second);
    assert!((half - whole / 2.).abs() < whole * 0.08, "{half} of {whole}");
    // On its way from none it is there in some of the pixels, and one that has gone leaves nothing out.
    let some = tell(&mut town, &[], Some((0, 1, 0.25, 490.)));
    let going = area(&town, &bare, &some);
    assert!((going - whole / 4.).abs() < whole * 0.04, "{going} of {whole}");
    assert_eq!(others(&tell(&mut town, &[], Some((1, 0, 1., 490.))), &bare), 0);

    // Tilted, houses over it go, and more of the land the deeper it lies: what is before it, as the eye has it.
    lean(&mut town, 50.);
    let bare = tell(&mut town, &[], None);
    let shallow = others(&bare, &tell(&mut town, &[], Some((0, 1, 1., 499.))));
    let deep = others(&bare, &tell(&mut town, &[], Some((0, 1, 1., 485.))));
    assert!(shallow > 500 && deep > shallow + 300, "{shallow} {deep}");
    let level = Some((0, 1, 1., 499.9));
    let (open, houses) = (tell(&mut town, &[], level), town.told(ON));
    let without = tell(&mut town, &[], None);
    assert!(others(&houses, &without) > 1000);
    let covered = (0..bare.len() / 4).filter(|i| {
        let at = |a: &[u8]| [a[i * 4], a[i * 4 + 1], a[i * 4 + 2]];
        at(&open) != at(&bare) && at(&houses) != at(&open)
    });
    let (covered, all) = (covered.count(), others(&open, &bare));
    assert!(all > 5000 && covered * 50 < all, "{covered} of {all}");
}

#[test]
fn a_box_is_cut_where_it_lies_over_the_outline_or_before_it() {
    let Some(town) = Town::new() else { return };
    let place = town.map.camera.middle;
    let ends = [DVec2::ZERO, DVec2::new(10., 10.)];
    let masks = Masks::new(&town.map.gpu.stage, place, ends, [2; 2], vec![vec![255, 0, 255, 255]]);
    let metre = 1. / metres_round(place);
    let at = |x: f64, y: f64| place + DVec2::new(x, -y) * metre;
    // (rows from the south, pixels from the west)
    assert!(masks.holds(1, at(2., 2.)) && !masks.holds(1, at(7., 2.)) && masks.holds(1, at(7., 7.)));
    assert!(!masks.holds(0, at(2., 2.)) && !masks.holds(2, at(2., 2.)) && !masks.holds(1, at(-1., 2.)));
    let cut = Cut { masks: Arc::new(masks), was: 0, now: 1, share: 1., tops: [0., 400.], dim: 0., looked: None };
    assert!(cut.holds(at(2., 2.)));
    // From another place its box is where it was.
    let [low, high] = cut.ends(at(-100., 50.));
    assert!((low - DVec2::new(100., -50.)).length() < 1e-3 && (high - low - 10.).length() < 1e-3);

    let (ends, eye) = (cut.ends(place), DVec3::new(5., -500., 900.));
    let meets = |x: f64, y: f64, low: f64, high: f64| {
        cut.meets(ends, [DVec3::new(x, y, low), DVec3::new(x + 5., y + 5., high)], eye)
    };
    assert!(meets(2., 2., 380., 420.) && !meets(20., 2., 380., 390.));
    // (100 metres high and as far to the south of it as the line of sight goes up in that)
    assert!(meets(5., -100., 400., 500.) && !meets(5., -200., 400., 500.) && !meets(5., 60., 400., 500.));
}
