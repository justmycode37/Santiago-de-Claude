use crate::matcher::*;
use crate::net::*;
use kante_core::geo::{LatLon, LocalFrame};
use kante_core::{Mode, Precision};

fn stop(x: f32, y: f32, label: &'static str) -> (LatLon, &'static str) {
    (LocalFrame::swiss().ll((x as f64, y as f64)), label)
}

fn run(net: &Net, mode: Mode, line: &str, stops: &[(LatLon, &'static str)]) -> Matched {
    let p = profile(mode).unwrap();
    let st: Vec<StopIn> = stops.iter().map(|(pos, l)| StopIn { pos: *pos, label: l, precision: Precision::Edge }).collect();
    let rel = pick_relation(net, &p, &norm_ref(line), &st).map(|r| r.0);
    let mut s = Scratch::new(net);
    match_pattern(net, &p, &mut s, &st, rel)
}

/// Largest distance of the path's points from the line y = `y` in `frame`.
fn off_line_in(frame: LocalFrame, m: &Matched, y: f32) -> f32 {
    m.pts.iter().map(|&q| (frame.xy32(q).1 - y).abs()).fold(0.0, f32::max)
}

/// Largest distance of the path's points from the line y = `y` in the Swiss frame.
fn off_line(m: &Matched, y: f32) -> f32 {
    off_line_in(LocalFrame::swiss(), m, y)
}

const BOTH: u8 = F_FWD | F_BWD;

/// Two parallel tracks 4.5 m apart joined by crossovers; the line's relation runs on the lower one. A stop in
/// the middle that is a little nearer the upper track does not move the train there.
#[test]
fn stays_on_its_own_track_when_one_stop_is_nearer_another() {
    let (ox, oy) = (1000.0, 1000.0);
    let pts = vec![
        [ox, oy],
        [ox + 1000.0, oy],
        [ox + 2000.0, oy],
        [ox + 3000.0, oy],
        [ox, oy + 4.5],
        [ox + 1000.0, oy + 4.5],
        [ox + 2000.0, oy + 4.5],
        [ox + 3000.0, oy + 4.5],
    ];
    let ways = vec![
        (RAIL, BOTH, "", vec![0, 1, 2, 3]),
        (RAIL, BOTH, "", vec![4, 5, 6, 7]),
        (RAIL, BOTH, "", vec![1, 6]), // a crossover
        (RAIL, BOTH, "", vec![5, 2]),
    ];
    let net = from_parts(&pts, &ways, &[(RK_TRAIN, "S1", vec![0])]);
    let m = run(&net, Mode::Rail, "S1", &[stop(ox + 100.0, oy - 3.0, ""), stop(ox + 1500.0, oy + 2.6, ""), stop(ox + 2900.0, oy - 3.0, "")]);
    assert_eq!(m.hops, vec![HOP_LINE, HOP_LINE], "{:?} {:?} rel {}", m.pts, m.at, m.relation);
    assert!(off_line(&m, oy) < 0.01, "{:?}", m.pts);
}

/// A train cannot take a switch from one branch into the other: from branch A to branch B it has to go on past
/// the switch and turn back at a stop (there is one on the stem); without that stop there is no way.
#[test]
fn no_kink_through_a_switch() {
    let (ox, oy) = (1000.0, 1000.0);
    // stem from (0,0) to (1000,0); branch A to (2000, 100), branch B to (2000, -100)
    let pts = vec![[ox, oy], [ox + 1000.0, oy], [ox + 2000.0, oy + 100.0], [ox + 2000.0, oy - 100.0]];
    let ways = vec![(RAIL, BOTH, "", vec![0, 1]), (RAIL, BOTH, "", vec![1, 2]), (RAIL, BOTH, "", vec![1, 3])];
    let net = from_parts(&pts, &ways, &[]);
    let a = stop(ox + 1900.0, oy + 95.0, "");
    let b = stop(ox + 1900.0, oy - 95.0, "");
    let m = run(&net, Mode::Rail, "", &[a, b]);
    assert_eq!(m.hops, vec![HOP_STRAIGHT], "no way from branch to branch: a straight line, not a kink");
    let m = run(&net, Mode::Rail, "", &[a, stop(ox + 300.0, oy + 3.0, ""), b]);
    assert_eq!(m.hops, vec![HOP_NET, HOP_NET], "turning back at the stop on the stem");
    let f = LocalFrame::swiss();
    assert!(m.pts.iter().any(|&q| f.xy32(q).0 < ox + 400.0));
}

/// A one-way street pair: the bus drives each street its own way and stays on the one its stops are on.
#[test]
fn buses_keep_to_one_way_streets() {
    let (ox, oy) = (1000.0, 1000.0);
    // eastbound street y = 0, westbound street y = 30, joined at both ends
    let pts = vec![[ox, oy], [ox + 500.0, oy], [ox + 1000.0, oy], [ox, oy + 30.0], [ox + 500.0, oy + 30.0], [ox + 1000.0, oy + 30.0]];
    // one-way as the importer reads `oneway=yes` (against it allowed, at a cost: contraflow lanes are not always mapped)
    let fwd_only = classify([("highway", "secondary"), ("oneway", "yes")].into_iter(), 0).0[0].1;
    assert_eq!(fwd_only, F_FWD | F_BWD | F_BWD_WRONG);
    let ways = vec![
        (SECONDARY, fwd_only, "", vec![0, 1, 2]),
        (SECONDARY, fwd_only, "", vec![5, 4, 3]),
        (SECONDARY, BOTH, "", vec![0, 3]),
        (SECONDARY, BOTH, "", vec![2, 5]),
    ];
    let net = from_parts(&pts, &ways, &[]);
    // eastwards: stops by the lower street (the middle one a little nearer the upper one would not change it)
    let f = LocalFrame::swiss();
    let m = run(&net, Mode::Bus, "", &[stop(ox + 50.0, oy - 5.0, ""), stop(ox + 500.0, oy + 16.0, ""), stop(ox + 950.0, oy - 5.0, "")]);
    assert!(off_line(&m, oy) < 0.05, "eastwards on the eastbound street: {:?}", m.pts);
    // westwards
    let m = run(&net, Mode::Bus, "", &[stop(ox + 950.0, oy + 35.0, ""), stop(ox + 50.0, oy + 35.0, "")]);
    assert!(m.pts.iter().all(|&q| (f.xy32(q).1 - (oy + 30.0)).abs() < 0.05), "westwards on the westbound street: {:?}", m.pts);
    // westwards with its stops by the eastbound street: round by the westbound one, not 900 m against the one-way
    let m = run(&net, Mode::Bus, "", &[stop(ox + 950.0, oy - 5.0, ""), stop(ox + 50.0, oy - 5.0, "")]);
    assert!(m.pts.iter().any(|&q| (f.xy32(q).1 - (oy + 30.0)).abs() < 0.05), "round by the westbound street: {:?}", m.pts);
}

/// In a station with four parallel tracks, the stop's platform number picks the track.
#[test]
fn the_platform_number_picks_the_track() {
    let (ox, oy) = (1000.0, 1000.0);
    let mut pts = Vec::new();
    let mut ways = Vec::new();
    for (k, tr) in ["1", "2", "3", "4"].iter().enumerate() {
        let y = oy + k as f32 * 5.0;
        pts.push([ox, y]);
        pts.push([ox + 2000.0, y]);
        ways.push((RAIL, BOTH, *tr, vec![2 * k, 2 * k + 1]));
    }
    let net = from_parts(&pts, &ways, &[]);
    // the platform between tracks 3 and 4, nearer 4
    let m = run(&net, Mode::Rail, "", &[stop(ox + 500.0, oy + 13.0, "3"), stop(ox + 1500.0, oy + 13.0, "3")]);
    assert!(off_line(&m, oy + 10.0) < 0.01, "on track 3: {:?}", m.pts);
}

/// Two relations with the same line number, one per direction: the pattern takes the one that passes its stops
/// in order.
#[test]
fn the_relation_in_the_pattern_s_direction() {
    let (ox, oy) = (1000.0, 1000.0);
    // a street loop: outbound on y = 0 (one-way east), back on y = 40 (one-way west)
    let pts = vec![[ox, oy], [ox + 400.0, oy], [ox + 800.0, oy], [ox + 800.0, oy + 40.0], [ox + 400.0, oy + 40.0], [ox, oy + 40.0]];
    let ways = vec![
        (TERTIARY, F_FWD, "", vec![0, 1]),
        (TERTIARY, F_FWD, "", vec![1, 2]),
        (TERTIARY, BOTH, "", vec![2, 3]),
        (TERTIARY, F_FWD, "", vec![3, 4]),
        (TERTIARY, F_FWD, "", vec![4, 5]),
        (TERTIARY, BOTH, "", vec![5, 0]),
    ];
    let net = from_parts(&pts, &ways, &[(RK_BUS, "7", vec![0, 1, 2]), (RK_BUS, "7", vec![3, 4, 5])]);
    let p = profile(Mode::Bus).unwrap();
    let st = |x: f32, y: f32| StopIn { pos: LatLon::from_xy(x, y), label: "", precision: Precision::Edge };
    let out = [st(ox + 100.0, oy - 4.0), st(ox + 400.0, oy - 4.0), st(ox + 700.0, oy - 4.0)];
    assert_eq!(pick_relation(&net, &p, "7", &out).map(|r| r.0), Some(0));
    let back = [st(ox + 700.0, oy + 44.0), st(ox + 400.0, oy + 44.0), st(ox + 100.0, oy + 44.0)];
    assert_eq!(pick_relation(&net, &p, "7", &back).map(|r| r.0), Some(1));
    assert_eq!(pick_relation(&net, &p, "8", &back), None, "another line number");
    // a two-stop pattern against a relation drawn once: both stops passed, backwards
    let net1 = from_parts(&pts, &ways, &[(RK_BUS, "9", vec![0, 1, 2])]);
    assert_eq!(pick_relation(&net1, &p, "9", &[st(ox + 700.0, oy - 4.0), st(ox + 100.0, oy - 4.0)]).map(|r| r.1), Some(2));
}

/// A stop far from every way (outside the map) makes only its own hops straight.
#[test]
fn a_stop_off_the_map_only_breaks_its_own_hops() {
    let (ox, oy) = (1000.0, 1000.0);
    let pts = vec![[ox, oy], [ox + 3000.0, oy]];
    let net = from_parts(&pts, &[(RAIL, BOTH, "", vec![0, 1])], &[]);
    let m = run(
        &net,
        Mode::Rail,
        "",
        &[stop(ox + 100.0, oy, ""), stop(ox + 1000.0, oy, ""), stop(ox + 2000.0, oy + 3000.0, ""), stop(ox + 2900.0, oy, ""), stop(ox + 2950.0, oy, "")],
    );
    assert_eq!(m.hops, vec![HOP_NET, HOP_STRAIGHT, HOP_STRAIGHT, HOP_NET]);
    assert_eq!(m.at.len(), 5);
}

#[test]
fn refs_and_tracks_compare_loosely() {
    assert_eq!(norm_ref("IC 1"), norm_ref("ic1"));
    assert_eq!(norm_ref("S 3"), "S3");
    assert_eq!(norm_track("07"), "7");
    assert_eq!(norm_track("3a"), "3A");
    assert_eq!(norm_track("0"), "0");
}

#[test]
fn polyline_encoding() {
    // Google's example: (38.5, -120.2), (40.7, -120.95), (43.252, -126.453)
    let pts = [LatLon::from_deg(38.5, -120.2), LatLon::from_deg(40.7, -120.95), LatLon::from_deg(43.252, -126.453)];
    assert_eq!(crate::encode(pts), "_p~iF~ps|U_ulLnnqC_mqNvxq`@");
}


#[test]
fn hop_lengths_measured_once_match_the_ways() {
    let p = |lat: f64, lon: f64| LatLon::from_deg(lat, lon);
    let mut sh = crate::Shapes {
        pattern_shape: vec![0].into(),
        shape_off: (vec![0, 2]).into(),
        shape_hops: (vec![0, 1]).into(),
        relation: vec![0].into(),
        hop_off: (vec![0, 3, 5]).into(),
        pts: (vec![p(46.94, 7.44), p(46.941, 7.441), p(46.942, 7.441), p(46.942, 7.441), p(46.95, 7.45)]).into(),
        hop_kind: (vec![crate::HOP_NET, crate::HOP_LINE]).into(),
        ..Default::default()
    };
    assert_eq!(sh.piece_len(0, 0, 2), None, "not measured yet");
    sh.compute_derived();
    let way: f32 = sh.piece(0, 0, 2).unwrap().pts.windows(2).map(|w| w[0].dist_m(&w[1])).sum();
    let m = sh.piece_len(0, 0, 2).unwrap();
    assert!((m - way).abs() < 0.01, "{m} vs {way}");
    assert!((sh.piece_len(0, 1, 2).unwrap() - sh.hop(1)[0].dist_m(&sh.hop(1)[1])).abs() < 0.01);
    sh.hop_kind[1] = crate::HOP_STRAIGHT;
    assert_eq!(sh.piece_len(0, 0, 2), None, "a straight hop has no way to measure");
    assert!(sh.piece_len(0, 0, 1).is_some());
}

/// A hop with the same points as one already pooled but found another way is a hop of its own, with its own kind.
#[test]
fn the_hop_pool_keeps_each_kind() {
    let (a, b) = (LatLon::from_deg(46.94, 7.44), LatLon::from_deg(46.95, 7.45));
    let mut out = crate::Shapes { hop_off: vec![0].into(), ..Default::default() };
    let mut ix = Default::default();
    let net = crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_NET);
    let straight = crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_STRAIGHT);
    assert_eq!(crate::pool_hop(&mut out, &mut ix, &[a, b], HOP_NET), net);
    assert_ne!(net, straight);
    assert_eq!((out.hop_kind[net as usize], out.hop_kind[straight as usize]), (HOP_NET, HOP_STRAIGHT));
    assert_eq!(out.hop_off, vec![0, 2, 4]);
}

/// A way drawn with its last point twice still has a heading at that end, so the turn limit holds there.
#[test]
fn a_repeated_end_point_keeps_the_heading() {
    let pts = vec![[1000.0, 1000.0], [1000.0, 1000.0], [1100.0, 1000.0], [1100.0, 1000.0], [1100.0, 1000.0]];
    let net = from_parts(&pts, &[(RAIL, BOTH, "", vec![0, 1, 2, 3, 4])], &[]);
    assert_eq!(net.geom(0).len(), 5, "the repeated points are kept");
    assert_eq!(net.de_heading(0, false), [1.0, 0.0]);
    assert_eq!(net.de_heading(0, true), [1.0, 0.0]);
    assert_eq!(net.de_heading(1, false), [-1.0, 0.0]);
    assert_eq!(net.de_heading(1, true), [-1.0, 0.0]);
}

/// At Flensburg latitude (54.78°N), true east-west distances and snap radii hold without the 19 % Swiss-frame distortion.
#[test]
fn matching_is_metric_at_flensburg_latitude() {
    let f = LocalFrame::at_deg(54.7836, 9.4321);
    let st = |x: f32, y: f32| (f.ll((x as f64, y as f64)), "");
    // A north-south road with a bus stop 65 m east of it (within Bus's 70 m radius in true metres,
    // which the legacy Swiss frame would distort to 77.6 m and reject!).
    let net = from_parts_at(f, &[[0.0, 0.0], [0.0, 1000.0]], &[(SECONDARY, BOTH, "", vec![0, 1])], &[]);
    let m = run(&net, Mode::Bus, "", &[st(65.0, 100.0), st(65.0, 900.0)]);
    assert_eq!(m.hops, vec![HOP_NET], "65 m east of road must snap within 70 m radius at 54.8°N");
    assert!((m.snap_m[0] - 65.0).abs() < 0.2, "true east-west snap distance: {}", m.snap_m[0]);
    // And an east-west edge 1000 m long has true length ~1000 m, not ~1190 m.
    let net_ew = from_parts_at(f, &[[0.0, 0.0], [1000.0, 0.0]], &[(RAIL, BOTH, "", vec![0, 1])], &[]);
    assert!((net_ew.e_len[0] - 1000.0).abs() < 1.0, "east-west edge length: {}", net_ew.e_len[0]);
    assert!(off_line_in(f, &run(&net_ew, Mode::Rail, "", &[st(100.0, 5.0), st(900.0, 5.0)]), 0.0) < 0.05);
}

#[test]
fn shapes_grid_stays_sparse_across_dach_span() {
    // Two tiny edges 1000 km apart (Bern and Flensburg): dense 100 m grid would allocate ~400 MB;
    // sparse tiled grid allocates only 2 tiles (< 2 KB).
    let sparse = from_parts(&[[0.0, 0.0], [100.0, 0.0], [100_000.0, 900_000.0], [100_100.0, 900_000.0]], &[(RAIL, BOTH, "", vec![0, 1]), (RAIL, BOTH, "", vec![2, 3])], &[]);
    assert!(sparse.grid.tiled.tiles() <= 8, "tiles = {}", sparse.grid.tiled.tiles());
    assert!(sparse.grid.tiled.byte_size() < 4096, "bytes = {}", sparse.grid.tiled.byte_size());
}

#[test]
fn shapes_derived_lengths_and_boxes_roundtrip_in_place() {
    let dir = std::env::temp_dir().join(format!("kante-shapes-derived-test-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let p = |lat: f64, lon: f64| LatLon::from_deg(lat, lon);
    let mut sh = crate::Shapes {
        pattern_shape: vec![0].into(),
        shape_off: vec![0, 2].into(),
        shape_hops: vec![0, 1].into(),
        relation: vec![0].into(),
        hop_off: vec![0, 3, 5].into(),
        pts: vec![p(46.94, 7.44), p(46.941, 7.441), p(46.942, 7.441), p(46.942, 7.441), p(46.95, 7.45)].into(),
        hop_kind: vec![crate::HOP_NET, crate::HOP_LINE].into(),
        ..Default::default()
    };
    sh.compute_derived();
    let spath = dir.join("shapes.bin");
    kante_core::io::save(&spath, crate::SHAPES_SCHEMA, &sh).unwrap();
    let loaded: crate::Shapes = kante_core::io::load(&spath, crate::SHAPES_SCHEMA).unwrap();
    assert!(loaded.hop_m.is_mapped() && loaded.hop_bbox.is_mapped() && loaded.pattern_bbox.is_mapped());
    assert_eq!(loaded.piece_len(0, 0, 2), sh.piece_len(0, 0, 2));
    assert_eq!(&loaded.pattern_bbox[..], &sh.pattern_bbox[..]);
    assert_eq!(&loaded.hop_bbox[..], &sh.hop_bbox[..]);
    drop(loaded);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn shapes_net_cache_and_incremental_build_are_byte_identical() {
    let dir = std::env::temp_dir().join(format!("kante-shapes-net-cache-test-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let (ox, oy) = (1000.0, 1000.0);
    let pts = vec![[ox, oy], [ox + 1000.0, oy], [ox + 2000.0, oy], [ox + 3000.0, oy], [ox, oy + 40.0], [ox + 1000.0, oy + 40.0], [ox + 2000.0, oy + 40.0]];
    let net = from_parts(&pts, &[(RAIL, BOTH, "", vec![0, 1, 2, 3]), (SECONDARY, BOTH, "", vec![4, 5, 6])], &[(RK_TRAIN, "S1", vec![0])]);
    let npath = dir.join("shapes-net.bin");
    save(&npath, &net).unwrap();
    let net2 = load_cache(&npath).unwrap();
    assert!(net2.node_pos.is_mapped() && net2.pts.is_mapped() && net2.ea.is_mapped());
    assert_eq!(net2.fp, net.fp);
    let sf = LocalFrame::swiss();
    let q = |x: f64, y: f64| sf.ll((ox as f64 + x, oy as f64 + y));
    // Initial input: two patterns (rail S1 and bus B1).
    let in1 = crate::Input {
        timetable: 111,
        stops: vec![
            (q(100.0, 0.0), "".into(), Precision::Edge, "A".into()),
            (q(2900.0, 0.0), "".into(), Precision::Edge, "B".into()),
            (q(100.0, 40.0), "".into(), Precision::Edge, "C".into()),
            (q(1900.0, 40.0), "".into(), Precision::Edge, "D".into()),
        ],
        group_of: vec![0, 1],
        groups: vec![(Mode::Rail, "S1".into(), vec![0, 1]), (Mode::Bus, "B1".into(), vec![2, 3])],
    };
    let (sh1, st1) = crate::build_with_net(in1, &net2, None, 2).unwrap();
    assert_eq!(st1.reused_shapes, 0);
    // Updated timetable: shift stop indices by inserting a new stop at 0, keep S1's stops identical,
    // change B1's destination stop.
    let mk_in2 = || crate::Input {
        timetable: 222,
        stops: vec![
            (q(500.0, 40.0), "".into(), Precision::Edge, "New".into()),
            (q(100.0, 0.0), "".into(), Precision::Edge, "A".into()),
            (q(2900.0, 0.0), "".into(), Precision::Edge, "B".into()),
            (q(100.0, 40.0), "".into(), Precision::Edge, "C".into()),
            (q(1500.0, 40.0), "".into(), Precision::Edge, "D2".into()),
        ],
        group_of: vec![0, 1],
        groups: vec![(Mode::Rail, "S1".into(), vec![1, 2]), (Mode::Bus, "B1".into(), vec![3, 4])],
    };
    let (inc2, st_inc) = crate::build_with_net(mk_in2(), &net2, Some(&sh1), 2).unwrap();
    let (clean2, st_clean) = crate::build_with_net(mk_in2(), &net2, None, 2).unwrap();
    assert_eq!(st_inc.reused_shapes, 1, "S1 must be reused despite StopIdx shift");
    assert_eq!(st_clean.reused_shapes, 0);
    let pa = dir.join("clean.bin");
    let pb = dir.join("inc.bin");
    kante_core::io::save(&pa, crate::SHAPES_SCHEMA, &clean2).unwrap();
    kante_core::io::save(&pb, crate::SHAPES_SCHEMA, &inc2).unwrap();
    assert_eq!(std::fs::read(&pa).unwrap(), std::fs::read(&pb).unwrap(), "incremental shapes must be byte-for-byte identical to clean build");
    drop(net2);
    let _ = std::fs::remove_dir_all(&dir);
}

#[test]
fn hop_max_pops_scales_for_long_dach_hops() {
    assert_eq!(hop_max_pops(1_000.0), 3_000_000);
    assert_eq!(hop_max_pops(150_000.0), 3_000_000);
    let berlin_hannover = hop_max_pops(250_000.0);
    assert!(berlin_hannover > 7_000_000 && berlin_hannover < 8_000_000, "250 km ICE hop pops={berlin_hannover}");
    assert_eq!(hop_max_pops(300_000.0), 10_000_000);
    assert_eq!(hop_max_pops(600_000.0), 10_000_000);
    // Match a 250 km non-stop rail corridor at Berlin–Hannover latitude (52.4°N): 250 edges of 1 km each.
    let f2 = LocalFrame::at_deg(52.376, 9.741);
    let mut pts: Vec<[f32; 2]> = (0..=250).map(|i| [i as f32 * 1000.0, 0.0]).collect();
    // Add one dead-end branch halfway to ensure the search navigates junctions cleanly.
    pts.push([125_000.0, 5_000.0]);
    let net = from_parts_at(f2, &pts, &[(RAIL, BOTH, "", (0..=250).collect()), (RAIL, BOTH, "", vec![125, 251])], &[]);
    let st2 = |x: f32, y: f32| (f2.ll((x as f64, y as f64)), "");
    let m = run(&net, Mode::Rail, "", &[st2(0.0, 0.0), st2(250_000.0, 0.0)]);
    assert_eq!(m.hops, vec![HOP_NET]);
    let d_m: f32 = m.pts.windows(2).map(|w| w[0].dist_m(&w[1])).sum();
    assert!((d_m - 250_000.0).abs() < 500.0, "expected ~250 km matched corridor, got {d_m} m");
    // ModeComps gives identical answers on connected and disconnected components.
    let prof = profile(Mode::Rail).unwrap();
    let comps = ModeComps::build(&net, ModeComps::class_mask(&prof));
    let ins = vec![
        StopIn { pos: st2(0.0, 0.0).0, label: "", precision: Precision::Edge },
        StopIn { pos: st2(250_000.0, 0.0).0, label: "", precision: Precision::Edge },
    ];
    let m2 = match_pattern_with_comps(&net, &prof, &mut Scratch::new(&net), &ins, None, Some(&comps));
    assert_eq!(m.hops, m2.hops);
    assert_eq!(m.pts, m2.pts);
}

/// The detour length cap rejects pathological multi-kilometre loops (even along a discounted route relation)
/// while preserving normal curved or serpentine tracks.
#[test]
fn detour_cap_rejects_huge_loops_and_keeps_curved_tracks() {
    let (ox, oy) = (1000.0, 1000.0);
    // Case 1: Stops A=(0,0) and B=(1000,0) (straight = 1 km, cap = 5*1 + 6 = 11 km), connected via a
    // multi-edge smooth ~14 km U-loop (every junction bend < 60°, well within Rail's 100° turn limit,
    // and along the pattern's own route relation so ON_LINE = 0.4 would pass the time budget without
    // the metre cap).
    let loop_pts = vec![
        [ox, oy],
        [ox, oy + 3000.0],
        [ox - 1500.0, oy + 5000.0],
        [ox + 500.0, oy + 6200.0],
        [ox + 2500.0, oy + 5000.0],
        [ox + 1000.0, oy + 3000.0],
        [ox + 1000.0, oy],
    ];
    let loop_net = from_parts(
        &loop_pts,
        &[
            (RAIL, BOTH, "", vec![0, 1, 2]),
            (RAIL, BOTH, "", vec![2, 3, 4]),
            (RAIL, BOTH, "", vec![4, 5, 6]),
        ],
        &[(RK_TRAIN, "RE1", vec![0, 1, 2])],
    );
    let m_loop = run(&loop_net, Mode::Rail, "RE1", &[stop(ox, oy + 100.0, ""), stop(ox + 1000.0, oy + 100.0, "")]);
    assert_eq!(m_loop.hops, vec![HOP_STRAIGHT], "14 km loop on a 1 km hop must be rejected by detour cap");

    // Case 2: Stops A=(0,0) and B=(2000,0) (straight = 2 km, cap = 5*2 + 6 = 16 km), connected by a smooth
    // curved/serpentine track ~4.5 km long (2.25x straight line): must stay matched on the network.
    let curve_pts = vec![
        [ox, oy],
        [ox + 400.0, oy + 1100.0],
        [ox + 1000.0, oy + 1600.0],
        [ox + 1600.0, oy + 1100.0],
        [ox + 2000.0, oy],
    ];
    let curve_net = from_parts(&curve_pts, &[(RAIL, BOTH, "", vec![0, 1, 2, 3, 4])], &[(RK_TRAIN, "RE1", vec![0])]);
    let m_curve = run(&curve_net, Mode::Rail, "RE1", &[stop(ox, oy, ""), stop(ox + 2000.0, oy, "")]);
    assert_eq!(m_curve.hops, vec![HOP_LINE], "normal 2.25x curved track must be preserved");
    let len_m: f32 = m_curve.pts.windows(2).map(|w| w[0].dist_m(&w[1])).sum();
    assert!(len_m > 3500.0 && len_m < 5000.0, "expected curved track length ~4 km, got {len_m} m");
}
