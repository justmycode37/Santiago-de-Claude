//! What of a station by itself is on the graphics chip, and how it is drawn (shaders/viewer.slang).
use super::make::{Corner, Paint, Part, With};
use crate::world::{Image, Kind, Many, Pass, Program, Solid, Stage, When};
use glam::DVec3;
use kante_station::architecture::viewer::camera::CutPiece;
use std::cell::Cell;
use std::mem::offset_of;

/// The values of a solid: `Values` in the shader.
type Values = [[f32; 4]; 7];
/// A height nothing reaches.
pub const NEVER: f64 = 6e4;

const CORNER: wgpu::VertexBufferLayout<'static> = wgpu::VertexBufferLayout {
    array_stride: size_of::<Corner>() as u64,
    step_mode: wgpu::VertexStepMode::Vertex,
    attributes: &wgpu::vertex_attr_array![0 => Float32x3, 1 => Snorm8x4, 2 => Unorm8x4, 3 => Float32x2, 4 => Float32],
};

/// One of the four corners of a line: at which end, and on which side.
const AT_LINE: wgpu::VertexBufferLayout<'static> = wgpu::VertexBufferLayout {
    array_stride: 8,
    step_mode: wgpu::VertexStepMode::Vertex,
    attributes: &wgpu::vertex_attr_array![0 => Float32x2],
};
/// Two `Corner`s in one: the ends of a line. The first number of `uv` is how wide it is at the one, metres; at the other it is
/// how high the face is that it lies on, and the colour is that one's (`Mesh::rim`).
const ENDS: wgpu::VertexBufferLayout<'static> = {
    const fn at(shader_location: u32, offset: usize, format: wgpu::VertexFormat) -> wgpu::VertexAttribute {
        wgpu::VertexAttribute { format, offset: offset as u64, shader_location }
    }
    const NEXT: usize = size_of::<Corner>();
    use wgpu::VertexFormat::{Float32, Float32x3, Unorm8x4};
    wgpu::VertexBufferLayout {
        array_stride: 2 * NEXT as u64,
        step_mode: wgpu::VertexStepMode::Instance,
        attributes: &[
            at(1, offset_of!(Corner, at), Float32x3),
            at(2, offset_of!(Corner, colour), Unorm8x4),
            at(3, offset_of!(Corner, uv), Float32),
            at(4, offset_of!(Corner, height), Float32),
            at(5, NEXT + offset_of!(Corner, at), Float32x3),
            at(6, NEXT + offset_of!(Corner, height), Float32),
            at(7, NEXT + offset_of!(Corner, uv), Float32),
            at(8, NEXT + offset_of!(Corner, colour), Unorm8x4),
        ],
    }
};

struct Programs([Program; 4]);
impl Programs {
    fn new(stage: &Stage) -> Self {
        let kind = |vertex, fragment, when| Kind {
            name: "viewer",
            shader: wgpu::include_wgsl!("../viewer.wgsl"),
            entries: [vertex, fragment],
            corner: CORNER,
            when,
            has_image: true,
        };
        Self([
            stage.program(kind("viewerVertex", "viewerFragment", When::Solid)),
            stage.program(kind("viewerVertex", "paneFragment", When::Over)),
            stage.program_of_many(Kind { corner: AT_LINE, ..kind("lineVertex", "lineFragment", When::Over) }, ENDS),
            stage.program(kind("viewerVertex", "trainFragment", When::Over)),
        ])
    }
}

/// What all of it is drawn with in a frame.
#[derive(Clone, Copy, Default)]
pub struct Round {
    /// Nothing over the first is drawn, and nothing between the eye and `sight` over the second.
    pub top: f64,
    pub clear: f64,
    pub sight: Option<(DVec3, f64)>,
    pub eye: bool,
    /// What far things go over into: linear.
    pub fog: [f64; 3],
    pub dark: bool,
    /// Seconds.
    pub clock: f64,
}
/// Where something stands, how far it is turned, how large and how clear it is.
#[derive(Clone, Copy)]
pub struct Pose {
    pub at: DVec3,
    pub turn: f64,
    pub size: f64,
    pub alpha: f64,
}
impl Default for Pose {
    fn default() -> Self {
        Self { at: DVec3::ZERO, turn: 0., size: 1., alpha: 1. }
    }
}

struct Thing {
    paint: Paint,
    solid: Solid,
    /// The lines that have its four corners.
    lines: Option<Many>,
    told: Cell<Option<Values>>,
}
impl Thing {
    fn new(stage: &Stage, part: &Part) -> Self {
        const LINE: [[f32; 2]; 4] = [[0., -1.], [1., -1.], [0., 1.], [1., 1.]];
        let none = Values::default();
        let values = bytemuck::bytes_of(&none);
        let is_line = part.paint.with == With::Line;
        Self {
            paint: part.paint,
            solid: match is_line {
                true => stage.large_solid(bytemuck::bytes_of(&LINE), &[0, 1, 2, 2, 1, 3], values),
                false => stage.large_solid(&part.corners, &part.indices, values),
            },
            lines: is_line.then(|| stage.many(part.corners.as_chunks::<{ 2 * size_of::<Corner>() }>().0, None)),
            told: Cell::new(None),
        }
    }
    fn draw(&self, pass: &mut Pass<'_, '_>) {
        match &self.lines {
            Some(lines) => pass.many(&self.solid, lines, 0..lines.count),
            None => pass.draw(&self.solid),
        }
    }
}

/// Things that are made and shown together.
#[derive(Default)]
pub struct Set {
    all: Vec<Thing>,
    pub is_hidden: bool,
}
impl Set {
    pub fn new(stage: &Stage, parts: &[Part]) -> Self {
        Self { all: parts.iter().map(|p| Thing::new(stage, p)).collect(), is_hidden: false }
    }
}

/// What is taken away over the way: for each place in plan the height over which nothing is drawn, and how far outside it is.
#[derive(Default)]
pub struct Cut {
    pub pieces: Vec<CutPiece>,
    image: Option<Image>,
    frame: [f32; 4],
}
/// Metres round it in which it is told how far away it is.
const EDGE: f64 = 3.;
/// Texels a side at the most, and metres of one in the least.
const MOST: f64 = 320.;
const LEAST: f64 = 0.6;
pub struct Plan {
    pub low: [f64; 2],
    pub metres: f64,
    pub size: [usize; 2],
    pub texels: Vec<[f64; 2]>,
}
pub fn plan(pieces: &[CutPiece]) -> Plan {
    let mut plan = Plan { low: [0.; 2], metres: 1., size: [1; 2], texels: vec![[NEVER, 60.]] };
    if pieces.is_empty() {
        return plan;
    }
    let ends = |p: &CutPiece, sign: f64| {
        let (r, pick) = (p.r + EDGE, if sign < 0. { f64::min } else { f64::max });
        [pick(p.a[0], p.b[0]) + sign * r, pick(p.a[2], p.b[2]) + sign * r]
    };
    let all = |sign, pick: fn(f64, f64) -> f64| {
        pieces.iter().map(|p| ends(p, sign)).reduce(|a, b| [pick(a[0], b[0]), pick(a[1], b[1])]).unwrap_or_default()
    };
    let (low, high) = (all(-1., f64::min), all(1., f64::max));
    let m = ((high[0] - low[0]).max(high[1] - low[1]) / MOST).max(LEAST);
    let [w, h] = [0, 1].map(|i| ((high[i] - low[i]) / m) as usize + 2);
    plan = Plan { low, metres: m, size: [w, h], texels: vec![[NEVER, EDGE]; w * h] };
    for p in pieces {
        let (from, to) = (ends(p, -1.), ends(p, 1.));
        let first = [0, 1].map(|i| ((from[i] - low[i]) / m).max(0.) as usize);
        let last = [0, 1].map(|i| (((to[i] - low[i]) / m).max(0.) as usize + 1).min(plan.size[i] - 1));
        let (abx, abz) = (p.b[0] - p.a[0], p.b[2] - p.a[2]);
        let long = abx * abx + abz * abz;
        for j in first[1]..=last[1] {
            for i in first[0]..=last[0] {
                let x = low[0] + (i as f64 + 0.5) * m - p.a[0];
                let z = low[1] + (j as f64 + 0.5) * m - p.a[2];
                let t = if long > 1e-6 { ((x * abx + z * abz) / long).clamp(0., 1.) } else { 0. };
                let out = (x - abx * t).hypot(z - abz * t) - p.r;
                if out >= EDGE {
                    continue;
                }
                let texel = &mut plan.texels[j * w + i];
                texel[1] = texel[1].min(out);
                // (it rises towards the edge, so that this is no staircase where the higher cut of another piece lies)
                texel[0] = texel[0].min(p.y + (out + m * 1.5).max(0.) * 1.5);
            }
        }
    }
    plan
}
/// A number of two bytes, as chips have them.
fn half(v: f64) -> u16 {
    let bits = (v as f32).to_bits();
    let sign = (bits >> 16 & 0x8000) as u16;
    let power = (bits >> 23 & 0xff) as i32 - 112;
    match power {
        ..=0 => sign,
        31.. => sign | 0x7bff,
        _ => sign | (power as u16) << 10 | (bits >> 13 & 0x3ff) as u16,
    }
}

#[derive(Default)]
pub struct Chip {
    programs: Option<Programs>,
    pub station: Set,
    pub way: Set,
    /// The step at hand, brighter over it.
    pub step: Set,
    pub trains: Set,
    pub zones: Set,
    /// How sure the phone is of where one is, which way one looks, and where that is.
    pub around: Set,
    pub arrow: Set,
    pub you: Set,
    pub walker: Set,
    pub car: Set,
    pub cut: Cut,
    place: Option<u32>,
}
impl Chip {
    pub fn cut(&mut self, stage: &Stage, pieces: Vec<CutPiece>) {
        let plan = plan(&pieces);
        let pixels: Vec<u16> = plan.texels.iter().flatten().map(|v| half(*v)).collect();
        let [w, h] = plan.size.map(|n| n as u32);
        let image = stage.image([w, h], wgpu::TextureFormat::Rg16Float, 4, bytemuck::cast_slice(&pixels));
        let share = |n: u32| 1. / (plan.metres * f64::from(n));
        let frame = [plan.low[0], plan.low[1], share(w), share(h)].map(|v| v as f32);
        self.cut = Cut { pieces, image: Some(image), frame };
    }
    pub fn is_ready(&self) -> bool {
        self.cut.image.is_some()
    }

    fn sets(&self) -> [(&Set, usize); 10] {
        let all = [
            &self.station,
            &self.way,
            &self.step,
            &self.trains,
            &self.zones,
            &self.around,
            &self.arrow,
            &self.you,
            &self.walker,
            &self.car,
        ];
        let mut n = 0..;
        all.map(|s| (s, n.next().unwrap_or_default()))
    }
    /// Says how all of it is drawn in a frame.
    /// - `poses`: of the sets in the order of `sets`
    pub fn tell(&mut self, stage: &Stage, place: Option<u32>, round: &Round, poses: &[Pose; 10]) {
        self.place = place;
        if self.programs.is_none() {
            self.programs = Some(Programs::new(stage));
        }
        let sight = round.sight.map_or([0.; 4], |(p, r)| [p.x, p.y, p.z, r].map(|v| v as f32));
        let [r, g, b] = round.fog.map(|v| v as f32);
        let is = |is: bool| f32::from(u8::from(is));
        for (set, n) in self.sets().into_iter().filter(|(s, _)| !s.is_hidden) {
            let pose = &poses[n];
            for Thing { paint, solid, told, .. } in &set.all {
                // (only what shimmers has a clock: the rest stays as it was told)
                let clock = if paint.with == With::Train { round.clock } else { 0. };
                let alpha = f64::from(paint.alpha) * pose.alpha;
                let values: Values = [
                    self.cut.frame,
                    sight,
                    [round.top.min(NEVER * 10.) as f32, round.clear as f32, clock as f32, is(round.eye)],
                    [r, g, b, is(round.dark)],
                    [paint.kind.into(), paint.glow, alpha as f32, is(paint.through)],
                    [pose.at.x as f32, pose.at.y as f32, pose.at.z as f32, pose.turn as f32],
                    [pose.size as f32, 1., pose.size as f32, 0.],
                ];
                if told.get() != Some(values) {
                    stage.values(solid, bytemuck::bytes_of(&values));
                    told.set(Some(values));
                }
            }
        }
    }

    fn begin(&self, pass: &mut Pass<'_, '_>, with: With) -> bool {
        let (Some(programs), Some(place), Some(image)) = (&self.programs, self.place, &self.cut.image) else {
            return false;
        };
        pass.with(&programs.0[with as usize]);
        pass.at(place);
        pass.image(image);
        true
    }
    pub fn solid(&self, pass: &mut Pass<'_, '_>) {
        if self.begin(pass, With::Solid) {
            let all = self.sets().into_iter().filter(|(s, _)| !s.is_hidden).flat_map(|(s, _)| &s.all);
            all.filter(|t| t.paint.with == With::Solid).for_each(|t| t.draw(pass));
        }
    }
    pub fn over(&self, pass: &mut Pass<'_, '_>) {
        let all = self.sets().into_iter().filter(|(s, _)| !s.is_hidden).flat_map(|(s, _)| &s.all);
        let mut all: Vec<_> = all.filter(|t| t.paint.with != With::Solid).collect();
        all.sort_by_key(|t| t.paint.order);
        let mut with = None;
        for thing in all {
            if with != Some(thing.paint.with) && !self.begin(pass, thing.paint.with) {
                return;
            }
            with = Some(thing.paint.with);
            thing.draw(pass);
        }
    }
}
