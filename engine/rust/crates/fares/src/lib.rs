//! What travelling costs somebody, and which ticket or travelcard is cheapest for them: worked out from the trips they confirmed, on their own device.
//! Pure functions: no network, no clock (`now` is given), no files. The words and their translations stay in the apps. docs/fares.md
use serde::{Deserialize, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use unicode_normalization::UnicodeNormalization;

mod day;
mod money;
mod quote;
mod shown;
mod tariff;
pub use money::Money;
pub use quote::{connection, quote, Ride};
pub use shown::{last_paid, shown, LastPaid, Quote, Rate, Shown};
use tariff::{Tariff, GA_MONTHS_AT_LEAST, YOUTH_UNDER};

/// Days that are looked back, today among them.
const DAYS: u64 = 30;

/// A trip as the apps keep it. What else they keep of it is not read.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Trip {
    /// The same trip kept twice counts once. Without one it is a trip of its own.
    pub id: String,
    pub from: String,
    pub to: String,
    /// The Swiss day it left, "2026-11-23".
    pub date: String,
    /// When it left, "2026-11-23T11:31:00.000Z".
    pub departure: Option<String>,
    /// What it cost in CHF, with the Half Fare Travelcard and without. None: not known.
    pub fare: Option<f64>,
    pub half_fare: Option<f64>,
}

/// Who travels, as the apps keep it. A value out of its range counts as not said.
#[derive(Clone, Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Profile {
    /// 16 to 130
    pub age: Option<u32>,
    /// The months to compare, 1 to 12; else one.
    pub months: Option<u32>,
    /// How many travel together, 1 to 4.
    pub group_size: Option<u32>,
    pub has_half_fare: Option<bool>,
    #[serde(rename = "hasGA")]
    pub has_ga: Option<bool>,
    /// All routes are where the GA is valid.
    pub covered: Option<bool>,
    /// Everybody in the group is.
    pub all_under25: Option<bool>,
    /// Has the age for the senior's GA: asked at 64, which it is for women and not for men.
    pub senior_eligibility: Option<bool>,
    /// Prices of Saver Day Passes they expect.
    pub saver: Option<Saver>,
}
#[derive(Clone, Copy, Debug, Default, Deserialize)]
#[serde(default)]
pub struct Saver {
    pub full: Option<f64>,
    pub half: Option<f64>,
}
/// The travelcard somebody has.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Card {
    None,
    HalfFare,
    Ga,
}
impl Profile {
    /// None: they have not said. Who has a GA needs no Half Fare.
    pub fn card(&self) -> Option<Card> {
        match (self.has_ga, self.has_half_fare) {
            (Some(true), _) => Some(Card::Ga),
            (_, half) => half.map(|h| if h { Card::HalfFare } else { Card::None }),
        }
    }
}

/// What can be bought: `page` is SBB's about it.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Offer {
    Tickets,
    HalfFare,
    DayPass,
    SaverDayPass,
    FriendsDayPass,
    MonthGa,
    Ga,
    SeniorGa,
}

/// One way to pay for the travel, and its cost for all the months compared.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Way {
    pub cost: Money,
    pub url: &'static str,
    #[serde(flatten)]
    pub pay: Pay,
}
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(tag = "kind", rename_all = "kebab-case", rename_all_fields = "camelCase")]
pub enum Pay {
    /// The cheapest each day.
    Tickets {
        #[serde(flatten)]
        days: Tickets,
    },
    /// The same, after buying the travelcard at `card` CHF.
    BuyHalfFare {
        card: u32,
        #[serde(flatten)]
        days: Tickets,
    },
    /// One for each month, at `price` CHF.
    OneMonthGa { price: u32 },
    /// The whole year at once, of which `months` are compared.
    AnnualGa { senior: bool, months: u32 },
    /// `price` CHF for each of `months`, which are at least six.
    MonthlyGa { senior: bool, price: u32, months: u32 },
}
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Tickets {
    /// What is bought on how many days, in the order in which it is first needed.
    pub counts: Vec<Count>,
    /// There are reduced fares in it that nobody knows, taken as half the full ones.
    pub estimated: bool,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
pub struct Count {
    pub offer: Offer,
    pub count: u32,
}

/// The way travelled on the most days, there or back, where that is more than one day.
#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Route {
    pub from: String,
    pub to: String,
    pub day_count: usize,
}

#[derive(Clone, Debug, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Advice {
    /// The cheapest first. None where nothing is known, or with a GA.
    pub ranked: Vec<Way>,
    /// Trips of the last 30 days that have left.
    pub trip_count: usize,
    /// Their days on which every fare is known, and those on which one is missing.
    pub day_count: usize,
    pub missing_count: usize,
    /// What the tickets of those days cost, with the travelcard they have.
    pub monthly_spend: Money,
    /// What the first of `ranked` saves against the tickets, over all the months.
    pub savings: Money,
    /// The way a point-to-point travelcard may pay off for. None with a GA.
    pub repeated_route: Option<Route>,
}

/// What the tickets of one day cost.
#[derive(Clone, Debug, PartialEq, Serialize)]
pub struct Spent {
    pub date: String,
    pub trips: usize,
    /// None: a fare is missing.
    pub amount: Option<Money>,
}

/// A trip's fares, or a day's.
#[derive(Clone, Copy)]
struct Fares {
    full: Option<Money>,
    half: Option<Money>,
}
impl Fares {
    fn of(trip: &Trip) -> Fares {
        Fares { full: Money::price(trip.fare), half: Money::price(trip.half_fare) }
    }
    /// The reduced fare where it is known, else half the full one.
    fn at(self, half_fare: bool) -> Option<Money> {
        if half_fare {
            self.half.or(self.full.map(|f| f / 2))
        } else {
            self.full
        }
    }
}

/// A day of which every fare that is needed is known.
struct Day {
    /// What its tickets cost at the traveller's own rate, and with the Half Fare Travelcard.
    own: Money,
    half: Money,
    estimated: bool,
}
impl Day {
    fn of(trips: &[Fares], half_fare: bool) -> Option<Day> {
        let sum = |half_fare| trips.iter().map(|t| t.at(half_fare)).sum::<Option<Money>>();
        Some(Day { own: sum(half_fare)?, half: sum(true)?, estimated: trips.iter().any(|t| t.half.is_none()) })
    }
}

/// What to buy for the months to come, if they are as the last 30 days before `now` (milliseconds since 1970).
pub fn advise(trips: &[Trip], profile: &Profile, now: i64) -> Advice {
    let (by_date, repeated_route) = recent(trips, now);
    let half_fare = profile.card() == Some(Card::HalfFare);
    let days: Vec<Day> = by_date.iter().filter_map(|d| Day::of(&d.1, half_fare)).collect();
    let months = in_range(profile.months, 1, 12).unwrap_or(1);
    let spend: Money = days.iter().map(|d| d.own).sum();
    let has_ga = profile.card() == Some(Card::Ga);
    let today = day::swiss(now).map(day::written).unwrap_or_default();
    let ranked = if has_ga || days.is_empty() { Vec::new() } else { ways(&days, profile, months, Tariff::on(&today)) };
    Advice {
        savings: ranked.first().map_or(Money::default(), |best| (spend * months - best.cost).max(Money::default())),
        ranked,
        trip_count: by_date.iter().map(|d| d.1.len()).sum(),
        day_count: days.len(),
        missing_count: by_date.len() - days.len(),
        monthly_spend: spend,
        repeated_route: repeated_route.filter(|_| !has_ga),
    }
}

/// What the tickets of each of the last 30 days cost at the traveller's rate, the oldest day first.
pub fn spending(trips: &[Trip], profile: &Profile, now: i64) -> Vec<Spent> {
    let by_date: BTreeMap<_, _> = recent(trips, now).0.into_iter().collect();
    let half_fare = profile.card() == Some(Card::HalfFare);
    let Some(today) = day::swiss(now) else { return Vec::new() };
    day::last(DAYS, today)
        .map(|date| {
            let fares = by_date.get(date.as_str()).map_or(&[][..], |d| d);
            Spent { trips: fares.len(), amount: fares.iter().map(|f| f.at(half_fare)).sum(), date }
        })
        .collect()
}

fn in_range(n: Option<u32>, least: u32, most: u32) -> Option<u32> {
    n.filter(|n| (least..=most).contains(n))
}

/// The trips of the last 30 days that have left, by day in the order they are kept in, and the way travelled most.
fn recent(trips: &[Trip], now: i64) -> (Vec<(&str, Vec<Fares>)>, Option<Route>) {
    let Some(today) = day::swiss(now) else { return Default::default() };
    let window: BTreeSet<String> = day::last(DAYS, today).collect();
    let mut seen = BTreeSet::new();
    let mut by_date: Vec<(&str, Vec<Fares>)> = Vec::new();
    let mut route_days: BTreeMap<[String; 2], BTreeSet<&str>> = BTreeMap::new();
    let mut most: Option<Route> = None;
    for trip in trips {
        if !window.contains(&trip.date) || !has_left(trip, now) || (!trip.id.is_empty() && !seen.insert(&trip.id)) {
            continue;
        }
        match by_date.iter_mut().find(|d| d.0 == trip.date) {
            Some(day) => day.1.push(Fares::of(trip)),
            None => by_date.push((&trip.date, vec![Fares::of(trip)])),
        }
        let mut ends = [stop_key(&trip.from), stop_key(&trip.to)];
        ends.sort();
        if ends[0].is_empty() || ends[0] == ends[1] {
            continue;
        }
        let dates = route_days.entry(ends).or_default();
        dates.insert(&trip.date);
        if dates.len() > most.as_ref().map_or(1, |r| r.day_count) {
            most = Some(Route { from: trip.from.clone(), to: trip.to.clone(), day_count: dates.len() });
        }
    }
    (by_date, most)
}

/// A trip that does not say when it left has.
fn has_left(trip: &Trip, now: i64) -> bool {
    trip.departure.as_deref().and_then(day::instant).is_none_or(|t| t <= now)
}

/// Two names of a stop are the same where only capitals, spaces around them or the way an accent is written differ.
fn stop_key(name: &str) -> String {
    name.trim().nfc().collect::<String>().to_lowercase()
}

/// Every way to pay that is open to the traveller, the cheapest first; of two at the same price the one that binds less.
fn ways(days: &[Day], profile: &Profile, months: u32, tariff: &Tariff) -> Vec<Way> {
    let age = in_range(profile.age, 16, 130);
    let covered = profile.covered == Some(true);
    let has_half_fare = profile.card() == Some(Card::HalfFare);
    let youth = age.is_some_and(|a| a < YOUTH_UNDER);
    let passes = |half_fare: bool| {
        let saver = profile.saver.unwrap_or_default();
        let saver = Money::price(if half_fare { saver.half } else { saver.full }).filter(|p| *p > Money::default());
        // (one may travel with it alone too)
        let friends = in_range(profile.group_size, 1, 4).filter(|_| profile.all_under25 == Some(true)).unwrap_or(1);
        [
            (Offer::DayPass, half_fare.then(|| Money::chf(tariff.day_pass))),
            (Offer::SaverDayPass, saver),
            (Offer::FriendsDayPass, youth.then(|| Money::chf(tariff.friends) / friends)),
        ]
        .into_iter()
        .filter_map(|(offer, cost)| Some((offer, cost.filter(|_| covered)?)))
        .collect::<Vec<_>>()
    };
    let tickets = |half_fare: bool| {
        let passes = passes(half_fare);
        let (mut total, mut counts, mut estimated) = (Money::default(), Vec::<Count>::new(), false);
        for day in days {
            let mut best = (Offer::Tickets, if half_fare { day.half } else { day.own });
            for pass in &passes {
                if pass.1 < best.1 {
                    best = *pass;
                }
            }
            total = total + best.1;
            estimated |= half_fare && best.0 == Offer::Tickets && day.estimated;
            match counts.iter_mut().find(|c| c.offer == best.0) {
                Some(c) => c.count += months,
                None => counts.push(Count { offer: best.0, count: months }),
            }
        }
        (total * months, Tickets { counts, estimated })
    };

    let (cost, bought) = tickets(has_half_fare);
    let one = if let [only] = bought.counts[..] { only.offer } else { Offer::Tickets };
    let mut ways = vec![Way { cost, url: tariff::page(one), pay: Pay::Tickets { days: bought } }];
    if let Some(age) = age {
        if !has_half_fare {
            let card = if youth { tariff.half_fare_youth } else { tariff.half_fare };
            let (cost, days) = tickets(true);
            ways.push(Way {
                cost: cost + Money::chf(card),
                url: tariff::page(Offer::HalfFare),
                pay: Pay::BuyHalfFare { card, days },
            });
        }
        if covered {
            let price = if youth { tariff.month_ga_youth } else { tariff.month_ga };
            ways.push(Way {
                cost: Money::chf(price) * months,
                url: tariff::page(Offer::MonthGa),
                pay: Pay::OneMonthGa { price },
            });
        }
        // (at 64 it depends)
        let senior = if age == 64 { profile.senior_eligibility } else { Some(age > 64) };
        if let Some(senior) = senior.filter(|_| covered) {
            let (ga, billed) = (tariff.ga(age, senior), months.max(GA_MONTHS_AT_LEAST));
            let url = tariff::page(if senior { Offer::SeniorGa } else { Offer::Ga });
            ways.push(Way { cost: Money::chf(ga.year), url, pay: Pay::AnnualGa { senior, months } });
            ways.push(Way {
                cost: Money::chf(ga.month) * billed,
                url,
                pay: Pay::MonthlyGa { senior, price: ga.month, months: billed },
            });
        }
    }
    ways.sort_by_key(|w| w.cost.rounded());
    ways
}
