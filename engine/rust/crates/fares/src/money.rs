//! Amounts in sixths of a Rappen, as whole numbers: half a fare and a third of a group's pass are then exact, and two sums that are the same are equal.
//! (In floating point CHF 25.90 + 26.10 + 29 could come out dearer than a day pass at CHF 81.)
use serde::{de::Error, Deserialize, Deserializer, Serialize, Serializer};
use std::iter::Sum;
use std::ops::{Add, Div, Mul, Sub};

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, PartialOrd, Ord)]
pub struct Money(i64);
const RAPPEN: i64 = 6;
/// Nothing costs more. It keeps every sum far from what the number can hold.
const MOST_CHF: f64 = 1e6;

impl Money {
    /// A price somebody typed or a server sent, to the Rappen; none where it is no price.
    pub fn price(chf: Option<f64>) -> Option<Money> {
        chf.filter(|x| (0.0..=MOST_CHF).contains(x)).map(|x| Money((x * 100.0).round() as i64 * RAPPEN))
    }
    pub const fn chf(francs: u32) -> Money {
        Money(francs as i64 * 100 * RAPPEN)
    }
    /// To the Rappen, half a one up.
    pub fn rounded(self) -> Money {
        Money((self.0 + RAPPEN / 2).div_euclid(RAPPEN) * RAPPEN)
    }
}
impl Add for Money {
    type Output = Money;
    fn add(self, other: Money) -> Money {
        Money(self.0 + other.0)
    }
}
impl Sub for Money {
    type Output = Money;
    fn sub(self, other: Money) -> Money {
        Money(self.0 - other.0)
    }
}
impl Mul<u32> for Money {
    type Output = Money;
    fn mul(self, times: u32) -> Money {
        Money(self.0 * times as i64)
    }
}
impl Div<u32> for Money {
    type Output = Money;
    fn div(self, by: u32) -> Money {
        Money(self.0 / by as i64)
    }
}
impl Sum for Money {
    fn sum<I: Iterator<Item = Money>>(all: I) -> Money {
        all.fold(Money::default(), Add::add)
    }
}
/// In CHF: 28.05.
impl Serialize for Money {
    fn serialize<S: Serializer>(&self, to: S) -> Result<S::Ok, S::Error> {
        to.serialize_f64((self.rounded().0 / RAPPEN) as f64 / 100.0)
    }
}
impl<'de> Deserialize<'de> for Money {
    fn deserialize<D: Deserializer<'de>>(from: D) -> Result<Money, D::Error> {
        Money::price(Some(f64::deserialize(from)?)).ok_or_else(|| D::Error::custom("not a price"))
    }
}
