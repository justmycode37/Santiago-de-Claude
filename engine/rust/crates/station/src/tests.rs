use crate::detail::{level, tight, Fade};
use crate::file::{Head, Index, Plan, Row, ThingKind, HEAD};
use crate::land::{Ground, SIDE};
use crate::mesh::{Carrier, Mesh, Tone, MOUTHS};
use crate::rails::Rails;
use crate::Order;
use glam::{Vec2, Vec3};
use std::sync::OnceLock;

struct File {
    all: Vec<u8>,
    step: f32,
    index: Index,
}
impl File {
    fn open(name: &str) -> Self {
        let folder = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Stations/");
        let all = std::fs::read(format!("{folder}{name}")).unwrap();
        let head = Head::read(&all[..HEAD]).unwrap();
        let tables = head.tables();
        let index = head.index(&all[tables.start as usize..tables.end as usize]).unwrap();
        Self { step: head.step, index, all }
    }
    fn part(&self, r: &Row) -> &[u8] {
        &self.all[r.at.start as usize..r.at.end as usize]
    }
    fn plan(&self, r: &Row) -> Plan {
        Plan::read(self.part(r), self.step).unwrap()
    }
    fn mesh(&self, r: &Row) -> Mesh {
        Mesh::new(&self.plan(r), r.reach, &[])
    }
    fn named(&self, name: &str) -> &Row {
        self.index.rows.iter().find(|r| self.plan(r).name == name).unwrap()
    }
}
fn stations() -> &'static File {
    static FILE: OnceLock<File> = OnceLock::new();
    FILE.get_or_init(|| File::open("stations.bin"))
}

#[test]
fn every_station_can_be_read_and_drawn() {
    let file = stations();
    assert_eq!(file.index.rows.len(), 1921);
    assert!(file.index.own.is_sorted_by(|a, b| a.0 < b.0) && !file.index.own.is_empty());
    let mut most = (0, 0);
    for r in &file.index.rows {
        let p = file.plan(r);
        assert!((45.7..47.9).contains(&r.place[1]) && (5.9..10.6).contains(&r.place[0]), "{}", p.name);
        assert!(p.tracks.iter().all(|t| t.line.len() > 1 && (0.5..2.).contains(&t.gauge)), "{}", p.name);
        assert!(p.platforms.iter().all(|q| q.rings.iter().all(|r| r.len() > 2) && !q.corners.is_empty()), "{}", p.name);
        let m = Mesh::new(&p, r.reach, &[]);
        most = most.max((m.mouths.len(), m.triangles(0)));
        let b = m.bounds;
        assert!(!m.indices.is_empty() && m.indices.iter().all(|i| (*i as usize) < m.vertices.len()), "{}", p.name);
        // (what the table says of its size is right, but for signs, wires and what goes down into the ground)
        let reach = b.low.truncate().abs().max(b.high.truncate().abs()).max_element();
        assert!(reach < r.reach + 12. && b.high.z < r.high + 9. && b.low.z > r.low - 60., "{}: {b:?} of {r:?}", p.name);
        for (level, name) in ["near", "middle", "far"].iter().enumerate() {
            let sum: usize = m.pieces.iter().map(|p| p.spans[level].len()).sum();
            assert_eq!(sum % 3, 0, "{} {name}", p.name);
        }
        assert!(
            m.triangles(2) <= m.triangles(1) && m.triangles(1) <= m.triangles(0) + 4 * p.bodies.len(),
            "{}",
            p.name
        );
    }
    assert!(most.0 < MOUTHS, "{most:?}");
}

/// The sizes the iPhone's own builder made of the same file (apps/ios/docs/world-stations.md), without the letters.
#[test]
fn meshes_are_as_large_as_the_iphones() {
    for (name, megabytes, triangles) in [("Uster", 0.4, 9_938), ("Olten", 1.4, 32_818), ("Zürich HB", 3.2, 74_172)] {
        let m = stations().mesh(stations().named(name));
        let size = (m.vertices.len() * 16 + m.indices.len() * 4) as f32 / 1e6;
        assert!((size / megabytes - 1.).abs() < 0.35, "{name}: {size} MB");
        let near = m.triangles(0) + (m.wells.len() + m.tails.len() + m.glass.len() + m.wires.len() + m.panes.len()) / 3;
        // (never all of it is near)
        assert!(near > triangles * 9 / 10, "{name}: {near}");
    }
}

#[test]
fn a_mesh_goes_to_another_thread_and_back() {
    let r = stations().named("Uster");
    let order = Order { step: stations().step, reach: r.reach, ground: None, carriers: vec![] };
    let there = Mesh::unpack(&Order::make(&order.pack(), stations().part(r)).unwrap()).unwrap();
    let here = stations().mesh(r);
    assert_eq!((&there.vertices, &there.indices, &there.words), (&here.vertices, &here.indices, &here.words));
    assert_eq!((there.panes, there.bounds, there.rails.len()), (here.panes, here.bounds, here.rails.len()));
    assert!(here.words.iter().any(|w| w.text == "A B") && !here.mouths.is_empty());
    assert!(Order::make(&order.pack(), &[1, 2, 3]).is_none() && Mesh::unpack(&[0; 9]).is_none());
}

#[test]
fn damaged_files_are_noticed() {
    assert!(Head::read(b"SST").is_none() && Head::read(&[7; 400]).is_none());
    let head = Head::read(&stations().all[..HEAD]).unwrap();
    assert!(head.index(&stations().all[HEAD..4000]).is_none());
}

/// Those of trams, buses and boats have no heights: they lie on the land there is.
#[test]
fn stops_lie_on_the_land() {
    let file = File::open("stops.bin");
    assert!(file.index.own.is_empty() && file.index.rows.len() > 1000);
    let (mut signs, mut plates) = (0, 0);
    for (i, r) in file.index.rows.iter().enumerate() {
        let mut p = file.plan(r);
        assert!(p.tracks.is_empty());
        signs += p.things.iter().filter(|t| t.kind == ThingKind::Stop).count();
        plates += p.platforms.len();
        let is_flat = |over: f32, z: f32| (z - over).abs() < 0.03;
        assert!(p.platforms.iter().all(|q| q.over < 1. && q.rings.iter().flatten().all(|c| is_flat(q.over, c.z))));
        if i % 50 == 0 {
            // A slope to the east, one metre in ten.
            let metres = Ground::places(r.reach).map(|p| 500. + p.x / 10.).collect();
            p.lay(&Ground { reach: r.reach, metres }, 500.);
            let is_laid = |over: f32, c: &Vec3| (c.z - over - c.x / 10.).abs() < 0.04;
            assert!(p.platforms.iter().all(|q| q.rings.iter().flatten().all(|c| is_laid(q.over, c))));
        }
    }
    assert!(signs > 20_000 && plates > 10_000, "{signs}, {plates}");
}

#[test]
fn the_land_is_known_between_its_points() {
    let ground = Ground { reach: 320., metres: Ground::places(320.).map(|p| p.x + 2. * p.y).collect() };
    assert_eq!(ground.metres.len(), SIDE * SIDE);
    for p in [Vec2::new(0., 0.), Vec2::new(-320., 320.), Vec2::new(33.3, -121.7)] {
        assert!((ground.at(p) - p.x - 2. * p.y).abs() < 0.01, "{p}");
    }
    assert_eq!(ground.at(Vec2::new(900., 0.)), 320.);
}

#[test]
fn the_height_of_a_rail_is_known() {
    let v = Vec3::new;
    let r = Rails::new(vec![
        [v(-100., 0., 1.), v(0., 0., 1.)],
        [v(0., 0., 1.), v(100., 0., 3.)],
        [v(-100., 4., 2.), v(100., 4., 2.)],
    ]);
    let up = |x, y| r.height(Vec2::new(x, y));
    assert_eq!((up(-50., 0.), up(50., 1.), up(50., 3.)), (Some(1.), Some(2.), Some(2.)), "the nearer of two");
    assert!([(0., 2.), (0., 40.), (103., 0.), (9000., 0.)].iter().all(|(x, y)| up(*x, *y).is_none()));
    // A track goes on behind a piece of less than 3 m between two switches.
    for (name, [lon, lat]) in [
        ("Göschenen", [8.588810, 46.662854]),
        ("Thayngen", [8.706563, 47.745572]),
        ("Burgdorf", [7.624882, 47.060621]),
        ("Poschiavo", [10.054427, 46.325723]),
    ] {
        let s = stations().named(name);
        let mercator = |lat: f64| lat.to_radians().tan().asinh();
        let metre = 6_378_137. * s.place[1].to_radians().cos();
        let at = [(lon - s.place[0]).to_radians() * metre, (mercator(lat) - mercator(s.place[1])) * metre];
        let rails = Rails::new(stations().mesh(s).rails);
        assert!(rails.height(Vec2::from(at.map(|v| v as f32))).is_some(), "{name}: there is no rail");
    }
}

/// Both faces of a clock show the time as whoever stands before them reads it: eight past ten, not ten to two.
#[test]
fn a_clock_goes_clockwise_on_both_sides() {
    use crate::file::Thing;
    for (turn, side) in [(0f32, -1.), (0.7, 1.), (3.9, -1.), (3.9, 1.)] {
        let clock = Thing { kind: ThingKind::Clock, at: Vec3::ZERO, turn, text: String::new(), size: 0. };
        let m = Mesh::new(&Plan { things: vec![clock], ..Default::default() }, 100., &[]);
        let front = Vec3::new(turn.cos(), turn.sin(), 0.) * side;
        let right = Vec3::Z.cross(front);
        let ink: Vec<Vec2> = (m.vertices.iter())
            .filter(|v| v.tone == Tone::Ink as u8)
            .map(|v| Vec3::from(v.at.map(f32::from)) * m.step - Vec3::Z * 3.35)
            .filter(|p| p.dot(front) > 0.)
            .map(|p| Vec2::new(p.dot(right), p.z))
            .collect();
        // (a hand begins at the middle, a mark does not)
        let mut hands: Vec<Vec2> = (ink.chunks(4))
            .map(|four| four.iter().filter(|p| p.length() > 0.1).copied().collect::<Vec<_>>())
            .filter(|ends| ends.len() == 2)
            .map(|ends| (ends[0] + ends[1]) / 2.)
            .collect();
        hands.sort_by(|a, b| a.length().total_cmp(&b.length()));
        let degrees: Vec<f32> = hands.iter().map(|v| v.x.atan2(v.y).to_degrees().rem_euclid(360.)).collect();
        assert!(degrees.len() == 2 && (degrees[0] - 304.).abs() < 8. && (degrees[1] - 48.).abs() < 8., "{degrees:?}");
    }
}

/// On a landmark's bridge that has its rails itself the station's own track is a part that goes with the landmark.
#[test]
fn a_track_on_a_landmarks_bridge_is_a_part_of_its_own() {
    let mut found = 0;
    for r in stations().index.rows.iter().step_by(7) {
        let plan = stations().plan(r);
        let Some(t) = plan.tracks.iter().find(|t| t.on_bridge && t.line.len() > 2 && t.fades == [false; 2]) else {
            continue;
        };
        let middle = t.line[t.line.len() / 2].truncate();
        let m = Mesh::new(&plan, r.reach, &[Carrier { key: 7, middle, reach: 9. }]);
        let own: Vec<_> = m.parts.iter().filter(|p| p.key == 7).collect();
        assert!(!own.is_empty(), "{}", plan.name);
        for k in own.iter().flat_map(|p| p.spans[0].clone()) {
            let v = m.vertices[m.indices[k as usize] as usize];
            let far = (Vec3::from(v.at.map(f32::from)) * m.step).truncate().distance(middle);
            assert!(far < 9. + 5., "{}: {far} m", plan.name);
        }
        found += 1;
    }
    assert!(found > 5, "{found}");
}

#[test]
fn a_station_has_less_from_afar() {
    assert_eq!(level(100., 1., 1., None), Some(0));
    assert_eq!((level(350., 1., 1., Some(0)), level(350., 1., 1., None)), (Some(0), Some(1)));
    assert_eq!((level(2000., 1., 1., None), level(9000., 1., 1., Some(2))), (Some(2), None));
    let many = [(100., [400_000, 60_000, 4_000]), (600., [400_000, 60_000, 4_000])];
    let t = tight(&many, 1., 120_000, 1.);
    assert!(t < 1. && tight(&many[1..], 1., 120_000, t) > t);
    let mut fade = Fade::at(None);
    fade.go(Some(2), 1.);
    fade.go(Some(1), 1.1);
    assert!(fade.level == Some(2) && fade.is_moving(1.1) && fade.share(1.125) == 0.5);
    fade.go(Some(1), 1.3);
    assert_eq!((fade.level, fade.before), (Some(1), Some(2)));
}
