//! What a feature says of itself, and what a style makes of it.
use serde::{Deserialize, Serialize};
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
    pub fn is_true(&self) -> bool {
        *self == Self::Flag(true)
    }
    pub fn to_text(&self) -> String {
        match self {
            Self::None => String::new(),
            Self::Flag(b) => b.to_string(),
            Self::Number(n) => n.0.to_string(),
            Self::Text(t) => t.to_string(),
            _ => String::new(),
        }
    }
    pub fn to_number(&self) -> Option<f64> {
        match self {
            Self::None => Some(0.),
            Self::Flag(b) => Some(f64::from(u8::from(*b))),
            Self::Number(n) => Some(n.0),
            Self::Text(t) if t.trim().is_empty() => Some(0.),
            Self::Text(t) => t.trim().parse().ok(),
            _ => None,
        }
    }
    pub fn between(&self, to: &Self, t: f64) -> Self {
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
