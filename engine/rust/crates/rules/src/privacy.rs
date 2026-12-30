//! Permission for an individual outbound request. Hosts attest provenance:
//! a coordinate comparison cannot distinguish a fresh directory selection
//! from a saved home. Never include coordinates or display text in this API.
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub enum Question {
    Plan { source: Source, from: Option<Point>, to: Option<Point>, via: Vec<Point>, wanted: bool },
    Reverse { id: String, positioned: bool },
}

#[derive(Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub enum Source {
    Private,
    Stations,
    Link,
    Directory,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Point {
    id: String,
    exact: bool,
    positioned: bool,
    /// Names, headings, quays, legacy via labels or unrecognized data.
    extra: bool,
}

fn station(id: &str) -> bool {
    id.strip_prefix("st:").is_some_and(|s| !s.is_empty() && !s.contains(|c: char| c.is_whitespace() || c.is_control()))
}

impl Point {
    fn allowed(&self, source: &Source, origin: bool) -> bool {
        if self.extra {
            return false;
        }
        if self.positioned {
            // Only an explicit host grant for every point can reach this branch.
            return *source == Source::Directory && !self.exact && (self.id.is_empty() || station(&self.id));
        }
        // At the origin exact asks for the walk from the station's public point.
        self.exact == origin && station(&self.id)
    }
}

impl Question {
    pub fn allowed(self) -> bool {
        match self {
            Self::Reverse { id, positioned } => !positioned && station(&id),
            Self::Plan { source, from, to, via, wanted } => {
                source != Source::Private
                    && (!wanted || source == Source::Link)
                    && from.is_some_and(|p| p.allowed(&source, true))
                    && to.is_some_and(|p| p.allowed(&source, false))
                    && via.iter().all(|p| p.allowed(&source, false))
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use serde_json::{json, Value};

    fn allowed(q: Value) -> bool {
        let answer = crate::answer(&json!({"privacy":q}).to_string());
        serde_json::from_str::<Value>(&answer).unwrap()["is"] == true
    }

    fn plan() -> Value {
        let stop = json!({"id":"st:Bern","exact":false,"positioned":false,"extra":false});
        json!({"plan":{"source":"stations","wanted":false,"from":{"id":"st:Thun","exact":true,
            "positioned":false,"extra":false},"to":stop,"via":[stop,stop]}})
    }

    #[test]
    fn every_point_and_every_retry_needs_permission() {
        let mut p = plan();
        assert!(allowed(p.clone()));
        p["plan"]["wanted"] = json!(true);
        assert!(!allowed(p.clone()));
        p["plan"]["source"] = json!("link");
        assert!(allowed(p.clone()));
        for field in ["/plan/from", "/plan/to", "/plan/via/0", "/plan/via/1"] {
            for (key, value) in [
                ("positioned", json!(true)),
                ("extra", json!(true)),
                ("exact", json!(field != "/plan/from")),
                ("id", json!("st:")),
                ("id", json!("pl:Home")),
                ("id", json!("st:Bern\n")),
                ("futureField", json!("sensitive")),
            ] {
                let mut changed = p.clone();
                changed.pointer_mut(field).unwrap()[key] = value;
                assert!(!allowed(changed), "{field}.{key}");
            }
        }
        p["plan"]["from"] = Value::Null;
        assert!(!allowed(p));
    }

    #[test]
    fn directory_provenance_never_survives_private_selection_or_wanted_rides() {
        let mut p = plan();
        p["plan"]["from"] = json!({"id":"","exact":false,"positioned":true,"extra":false});
        for (source, ok) in [("private", false), ("stations", false), ("link", false), ("directory", true)] {
            p["plan"]["source"] = json!(source);
            assert_eq!(allowed(p.clone()), ok);
        }
        p["plan"]["wanted"] = json!(true);
        assert!(!allowed(p));
        let mut p = plan();
        p["plan"]["source"] = json!("private");
        assert!(!allowed(p));
    }

    #[test]
    fn only_station_lookups_leave_the_device() {
        for (id, positioned, ok) in [("st:1", false, true), ("st:1", true, false), ("home", false, false)] {
            assert_eq!(allowed(json!({"reverse":{"id":id,"positioned":positioned}})), ok);
        }
    }
}
