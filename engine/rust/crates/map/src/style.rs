//! A map style as the engine keeps it: MapLibre's file, read once. A layer with a rule we do not know is an error and not a
//! gap in the map: the styles are our own (tests/style.rs reads all of them).
use crate::rule::{Rule, Unknown, Value};
use serde_json::Value as Json;

pub struct Style {
    /// The first layer that lies over the land's relief.
    pub relief: usize,
    pub photos: Option<crate::photo::Photos>,
    pub layers: Vec<Layer>,
    pub sources: Vec<Source>,
    /// Premultiplied.
    pub ground: [f32; 4],
    pub sprite: String,
    pub letters: String,
}

#[derive(Clone, Debug)]
pub struct Source {
    pub name: String,
    pub address: String,
    pub deepest: u8,
}

pub struct Layer {
    pub name: String,
    pub source: usize,
    pub from: String,
    /// It is drawn from this zoom on, and up to that one.
    pub least: f64,
    pub most: f64,
    pub filter: Option<Rule>,
    pub paint: Paint,
}

#[allow(clippy::large_enum_variant)] // (one for each layer of the style)
pub enum Paint {
    Area {
        colour: Rule,
        opacity: Rule,
        pattern: Option<Rule>,
    },
    Line {
        colour: Rule,
        opacity: Rule,
        width: Rule,
        blur: Rule,
        offset: Rule,
        dash: Option<Rule>,
        ends: Ends,
        corners: Corners,
    },
    Sign(Box<SignRules>),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Ends {
    Butt,
    Round,
    Square,
}
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Corners {
    Miter,
    Round,
    Bevel,
}

#[derive(Clone, Copy, PartialEq, Eq, Debug, Hash, serde::Serialize, serde::Deserialize)]
pub enum Placement {
    /// At its point, or in the middle of its line.
    Point,
    /// Along its line, again and again.
    Line,
    /// Along its line, once in its middle.
    Middle,
}

/// All a sign's look depends on. What is written is not among it: it is another for nearly every sign.
#[derive(Clone, Debug, PartialEq, Eq, Hash, serde::Serialize, serde::Deserialize)]
pub struct SignLook {
    pub icon: Rule,
    pub icon_size: Rule,
    pub icon_turn: Rule,
    pub icon_moved: Rule,
    pub icon_anchor: Rule,
    pub icon_opacity: Rule,
    pub icon_room: Rule,
    pub font: Rule,
    pub size: Rule,
    pub colour: Rule,
    pub halo: Rule,
    pub halo_width: Rule,
    pub halo_blur: Rule,
    pub opacity: Rule,
    pub anchor: Rule,
    pub moved: Rule,
    pub away: Rule,
    pub justify: Rule,
    pub line: Rule,
    pub widest: Rule,
    pub apart: Rule,
    pub room: Rule,
    pub turn: Rule,
    pub case: Rule,
    pub spacing: Rule,
    /// The anchors to try, one after the other.
    pub anchors: Rule,
}

pub struct SignRules {
    pub text: Rule,
    pub rank: Rule,
    pub look: SignLook,
    pub placement: Placement,
    /// Letters and picture turn with the map (and follow a line), or stand upright on the screen.
    pub text_turns: bool,
    pub icon_turns: bool,
}

impl SignLook {
    /// Every rule of it, settled for one feature.
    pub fn settle(&self, f: &dyn crate::rule::Asked) -> Self {
        let s = |r: &Rule| r.settle(f);
        Self {
            icon: s(&self.icon),
            icon_size: s(&self.icon_size),
            icon_turn: s(&self.icon_turn),
            icon_moved: s(&self.icon_moved),
            icon_anchor: s(&self.icon_anchor),
            icon_opacity: s(&self.icon_opacity),
            icon_room: s(&self.icon_room),
            font: s(&self.font),
            size: s(&self.size),
            colour: s(&self.colour),
            halo: s(&self.halo),
            halo_width: s(&self.halo_width),
            halo_blur: s(&self.halo_blur),
            opacity: s(&self.opacity),
            anchor: s(&self.anchor),
            moved: s(&self.moved),
            away: s(&self.away),
            justify: s(&self.justify),
            line: s(&self.line),
            widest: s(&self.widest),
            apart: s(&self.apart),
            room: s(&self.room),
            turn: s(&self.turn),
            case: s(&self.case),
            spacing: s(&self.spacing),
            anchors: s(&self.anchors),
        }
    }
}

impl Style {
    pub fn read(json: &str) -> Result<Self, Unknown> {
        // Asset names are the complete production style API. Raw JSON remains useful for
        // authoring styles and the headless picture tool.
        let own = matches!(json, "light" | "dark" | "satellite").then_some(json == "dark");
        let json = match json {
            "light" => include_str!("../../../../../apps/ios/Santiago/Resources/Data/Map/ground-light.json"),
            "dark" => include_str!("../../../../../apps/ios/Santiago/Resources/Data/Map/ground-dark.json"),
            "satellite" => include_str!("../../../../../apps/ios/Santiago/Resources/Data/Map/ground-satellite.json"),
            other => other,
        };
        let d: Json = serde_json::from_str(json).map_err(|e| Unknown(e.to_string()))?;
        let text = |v: &Json, key: &str| v.get(key).and_then(Json::as_str).unwrap_or_default().to_owned();
        let mut photos = None;
        let mut sources = vec![];
        for (name, s) in d.get("sources").and_then(Json::as_object).into_iter().flatten() {
            if s["type"] == "raster"
                && d["layers"]
                    .as_array()
                    .is_some_and(|layers| layers.iter().any(|l| l["type"] == "raster" && l["source"] == *name))
            {
                if s["tileSize"] != 256 || photos.is_some() {
                    return Err(Unknown(format!("unsupported aerial source {name}")));
                }
                photos = Some(crate::photo::Photos {
                    address: s["tiles"][0].as_str().ok_or_else(|| Unknown(format!("source {name}")))?.to_owned(),
                    deepest: s["maxzoom"].as_u64().unwrap_or(20).clamp(1, 22) as u8,
                    bounds: serde_json::from_value(s["bounds"].clone()).unwrap_or([-180., -85., 180., 85.]),
                });
            }
            // (what the app itself puts on the map comes to the engine as such, not as a source of the style)
            if s.get("type").and_then(Json::as_str) != Some("vector") {
                continue;
            }
            let address = s.get("tiles").and_then(|t| t.get(0)).and_then(Json::as_str);
            sources.push(Source {
                name: name.clone(),
                address: address.ok_or_else(|| Unknown(format!("source {name}")))?.to_owned(),
                deepest: s.get("maxzoom").and_then(Json::as_u64).unwrap_or(14).min(22) as u8,
            });
        }
        let mut out = Self {
            relief: usize::MAX,
            photos,
            layers: vec![],
            sources,
            ground: [1.; 4],
            sprite: text(&d, "sprite"),
            letters: text(&d, "glyphs"),
        };
        let layers = d.get("layers").and_then(Json::as_array).into_iter().flatten();
        let streets = layers.clone().find(|l| l["source-layer"] == crate::tunnels::STREETS);
        let mouths = own.zip(streets).map(|(is_dark, l)| crate::tunnels::layer(&text(l, "source"), is_dark));
        for l in mouths.iter().chain(layers) {
            let name = text(l, "id");
            if name == "landuse_outline" {
                out.relief = out.layers.len();
            }
            out.layer(l, &name).map_err(|e| Unknown(format!("{name}: {}", e.0)))?;
        }
        Ok(out)
    }

    fn layer(&mut self, l: &Json, name: &str) -> Result<(), Unknown> {
        let word = |group: &str, key: &str| l.get(group).and_then(|g| g.get(key));
        if word("layout", "visibility").and_then(Json::as_str) == Some("none") {
            return Ok(());
        }
        let rule = |group: &str, key: &str, usual: Value| {
            word(group, key).map_or(Ok(Rule::Value(usual)), Rule::read).map_err(|e| Unknown(format!("{key} {}", e.0)))
        };
        let paint = |key: &str, usual: Value| rule("paint", key, usual);
        let layout = |key: &str, usual: Value| rule("layout", key, usual);
        let chosen = |key: &str| {
            let at = Rule::read(word("layout", key)?).ok()?.at(0.);
            at.as_text().map(str::to_owned)
        };
        let n = Value::number;
        let black = Value::Colour([0., 0., 0., 1.].map(crate::rule::Bits));
        let kind = l.get("type").and_then(Json::as_str).unwrap_or_default();
        if kind == "background" {
            if let Some(c) = paint("background-color", black)?.at(0.).as_colour() {
                self.ground = c;
            }
            return Ok(());
        }
        let Some(source) =
            l.get("source").and_then(Json::as_str).and_then(|s| self.sources.iter().position(|o| o.name == s))
        else {
            return Ok(());
        };
        let paint = match kind {
            "fill" => Paint::Area {
                colour: paint("fill-color", black)?,
                opacity: paint("fill-opacity", n(1.))?,
                pattern: word("paint", "fill-pattern").map(Rule::read).transpose()?,
            },
            "line" => Paint::Line {
                colour: paint("line-color", black)?,
                opacity: paint("line-opacity", n(1.))?,
                width: paint("line-width", n(1.))?,
                blur: paint("line-blur", n(0.))?,
                offset: paint("line-offset", n(0.))?,
                dash: word("paint", "line-dasharray").map(Rule::read).transpose()?,
                ends: match chosen("line-cap").as_deref() {
                    Some("round") => Ends::Round,
                    Some("square") => Ends::Square,
                    _ => Ends::Butt,
                },
                corners: match chosen("line-join").as_deref() {
                    Some("round") => Corners::Round,
                    Some("bevel") => Corners::Bevel,
                    _ => Corners::Miter,
                },
            },
            "symbol" => {
                let text = |t: &str| Value::Text(t.into());
                let clear = Value::Colour([0.; 4].map(crate::rule::Bits));
                let nowhere = Value::List(vec![n(0.), n(0.)]);
                let along = chosen("symbol-placement").unwrap_or_default();
                let turns = |key: &str| match chosen(key).as_deref() {
                    Some("map") => true,
                    Some("viewport") => false,
                    _ => along != "point" && !along.is_empty(),
                };
                Paint::Sign(Box::new(SignRules {
                    text: layout("text-field", text(""))?,
                    rank: layout("symbol-sort-key", n(0.))?,
                    placement: match along.as_str() {
                        "line" => Placement::Line,
                        "line-center" => Placement::Middle,
                        _ => Placement::Point,
                    },
                    text_turns: turns("text-rotation-alignment"),
                    icon_turns: turns("icon-rotation-alignment"),
                    look: SignLook {
                        icon: layout("icon-image", text(""))?,
                        icon_size: layout("icon-size", n(1.))?,
                        icon_turn: layout("icon-rotate", n(0.))?,
                        icon_moved: layout("icon-offset", nowhere.clone())?,
                        icon_anchor: layout("icon-anchor", text("center"))?,
                        icon_opacity: self::ruled(word("paint", "icon-opacity"), n(1.))?,
                        icon_room: layout("icon-padding", n(2.))?,
                        font: layout("text-font", Value::List(vec![]))?,
                        size: layout("text-size", n(16.))?,
                        colour: self::ruled(word("paint", "text-color"), black)?,
                        halo: self::ruled(word("paint", "text-halo-color"), clear)?,
                        halo_width: self::ruled(word("paint", "text-halo-width"), n(0.))?,
                        halo_blur: self::ruled(word("paint", "text-halo-blur"), n(0.))?,
                        opacity: self::ruled(word("paint", "text-opacity"), n(1.))?,
                        anchor: layout("text-anchor", text("center"))?,
                        moved: layout("text-offset", nowhere)?,
                        away: layout("text-radial-offset", n(0.))?,
                        justify: layout("text-justify", text("center"))?,
                        line: layout("text-line-height", n(1.2))?,
                        widest: layout("text-max-width", n(10.))?,
                        apart: layout("text-letter-spacing", n(0.))?,
                        room: layout("text-padding", n(2.))?,
                        turn: layout("text-rotate", n(0.))?,
                        case: layout("text-transform", text("none"))?,
                        spacing: layout("symbol-spacing", n(250.))?,
                        anchors: layout("text-variable-anchor", Value::None)?,
                    },
                }))
            }
            other => return Err(Unknown(format!("a layer of type {other}"))),
        };
        self.layers.push(Layer {
            name: name.to_owned(),
            source,
            from: l.get("source-layer").and_then(Json::as_str).unwrap_or_default().to_owned(),
            least: l.get("minzoom").and_then(Json::as_f64).unwrap_or(0.),
            most: l.get("maxzoom").and_then(Json::as_f64).unwrap_or(99.),
            filter: l.get("filter").map(Rule::filter).transpose()?,
            paint,
        });
        Ok(())
    }
}

fn ruled(json: Option<&Json>, usual: Value) -> Result<Rule, Unknown> {
    json.map_or(Ok(Rule::Value(usual)), Rule::read)
}
