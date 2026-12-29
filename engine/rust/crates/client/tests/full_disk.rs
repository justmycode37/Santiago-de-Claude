//! The engine as a phone's library has it: what it unpacks lies in files, with the allocator of the phones. A program of
//! its own, with one test: the limit for files and the places of the allocator are the whole process's.
#![cfg(unix)]
use kante_answer::{file, pb};
use kante_client::{base, ground, Answer, Engine};
use kante_core::{ground::cells, BBox, EdgeKind, FlatStopLink, Footpaths, LatLon, LinkMatch, Timetable, WalkEdge};
use prost::Message;
use std::path::Path;

#[global_allocator]
static STRAIGHT: kante_core::large::Straight = kante_core::large::Straight;

const RELEASE: u64 = 7;
/// Of 11 cm each, so that their arrays are too large for memory.
const WAYS: u32 = 5000;
const SIDE: i32 = 8000;
fn at(n: u32) -> LatLon {
    LatLon { lat: 469_500_000 + 10 * n as i32, lon: 74_400_000 }
}

/// Two stops and one street from one to the other.
fn base() -> Vec<u8> {
    let mut tt = Timetable { start_date: 20_816, n_days: 3, ..Default::default() };
    for (i, pos) in [at(0), at(WAYS)].into_iter().enumerate() {
        tt.stations.push(kante_core::Station {
            gtfs_id: format!("{i}"),
            name: format!("Stop {i}"),
            pos,
            didok: 0,
            stops: vec![i as u32],
            weight: 1,
            modes: 1,
        });
        tt.stops.push(kante_core::Stop {
            gtfs_id: format!("{i}"),
            sloid: String::new(),
            station: i as u32,
            pos,
            label: String::new(),
            sectors: String::new(),
            precision: kante_core::Precision::Edge,
            compass: -1,
            access: kante_core::QuayAccess::Unknown,
            modes: 1,
        });
    }
    tt.stop_pattern_off = vec![0; 3].into();
    let link = FlatStopLink {
        osm_id: 0,
        snap_edge: u32::MAX,
        snap_frac: 0.0,
        snap_pos: at(0),
        snap_dist_m: 0.0,
        side_street: 0,
        side_place: 0,
        side_dist_m: 0.0,
        side_line_bearing: 0,
        matched: LinkMatch::None,
        level: Default::default(),
        osm_type: 0,
        side_side: 0,
        side_ref_kind: 0,
        pad: 0,
    };
    let links = kante_core::LinkData { links: vec![link; 2].into(), ..Default::default() };
    let paths = Footpaths { off: vec![0; 3].into(), ..Default::default() };
    let map = base::Map {
        cells: cells(&BBox { min: at(0), max: at(WAYS) }, SIDE).collect(),
        lifts: Default::default(),
        walk_bbox: BBox { min: at(0), max: at(WAYS) },
        walks_abroad: false,
        trips: 1,
        near: None,
        text: None,
    };
    file::write(RELEASE, |w| {
        file::put(w, &map)?;
        base::put_timetable(w, &tt)?;
        base::put_links(w, &links)?;
        base::put_footpaths(w, &paths)?;
        base::put_shapes(w, &Default::default())
    })
    .unwrap()
}
fn square() -> Vec<u8> {
    let step = |n: u32| u32::from(n > 0);
    let edge = |a: u32| ground::Edge {
        id: step(a),
        edge: WalkEdge {
            a,
            b: a + 1,
            geom_off: 0,
            name: 0,
            flags: 0,
            len_dm: 1,
            kind: EdgeKind::Footway,
            level_a: Default::default(),
            level_b: Default::default(),
            steps: 0,
        },
        way: 1,
        attr: 0,
        kerb: 0,
        mark: 0,
        hours: None,
        slope: None,
        long_dm: None,
        ends: true,
        steps: Vec::new(),
    };
    let tile = ground::Tile {
        nodes: (0..=WAYS).map(|n| ground::Node { id: step(n), pos: at(n), flags: 0, attr: 0, turns: 0 }).collect(),
        edges: (0..WAYS).map(edge).collect(),
        names: vec!["Weg".into()],
        ..Default::default()
    };
    file::write_one(RELEASE, &tile).unwrap()
}
/// From one end of the street to the other. `None`: that is for the server.
fn ask(e: &mut Engine) -> Option<Vec<u8>> {
    let place =
        |p: LatLon| pb::PlaceRef { pos: Some(pb::Coord { lat_e7: p.lat, lon_e7: p.lon }), ..Default::default() };
    let asked = pb::PlanRequest {
        start: Some(pb::plan_request::Start::From(place(at(0)))),
        to: Some(place(at(WAYS))),
        time: Some(1_798_614_000),
        ..Default::default()
    };
    for _ in 0..5 {
        match e.ask("Plan", &asked.encode_to_vec()).unwrap() {
            Answer::Done(m) => {
                let m = pb::PlanResponse { took_ms: 0.0, ..pb::PlanResponse::decode(&m[..]).unwrap() };
                return Some(m.encode_to_vec());
            }
            Answer::Refused(s) => panic!("{s}"),
            Answer::Wants(w) if w == ["server"] => return None,
            Answer::Wants(w) => w.iter().for_each(|w| {
                assert!(w.starts_with("ground/"), "{w}");
                e.add(w, Some(&square())).unwrap();
            }),
        }
    }
    panic!("no answer");
}
/// No file gets longer than this: what is written beyond it fails, as on a full disk.
fn files_have_at_most(bytes: libc::rlim_t) {
    // SAFETY: they are given what they ask for.
    unsafe {
        libc::signal(libc::SIGXFSZ, libc::SIG_IGN);
        let mut now = std::mem::zeroed::<libc::rlimit>();
        assert_eq!(libc::getrlimit(libc::RLIMIT_FSIZE, &mut now), 0);
        now.rlim_cur = bytes.min(now.rlim_max);
        assert_eq!(libc::setrlimit(libc::RLIMIT_FSIZE, &now), 0);
    }
}
/// With threads of its own, as in an app: rayon's would stay with whatever they were started for.
struct Own(Engine, rayon::ThreadPool);
impl Own {
    fn ask(&mut self) -> Option<Vec<u8>> {
        self.1.install(|| ask(&mut self.0))
    }
}
fn open(folder: &Path, data: Option<&[u8]>) -> Option<Own> {
    let pool = rayon::ThreadPoolBuilder::new().num_threads(2).build().unwrap();
    let e = pool.install(|| Engine::in_folder(folder, RELEASE, data)).unwrap()?;
    Some(Own(e, pool))
}

#[test]
fn an_engine_leaves_nothing_and_does_without_a_disk() {
    let folder = std::env::temp_dir().join(format!("kante-full-{}", std::process::id()));
    std::fs::create_dir_all(&folder).unwrap();
    let (base, taken) = (base(), kante_core::large::places);
    assert!(open(&folder, None).is_none());
    let mut e = open(&folder, Some(&base)).unwrap();
    assert_eq!(taken(), 1);
    let whole = e.ask().unwrap();
    let said = pb::PlanResponse::decode(&whole[..]).unwrap();
    assert!(matches!(&said.walk_only.unwrap().legs[0].kind, Some(pb::leg::Kind::Walk(w)) if !w.approximate));
    drop(e);
    assert_eq!(taken(), 0);

    // From a file that this process has not seen yet: what is noted of it does not hold the place.
    for n in ["1", "2", "3"] {
        let new = folder.join(n);
        std::fs::create_dir_all(&new).unwrap();
        for f in ["base.kept", "base.sum"] {
            std::fs::copy(folder.join(f), new.join(f)).unwrap();
        }
        let e = open(&new, None).unwrap();
        assert_eq!(taken(), 1);
        drop(e);
        assert_eq!(taken(), 0);
    }

    // The disk is full from now on: a long question is for the server, whatever of it was in files already.
    let mut e = open(&folder, None).unwrap();
    e.0.ways_in_memory = WAYS as usize - 1;
    files_have_at_most(100_000);
    assert_eq!(e.ask(), None);
    assert_eq!(e.ask(), None);
    drop(e);
    // Opened like that it takes memory, and says the same.
    let mut e = open(&folder, None).unwrap();
    assert_eq!(taken(), 0);
    assert!(e.ask().unwrap() == whole);
    drop(e);
    let mut e = open(&folder, None).unwrap();
    e.0.ways_in_memory = WAYS as usize - 1;
    assert_eq!(e.ask(), None);
    drop(e);
    // Nothing is left of one that could not be unpacked, and on a computer it is in memory.
    let other = folder.join("other");
    std::fs::create_dir_all(&other).unwrap();
    files_have_at_most(100);
    assert!(open(&other, Some(&base)).unwrap().ask().unwrap() == whole);
    assert_eq!(std::fs::read_dir(&other).unwrap().count(), 0);

    // With room again all is as before.
    files_have_at_most(libc::RLIM_INFINITY);
    let mut e = open(&folder, None).unwrap();
    e.0.ways_in_memory = WAYS as usize - 1;
    assert!(taken() == 1 && e.ask().unwrap() == whole);
    drop(e);
    assert_eq!(taken(), 0);
    std::fs::remove_dir_all(folder).unwrap();
}
