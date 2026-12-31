//! A station as the viewer needs it, read once from the records of an open station (`ways.load`).
//! Hosts name it by its handle, so none of them picks or converts what is drawn.
use super::{
    world::{
        props::{Prop, Sector},
        Place, Roof, Solid, World,
    },
    *,
};
use std::sync::{Arc, Mutex};

/// What hides something from somebody on a floor, by the height of the floor. Tags as in [`World::obstacles`].
pub(super) type Sight = Vec<(f64, Vec<(Segment, i32)>)>;

#[derive(Default)]
pub(crate) struct Station {
    pub(super) solid: Solid,
    pub(super) nodes: Vec<Node>,
    pub(super) links: Vec<[usize; 2]>,
    /// The areas of the platforms: a level, then the outline and its holes.
    pub(super) platforms: Vec<(f64, Vec<Line>)>,
    pub(super) roofs: Vec<Roof>,
    pub(super) pois: Vec<Place>,
    pub(super) props: Vec<Prop>,
    pub(super) sectors: Vec<Sector>,
    /// A plan without a surveyed model.
    pub(super) layout: bool,
    /// For the ways somebody looked round on last. A way opens the walls and rooms it goes through.
    sight: Mutex<Vec<(Vec<way::Row>, Arc<Sight>)>>,
}

/// An open station, by its number.
#[derive(Deserialize, Default, Clone)]
#[serde(try_from = "u64")]
pub(crate) struct Handle(Arc<Station>);
impl TryFrom<u64> for Handle {
    type Error = String;
    fn try_from(id: u64) -> Result<Self, String> {
        crate::ways::get(id).ok_or("unknown station")?.drawn().map(Self)
    }
}
impl Handle {
    /// The walls of every floor with their doorways.
    pub fn walls(self) -> Vec<(f64, Vec<Segment>)> {
        World::of(self).walls()
    }
    /// What stands between the eye and a name on the floor at a height, and the room it belongs to.
    pub(super) fn sight(&self, route: &way::Route) -> Arc<Sight> {
        // (a lock that a panic left behind still holds whole entries)
        let known = || self.sight.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((_, sight)) = known().iter().find(|s| s.0 == route.points) {
            return sight.clone();
        }
        let sight = Arc::new(World::of(self.clone()).sight(route.clone()));
        let mut all = known();
        all.truncate(1);
        all.insert(0, (route.points.clone(), sight.clone()));
        sight
    }
}
impl std::ops::Deref for Handle {
    type Target = Station;
    fn deref(&self) -> &Station {
        &self.0
    }
}

#[derive(Deserialize)]
struct Area {
    kind: String,
    level: f64,
    ring: Line,
    #[serde(default)]
    holes: Vec<Line>,
}
#[derive(Deserialize)]
struct Sign {
    #[serde(rename = "ref")]
    platform: String,
    name: String,
    xy: Option<Point>,
    node: Option<i64>,
}
#[derive(Deserialize)]
struct Span {
    #[serde(rename = "ref")]
    platform: String,
    name: String,
    a: Point,
    b: Point,
}
#[derive(Deserialize)]
struct Edge {
    a: i64,
    b: i64,
    #[serde(default)]
    inferred: bool,
}
#[derive(Deserialize, Default)]
struct Graph {
    nodes: Vec<V>,
    edges: Vec<Edge>,
}
#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct Model {
    areas: Vec<Area>,
    shell_mesh: Vec<Roof>,
    pois: Vec<Place>,
    props: Vec<Prop>,
    sectors: Vec<Sign>,
    sector_spans: Vec<Span>,
    graph: Graph,
    /// Metres over the street by level.
    heights: Vec<Point>,
    layout: Option<Value>,
}
impl Model {
    /// Straight between two levels, and on beyond the last ones.
    fn height(&self, level: f64) -> f64 {
        let n = self.heights.len();
        if n < 2 {
            return self.heights.first().map_or(0., |h| h[1]);
        }
        let i = self.heights.partition_point(|h| h[0] < level).clamp(1, n - 1);
        let ([a, low], [b, high]) = (self.heights[i - 1], self.heights[i]);
        mix(low, high, (level - a) / (b - a))
    }
}

impl Station {
    pub fn new((model, solid): (Value, Option<Value>)) -> Result<Self, String> {
        if !model["heights"].is_array() {
            return Err("station model: no heights".into());
        }
        let model: Model = serde_json::from_value(model).map_err(|e| format!("station model: {e}"))?;
        let mut solid: Solid =
            serde_json::from_value(solid.ok_or("a station without its floors")?).map_err(|e| format!("solid: {e}"))?;
        // Floors and the stops of lifts from the lowest up.
        solid.levels.sort_by(|a, b| a.id.total_cmp(&b.id));
        for c in &mut solid.connectors {
            c.zs.sort_by(f64::total_cmp)
        }
        let nodes: Vec<Node> = model.graph.nodes.iter().map(|&[x, y, l]| [x, y, l, model.height(l)]).collect();
        // The middle of a sector's own stretch of the platform comes before a single sign of it.
        let spans = model.sector_spans.iter().map(|s| Sector {
            platform: s.platform.clone(),
            name: s.name.clone(),
            xy: add(s.a, sub(s.b, s.a), 0.5),
        });
        let signs = model.sectors.iter().filter_map(|s| {
            let xy =
                s.xy.or_else(|| s.node.and_then(|i| nodes.get(usize::try_from(i).ok()?)).map(|&[x, y, ..]| [x, y]))?;
            Some(Sector { platform: s.platform.clone(), name: s.name.clone(), xy })
        });
        Ok(Self {
            sectors: spans.chain(signs).collect(),
            // (an edge to no node leads nowhere)
            links: (model.graph.edges.iter().filter(|e| !e.inferred))
                .filter_map(|e| Some([usize::try_from(e.a).ok()?, usize::try_from(e.b).ok()?]))
                .filter(|l| l.iter().all(|&i| i < nodes.len()))
                .collect(),
            platforms: model
                .areas
                .into_iter()
                .filter(|a| a.kind == "platform")
                .map(|a| (a.level, std::iter::once(a.ring).chain(a.holes).collect()))
                .collect(),
            layout: model.layout.is_some(),
            sight: Mutex::default(),
            roofs: model.shell_mesh,
            pois: model.pois,
            props: model.props,
            solid,
            nodes,
        })
    }
}
