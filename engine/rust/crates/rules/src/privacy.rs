//! Permission for an individual outbound request. Hosts attest provenance:
//! a coordinate comparison cannot distinguish a fresh directory selection
//! from a saved home. Never include coordinates or display text in this API.
use serde::Deserialize;

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub enum Question {
    Plan { source: Source, from: Option<Point>, to: Option<Point>, via: Vec<Point>, wanted: bool },
    Reverse { id: String, positioned: bool },
    Selection(Selection),
    Binding(Binding),
    Access(Access),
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
    /// Names, headings, quays, unrecognized via fields or other extra data.
    extra: bool,
}

pub(crate) fn station(id: &str) -> bool {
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

/// The host attests object equality. A derived endpoint stays private through
/// reversal and partial edits. Public provenance never spreads to a new pair.
#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Binding {
    granted: bool,
    original: bool,
    reversed: bool,
    retained: bool,
}

impl Binding {
    fn applies(&self) -> bool {
        self.original || self.reversed || (!self.granted && self.retained)
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Access {
    public_plan: bool,
    current: bool,
    held: bool,
}

impl Access {
    fn allowed(&self) -> bool {
        self.public_plan && self.current && !self.held
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
enum Evidence {
    /// A host can attest a directory selection by object identity.
    Directory,
    /// An explicitly selected or linked station, never its saved coordinates.
    Station,
    /// An engine catalogue id, vetoed by a match in the user's saved places.
    Catalogue,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Endpoint {
    id: String,
    attested: bool,
    saved: bool,
}

impl Endpoint {
    fn eligible(&self, evidence: &Evidence, via: bool) -> bool {
        if self.saved || !self.attested {
            return false;
        }
        match evidence {
            Evidence::Directory => self.id.is_empty(),
            Evidence::Station => station(&self.id),
            Evidence::Catalogue => {
                station(&self.id)
                    || !via
                        && (["pl:", "sports:"].iter().any(|prefix| {
                            self.id.strip_prefix(prefix).is_some_and(|id| {
                                !id.is_empty() && !id.contains(|c: char| c.is_whitespace() || c.is_control())
                            })
                        }) && !(self.id.starts_with("sports:") && self.id.contains(":point:")))
            }
        }
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
enum Intent {
    Select,
    Query { onboard: bool, retry: bool, granted: bool },
    Resume { granted: bool },
    Journey { access: Access, listed: bool },
    Follow { access: Access, listed: bool, active: bool, matches: bool },
    Sports { granted: bool, matches: bool, direct: bool },
}

impl Intent {
    fn allowed(&self) -> bool {
        match *self {
            Self::Select => true,
            Self::Query { onboard, retry, granted } => !onboard && (!retry || granted),
            Self::Resume { granted } => granted,
            Self::Journey { ref access, listed } => access.allowed() && listed,
            Self::Follow { ref access, listed, active, matches } => access.allowed() && listed && active && matches,
            Self::Sports { granted, matches, direct } => granted && matches && direct,
        }
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Selection {
    evidence: Evidence,
    from: Endpoint,
    to: Endpoint,
    via: Vec<Endpoint>,
    /// null means that the current endpoints no longer carry a prior restriction.
    prior: Option<bool>,
    intent: Intent,
}

impl Selection {
    fn allowed(&self) -> bool {
        self.prior != Some(false)
            && self.intent.allowed()
            && self.from.eligible(&self.evidence, false)
            && self.to.eligible(&self.evidence, false)
            && self.via.iter().all(|p| p.eligible(&self.evidence, true))
    }
}

impl Question {
    pub fn allowed(self) -> bool {
        match self {
            Self::Binding(binding) => binding.applies(),
            Self::Access(access) => access.allowed(),
            Self::Selection(selection) => selection.allowed(),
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

    #[test]
    fn a_private_binding_survives_reversal_and_a_single_endpoint_replacement() {
        for granted in [true, false] {
            for (original, reversed, retained, expected) in [
                (true, false, true, true),
                (false, true, true, true),
                (false, false, true, !granted),
                (false, false, false, false),
            ] {
                assert_eq!(
                    allowed(
                        json!({"binding":{"granted":granted,"original":original,"reversed":reversed,"retained":retained}})
                    ),
                    expected
                );
            }
        }
    }

    fn selection() -> Value {
        let end = json!({"id":"st:a","saved":false,"attested":true});
        json!({"selection":{"evidence":"catalogue","from":end,"to":end,"via":[end],"intent":"select"}})
    }

    #[test]
    fn selection_requires_unsaved_attestation_for_every_endpoint() {
        for kind in ["catalogue", "directory", "station"] {
            let mut q = selection();
            q["selection"]["evidence"] = json!(kind);
            let paths = ["/selection/from", "/selection/to", "/selection/via/0"];
            if kind == "directory" {
                for path in paths {
                    q.pointer_mut(path).unwrap()["id"] = json!("");
                }
            }
            assert!(allowed(q.clone()));
            for path in paths {
                for (key, value) in [("attested", false), ("saved", true)] {
                    let mut denied = q.clone();
                    denied.pointer_mut(path).unwrap()[key] = json!(value);
                    assert!(!allowed(denied));
                }
            }
            q["selection"]["prior"] = json!(false);
            assert!(!allowed(q));
        }
        let mut q = selection();
        for (id, ok) in
            [("sports:area:7", true), ("sports:area:point:7", false), ("pl:7", true), ("pl:", false), ("addr:7", false)]
        {
            q["selection"]["from"]["id"] = json!(id);
            assert_eq!(allowed(q.clone()), ok);
        }
        q["selection"]["from"]["id"] = json!("pl:7");
        q["selection"]["via"][0]["id"] = json!("pl:7");
        assert!(!allowed(q));
    }

    #[test]
    fn only_current_public_selections_can_follow_and_retries_cannot_escalate() {
        let access = json!({"publicPlan":true,"current":true,"held":false});
        let follow = json!({"access":access,"active":true,"matches":true,"listed":true});
        let mut q = selection();
        q["selection"]["intent"] = json!({"follow":follow});
        assert!(allowed(q.clone()));
        for path in ["/active", "/matches", "/listed", "/access/current", "/access/publicPlan", "/access/held"] {
            let mut bad = follow.clone();
            *bad.pointer_mut(path).unwrap() = json!(path == "/access/held");
            q["selection"]["intent"] = json!({"follow":bad});
            assert!(!allowed(q.clone()));
        }
        for (intent, ok) in [
            (json!({"resume":{"granted":false}}), false),
            (json!({"query":{"onboard":false,"retry":true,"granted":false}}), false),
            (json!({"query":{"onboard":true,"retry":false,"granted":true}}), false),
            (json!({"sports":{"matches":true,"direct":false,"granted":true}}), false),
            (json!({"journey":{"access":access,"listed":true}}), true),
        ] {
            q["selection"]["intent"] = intent;
            assert_eq!(allowed(q.clone()), ok);
        }
    }
}
