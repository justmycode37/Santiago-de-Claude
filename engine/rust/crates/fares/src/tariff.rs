//! SBB's prices, second class, in CHF, and SBB's pages about them. A new tariff is a new entry in `TARIFFS`.
use crate::Offer;

pub struct Tariff {
    /// The first day it holds, "2026-12-13"; the oldest: "".
    from: &'static str,
    /// Half Fare Travelcard for a year, bought new.
    pub half_fare: u32,
    pub half_fare_youth: u32,
    /// Day Pass for the Half Fare Travelcard.
    pub day_pass: u32,
    /// Friends Day Pass for Youth, for the whole group.
    pub friends: u32,
    pub month_ga: u32,
    pub month_ga_youth: u32,
    ga_youth: Ga,
    ga_25: Ga,
    ga_adult: Ga,
    ga_senior: Ga,
}

/// A GA paid once a year or every month.
#[derive(Clone, Copy)]
pub struct Ga {
    pub year: u32,
    pub month: u32,
}
const fn ga(year: u32, month: u32) -> Ga {
    Ga { year, month }
}

/// The newest first.
const TARIFFS: [Tariff; 2] = [
    Tariff {
        from: "2026-12-13",
        half_fare: 195,
        half_fare_youth: 120,
        day_pass: 81,
        friends: 80,
        month_ga: 465,
        month_ga_youth: 310,
        ga_youth: ga(2875, 265),
        ga_25: ga(3535, 315),
        ga_adult: ga(4095, 365),
        ga_senior: ga(3260, 295),
    },
    Tariff {
        from: "",
        half_fare: 190,
        half_fare_youth: 120,
        day_pass: 78,
        friends: 80,
        month_ga: 440,
        month_ga_youth: 295,
        ga_youth: ga(2780, 260),
        ga_25: ga(3495, 310),
        ga_adult: ga(3995, 355),
        ga_senior: ga(3040, 275),
    },
];
/// Below this age one pays the price for young people.
pub const YOUTH_UNDER: u32 = 25;
/// A GA runs at least so many months.
pub const GA_MONTHS_AT_LEAST: u32 = 6;

impl Tariff {
    /// Of a day, "2026-12-28".
    pub fn on(day: &str) -> &'static Tariff {
        TARIFFS.iter().find(|t| day >= t.from).expect("the oldest holds on every day")
    }

    pub fn ga(&self, age: u32, senior: bool) -> Ga {
        match age {
            _ if senior => self.ga_senior,
            _ if age < YOUTH_UNDER => self.ga_youth,
            25 => self.ga_25,
            _ => self.ga_adult,
        }
    }
}

pub const ROUTE_PAGE: &str = "https://www.sbb.ch/en/offers/point-to-point-modular-regional-travelcards";
pub fn page(offer: Offer) -> &'static str {
    match offer {
        Offer::Tickets => "https://www.sbb.ch/en/tickets-offers/tickets.html",
        Offer::HalfFare => "https://www.sbb.ch/en/offers/half-fare-travelcard",
        Offer::DayPass => "https://www.sbb.ch/en/offers/day-pass-for-the-half-fare-travelcard",
        Offer::SaverDayPass => "https://www.sbb.ch/en/offers/saver-day-pass",
        Offer::FriendsDayPass => "https://www.sbb.ch/en/offers/friends-day-pass-youth",
        Offer::MonthGa => "https://www.sbb.ch/en/offers/ga-1-month",
        Offer::Ga => "https://www.sbb.ch/en/offers/ga-travelcard",
        Offer::SeniorGa => "https://www.sbb.ch/en/offers/ga-travelcard-senior",
    }
}
