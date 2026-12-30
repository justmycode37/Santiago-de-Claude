//! Search on the device. Only indices come back, so a row keeps its actions, translation and details.
use crate::search_intent::{self, fold, words};
use serde::{Deserialize, Serialize};

#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Question {
    text: String,
    hits: Vec<Row>,
    here: Option<[f64; 2]>,
    view: Option<[f64; 4]>,
    saved: Vec<Row>,
    recent: Vec<Row>,
    category: bool,
    house: Option<String>,
    stops: bool,
    exact_station: bool,
    distinct: bool,
    category_label: Option<String>,
    toilet_spots: Vec<[f64; 2]>,
    best: Option<String>,
    list: Option<List>,
    limit: Option<usize>,
}

#[derive(Deserialize, Clone, Copy)]
#[serde(rename_all = "lowercase")]
enum List {
    Dedupe,
    Nearest,
    Open,
}

#[derive(Default, Deserialize)]
#[serde(default)]
struct Row {
    title: String,
    detail: String,
    building: bool,
    open: Option<bool>,
    id: Option<String>,
    ll: Option<[f64; 2]>, // longitude, latitude
    kind: String,
    alias: String,
    role: String,
    score: f64, // history weight at the time of the question
    #[serde(skip)]
    km: Option<f64>, // computed once from the search origin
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
}

#[derive(Serialize, Default)]
pub struct Order {
    hits: Vec<usize>,
    saved: Vec<usize>,
    recent: Vec<usize>,
    #[serde(skip_serializing_if = "Option::is_none")]
    category_label: Option<String>,
}

fn metres([x, y]: [f64; 2], [u, v]: [f64; 2]) -> f64 {
    crate::geo::dist_m([y, x].into(), [v, u].into())
}

impl Row {
    fn settlement(&self) -> bool {
        matches!(
            self.detail.split(" · ").next().unwrap_or_default(),
            "City"
                | "Town"
                | "Village"
                | "Hamlet"
                | "Suburb"
                | "Quarter"
                | "Neighbourhood"
                | "Locality"
                | "Isolated dwelling"
        )
    }

    fn best(&self, key: &str, view: Option<[f64; 4]>) -> f64 {
        let outside = self.ll.zip(view).is_some_and(|(p, bounds)| !search_intent::inside(p, bounds));
        let office = key == "offices"
            && ["migra", "einwohner", "integration", "population"].iter().any(|w| self.title.contains(w));
        self.score - self.km.unwrap_or_default() * 0.6 - if outside { 3. } else { 0. } + if office { 4. } else { 0. }
    }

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
        let distance = metres([x, y], [u, v]);
        if self.kind == "toilet" || other.kind == "toilet" {
            return self.kind == other.kind && distance < 5.;
        }
        distance < radius
            && (self.title == other.title
                || (!self.alias.is_empty() && self.alias == other.title)
                || (!other.alias.is_empty() && other.alias == self.title))
    }

    // Offline stop identifiers may use a UIC number where the timetable uses a SLOID.
    fn same_result(&self, other: &Self) -> bool {
        if self.kind == "station"
            && other.kind == "station"
            && self.title == other.title
            && self.ll.zip(other.ll).is_some_and(|(a, b)| metres(a, b) < 150.)
        {
            return true;
        }
        self.same(other)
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
        for row in &mut self.hits {
            row.km = self.here.zip(row.ll).map(|(here, ll)| search_intent::km(here, ll));
            if self.list.is_some() || self.best.is_some() {
                if let Some(km) = row.km {
                    row.distance = Some(km * 1000.);
                }
            }
        }
        if let Some(list) = self.list {
            return Order { hits: self.list(list, self.limit), ..Order::default() };
        }
        if let Some(key) = &self.best {
            // Preserve nearby named places even if the closest results are all unnamed.
            let mut hits = self.list(List::Nearest, Some(30));
            let score = |i: usize| self.hits[i].best(key, self.view);
            hits.sort_by(|&a, &b| score(b).total_cmp(&score(a)));
            hits.truncate(self.limit.unwrap_or(15));
            return Order { hits, ..Order::default() };
        }
        // A typed prefix may be a whole name. Keep the category only for a whole category word.
        if self.category_label.is_some() {
            let q = fold(&search_intent::parse(&self.text).asks[0]);
            if self.hits.iter().find(|r| r.source == Source::Engine).is_some_and(|r| r.title == q)
                && search_intent::category(&self.text, true).is_none()
            {
                self.category_label = None;
            }
            self.category |= self.category_label.is_some();
        }
        let mut order =
            Order { hits: self.public(&typed), category_label: self.category_label.take(), ..Order::default() };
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

    fn list(&self, mode: List, limit: Option<usize>) -> Vec<usize> {
        let rows = &self.hits;
        let mut hits: Vec<_> = (0..rows.len()).collect();
        match mode {
            List::Open => {
                hits.retain(|&i| rows[i].open != Some(false));
                hits.sort_by_key(|&i| rows[i].open.is_none());
            }
            List::Nearest => {
                hits.sort_by(|&i, &j| rows[i].near().total_cmp(&rows[j].near()));
                // The nearest n and the nearest n with names, with their original order in each group.
                if let Some(n) = limit {
                    let mut pool = hits.iter().copied().take(n).collect::<Vec<_>>();
                    for i in hits.into_iter().filter(|&i| !rows[i].unnamed).take(n) {
                        if !pool.iter().any(|&j| j == i || (rows[i].id.is_some() && rows[i].id == rows[j].id)) {
                            pool.push(i);
                        }
                    }
                    return pool;
                }
            }
            List::Dedupe => {
                let mut kept: Vec<usize> = Vec::new();
                for i in hits {
                    let row = &rows[i];
                    if let Some(at) = kept.iter().position(|&j| {
                        rows[j].title == row.title && row.ll.zip(rows[j].ll).is_some_and(|(a, b)| metres(a, b) < 80.)
                    }) {
                        if rows[kept[at]].building && !row.building {
                            kept[at] = i;
                        }
                    } else {
                        kept.push(i);
                    }
                }
                return kept;
            }
        }
        hits
    }

    fn public(&self, typed: &str) -> Vec<usize> {
        use Source::*;
        let rows = &self.hits;
        let mut hits = Vec::<usize>::new();
        // Map names win duplicates over category lookups.
        for source in [Engine, Kind, Name, Online] {
            for (i, r) in rows.iter().enumerate().filter(|(_, r)| r.source == source) {
                if source == Online && r.ll.is_some_and(|p| self.toilet_spots.iter().any(|&spot| metres(p, spot) < 50.))
                {
                    continue;
                }
                if r.settlement() && hits.iter().any(|&j| rows[j].title == r.title && rows[j].detail == r.detail) {
                    continue;
                }
                if self.distinct && hits.iter().any(|&j| rows[j].same_result(r)) {
                    continue;
                }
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
        let by_distance =
            kept().any(|r| r.source == Name) && kept().filter(|r| r.source == Online).all(|r| r.distance.is_some());
        // Map names win duplicates. With no comparable distances show the online list before those names.
        let key = |r: &Row| match r.source {
            Engine | Kind => (0, 0., false),
            Online | Name => (1, if by_distance { r.distance.unwrap_or_default() } else { 0. }, r.source == Name),
        };
        hits.sort_by(|&a, &b| key(&rows[a]).partial_cmp(&key(&rows[b])).unwrap());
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
    fn category_pools_do_not_drop_named_places_or_prefer_the_building() {
        let rows = json!([{"title":"Café","building":true,"ll":[8.,47.]},{"title":"Cafe","ll":[8.,47.0001]},{"title":"Cafe","ll":[8.,47.001]}]);
        assert_eq!(rank(json!({"list":"dedupe","hits":rows}))["hits"], json!([1, 2]));
        let rows = json!([{"distance":600,"open":true},{"distance":80,"unnamed":true},{"distance":10,"unnamed":true,"open":false}]);
        assert_eq!(rank(json!({"list":"nearest","limit":1,"hits":rows}))["hits"], json!([2, 0]));
        assert_eq!(rank(json!({"list":"open","hits":rows}))["hits"], json!([0, 1]));
        assert!(serde_json::from_value::<Question>(json!({"list":"photon","hits":rows})).is_err());
        let hits = json!([{"title":"Engelberg","detail":"Village · 6390"},{"title":"Engelberg","detail":"Village · 6390"},{"title":"Engelberg","kind":"station"}]);
        assert_eq!(rank(json!({"stops":true,"hits":hits}))["hits"], json!([2, 0]));
    }

    #[test]
    fn discovery_limits_candidates_before_scoring_and_keeps_named_places() {
        let mut hits =
            (0..32).map(|i| json!({"unnamed":true,"ll":[8.,47.+i as f64*0.00001],"score":i})).collect::<Vec<_>>();
        hits.push(json!({"ll":[8.,47.01],"score":40.}));
        let ask = |limit| rank(json!({"here":[8.,47.],"best":"parks","limit":limit,"hits":hits}))["hits"].clone();
        assert_eq!(ask(Some(3)), json!([32, 29, 28]));
        assert_eq!(ask(None).as_array().unwrap().len(), 15);
    }

    #[test]
    fn combine_category_intent_and_local_toilets() {
        let hits = json!([{"title":"Restau"},{"source":"online","place":true,"ll":[8.,47.]}]);
        let out = rank(json!({"text":"Restau","category_label":"Restaurants","hits":hits}));
        assert!(out["category_label"].is_null());
        assert_eq!(out["hits"], json!([0, 1]));
        let out = rank(json!({"text":"restaurant","category_label":"Restaurants","hits":hits}));
        assert_eq!(out["category_label"], "Restaurants");
        assert_eq!(out["hits"], json!([1, 0]));
        assert_eq!(rank(json!({"toilet_spots":[[8.,47.0002]],"hits":hits}))["hits"], json!([0]));
        let hits = json!([{"title":"Town hall","score":2.,"ll":[8.,47.]},{"title":"Integration","ll":[8.,47.009]},{"title":"Commune","score":4.,"ll":[8.,46.999]}]);
        assert_eq!(
            rank(json!({"best":"offices","here":[8.,47.],"view":[7.,47.,9.,48.],"hits":hits}))["hits"],
            json!([1, 0, 2])
        );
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
        let order = |text: &str, hits: Value| rank(json!({"text":text,"here":[8.,47.],"hits":hits}))["hits"].clone();
        assert_eq!(
            order("coop", json!([{"ll":[8.,48.]},{"ll":[8.,47.005]},{"ll":[8.,48.5]},{"ll":[8.,47.01]}])),
            json!([1, 0, 3, 2])
        );
        assert_eq!(order("x", json!([{"ll":[8.,48.5]},{"ll":[8.,48.]},{"ll":[8.,47.01]}])), json!([0, 2, 1]));
        assert_eq!(
            order("zurich", json!([{"title":"Zürich","ll":[8.,49.]},{"title":"Zürich HB","ll":[8.,47.001]}])),
            json!([0, 1])
        );
        assert_eq!(
            order(
                "Bellevue",
                json!([{"title":"Bellevue","ll":[8.,49.]},{"title":"Zürich, Bellevue","ll":[8.,47.001]}])
            ),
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
