//! The colours of a station by itself, dark and light: neutrals for all that stands there, and the accent for the way, the
//! platform and the coach that are the traveller's.
use kante_station::architecture::viewer::route::Colors;
use std::collections::HashMap;

#[derive(Clone, Copy, PartialEq, Eq, Default)]
pub struct Look {
    pub dark: bool,
}
impl Look {
    fn c(self, dark: u32, light: u32) -> u32 {
        if self.dark {
            dark
        } else {
            light
        }
    }
    pub fn sky(self) -> u32 {
        self.c(0x151515, 0xF6F6F6)
    }
    /// What the light goes over into below the street.
    pub fn under(self) -> u32 {
        self.c(0x212121, 0x444444)
    }
    pub fn accent(self) -> u32 {
        self.c(0x65B5CE, 0x176B87)
    }
    pub fn on_accent(self) -> u32 {
        self.c(0x151515, 0xFFFFFF)
    }
    pub fn paper(self) -> u32 {
        self.c(0x212121, 0xFFFFFF)
    }
    pub fn ink(self) -> u32 {
        self.c(0xFFFFFF, 0x151515)
    }
    pub fn soft(self) -> u32 {
        self.c(0xB8B8B8, 0x5C5C5C)
    }
    /// Round the way and the one who walks it.
    pub fn case(self) -> u32 {
        self.c(0x1D4553, 0x0C4254)
    }
    /// A vehicle, and the coaches of it that are the traveller's.
    pub fn vehicle(self) -> [u32; 2] {
        [self.c(0xA3A3A3, 0x6C6C6C), self.accent()]
    }
    /// What the station is made of, by the names of `world::COLOURS`.
    pub fn station(self) -> HashMap<String, i64> {
        // (the belt of an escalator is darker than stairs: the marks on it say which way it runs)
        let (pin, belt) = (self.c(0x949494, 0x7A7A7A), self.c(0x7A7A7A, 0x8A8A8A));
        [
            ("top", self.c(0x484848, 0xFFFFFF)),
            ("deep", self.c(0x2A2A2A, 0xCFCFCF)),
            ("wall", self.c(0x606060, 0xFFFFFF)),
            ("kerb", self.c(0x151515, 0x8C8C8C)),
            ("glass", self.c(0xB5B5B5, 0xA8A8A8)),
            ("glassEdge", 0x8C8C8C),
            ("track", self.c(0x151515, 0x9C9C9C)),
            ("rail", self.c(0x6E6E6E, 0xD2D2D2)),
            ("step", self.c(0x7E7E7E, 0xFFFFFF)),
            ("riser", self.c(0x444444, 0xA8A8A8)),
            ("up", belt),
            ("down", belt),
            ("both", belt),
            ("truss", self.c(0x383838, 0xB4B4B4)),
            ("handrail", self.c(0x0E0E0E, 0x444444)),
            ("room", self.c(0x595959, 0xE5E5E5)),
            ("outline", self.c(0x8A8A8A, 0x6A6A6A)),
            ("shop", pin),
            ("food", pin),
            ("service", pin),
            ("toilets", pin),
            ("eyeWall", self.c(0x787878, 0xF4F4F4)),
            ("ceil", self.c(0x6E6E6E, 0xF0F0F0)),
            ("floor", self.c(0x6A6A6A, 0xE5E5E5)),
            ("bed", self.c(0x2B2B2B, 0x545454)),
            ("steel", self.c(0x8E8E8E, 0x9D9D9D)),
            ("route", self.accent()),
        ]
        .map(|(k, c)| (k.to_owned(), c.into()))
        .into()
    }
    /// And the way: the step at hand has a rim round it.
    pub fn way(self) -> Colors {
        let accent = self.accent().into();
        Colors {
            line: accent,
            active: accent,
            end: accent,
            done: accent,
            start: 0xFFFFFF,
            mark: self.on_accent().into(),
            case: self.case().into(),
            rim: self.c(0xFFFFFF, 0x93C3D3).into(),
        }
    }
}

pub fn linear(rgb: u32) -> [f64; 3] {
    let [_, r, g, b] = rgb.to_be_bytes();
    [r, g, b].map(|c| {
        let c = f64::from(c) / 255.;
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    })
}
/// And back, to what a screen takes.
pub fn shown(c: [f64; 3]) -> [f64; 3] {
    c.map(|c| if c <= 0.0031308 { c * 12.92 } else { 1.055 * c.powf(1. / 2.4) - 0.055 })
}
