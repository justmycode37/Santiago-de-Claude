//! How areas and lines are drawn. A tile's corners name a look by its number; what that look is at the zoom of a frame
//! stands in a table (shaders/table.slang), written anew when the zoom changes.
use crate::rule::{Bits, Rule, Value};
use crate::sprite::Sprite;
use serde::{Deserialize, Serialize};

/// The rules of a layer, settled for the features that look like this.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub struct Look {
    pub least: Bits,
    pub most: Bits,
    pub colour: Rule,
    pub opacity: Rule,
    pub kind: LookKind,
    pub solid: Solid,
    /// It is no help on the way: gone while a journey is looked at as a whole.
    pub aside: bool,
}

/// The layers of a style that say nothing about a journey: houses, borders, the relief's drawing, the other railways.
pub fn is_aside(layer: &str) -> bool {
    const NAMES: [&str; 9] = [
        "building",
        "boundary",
        "contour",
        "hillshade",
        "scree",
        "hachure",
        "construct",
        "landuse",
        "pattern_landcover",
    ];
    layer.starts_with("public_transport")
        || layer.contains("_public_transport")
        || NAMES.iter().any(|n| layer.starts_with(n))
}

/// What of the flat ground is in the way where the same thing stands on it in 3D.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Solid {
    #[default]
    Never,
    Bridge,
    /// The edge of a house's plan.
    House,
    /// The line of a cableway; and one of the host's own for that, by whether it is seen from nearer than others.
    Rope,
    Lift {
        is_slim: bool,
    },
}
impl Solid {
    /// The classes of roads and railways whose bridges are built in 3D.
    pub fn of(from: &str, is_line: bool, value: impl Fn(&str) -> Option<Value>) -> Self {
        let is =
            |key: &str, all: &[&str]| value(key).as_ref().and_then(Value::as_text).is_some_and(|v| all.contains(&v));
        match from {
            "building" if is_line => Self::House,
            "transportation" if is("brunnel", &["bridge"]) && is("class", &CLASSES) => Self::Bridge,
            "transportation" if is("class", &["cable_car", "chair_lift", "gondola"]) => Self::Rope,
            _ => Self::Never,
        }
    }
    /// How much of it is left. - `ropes`: they stand there; `land`: the map lies on it, with its houses
    fn left(self, zoom: f64, [ropes, land]: [bool; 2]) -> f32 {
        match self {
            Self::Rope if ropes => 0.,
            Self::Lift { is_slim } if ropes => 1. - crate::ways::hangs(zoom, is_slim) as f32,
            Self::House if land => ((15.5 - zoom) * 2.).clamp(0., 1.) as f32,
            _ => 1.,
        }
    }
}
const CLASSES: [&str; 13] = [
    "rail",
    "transit",
    "motorway",
    "trunk",
    "primary",
    "secondary",
    "tertiary",
    "minor",
    "service",
    "busway",
    "track",
    "path",
    "footway",
];

// (there are some hundreds, all in one list: nothing to gain from a box)
#[allow(clippy::large_enum_variant)]
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum LookKind {
    Area { pattern: Option<Rule> },
    Line { width: Rule, blur: Rule, offset: Rule, dash: Option<Rule> },
}

/// shaders/table.slang has the same numbers.
pub const TEXELS: usize = 4;
pub const TABLE_WIDTH: usize = 1024;
pub type Row = [[f32; 4]; TEXELS];

fn number(r: &Rule, zoom: f64) -> f32 {
    r.at(zoom).as_number().unwrap_or(0.) as f32
}

impl Look {
    /// Nothing of it is seen at any zoom.
    pub fn is_never_seen(&self) -> bool {
        let zero = |r: &Rule| matches!(r, Rule::Value(v) if v.as_number().is_some_and(|n| n <= 0.));
        let clear = matches!(&self.colour, Rule::Value(v) if v.as_colour().is_none_or(|c| c[3] <= 0.));
        zero(&self.opacity)
            || match &self.kind {
                LookKind::Area { pattern: None } => clear,
                LookKind::Area { pattern: Some(p) } => {
                    matches!(p, Rule::Value(v) if v.as_text().is_none_or(str::is_empty))
                }
                LookKind::Line { width, .. } => clear || zero(width),
            }
    }

    /// - `stands`: whether cableways and the land do in 3D
    pub fn row(&self, zoom: f64, sprite: &Sprite, stands: [bool; 2], quiet: bool) -> Row {
        let mut row = Row::default();
        if quiet && self.aside || zoom < self.least.0 || zoom >= self.most.0 {
            return row;
        }
        let opacity = number(&self.opacity, zoom).clamp(0., 1.) * self.solid.left(zoom, stands);
        let colour = self.colour.at(zoom).as_colour().unwrap_or([0.; 4]);
        row[0] = colour.map(|c| c * opacity);
        // How much larger the ground is than at the whole zoom below: what lies on it as a pattern grows along.
        let grown = (zoom - zoom.floor()).exp2();
        match &self.kind {
            LookKind::Area { pattern: None } => {}
            LookKind::Area { pattern: Some(pattern) } => {
                let name = pattern.at(zoom);
                row[0] = [0.; 4];
                if let Some(p) = name.as_text().and_then(|n| sprite.picture(n)) {
                    row[0] = [opacity; 4];
                    row[1][3] = p.ratio / grown as f32;
                    row[3] = p.at.map(f32::from);
                }
            }
            LookKind::Line { width, blur, offset, dash } => {
                row[1] = [number(width, zoom), number(blur, zoom), number(offset, zoom), 0.];
                if let Some(Value::List(d)) = dash.as_ref().map(|d| d.at(zoom)) {
                    // (counted in widths of the line at the whole zoom, so a dash stays where it lies while one zooms)
                    let wide = f64::from(number(width, zoom.floor().max(self.least.0))) * grown;
                    let d: Vec<f32> = d.iter().filter_map(Value::as_number).map(|n| (n * wide) as f32).collect();
                    match d[..] {
                        [a, b] => row[2] = [a, b, 0., 0.],
                        [a, b, c, e] => row[2] = [a, b, c, e],
                        _ => {}
                    }
                }
            }
        }
        // (whether that stands there each piece of the ground knows for itself)
        if self.solid == Solid::Bridge {
            row[1][3] = -1.;
        }
        row
    }
}
