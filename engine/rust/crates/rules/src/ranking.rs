//! Search on the device. Only indices come back, so a row keeps its actions, translation and details.
use serde::{Deserialize, Serialize};
use unicode_normalization::{char::is_combining_mark, UnicodeNormalization};

#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Question {
    text: String,
    hits: Vec<Row>,
    saved: Vec<Row>,
    recent: Vec<Row>,
    category: bool,
    house: Option<String>,
    stops: bool,
    exact_station: bool,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Row {
    title: String,
    id: Option<String>,
    ll: Option<[f64; 2]>, // longitude, latitude
    kind: String,
    alias: String,
    role: String,
    score: f64,            // history weight at the time of the question
    km: Option<f64>,       // from GPS, absent when off
    distance: Option<f64>, // category distance in metres, from the search origin
    prominence: Option<f64>,
    unnamed: bool,
    place: bool,
    source: Source,
}

#[derive(Default, Deserialize, PartialEq, Eq, Clone, Copy)]
#[serde(rename_all = "lowercase")]
enum Source {
    #[default]
    Engine,
    Kind,
    Online,
    Name,
    Swiss,
}

#[derive(Serialize, Default)]
pub struct Order {
    hits: Vec<usize>,
    saved: Vec<usize>,
    recent: Vec<usize>,
}

fn fold(s: &str) -> String {
    s.to_lowercase()
        .nfd()
        .filter(|&c| !is_combining_mark(c))
        .collect::<String>()
        .replace('ß', "ss")
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

fn words(s: &str) -> impl Iterator<Item = &str> {
    s.split(|c: char| !c.is_alphanumeric()).filter(|w| !w.is_empty())
}

impl Row {
    fn matches(&self, query: &[&str]) -> bool {
        let roles = match self.role.as_str() {
            "home" => "home zuhause zu hause daheim heim maison chez moi domicile casa",
            "work" => "work arbeit buro geschaft office travail bureau lavoro ufficio",
            _ => "",
        };
        let text = format!("{} {} {roles}", self.title, self.alias);
        query.iter().all(|q| words(&text).any(|w| w.starts_with(q)))
    }

    fn same(&self, other: &Self) -> bool {
        if let (Some(a), Some(b)) = (&self.id, &other.id) {
            // A bundled place and its public record have different namespaces. IDs within one source win.
            if !a.is_empty() && !b.is_empty() {
                if a == b {
                    return true;
                }
                let namespace = |id: &str| id.starts_with("pl:") || id.starts_with("swisstopo:");
                if a.split(':').next() == b.split(':').next() || !(namespace(a) || namespace(b)) {
                    return false;
                }
            }
        }
        let (Some([x, y]), Some([u, v])) = (self.ll, other.ll) else { return false };
        let radius = if self.kind == "address" || other.kind == "address" { 30. } else { 150. };
        let dx = (x - u) * ((y + v) * 0.5).to_radians().cos();
        let distance = dx.hypot(y - v) * 111195.;
        if self.kind == "toilet" || other.kind == "toilet" {
            return self.kind == other.kind && distance < 5.;
        }
        distance < radius
            && (self.title == other.title
                || (!self.alias.is_empty() && self.alias == other.title)
                || (!other.alias.is_empty() && other.alias == self.title))
    }

    fn near(&self) -> f64 {
        let fame = (self.prominence.unwrap_or_default() - 50.).max(0.);
        (self.distance.unwrap_or(f64::INFINITY) + if self.unnamed { 250. } else { 0. }) * (-fame / 15.).exp2()
    }
}

fn pull(km: f64) -> f64 {
    1.5 * (km.clamp(0., 200.).ln_1p() / 200_f64.ln_1p())
}

impl Question {
    pub fn rank(mut self) -> Order {
        let typed = fold(&self.text);
        let query: Vec<_> = words(&typed).collect();
        for row in self.hits.iter_mut().chain(&mut self.saved).chain(&mut self.recent) {
            row.title = fold(&row.title);
            row.alias = fold(&row.alias);
        }
        let mut order = Order { hits: self.public(&typed, &query), ..Order::default() };
        if query.is_empty() {
            return order;
        }
        let mut shown: Vec<_> = self.hits.iter().collect();
        for (rows, chosen) in [(&self.saved, &mut order.saved), (&self.recent, &mut order.recent)] {
            let mut candidates: Vec<_> = rows.iter().enumerate().filter(|(_, r)| r.matches(&query)).collect();
            candidates
                .sort_by(|(_, a), (_, b)| (a.role == "fav").cmp(&(b.role == "fav")).then(b.score.total_cmp(&a.score)));
            for (i, row) in candidates {
                if !shown.iter().any(|r| r.same(row)) {
                    chosen.push(i);
                    shown.push(row);
                    if chosen.len() == 2 {
                        break;
                    }
                }
            }
        }
        order
    }

    fn public(&self, typed: &str, query: &[&str]) -> Vec<usize> {
        use Source::*;
        let rows = &self.hits;
        let mut hits = Vec::<usize>::new();
        // Engine records lead. Among fallback sources prefer the map's own places, then online, then swisstopo.
        for source in [Engine, Kind, Name, Online, Swiss] {
            for (i, r) in rows.iter().enumerate().filter(|(_, r)| r.source == source) {
                // A park can be a landscape label in the engine but an actionable place on the map.
                // Keep the place in a category search, without hiding a nearby stop of the same name.
                if self.category
                    && source == Engine
                    && !r.place
                    && r.id.as_deref().is_some_and(|id| id.starts_with("poi:"))
                    && rows.iter().any(|p| p.place && matches!(p.source, Kind | Name) && r.same(p))
                {
                    continue;
                }
                if !hits.iter().any(|&j| {
                    rows[j].source != source && rows[j].same(r) && (!self.category || rows[j].place == r.place)
                }) {
                    hits.push(i);
                }
            }
        }
        if self.category {
            hits.sort_by(|&a, &b| {
                rows[b].place.cmp(&rows[a].place).then_with(|| {
                    if rows[a].place {
                        rows[a].near().total_cmp(&rows[b].near())
                    } else {
                        std::cmp::Ordering::Equal
                    }
                })
            });
            return hits;
        }
        let kept = || hits.iter().map(|&i| &rows[i]);
        let swiss = kept().find(|r| r.source == Swiss);
        let by_distance =
            kept().any(|r| r.source == Name) && kept().filter(|r| r.source == Online).all(|r| r.distance.is_some());
        // Map names win duplicates. With no comparable distances show the online list before those names.
        let key = |r: &Row| match r.source {
            Engine | Kind => (0, 0., false),
            Online | Name => (1, if by_distance { r.distance.unwrap_or_default() } else { 0. }, r.source == Name),
            Swiss => (2, 0., false),
        };
        hits.sort_by(|&a, &b| key(&rows[a]).partial_cmp(&key(&rows[b])).unwrap());
        if let Some(swiss) = swiss {
            let fit = |r: &Row| {
                query
                    .iter()
                    .filter(|&&w| words(&r.title).any(|t| t.starts_with(w) || (t.len() >= 3 && w.starts_with(t))))
                    .count()
            };
            let places = hits.iter().map(|&i| &rows[i]).find(|r| matches!(r.source, Online | Name)).map_or(0, fit);
            let swiss_first = typed.contains(|c: char| c.is_ascii_digit())
                || places == 0
                || fit(swiss) > places
                || (fit(swiss) == places && swiss.title == typed);
            if swiss_first {
                hits.sort_by_key(|&i| !matches!(rows[i].source, Engine | Swiss));
            }
        }
        // Distance can exchange neighbours. Protect an exact match unless a namesake is ten times nearer.
        let nearest = rows
            .iter()
            .filter(|r| r.title == typed || r.title.rsplit(", ").next() == Some(typed))
            .filter_map(|r| r.km)
            .fold(f64::INFINITY, f64::min);
        let mut scored: Vec<_> = hits
            .into_iter()
            .enumerate()
            .map(|(index, i)| {
                let r = &rows[i];
                let km = r.km.unwrap_or_default();
                let exact = !typed.is_empty() && r.title == typed && !(km > 30. && nearest < km / 10.);
                let mut score = index as f64 + if exact { 0. } else { pull(km) };
                if self.exact_station && exact && r.kind == "station" {
                    score -= 100.;
                }
                if self.stops && r.kind == "station" {
                    score -= 50.;
                }
                if let Some(n) = &self.house {
                    if r.kind == "address" && r.title.ends_with(&format!(" {}", fold(n))) {
                        score -= 40.;
                    }
                }
                (i, score)
            })
            .collect();
        scored.sort_by(|a, b| a.1.total_cmp(&b.1));
        scored.into_iter().map(|(i, _)| i).collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};

    fn rank(question: Value) -> Value {
        let answer: Value = serde_json::from_str(&crate::answer(&json!({"ranking":question}).to_string())).unwrap();
        answer["is"].clone()
    }

    #[test]
    fn offline_titles_roles_and_scores() {
        let saved = json!([{"title":"Feld","alias":"Zürich HB"},{"title":"Zürich","role":"home"},{"title":"Zürich HB Nord","role":"fav"}]);
        let recent = json!([{"title":"Zürich HB West","score":1},{"title":"ZURICH HB Süd","score":8},{"title":"Zürich HB Südplatz","score":3}]);
        let ask = |text: &str| rank(json!({"text":text,"saved":saved,"recent":recent}));
        assert_eq!(ask("hb zur"), json!({"hits":[],"saved":[0,2],"recent":[1,2]}));
        assert_eq!(ask("zuh")["saved"], json!([1]));
        assert_eq!(ask("...")["saved"], json!([]));
        assert_eq!(rank(json!({"text":"büro","saved":[{"role":"work","title":"A"}]}))["saved"], json!([0]));
        assert_eq!(rank(json!({"text":"東京 strass","recent":[{"title":"Straße 東京"}]}))["recent"], json!([0]));
    }

    #[test]
    fn public_before_saved_before_recent() {
        let bern = json!({"kind":"station","id":"st:1","title":"Bern","ll":[7.44,46.95]});
        let street = json!({"title":"Bernstrasse","ll":[7.44,46.95],"kind":"address"});
        let answer = rank(json!({"text":"bern","hits":[bern],
            "saved":[bern,street,{"title":"Bern","kind":"station","id":"st:2","ll":[7.44,46.95]}],
            "recent":[street,bern,{"title":"Bernstrasse","ll":[7.44,46.9505],"kind":"address"},
                      {"title":"Bérn","ll":[7.44,46.951]}]}));
        assert_eq!(answer, json!({"hits":[0],"saved":[1,2],"recent":[2]}));
    }

    #[test]
    fn facilities_and_different_sources() {
        let hit = json!({"id":"poi:1","title":"Toilets","kind":"toilet","ll":[8.,47.]});
        let saved = json!([{"id":"pl:1","title":"Public toilet","kind":"toilet","ll":[8.,47.00001]},
            {"id":"pl:2","title":"Public toilet","kind":"toilet","ll":[8.,47.0001]}]);
        assert_eq!(rank(json!({"text":"public","hits":[hit],"saved":saved}))["saved"], json!([1]));
    }

    #[test]
    fn only_a_neighbour_and_not_an_exact_match() {
        assert_eq!(pull(0.), 0.);
        assert!(pull(1.) < 0.25 && pull(10.) > pull(1.) && pull(10.) < 0.75 && pull(25.) < 1.);
        assert_eq!(pull(500.), 1.5);
        let order = |text: &str, hits: Value| rank(json!({"text":text,"hits":hits}))["hits"].clone();
        assert_eq!(order("coop", json!([{"km":100},{"km":0.5},{"km":150},{"km":1}])), json!([1, 0, 3, 2]));
        assert_eq!(order("x", json!([{"km":150},{"km":100},{"km":1}])), json!([0, 2, 1]));
        assert_eq!(order("zurich", json!([{"title":"Zürich","km":200},{"title":"Zürich HB","km":0.1}])), json!([0, 1]));
        assert_eq!(
            order("Bellevue", json!([{"title":"Bellevue","km":200},{"title":"Zürich, Bellevue","km":0.1}])),
            json!([1, 0])
        );
        assert_eq!(order("Bellevue", json!([{"title":"Bellevue"},{"title":"Zürich, Bellevue"}])), json!([0, 1]));
    }

    #[test]
    fn category_keeps_one_playground_and_the_stop_of_the_same_name() {
        let hits = json!([
            {"title":"Playground","id":"poi:1","kind":"nature","ll":[8.541541,47.050454]},
            {"title":"Playground","id":"st:1","kind":"station","ll":[8.541541,47.050454]},
            {"title":"Playground","id":"poi:2","kind":"nature","ll":[8.55,47.05]},
            {"title":"Playground","source":"name","place":true,"ll":[8.541401,47.050137]}
        ]);
        assert_eq!(rank(json!({"category":true,"hits":hits}))["hits"], json!([3, 1, 2]));
    }

    #[test]
    fn category_keeps_engine_record_and_prominence() {
        let hits = json!([{"title":"Aviary","place":true,"distance":1700,"prominence":72},
            {"title":"Zoo","place":true,"distance":2800,"prominence":86,"ll":[8.,47.]},
            {"source":"online","title":"Zoo","place":true,"distance":200,"ll":[8.,47.]},
            {"title":"Zoo","kind":"station","ll":[8.,47.]},
            {"title":"Shop","place":true,"distance":300},{"title":"Kiosk","place":true,"distance":100,"unnamed":true}]);
        assert_eq!(rank(json!({"category":true,"hits":hits}))["hits"], json!([4, 5, 1, 0, 3]));
    }

    #[test]
    fn fallback_names_and_address_intent() {
        let fallback = json!([{"source":"name","title":"Migros Shop","distance":10},
            {"source":"online","title":"Migros"}]);
        assert_eq!(rank(json!({"text":"Migros","hits":fallback}))["hits"], json!([1, 0]));
        let duplicate = json!([{"source":"name","title":"Café","id":"pl:2","ll":[7.,47.]},
            {"title":"Cafe","id":"poi:9","ll":[7.,47.0001]}]);
        assert_eq!(rank(json!({"text":"Cafe","hits":duplicate}))["hits"], json!([1]));
        let hits = json!([{"source":"swiss","title":"Migros Strasse"},{"source":"online","title":"Migros"}]);
        assert_eq!(rank(json!({"text":"Migros","hits":hits}))["hits"], json!([1, 0]));
        assert_eq!(rank(json!({"text":"Migros 12","hits":hits}))["hits"], json!([0, 1]));
        assert_eq!(
            rank(
                json!({"text":"Bern","exact_station":true,"hits":[{"title":"Bern Zoo"},{"title":"Bern","kind":"station"}]})
            )["hits"],
            json!([1, 0])
        );
        assert_eq!(
            rank(
                json!({"house":"12","hits":[{"title":"Kramgasse 1","kind":"address"},{"title":"Kramgasse 12","kind":"address"}]})
            )["hits"],
            json!([1, 0])
        );
    }
}
