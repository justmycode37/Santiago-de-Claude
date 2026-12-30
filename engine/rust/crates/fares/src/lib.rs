//! What travelling costs somebody, and which ticket or travelcard is cheapest for them: worked out from the trips they confirmed, on their own device.
//! Pure functions: no network, no clock (`now` is given), no files. The words and their translations stay in the apps. docs/fares.md
use chrono::NaiveDate;
use serde::{de::DeserializeOwned, Deserialize, Deserializer, Serialize};
use std::collections::{BTreeMap, BTreeSet};
use unicode_normalization::UnicodeNormalization;

pub mod day;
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

/// A value of another kind than it should be counts as not said; the others stay.
fn lenient<'de, D: Deserializer<'de>, T: DeserializeOwned + Default>(from: D) -> Result<T, D::Error> {
    Ok(serde_json::from_value(serde_json::Value::deserialize(from)?).unwrap_or_default())
}

/// A trip as the apps keep it. What else they keep of it is not read.
#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Trip {
    /// The same trip kept twice counts once. Without one it is a trip of its own.
    #[serde(deserialize_with = "lenient")]
    pub id: String,
    #[serde(deserialize_with = "lenient")]
    pub from: String,
    #[serde(deserialize_with = "lenient")]
    pub to: String,
    /// The Swiss day it left, "2026-11-23".
    #[serde(deserialize_with = "lenient")]
    pub date: String,
    /// When it left, "2026-11-23T11:31:00.000Z".
    #[serde(deserialize_with = "lenient")]
    pub departure: Option<String>,
    /// What it cost in CHF, with the Half Fare Travelcard and without. None: not known.
    #[serde(deserialize_with = "lenient")]
    pub fare: Option<f64>,
    #[serde(deserialize_with = "lenient")]
    pub half_fare: Option<f64>,
    /// Not true: they have not made this trip, it does not count.
    #[serde(deserialize_with = "lenient")]
    pub confirmed: Option<bool>,
}

/// Who travels, as the apps keep it. A value out of its range counts as not said.
#[derive(Clone, Debug, Default, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", default)]
pub struct Profile {
    /// 16 to 130
    #[serde(deserialize_with = "lenient")]
    pub age: Option<u32>,
    /// The months to compare, 1 to 12; else one.
    #[serde(deserialize_with = "lenient")]
    pub months: Option<u32>,
    /// How many travel together, 1 to 4.
    #[serde(deserialize_with = "lenient")]
    pub group_size: Option<u32>,
    #[serde(deserialize_with = "lenient")]
    pub has_half_fare: Option<bool>,
    #[serde(rename = "hasGA")]
    #[serde(deserialize_with = "lenient")]
    pub has_ga: Option<bool>,
    /// All routes are where the GA is valid.
    #[serde(deserialize_with = "lenient")]
    pub covered: Option<bool>,
    /// Everybody in the group is.
    #[serde(deserialize_with = "lenient")]
    pub all_under25: Option<bool>,
    /// Has the age for the senior's GA: asked at 64, which it is for women and not for men.
    #[serde(deserialize_with = "lenient")]
    pub senior_eligibility: Option<bool>,
    /// Prices of Saver Day Passes they expect.
    #[serde(deserialize_with = "lenient")]
    pub saver: Option<Saver>,
}
#[derive(Clone, Copy, Debug, Default, Deserialize, Serialize)]
#[serde(default)]
pub struct Saver {
    #[serde(deserialize_with = "lenient")]
    pub full: Option<f64>,
    #[serde(deserialize_with = "lenient")]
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
    pub fn clean(&mut self) {
        self.age = in_range(self.age, 16, 130);
        self.months = in_range(self.months, 1, 12);
        self.group_size = in_range(self.group_size, 1, 4);
        self.saver = self.saver.and_then(|mut saver| {
            let positive = |v: &f64| *v > 0.0 && Money::price(Some(*v)).is_some();
            saver.full = saver.full.filter(positive);
            saver.half = saver.half.filter(positive);
            (saver.full.is_some() || saver.half.is_some()).then_some(saver)
        });
        self.set_card(self.card());
    }

    pub fn set_card(&mut self, card: Option<Card>) {
        self.has_ga = (card == Some(Card::Ga)).then_some(true);
        self.has_half_fare = card.map(|c| c == Card::HalfFare);
    }

    /// The price for a history row, and whether it is an estimate.
    pub fn history_price(&self, trip: &Trip) -> (Option<Money>, bool) {
        let fares = Fares::of(trip);
        let reduced = self.card() == Some(Card::HalfFare);
        let price = fares.at(reduced);
        (price, reduced && price.is_some() && fares.half.is_none())
    }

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
    /// SBB's page about travelcards for one route.
    pub url: &'static str,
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
    /// What the tickets of those days cost, reduced with the Half Fare Travelcard. (With a GA, what it saves them.)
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

/// A trip's fares.
#[derive(Clone, Copy)]
struct Fares {
    full: Option<Money>,
    half: Option<Money>,
    /// It left while the day passes of the day before still held.
    night: bool,
}
impl Fares {
    fn of(trip: &Trip) -> Fares {
        let night = trip.departure.as_deref().and_then(day::instant).is_some_and(day::is_night);
        Fares { full: Money::price(trip.fare), half: Money::price(trip.half_fare), night }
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
    date: NaiveDate,
    /// The trips before 05:00, which a day pass of the day before covers too, and the others.
    night: Option<Cost>,
    rest: Option<Cost>,
}
/// What tickets cost at the traveller's own rate, and with the Half Fare Travelcard.
#[derive(Clone, Copy)]
struct Cost {
    own: Money,
    half: Money,
    estimated: bool,
}
impl Day {
    fn of(date: &str, trips: &[Fares], half_fare: bool) -> Option<Day> {
        let (mut night, mut rest) = (None::<Cost>, None::<Cost>);
        for trip in trips {
            let (own, half) = (trip.at(half_fare)?, trip.at(true)?);
            let part = if trip.night { &mut night } else { &mut rest };
            let c = part.get_or_insert(Cost { own: Money::default(), half: Money::default(), estimated: false });
            *c = Cost { own: c.own + own, half: c.half + half, estimated: c.estimated || trip.half.is_none() };
        }
        Some(Day { date: day::read(date)?, night, rest })
    }
    /// What needs a ticket if there is no pass for this day.
    fn unpaid(&self, pass_before: bool) -> impl Iterator<Item = Cost> {
        self.night.filter(|_| !pass_before).into_iter().chain(self.rest)
    }
}

/// What to buy for the months to come, if they are as the last 30 days before `now` (milliseconds since 1970).
pub fn advise(trips: &[Trip], profile: &Profile, now: i64) -> Advice {
    let (by_date, repeated_route) = recent(trips, now);
    let half_fare = profile.card() == Some(Card::HalfFare);
    let days: Vec<Day> = by_date.iter().filter_map(|d| Day::of(d.0, &d.1, half_fare)).collect();
    let months = in_range(profile.months, 1, 12).unwrap_or(1);
    let spend: Money = days.iter().flat_map(|d| d.unpaid(false)).map(|c| c.own).sum();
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
        if !window.contains(&trip.date) || !was_made(trip, now) || (!trip.id.is_empty() && !seen.insert(&trip.id)) {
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
            most = Some(Route {
                from: trip.from.clone(),
                to: trip.to.clone(),
                day_count: dates.len(),
                url: tariff::ROUTE_PAGE,
            });
        }
    }
    (by_date, most)
}

/// A trip that does not say when it left has.
fn was_made(trip: &Trip, now: i64) -> bool {
    trip.confirmed != Some(false) && trip.departure.as_deref().and_then(day::instant).is_none_or(|t| t <= now)
}

/// Two names of a stop are the same where only capitals, spaces around them or the way an accent is written differ.
pub fn stop_key(name: &str) -> String {
    name.trim().nfc().collect::<String>().to_lowercase()
}

/// On which days a day pass at this price is cheaper than tickets, and what all the days cost then; of two ways at the same price the one with fewer passes.
/// A pass holds until 05:00 of the next day, so that a day's choice depends on that of the day before.
fn pass_days(days: &[Day], half_fare: bool, pass: Option<Money>) -> (Money, Vec<NaiveDate>) {
    type Plan = (Money, Vec<NaiveDate>);
    let cheaper = |a: Plan, b: Option<Plan>| match b {
        Some(b) if (b.0, b.1.len()) < (a.0, a.1.len()) => b,
        _ => a,
    };
    let mut in_order: Vec<&Day> = days.iter().collect();
    in_order.sort_by_key(|d| d.date);
    // the cheapest up to a day, without a pass for that day and with one
    let (mut without, mut with): (Plan, Option<Plan>) = Default::default();
    for day in in_order {
        let tickets = |(cost, passes): Plan| {
            let pass_before = passes.last().is_some_and(|d| d.succ_opt() == Some(day.date));
            let unpaid = day.unpaid(pass_before).map(|c| if half_fare { c.half } else { c.own });
            (cost + unpaid.sum(), passes)
        };
        let with_today = pass.map(|price| {
            let (cost, mut passes) = cheaper(without.clone(), with.clone());
            passes.push(day.date);
            (cost + price, passes)
        });
        without = cheaper(tickets(without), with.map(tickets));
        with = with_today;
    }
    cheaper(without, with)
}

/// Every way to pay that is open to the traveller, the cheapest first; of two at the same price the one that is named first here.
fn ways(days: &[Day], profile: &Profile, months: u32, tariff: &Tariff) -> Vec<Way> {
    let age = in_range(profile.age, 16, 130);
    let covered = profile.covered == Some(true);
    let has_half_fare = profile.card() == Some(Card::HalfFare);
    let youth = age.is_some_and(|a| a < YOUTH_UNDER);
    let cheapest_pass = |half_fare: bool| {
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
        .min_by_key(|p| p.1)
    };
    let tickets = |half_fare: bool| {
        let pass = cheapest_pass(half_fare);
        let (cost, with_pass) = pass_days(days, half_fare, pass.map(|p| p.1));
        let (mut counts, mut estimated) = (Vec::<Count>::new(), false);
        for day in days {
            let offer = match pass {
                Some((offer, _)) if with_pass.contains(&day.date) => offer,
                _ => {
                    let pass_before = day.date.pred_opt().is_some_and(|d| with_pass.contains(&d));
                    let mut unpaid = day.unpaid(pass_before).peekable();
                    if unpaid.peek().is_none() {
                        continue;
                    }
                    estimated |= half_fare && unpaid.any(|c| c.estimated);
                    Offer::Tickets
                }
            };
            match counts.iter_mut().find(|c| c.offer == offer) {
                Some(c) => c.count += months,
                None => counts.push(Count { offer, count: months }),
            }
        }
        (cost * months, Tickets { counts, estimated })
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

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    /// The apps' storage holds what earlier versions and people's hands wrote.
    #[test]
    fn what_cannot_be_read_is_not_said() {
        let profile: Profile = serde_json::from_value(
            json!({"age": -1, "months": 2.5, "groupSize": "3", "hasHalfFare": 1, "covered": true, "saver": []}),
        )
        .unwrap();
        assert_eq!((profile.age, profile.months, profile.group_size, profile.covered), (None, None, None, Some(true)));
        assert_eq!(profile.card(), None);
        assert!(profile.saver.is_none_or(|s| s.full.is_none() && s.half.is_none()));
        let trip = |more: Value| {
            let mut trip =
                json!({"id": null, "from": "Bern", "to": "Thun", "date": "2026-12-20", "fare": 10, "halfFare": "5"});
            trip.as_object_mut().unwrap().extend(more.as_object().unwrap().clone());
            serde_json::from_value::<Trip>(trip).unwrap()
        };
        let now = day::instant("2026-12-28T12:00:00+01:00").unwrap();
        let trips = [trip(json!({})), trip(json!({"confirmed": false})), trip(json!({"date": "", "departure": 7}))];
        let got = advise(&trips, &Profile::default(), now);
        assert_eq!((got.trip_count, got.monthly_spend), (1, Money::chf(10)));
        assert_eq!(last_paid(&trips[1..], "Bern", "Thun", now), None);
    }

    /// Against every choice of days there is.
    #[test]
    fn the_passes_are_bought_on_the_best_days() {
        let mut seed = 7u32;
        let mut random = |below: u32| {
            seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
            (seed >> 16) % below
        };
        let first = day::read("2026-12-01").unwrap();
        for _ in 0..3000 {
            let mut part = |of: u32| {
                let cost = Money::chf(random(12) * 5);
                (random(of) > 0).then_some(Cost { own: cost, half: cost, estimated: false })
            };
            let days: Vec<Day> = (0..8)
                .map(|n| Day { date: first + chrono::Days::new(n), night: part(2), rest: part(4) })
                .filter(|d| d.night.is_some() || d.rest.is_some())
                .collect();
            let pass = Money::chf(40);
            let of = |chosen: u32| {
                let has =
                    |date: NaiveDate| days.iter().enumerate().any(|(i, d)| d.date == date && chosen >> i & 1 == 1);
                let day = |d: &Day| match has(d.date) {
                    true => pass,
                    false => d.unpaid(has(d.date.pred_opt().unwrap())).map(|c| c.own).sum(),
                };
                (days.iter().map(day).sum::<Money>(), chosen.count_ones() as usize)
            };
            let best = (0..1u32 << days.len()).map(of).min().unwrap();
            let (cost, dates) = pass_days(&days, true, Some(pass));
            assert_eq!((cost, dates.len()), best);
        }
    }
}
