//! The cabin of a lift round the rider. It faces +x, its floor is at zero and the
//! rider stands at the origin. The display over the door is left to the host.
use super::{mesh::*, *};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Car {
    #[serde(default)]
    pub compact: bool,
}
impl Car {
    pub fn build(self) -> Vec<u8> {
        self.mesh().finish(json!({}))
    }
    pub fn mesh(self) -> Mesh {
        const DEEP: f64 = 1.6;
        const WIDE: f64 = 1.4;
        const HIGH: f64 = 2.3;
        const DOOR: f64 = 0.9;
        const LINTEL: f64 = 1.95;
        let (x0, x1) = (-0.3, DEEP - 0.3);
        let (mid, w) = ((x0 + x1) / 2., WIDE / 2.);
        let (steel, door, dark, rail, glass) = (0xb9bec5, 0x9ba2ab, 0x2b2e33, 0x8c9198, 0xcfe6f2);
        let pane = LINTEL - 1.25;
        // Sizes along, across and up, then the middle of the lower face.
        let one = [
            ([DEEP, WIDE, 0.04], [mid, 0., -0.04], dark),
            ([DEEP, WIDE, 0.04], [mid, 0., HIGH], steel),
            ([0.03, WIDE, HIGH], [x0, 0., 0.], steel),
            ([0.05, WIDE - 0.2, 0.05], [x0 + 0.06, 0., 0.895], rail),
            ([0.03, WIDE, HIGH - LINTEL], [x1, 0., LINTEL], steel),
            ([0.035, 0.012, LINTEL], [x1 - 0.02, 0., 0.], dark),
            ([0.03, 0.12, 0.34], [x1 - 0.03, DOOR / 2. + 0.13, 0.98], dark),
        ];
        let both = [
            ([DEEP, 0.03, 1.], [mid, w, 0.], steel),
            ([DEEP, 0.02, HIGH - 1.], [mid, w, 1.], glass),
            ([0.04, 0.05, HIGH - 1.], [x1 - 0.02, w, 1.], steel),
            ([DEEP - 0.2, 0.05, 0.05], [mid, w - 0.06, 0.895], rail),
            ([0.03, (WIDE - DOOR) / 2., LINTEL], [x1, DOOR / 2. + (WIDE - DOOR) / 4., 0.], steel),
            ([0.025, DOOR / 2. - 0.01, 1.], [x1 - 0.01, DOOR / 4., 0.], door),
            ([0.02, DOOR / 2. - 0.12, pane], [x1 - 0.01, DOOR / 4., 1.05], glass),
            ([0.025, DOOR / 2. - 0.01, 0.25], [x1 - 0.01, DOOR / 4., LINTEL - 0.25], door),
            ([0.025, 0.06, pane], [x1 - 0.01, DOOR / 2. - 0.03, 1.05], door),
            ([0.025, 0.05, pane], [x1 - 0.01, 0.03, 1.05], door),
        ];
        let mut m = Mesh::new(self.compact, [0.; 2]);
        m.pass = if self.compact { "car" } else { "" };
        let mirrored = both.iter().map(|&(size, [x, y, z], c)| (size, [x, -y, z], c));
        for (size, at, c) in one.into_iter().chain(both).chain(mirrored) {
            m.use_group(if c == glass { "glass" } else { "solid" });
            m.alpha = (c == glass).then_some(0.22);
            m.crate_at(at, size, c)
        }
        m.use_group("light");
        m.mat = 7.;
        m.crate_at([mid, 0., HIGH - 0.01], [0.9, 0.6, 0.01], 0xfff8e6);
        m
    }
}
