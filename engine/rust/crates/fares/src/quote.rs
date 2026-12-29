//! What transport.opendata.ch answers about a journey's fare. The app asks it; here is read what came back: first the journey among the connections
//! of its timetable (`GET connections`), then the fare of that connection (`POST fare`).
use crate::{day, Money, Quote};
use serde::Deserialize;
use serde_json::Value;

/// A train of the journey from getting on to getting off, by the timetable. Every field has to be there: the fare of another train would be a wrong one.
#[derive(Clone, Debug, Deserialize)]
pub struct Ride {
    /// The stops' UIC numbers: "8507000".
    pub from: String,
    pub to: String,
    /// Seconds since 1970.
    pub dep: i64,
    pub arr: i64,
    /// "IC". Empty: not known.
    pub category: String,
}

/// The one connection that is exactly these rides, to be sent on as it is. None where there is none, or more than one: then the fare is not certain.
pub fn connection(answer: &str, rides: &[Ride]) -> Option<String> {
    let answer: Value = serde_json::from_str(answer).ok()?;
    let is_it = |c: &&Value| {
        // (the walks between have no "journey")
        let theirs = c["sections"].as_array().into_iter().flatten().filter(|s| s["journey"].is_object());
        theirs.clone().count() == rides.len() && theirs.zip(rides).all(|(s, ride)| same(s, ride))
    };
    let mut found = answer["connections"].as_array()?.iter().filter(is_it);
    let one = found.next().filter(|_| !rides.is_empty())?;
    found.next().is_none().then(|| one.to_string())
}

fn same(section: &Value, ride: &Ride) -> bool {
    let at = |end: &Value, key: &str, stop: &str, time: i64| {
        let id = match &end["station"]["id"] {
            Value::String(id) => id.clone(),
            Value::Number(id) => id.to_string(),
            _ => return false,
        };
        let time = time.checked_mul(1000);
        !bare(stop).is_empty()
            && bare(&id) == bare(stop)
            && time.is_some()
            && end[key].as_str().and_then(day::instant) == time
    };
    at(&section["departure"], "departure", &ride.from, ride.dep)
        && at(&section["arrival"], "arrival", &ride.to, ride.arr)
        && (ride.category.is_empty() || section["journey"]["category"] == *ride.category)
}

/// A stop's number without the zeros some write before it.
fn bare(id: &str) -> &str {
    id.trim().trim_start_matches('0')
}

/// The standard second-class fare in what `POST fare` answered.
pub fn quote(answer: &str) -> Option<Quote> {
    let answer: Value = serde_json::from_str(answer).ok()?;
    if answer["currency"] != "CHF" {
        return None;
    }
    let second = &answer["fares"]["2nd"];
    let price = |key: &str| second[key].as_f64().filter(|p| Money::price(Some(*p)).is_some());
    let quote = Quote { fare: price("full"), half_fare: price("halfFare") };
    (quote.fare.is_some() || quote.half_fare.is_some()).then_some(quote)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn section(from: &str, dep: &str, to: &str, arr: &str, category: &str) -> String {
        format!(
            r#"{{"journey":{{"category":"{category}"}},"departure":{{"station":{{"id":"{from}"}},"departure":"{dep}"}},"arrival":{{"station":{{"id":"{to}"}},"arrival":"{arr}"}}}}"#
        )
    }
    fn answer(connections: &[&[String]]) -> String {
        let all: Vec<String> = connections.iter().map(|c| format!(r#"{{"sections":[{}]}}"#, c.join(","))).collect();
        format!(r#"{{"connections":[{}]}}"#, all.join(","))
    }

    #[test]
    fn only_exactly_this_journey_is_priced() {
        let walk = r#"{"journey":null,"walk":{"duration":300}}"#.to_string();
        let one = section("8507000", "2026-12-28T12:02:00+0100", "8503000", "2026-12-28T12:58:00+0100", "IC");
        let two = section("8503000", "2026-12-28T13:05:00+0100", "8506000", "2026-12-28T13:31:00+0100", "IR");
        let later = section("8507000", "2026-12-28T12:32:00+0100", "8503000", "2026-12-28T13:28:00+0100", "IC");
        let rides = [
            Ride {
                from: "8507000".into(),
                to: "8503000".into(),
                dep: 1798455720,
                arr: 1798459080,
                category: "IC".into(),
            },
            Ride {
                from: "08503000".into(),
                to: "8506000".into(),
                dep: 1798459500,
                arr: 1798461060,
                category: String::new(),
            },
        ];
        let this = [one.clone(), walk, two.clone()];
        let got = connection(&answer(&[&[later.clone(), two.clone()], &this]), &rides).expect("it is there once");
        assert_eq!(
            serde_json::from_str::<Value>(&got).unwrap()["sections"][2],
            serde_json::from_str::<Value>(&two).unwrap()
        );
        assert_eq!(connection(&answer(&[&this, &this]), &rides), None, "twice");
        assert_eq!(connection(&answer(&[std::slice::from_ref(&one)]), &rides), None, "a train less");
        assert_eq!(
            connection(&answer(&[&[one.clone(), two.replace("8506000", "8506302")]]), &rides),
            None,
            "another stop"
        );
        assert_eq!(connection(&answer(&[&[one.replace("IC", "IR"), two]]), &rides), None, "another train");
        assert_eq!(connection(&answer(&[&[]]), &[]), None, "nothing asked");
        let far = [Ride { dep: i64::MAX, ..rides[0].clone() }];
        assert_eq!(connection(&answer(&[std::slice::from_ref(&one)]), &far), None, "no such time");
        for (id, stop) in [("\"\"", " "), ("\"0\"", "0"), ("null", "null")] {
            let unnamed = one.replace("\"8507000\"", id);
            let ride = [Ride { from: stop.into(), ..rides[0].clone() }];
            assert_eq!(connection(&answer(&[&[unnamed]]), &ride), None, "a stop without a number: {id}");
        }
        assert_eq!(connection("<html>", &rides), None);
        assert_eq!(connection("{}", &rides), None);
    }

    #[test]
    fn a_fare_is_a_price_in_francs() {
        let read = |s: &str| quote(s).map(|q| (q.fare, q.half_fare));
        assert_eq!(
            read(r#"{"currency":"CHF","fares":{"2nd":{"full":56,"halfFare":28.5}}}"#),
            Some((Some(56.0), Some(28.5)))
        );
        assert_eq!(read(r#"{"currency":"CHF","fares":{"2nd":{"full":56,"halfFare":null}}}"#), Some((Some(56.0), None)));
        assert_eq!(read(r#"{"currency":"CHF","fares":{"2nd":{"full":-1,"halfFare":"28"}}}"#), None);
        assert_eq!(read(r#"{"currency":"EUR","fares":{"2nd":{"full":56}}}"#), None);
        assert_eq!(read(r#"{"currency":"CHF","fares":{}}"#), None);
        assert_eq!(read("no"), None);
    }
}
