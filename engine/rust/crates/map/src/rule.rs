//! The rules of a map style (MapLibre's language, as far as our styles use it): what a property is for a feature at a zoom.
//!
//! A rule is settled for a feature once, when its tile is read (`Rule::settle`). What is left depends on the zoom alone and
//! is the same for all the features that look alike, so thousands of them come down to a few hundred looks (look.rs), and
//! those are worked out anew in every frame: nothing of a tile is made again as the map zooms.
use serde::{Deserialize, Serialize};
use serde_json::Value as Json;
use std::sync::Arc;

/// A number that can be compared and hashed: by its bits.
#[derive(Clone, Copy, Debug, Serialize, Deserialize)]
pub struct Bits(pub f64);
impl PartialEq for Bits {
    fn eq(&self, o: &Self) -> bool {
        self.0.to_bits() == o.0.to_bits()
    }
}
impl Eq for Bits {}
impl std::hash::Hash for Bits {
    fn hash<H: std::hash::Hasher>(&self, h: &mut H) {
        self.0.to_bits().hash(h)
    }
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Value {
    None,
    Flag(bool),
    Number(Bits),
    Text(Arc<str>),
    /// Red, green, blue, alpha, 0…1, premultiplied.
    Colour([Bits; 4]),
    List(Vec<Value>),
}

impl Value {
    pub fn number(n: f64) -> Self {
        // (one zero: they are compared by their bits)
        Self::Number(Bits(if n == 0. { 0. } else { n }))
    }
    pub fn as_number(&self) -> Option<f64> {
        match self {
            Self::Number(n) => Some(n.0),
            _ => None,
        }
    }
    pub fn as_text(&self) -> Option<&str> {
        match self {
            Self::Text(t) => Some(t),
            _ => None,
        }
    }
    pub fn as_colour(&self) -> Option<[f32; 4]> {
        match self {
            Self::Colour(c) => Some(c.map(|v| v.0 as f32)),
            _ => None,
        }
    }
    pub fn as_pair(&self) -> Option<[f32; 2]> {
        match self {
            Self::List(l) if l.len() == 2 => Some([l[0].as_number()? as f32, l[1].as_number()? as f32]),
            _ => None,
        }
    }
    fn is_true(&self) -> bool {
        *self == Self::Flag(true)
    }
    fn to_text(&self) -> String {
        match self {
            Self::None => String::new(),
            Self::Flag(b) => b.to_string(),
            Self::Number(n) => n.0.to_string(),
            Self::Text(t) => t.to_string(),
            _ => String::new(),
        }
    }
    fn to_number(&self) -> Option<f64> {
        match self {
            Self::None => Some(0.),
            Self::Flag(b) => Some(f64::from(u8::from(*b))),
            Self::Number(n) => Some(n.0),
            Self::Text(t) if t.trim().is_empty() => Some(0.),
            Self::Text(t) => t.trim().parse().ok(),
            _ => None,
        }
    }
    fn between(&self, to: &Self, t: f64) -> Self {
        let mix = |a: Bits, b: Bits| Bits(a.0 + (b.0 - a.0) * t);
        match (self, to) {
            (Self::Number(a), Self::Number(b)) => Self::Number(mix(*a, *b)),
            (Self::Colour(a), Self::Colour(b)) => Self::Colour(std::array::from_fn(|i| mix(a[i], b[i]))),
            (Self::List(a), Self::List(b)) if a.len() == b.len() => {
                Self::List(a.iter().zip(b).map(|(a, b)| a.between(b, t)).collect())
            }
            _ => self.clone(),
        }
    }
}

/// `#rgb`, `#rrggbb`, `#rrggbbaa`, `rgb(…)`, `rgba(…)`, `hsl(…)`, `hsla(…)`.
pub fn colour(s: &str) -> Option<Value> {
    let s = s.trim();
    let [r, g, b, a] = if let Some(hex) = s.strip_prefix('#') {
        let digits: Vec<u32> = hex.chars().map(|c| c.to_digit(16)).collect::<Option<_>>()?;
        let two = |i: usize| f64::from(digits[i] * 16 + digits[i + 1]) / 255.;
        let one = |i: usize| f64::from(digits[i] * 17) / 255.;
        match digits.len() {
            3 => [one(0), one(1), one(2), 1.],
            4 => [one(0), one(1), one(2), one(3)],
            6 => [two(0), two(2), two(4), 1.],
            8 => [two(0), two(2), two(4), two(6)],
            _ => return None,
        }
    } else {
        let (name, inner) = s.strip_suffix(')')?.split_once('(')?;
        let parts: Vec<f64> = inner
            .split([',', ' ', '/'])
            .filter(|p| !p.is_empty())
            .map(|p| p.trim_end_matches('%').parse().ok())
            .collect::<Option<_>>()?;
        let (&[x, y, z], alpha) = (parts.first_chunk::<3>()?, parts.get(3).copied().unwrap_or(1.));
        match name {
            "rgb" | "rgba" => [x / 255., y / 255., z / 255., alpha],
            "hsl" | "hsla" => {
                let (s, l) = (y / 100., z / 100.);
                let f = |n: f64| {
                    let k = (n + x / 30.).rem_euclid(12.);
                    l - s * l.min(1. - l) * (k - 3.).min(9. - k).clamp(-1., 1.)
                };
                [f(0.), f(8.), f(4.), alpha]
            }
            _ => return None,
        }
    };
    Some(Value::Colour([r * a, g * a, b * a, a].map(Bits)))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Ease {
    Power(Bits),
    Bezier([Bits; 4]),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Op {
    All,
    Any,
    Not,
    Equal,
    Unequal,
    Less,
    LessEqual,
    More,
    MoreEqual,
    In,
    Add,
    Subtract,
    Multiply,
    Divide,
    Rest,
    Text,
    Number,
    Join,
    Length,
    First,
    Type,
}

#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum Rule {
    Value(Value),
    Zoom,
    Get(Arc<str>),
    Has(Arc<str>),
    /// "Point", "LineString" or "Polygon".
    Kind,
    Call(Op, Vec<Rule>),
    /// The first whose condition holds, or else the last.
    Case(Vec<(Rule, Rule)>, Box<Rule>),
    Match(Box<Rule>, Vec<(Vec<Value>, Rule)>, Box<Rule>),
    Step(Box<Rule>, Box<Rule>, Vec<(Bits, Rule)>),
    Ramp(Ease, Box<Rule>, Vec<(Bits, Rule)>),
}

/// What a rule can ask of a feature.
pub trait Asked {
    fn value(&self, key: &str) -> Option<Value>;
    fn kind(&self) -> &'static str;
}

#[derive(Debug, PartialEq)]
pub struct Unknown(pub String);

impl Rule {
    /// A property of a layer.
    pub fn read(json: &Json) -> Result<Self, Unknown> {
        match json {
            Json::Array(a) => match a.first().and_then(Json::as_str) {
                Some(op) if KNOWN.contains(&op) => Self::call(op, &a[1..]),
                // (lengths and typefaces may stand there without the word "literal")
                _ => Ok(Self::Value(literal(json))),
            },
            Json::Object(o) => {
                let stops = o.get("stops").and_then(Json::as_array).ok_or_else(|| Unknown(json.to_string()))?;
                let base = o.get("base").and_then(Json::as_f64).unwrap_or(1.);
                let stops = stops
                    .iter()
                    .map(|s| Some((Bits(s.get(0)?.as_f64()?), Self::Value(literal(s.get(1)?)))))
                    .collect::<Option<Vec<_>>>()
                    .filter(|s| !s.is_empty())
                    .ok_or_else(|| Unknown(json.to_string()))?;
                let slides = matches!(stops[0].1, Self::Value(Value::Number(_) | Value::Colour(_)));
                Ok(if slides {
                    Self::Ramp(Ease::Power(Bits(base)), Box::new(Self::Zoom), stops)
                } else {
                    Self::Step(Box::new(Self::Zoom), Box::new(stops[0].1.clone()), stops)
                })
            }
            Json::String(s) if s.contains('{') => Ok(tokens(s)),
            _ => Ok(Self::Value(literal(json))),
        }
    }

    /// The filter of a layer, in the language's older or newer form.
    pub fn filter(json: &Json) -> Result<Self, Unknown> {
        let unknown = || Unknown(json.to_string());
        let a = json.as_array().ok_or_else(unknown)?;
        let op = a.first().and_then(Json::as_str).ok_or_else(unknown)?;
        let older = |key: &str| if key == "$type" { Self::Kind } else { Self::Get(key.into()) };
        let not = |r| Self::Call(Op::Not, vec![r]);
        Ok(match (op, a.get(1).and_then(Json::as_str)) {
            ("all" | "any" | "none", _) => {
                let parts = a[1..].iter().map(Self::filter).collect::<Result<_, _>>()?;
                match op {
                    "all" => Self::Call(Op::All, parts),
                    "any" => Self::Call(Op::Any, parts),
                    _ => not(Self::Call(Op::Any, parts)),
                }
            }
            ("==" | "!=" | "<" | "<=" | ">" | ">=", Some(key)) => {
                let to = Self::Value(literal(a.get(2).ok_or_else(unknown)?));
                Self::Call(compare(op).ok_or_else(unknown)?, vec![older(key), to])
            }
            ("in" | "!in", Some(key)) => {
                let any = Self::Value(Value::List(a[2..].iter().map(plain).collect()));
                let is = Self::Call(Op::In, vec![older(key), any]);
                if op == "in" {
                    is
                } else {
                    not(is)
                }
            }
            ("!has", Some(key)) => not(Self::Has(key.into())),
            _ => Self::read(json)?,
        })
    }

    fn call(op: &str, a: &[Json]) -> Result<Self, Unknown> {
        let unknown =
            || Unknown(format!("[\"{op}\", {}]", a.iter().map(Json::to_string).collect::<Vec<_>>().join(", ")));
        let rule = |i: usize| a.get(i).ok_or_else(unknown).and_then(Self::read);
        let key = || a.first().and_then(Json::as_str).ok_or_else(unknown);
        let stops = |from: usize| {
            let pairs = a.get(from..).filter(|p| p.len() % 2 == 0).ok_or_else(unknown)?;
            pairs
                .as_chunks::<2>()
                .0
                .iter()
                .map(|p| Ok((Bits(p[0].as_f64().ok_or_else(unknown)?), Self::read(&p[1])?)))
                .collect::<Result<Vec<_>, _>>()
        };
        Ok(match op {
            "literal" => Self::Value(literal(a.first().ok_or_else(unknown)?)),
            "zoom" => Self::Zoom,
            "geometry-type" => Self::Kind,
            "get" => Self::Get(key()?.into()),
            "has" => Self::Has(key()?.into()),
            // (["array", "number", 2, x]: x, which is looked at where it is used)
            "array" => rule(a.len().wrapping_sub(1))?,
            // The size of a part of a text is the one thing its sections differ in: it is written into the text (`SMALLER`).
            "format" => {
                let mut parts = vec![];
                for p in a.chunks(2) {
                    let scale = p.get(1).and_then(|o| o.get("font-scale")).and_then(Json::as_f64);
                    if scale.is_some_and(|s| s != 1.) {
                        parts.push(Self::Value(Value::Text(SMALLER.into())));
                    }
                    parts.push(Self::read(&p[0])?);
                }
                Self::Call(Op::Join, parts)
            }
            "case" => {
                if a.len().is_multiple_of(2) {
                    return Err(unknown());
                }
                let pairs = a.as_chunks::<2>().0.iter().map(|p| Ok((Self::read(&p[0])?, Self::read(&p[1])?)));
                Self::Case(pairs.collect::<Result<_, _>>()?, Box::new(rule(a.len() - 1)?))
            }
            "match" => {
                if a.len() < 2 || !a.len().is_multiple_of(2) {
                    return Err(unknown());
                }
                let pairs = a[1..a.len() - 1].as_chunks::<2>().0.iter().map(|p| {
                    let labels = p[0].as_array().map_or_else(|| vec![plain(&p[0])], |l| l.iter().map(plain).collect());
                    Ok((labels, Self::read(&p[1])?))
                });
                let pairs = pairs.collect::<Result<_, _>>()?;
                Self::Match(Box::new(rule(0)?), pairs, Box::new(rule(a.len() - 1)?))
            }
            "step" => Self::Step(Box::new(rule(0)?), Box::new(rule(1)?), stops(2)?),
            "interpolate" => {
                let how = a.first().and_then(Json::as_array).ok_or_else(unknown)?;
                let n = |i: usize| how.get(i).and_then(Json::as_f64).map(Bits).ok_or_else(unknown);
                let ease = match how.first().and_then(Json::as_str) {
                    Some("linear") => Ease::Power(Bits(1.)),
                    Some("exponential") => Ease::Power(n(1)?),
                    Some("cubic-bezier") => Ease::Bezier([n(1)?, n(2)?, n(3)?, n(4)?]),
                    _ => return Err(unknown()),
                };
                let stops = stops(2)?;
                if stops.is_empty() {
                    return Err(unknown());
                }
                Self::Ramp(ease, Box::new(rule(1)?), stops)
            }
            _ => {
                let op = match op {
                    "all" => Op::All,
                    "any" => Op::Any,
                    "!" => Op::Not,
                    "in" => Op::In,
                    "+" => Op::Add,
                    "-" => Op::Subtract,
                    "*" => Op::Multiply,
                    "/" => Op::Divide,
                    "%" => Op::Rest,
                    "to-string" => Op::Text,
                    "to-number" => Op::Number,
                    "concat" => Op::Join,
                    "length" => Op::Length,
                    "coalesce" => Op::First,
                    "typeof" => Op::Type,
                    _ => compare(op).ok_or_else(unknown)?,
                };
                Self::Call(op, a.iter().map(Self::read).collect::<Result<_, _>>()?)
            }
        })
    }

    /// What is left of it once the feature is known: the zoom alone, or nothing.
    pub fn settle(&self, f: &dyn Asked) -> Self {
        let settled = |r: &Self| r.settle(f);
        let known = |r: &Self| match r {
            Self::Value(v) => Some(v.clone()),
            _ => None,
        };
        let each = |stops: &[(Bits, Self)]| stops.iter().map(|(z, r)| (*z, r.settle(f))).collect::<Vec<_>>();
        match self {
            Self::Value(_) | Self::Zoom => self.clone(),
            Self::Get(key) => Self::Value(f.value(key).unwrap_or(Value::None)),
            Self::Has(key) => Self::Value(Value::Flag(f.value(key).is_some())),
            Self::Kind => Self::Value(Value::Text(f.kind().into())),
            Self::Call(op, a) => {
                let a: Vec<_> = a.iter().map(settled).collect();
                match a.iter().map(known).collect::<Option<Vec<_>>>() {
                    Some(v) => Self::Value(apply(*op, &v)),
                    None => Self::Call(*op, a),
                }
            }
            Self::Case(cases, otherwise) => {
                let mut left = vec![];
                for (when, then) in cases {
                    match when.settle(f) {
                        Self::Value(v) if !v.is_true() => {}
                        Self::Value(_) if left.is_empty() => return then.settle(f),
                        Self::Value(_) => return Self::Case(left, Box::new(then.settle(f))),
                        when => left.push((when, then.settle(f))),
                    }
                }
                let otherwise = otherwise.settle(f);
                if left.is_empty() {
                    otherwise
                } else {
                    Self::Case(left, Box::new(otherwise))
                }
            }
            Self::Match(of, cases, otherwise) => match of.settle(f) {
                Self::Value(v) => cases.iter().find(|(l, _)| l.contains(&v)).map_or(&**otherwise, |(_, r)| r).settle(f),
                of => Self::Match(
                    Box::new(of),
                    cases.iter().map(|(l, r)| (l.clone(), r.settle(f))).collect(),
                    Box::new(otherwise.settle(f)),
                ),
            },
            Self::Step(of, first, stops) => match of.settle(f) {
                Self::Value(v) => stops
                    .iter()
                    .rev()
                    .find(|(z, _)| v.as_number().is_some_and(|v| v >= z.0))
                    .map_or(&**first, |(_, r)| r)
                    .settle(f),
                of => {
                    same(first.settle(f), each(stops), |first, stops| Self::Step(Box::new(of), Box::new(first), stops))
                }
            },
            Self::Ramp(ease, of, stops) => match (of.settle(f), each(stops)) {
                (Self::Value(v), stops) => Self::Value(Self::Ramp(*ease, Box::new(Self::Value(v)), stops).at(0.)),
                (of, stops) => {
                    let first = stops[0].1.clone();
                    same(first, stops, |_, stops| Self::Ramp(*ease, Box::new(of), stops))
                }
            },
        }
    }

    /// What it is at a zoom; what is asked of a feature has to be settled before.
    pub fn at(&self, zoom: f64) -> Value {
        match self {
            Self::Value(v) => v.clone(),
            Self::Zoom => Value::number(zoom),
            Self::Get(_) | Self::Has(_) | Self::Kind => Value::None,
            Self::Call(op, a) => apply(*op, &a.iter().map(|r| r.at(zoom)).collect::<Vec<_>>()),
            Self::Case(cases, otherwise) => {
                cases.iter().find(|(when, _)| when.at(zoom).is_true()).map_or(&**otherwise, |(_, r)| r).at(zoom)
            }
            Self::Match(of, cases, otherwise) => {
                let v = of.at(zoom);
                cases.iter().find(|(l, _)| l.contains(&v)).map_or(&**otherwise, |(_, r)| r).at(zoom)
            }
            Self::Step(of, first, stops) => {
                let v = of.at(zoom).as_number().unwrap_or(f64::MIN);
                stops.iter().rev().find(|(z, _)| v >= z.0).map_or(&**first, |(_, r)| r).at(zoom)
            }
            Self::Ramp(ease, of, stops) => {
                let v = of.at(zoom).as_number().unwrap_or(f64::MIN);
                let i = stops.partition_point(|(z, _)| z.0 <= v);
                if i == 0 {
                    return stops[0].1.at(zoom);
                }
                let (a, from) = &stops[i - 1];
                let Some((b, to)) = stops.get(i) else { return from.at(zoom) };
                let (span, on) = (b.0 - a.0, v - a.0);
                let t = match ease {
                    Ease::Power(p) if (p.0 - 1.).abs() < 1e-6 => on / span,
                    Ease::Power(p) => (p.0.powf(on) - 1.) / (p.0.powf(span) - 1.),
                    Ease::Bezier(c) => bezier(c.map(|c| c.0), on / span),
                };
                from.at(zoom).between(&to.at(zoom), t)
            }
        }
    }

    /// Whether a filter lets a feature through. (Ours never ask for the zoom; one that does counts at the tile's.)
    pub fn takes(&self, f: &dyn Asked, zoom: f64) -> bool {
        self.settle(f).at(zoom).is_true()
    }

    /// Every value it can come to, of those it holds.
    pub fn values(&self, out: &mut Vec<Value>) {
        match self {
            Self::Value(v) => out.push(v.clone()),
            Self::Case(cases, r) => {
                cases.iter().for_each(|(_, r)| r.values(out));
                r.values(out)
            }
            Self::Match(_, cases, r) => {
                cases.iter().for_each(|(_, r)| r.values(out));
                r.values(out)
            }
            Self::Step(_, r, stops) => {
                r.values(out);
                stops.iter().for_each(|(_, r)| r.values(out))
            }
            Self::Ramp(_, _, stops) => stops.iter().for_each(|(_, r)| r.values(out)),
            _ => {}
        }
    }
}

/// Stands in a text before what is written smaller: a summit's height under its name.
pub const SMALLER: &str = "\u{1}";

const KNOWN: [&str; 34] = [
    "literal",
    "zoom",
    "geometry-type",
    "get",
    "has",
    "array",
    "format",
    "case",
    "match",
    "step",
    "interpolate",
    "all",
    "any",
    "!",
    "in",
    "+",
    "-",
    "*",
    "/",
    "%",
    "to-string",
    "to-number",
    "concat",
    "length",
    "coalesce",
    "typeof",
    "==",
    "!=",
    "<",
    "<=",
    ">",
    ">=",
    "!in",
    "!has",
];

fn compare(op: &str) -> Option<Op> {
    Some(match op {
        "==" => Op::Equal,
        "!=" => Op::Unequal,
        "<" => Op::Less,
        "<=" => Op::LessEqual,
        ">" => Op::More,
        ">=" => Op::MoreEqual,
        _ => return None,
    })
}

/// If the zoom changes nothing, it is a value.
fn same(first: Rule, stops: Vec<(Bits, Rule)>, otherwise: impl FnOnce(Rule, Vec<(Bits, Rule)>) -> Rule) -> Rule {
    if matches!(first, Rule::Value(_)) && stops.iter().all(|(_, r)| *r == first) {
        first
    } else {
        otherwise(first, stops)
    }
}

/// As it stands there, a colour as text.
fn plain(json: &Json) -> Value {
    match json {
        Json::Null | Json::Object(_) => Value::None,
        Json::Bool(b) => Value::Flag(*b),
        Json::Number(n) => Value::number(n.as_f64().unwrap_or(0.)),
        Json::String(s) => Value::Text((**s).into()),
        Json::Array(a) => Value::List(a.iter().map(plain).collect()),
    }
}
fn literal(json: &Json) -> Value {
    json.as_str().and_then(colour).unwrap_or_else(|| plain(json))
}

/// "box_{ref_length}": the older way to put a value into a text.
fn tokens(s: &str) -> Rule {
    let mut parts = vec![];
    let mut left = s;
    while let Some((before, (key, after))) = left.split_once('{').and_then(|(b, r)| Some((b, r.split_once('}')?))) {
        if !before.is_empty() {
            parts.push(Rule::Value(Value::Text(before.into())));
        }
        parts.push(Rule::Get(key.into()));
        left = after;
    }
    if !left.is_empty() {
        parts.push(Rule::Value(Value::Text(left.into())));
    }
    Rule::Call(Op::Join, parts)
}

fn apply(op: Op, v: &[Value]) -> Value {
    let number = |i: usize| v.get(i).and_then(Value::as_number);
    let two = |f: fn(f64, f64) -> f64| number(0).zip(number(1)).map_or(Value::None, |(a, b)| Value::number(f(a, b)));
    let ordered = |f: fn(std::cmp::Ordering) -> bool| {
        Value::Flag(match (v.first(), v.get(1)) {
            (Some(Value::Number(a)), Some(Value::Number(b))) => a.0.partial_cmp(&b.0).is_some_and(f),
            (Some(Value::Text(a)), Some(Value::Text(b))) => f(a.cmp(b)),
            _ => false,
        })
    };
    match op {
        Op::All => Value::Flag(v.iter().all(Value::is_true)),
        Op::Any => Value::Flag(v.iter().any(Value::is_true)),
        Op::Not => Value::Flag(!v.first().is_some_and(Value::is_true)),
        Op::Equal => Value::Flag(v.first() == v.get(1)),
        Op::Unequal => Value::Flag(v.first() != v.get(1)),
        Op::Less => ordered(|o| o.is_lt()),
        Op::LessEqual => ordered(|o| o.is_le()),
        Op::More => ordered(|o| o.is_gt()),
        Op::MoreEqual => ordered(|o| o.is_ge()),
        Op::In => Value::Flag(match (v.first(), v.get(1)) {
            (Some(x), Some(Value::List(l))) => l.contains(x),
            (Some(Value::Text(x)), Some(Value::Text(t))) => t.contains(&**x),
            _ => false,
        }),
        Op::Add => Value::number(v.iter().filter_map(Value::as_number).sum()),
        Op::Multiply => Value::number(v.iter().filter_map(Value::as_number).product()),
        Op::Subtract if v.len() == 1 => number(0).map_or(Value::None, |a| Value::number(-a)),
        Op::Subtract => two(|a, b| a - b),
        Op::Divide => two(|a, b| a / b),
        Op::Rest => two(|a, b| a % b),
        Op::Text => Value::Text(v.first().map(Value::to_text).unwrap_or_default().into()),
        Op::Number => v.iter().find_map(Value::to_number).map_or(Value::None, Value::number),
        Op::Join => Value::Text(v.iter().map(Value::to_text).collect::<String>().into()),
        Op::Length => match v.first() {
            Some(Value::Text(t)) => Value::number(t.chars().count() as f64),
            Some(Value::List(l)) => Value::number(l.len() as f64),
            _ => Value::None,
        },
        Op::First => v.iter().find(|v| **v != Value::None).cloned().unwrap_or(Value::None),
        Op::Type => Value::Text(
            match v.first() {
                None | Some(Value::None) => "null",
                Some(Value::Flag(_)) => "boolean",
                Some(Value::Number(_)) => "number",
                Some(Value::Text(_)) => "string",
                Some(Value::Colour(_)) => "color",
                Some(Value::List(_)) => "array",
            }
            .into(),
        ),
    }
}

/// How far up the curve is at `x`, both ends of it at 0 and 1.
fn bezier([x1, y1, x2, y2]: [f64; 4], x: f64) -> f64 {
    let along = |a: f64, b: f64, t: f64| {
        let u = 1. - t;
        3. * u * u * t * a + 3. * u * t * t * b + t * t * t
    };
    let (mut low, mut high) = (0., 1.);
    for _ in 0..32 {
        let t = (low + high) / 2.;
        if along(x1, x2, t) < x {
            low = t
        } else {
            high = t
        }
    }
    along(y1, y2, (low + high) / 2.)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    struct Thing(Json);
    impl Asked for Thing {
        fn value(&self, key: &str) -> Option<Value> {
            self.0.get(key).map(plain)
        }
        fn kind(&self) -> &'static str {
            "LineString"
        }
    }
    fn at(rule: Json, thing: Json, zoom: f64) -> Value {
        let rule = Rule::read(&rule).unwrap().settle(&Thing(thing));
        rule.at(zoom)
    }

    #[test]
    fn a_ramp_goes_as_maplibres() {
        let rule =
            json!(["interpolate", ["exponential", 1.5], ["zoom"], 10, 1, 12, ["match", ["get", "c"], "a", 11, 3]]);
        assert_eq!(at(rule.clone(), json!({"c": "a"}), 9.), Value::number(1.));
        assert_eq!(at(rule.clone(), json!({"c": "a"}), 13.), Value::number(11.));
        // (1.5¹ − 1) / (1.5² − 1) = 0.4
        assert!((at(rule, json!({"c": "a"}), 11.).as_number().unwrap() - 5.).abs() < 1e-9);
        let bent = at(json!(["interpolate", ["cubic-bezier", 0.5, 0.1, 0.7, 1], ["zoom"], 0, 0, 1, 1]), json!({}), 0.5);
        // (x is 0.5 at t = 0.419, where y is 0.422)
        assert!((bent.as_number().unwrap() - 0.422).abs() < 1e-3, "{bent:?}");
    }

    #[test]
    fn what_the_zoom_does_not_change_is_a_value() {
        let r = Rule::read(&json!(["interpolate", ["linear"], ["zoom"], 8, ["get", "w"], 14, 2])).unwrap();
        assert_eq!(r.settle(&Thing(json!({"w": 2}))), Rule::Value(Value::number(2.)));
        assert_ne!(r.settle(&Thing(json!({"w": 3}))), r.settle(&Thing(json!({"w": 4}))));
    }

    #[test]
    fn both_forms_of_a_filter() {
        let takes = |f: Json, t: Json| Rule::filter(&f).unwrap().takes(&Thing(t), 14.);
        assert!(takes(json!(["all", ["in", "class", "a", "b"], ["==", "$type", "LineString"]]), json!({"class": "b"})));
        assert!(!takes(json!(["!in", "class", "a", "b"]), json!({"class": "b"})));
        assert!(takes(json!(["all", ["!=", "class", "a"]]), json!({})));
        assert!(takes(json!(["match", ["get", "class"], ["x", "y"], true, false]), json!({"class": "y"})));
        assert!(takes(json!(["<=", 4000, ["get", "ele"]]), json!({"ele": 4478})));
        assert!(!takes(json!(["<=", 4000, ["get", "ele"]]), json!({})));
    }

    #[test]
    fn texts_and_lists() {
        assert_eq!(at(json!("box_{n}"), json!({"n": 3}), 1.), Value::Text("box_3".into()));
        let format = json!(["format", ["get", "n"], {}, "\n", {}, ["get", "h"], {"font-scale": 0.75}]);
        assert_eq!(at(format, json!({"n": "Rigi", "h": 1797}), 1.), Value::Text("Rigi\n\u{1}1797".into()));
        assert_eq!(at(json!([0, -0.5]), json!({}), 1.).as_pair(), Some([0., -0.5]));
        let dashes = json!({"stops": [[13, [4, 2.5]], [14, [6, 3.75]]]});
        assert_eq!(at(dashes, json!({}), 13.9).as_pair(), Some([4., 2.5]));
    }

    #[test]
    fn colours() {
        assert_eq!(colour("#fff"), colour("rgb(255, 255, 255)"));
        assert_eq!(colour("hsl(120, 100%, 50%)"), colour("#00ff00"));
        assert_eq!(colour("rgba(255,0,0,0.5)").unwrap().as_colour(), Some([0.5, 0., 0., 0.5]));
        assert_eq!(colour("water"), None);
    }
}
