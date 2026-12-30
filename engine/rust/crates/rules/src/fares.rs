//! docs/fares.md
mod ledger;
use crate::json;
use kante_fares::{advise, connection, last_paid, quote, shown, spending, Card, LastPaid, Profile, Quote, Ride, Trip};
use serde::Deserialize;
use serde_json::Value;

/// `now` in milliseconds since 1970.
#[derive(Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Question {
    Ledger(Box<ledger::Request>),
    Identify(ledger::Journey),
    /// A ticket link alone says nothing about permission to send its rides.
    #[serde(rename_all = "camelCase")]
    Automatic {
        public_plan: bool,
        current: bool,
        held: bool,
    },
    Lookup {
        rides: Vec<Ride>,
    },
    Entry(ledger::Entry),
    Advise {
        trips: Vec<Trip>,
        profile: Profile,
        now: i64,
    },
    Spending {
        trips: Vec<Trip>,
        profile: Profile,
        now: i64,
    },
    LastPaid {
        trips: Vec<Trip>,
        from: String,
        to: String,
        now: i64,
    },
    Shown {
        quote: Quote,
        last: Option<LastPaid>,
        card: Option<Card>,
    },
    Connection {
        answer: String,
        rides: Vec<Ride>,
    },
    Quote {
        answer: String,
    },
}

pub fn answer(question: Question) -> Value {
    match question {
        Question::Ledger(q) => q.apply(),
        Question::Identify(trip) => json(trip.identify()),
        Question::Automatic { public_plan, current, held } => json(public_plan && current && !held),
        Question::Lookup { rides } => json(ledger::lookup(&rides)),
        Question::Entry(entry) => entry.resolve(),
        Question::Advise { trips, profile, now } => json(advise(&trips, &profile, now)),
        Question::Spending { trips, profile, now } => json(spending(&trips, &profile, now)),
        Question::LastPaid { trips, from, to, now } => json(last_paid(&trips, &from, &to, now)),
        Question::Shown { quote, last, card } => json(shown(&quote, last.as_ref(), card)),
        Question::Connection { answer, rides } => json(connection(&answer, &rides)),
        Question::Quote { answer } => json(quote(&answer)),
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{json, Value};

    fn ask(question: Value) -> Value {
        let reply: Value = serde_json::from_str(&crate::answer(&json!({"fares":question}).to_string())).unwrap();
        assert!(reply.get("wrong").is_none(), "{reply}");
        reply["is"].clone()
    }

    fn ledger(trips: &Value, action: Value) -> Value {
        ask(json!({"ledger":{"trips":trips.to_string(),"keeping":true,"action":action}}))
    }

    #[test]
    fn automatic_quotes_need_a_current_public_plan_and_no_held_ride() {
        for public in [false, true] {
            for current in [false, true] {
                for held in [false, true] {
                    let access = json!({"publicPlan":public,"current":current,"held":held});
                    assert_eq!(ask(json!({"automatic":access})), public && current && !held);
                }
            }
        }
        let mut ride = json!({"from":"8507000","to":"8503000","category":"IC","dep":1798455720,"arr":1798459080});
        assert_eq!(
            ask(json!({"lookup":{"rides":[ride]}})),
            json!({
                "from":"8507000","to":"8503000","date":"2026-12-28","time":"12:02","limit":"5"
            })
        );
        ride["to"] = json!("46.9843,7.9249");
        assert!(ask(json!({"lookup":{"rides":[ride]}})).is_null());
    }

    #[test]
    fn the_form_and_confirmation_use_the_same_fares() {
        let mut entry = json!({"fields":{},"editedFull":false,"editedHalf":false,"pending":false,
            "quote":{"fare":40,"halfFare":20}});
        assert_eq!(ask(json!({"entry":entry})), json!({"wait":false,"fare":40.0,"halfFare":20.0}));
        entry["saved"] = json!({"fare":30});
        assert_eq!(ask(json!({"entry":entry})), json!({"wait":false,"fare":30.0,"halfFare":null}));
        entry["editedFull"] = json!(true);
        assert!(ask(json!({"entry":entry}))["fare"].is_null());
    }

    #[test]
    fn migrate_once_and_preserve_manual_prices_on_restart() {
        let at = "2026-03-30T00:32:00+0200";
        let rides = json!([["IC 8", "Bern", "Zürich HB", at]]);
        let id = json!(["Bern", "Zürich HB", at, rides]).to_string();
        let old = json!([{"id":id,"from":"Bern","to":"Zürich HB","date":"2026-03-30","fare":56,"halfFare":28}]);
        let trip = json!({"from":"Bern","to":"Zürich HB","departure":"2026-03-29T22:32:00Z","rides":rides,
            "sections":[{"from":"8507000","to":"8503000","dep":1774823520,"arr":1774827000,"category":"IC"}]});
        let start = json!({"op":"confirm","trip":trip,"preserve":true,"prices":{}});
        let reply = ledger(&old, start.clone());
        assert_eq!(reply["outcome"], "duplicate");
        let data: Value = serde_json::from_str(reply["writes"][0]["data"].as_str().unwrap()).unwrap();
        assert_eq!(data.as_array().unwrap().len(), 1);
        assert_eq!(data[0]["date"], "2026-03-30");
        assert_eq!(data[0]["departure"], "2026-03-29T22:32:00.000Z");
        assert_eq!(data[0]["fare"], 56.0);
        assert_eq!(data[0]["sections"][0]["cat"], "IC");
        assert!(data[0].get("estimated").is_none());
        assert_eq!(ledger(&data, start)["writes"], json!([]));
        let changed = ledger(&data, json!({"op":"confirm","trip":trip,"prices":{"fare":60}}));
        assert_eq!(changed["outcome"], "updated");
        assert!(changed["trips"][0]["halfFare"].is_null());
    }

    #[test]
    fn paused_history_still_allows_clear_and_card_changes_and_clear_revokes_undo() {
        let trips = json!([{"id":"saved","from":"Bern","to":"Thun","date":"2026-12-01","fare":10}]);
        let gone = ledger(&trips, json!({"op":"remove","id":"saved"}));
        let back = json!({"op":"restore","removed":gone["removed"]});
        let turn = |keeping: bool, undo: &Value, action: Value| {
            ask(json!({"ledger":{"keeping":keeping,"undo":undo,"action":action}}))
        };
        assert!(turn(false, &gone["undo"], back.clone()).is_null());
        assert_eq!(turn(true, &gone["undo"], back.clone())["trips"][0]["id"], "saved");
        let clear = turn(false, &gone["undo"], json!({"op":"clear"}));
        assert!(clear["clearDamage"].as_bool().unwrap());
        assert!(turn(true, &clear["undo"], back).is_null());
        assert!(turn(false, &json!([]), json!({"op":"profile","value":{"months":3}})).is_null());
        let card = turn(false, &json!([]), json!({"op":"card","card":"ga"}));
        assert_eq!(card["card"], "ga");
        assert_eq!(card["profile"]["hasHalfFare"], false);
    }

    #[test]
    fn damaged_data_is_recoverable_and_estimates_are_only_for_display() {
        let raw = json!([{"id":"a","from":"Bern","to":"Thun","date":"2026-12-01","fare":11.05}, {"id":42}]);
        let profile = json!({"age":"old","months":3,"hasHalfFare":true,"saver":{"full":0,"half":12}});
        let reply = ask(
            json!({"ledger":{"trips":raw.to_string(),"profile":profile.to_string(),"keeping":true,"action":{"op":"read"}}}),
        );
        assert_eq!(reply["damagedProfile"], true);
        assert_eq!(reply["damagedTrips"], true);
        assert_eq!(reply["writes"], json!([]));
        assert_eq!(reply["trips"][0]["estimated"], true);
        assert_eq!(reply["trips"][0]["price"], 5.53);
        let find = ask(json!({"ledger":{"trips":raw.to_string(),"profile":profile.to_string(),
            "keeping":true,"action":{"op":"find","id":"a"}}}));
        assert_eq!(find["found"], reply["trips"][0]);
        assert!(reply["trips"][0]["halfFare"].is_null());
        assert_eq!(reply["profile"]["months"], 3);
        assert!(reply["profile"]["saver"]["full"].is_null());
    }

    #[test]
    fn manual_and_demo_departures_use_swiss_days_across_the_clock_change() {
        let now = 1774951200000_i64;
        let manual = |from: &str| {
            ledger(&json!([]), json!({"op":"manual","from":from,"to":"Thun","date":"2026-03-29","now":now,"prices":{}}))
        };
        assert_eq!(manual("Bern")["trips"][0]["departure"], "2026-03-29T10:00:00.000Z");
        assert!(manual("46.94883, 7.43912").is_null());
        assert!(manual("THUN ").is_null());
        let demo = ask(json!({"ledger":{"keeping":true,"tools":true,"action":{"op":"dummy","on":true,"now":now}}}));
        let trips = demo["trips"].as_array().unwrap();
        assert_eq!(trips.len(), 40);
        assert_eq!(trips[0]["departure"], "2026-03-30T15:32:00.000Z");
        assert_eq!(trips[2]["departure"], "2026-03-27T16:32:00.000Z");
    }
}
