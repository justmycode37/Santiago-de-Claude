use crate::*;

/// Metres east and north of a place in the Alps.
fn at(x: f64, y: f64) -> Point {
    [8.6 + x / (METRES * 46.6_f64.to_radians().cos()), 46.6 + y / METRES]
}
fn way(points: &[Point]) -> Vec<f64> {
    let mut along = vec![0.];
    for p in points.windows(2) {
        let kx = METRES * p[0][1].to_radians().cos();
        along.push(along[along.len() - 1] + ((p[1][0] - p[0][0]) * kx).hypot((p[1][1] - p[0][1]) * METRES));
    }
    along
}
fn near(a: f64, b: f64, by: f64) {
    assert!((a - b).abs() <= by, "{a} is not {b}")
}

#[test]
fn a_way_is_in_a_tunnel_where_it_goes_along_one() {
    let rails = Rails::new(&[vec![at(100., 0.), at(600., 0.)]], &[vec![at(0., 300.), at(900., 300.)]], &[]);
    let found = |points: &[Point], track| rails.tunnels(points, &way(points), track);
    let line = [at(0., 1.), at(300., 1.), at(900., 1.)];
    let tunnel = found(&line, Track::Train);
    assert_eq!(tunnel.len(), 1);
    near(tunnel[0][0], 100., 16.);
    near(tunnel[0][1], 600., 16.);
    assert!(found(&line, Track::Tram).is_empty(), "a tram in the street above");
    assert!(found(&[at(0., 8.), at(900., 8.)], Track::Train).is_empty(), "a track beside it");
    assert!(found(&[at(300., -100.), at(300., 100.)], Track::Train).is_empty(), "one that crosses above");
    assert_eq!(found(&[at(800., 300.), at(200., 300.)], Track::Tram).len(), 1, "the other way");
    assert!(found(&line[..1], Track::Train).is_empty() && rails.tunnels(&line, &[0.], Track::Train).is_empty());
    assert!(found(&[at(5., 0.), at(5., 0.)], Track::Train).is_empty());

    assert!(rails.is_along(at(200., 2.), at(225., 2.), Track::Train));
    assert!(!rails.is_along(at(200., 2.), at(225., 2.), Track::Tram));
    assert!(!rails.is_along(at(700., 0.), at(725., 0.), Track::Train));
    assert_eq!([1, 2, 3, 4, 5, 6, 7, 8].map(Track::of).iter().flatten().count(), 5);
}

/// Whose way it is shows over the whole stretch, not where the two cross.
#[test]
fn a_track_in_the_open_over_a_tunnel_is_not_in_it() {
    let tunnel = vec![at(0., 0.), at(900., 0.)];
    let above = vec![at(0., 3.), at(400., 0.), at(800., 3.)];
    let rails = Rails::new(std::slice::from_ref(&tunnel), &[], std::slice::from_ref(&above));
    assert!(rails.tunnels(&above, &way(&above), Track::Train).is_empty());
    assert_eq!(rails.tunnels(&tunnel, &way(&tunnel), Track::Train).len(), 1);
}

#[test]
fn under_a_mountain_it_goes_straight_through_and_under_a_town_just_below() {
    let along: Vec<f64> = (0..=100).map(|i| f64::from(i) * 100.).collect();
    let hill = |s: f64| 500. + 1500. * (s / 10_000. * std::f64::consts::PI).sin();
    let both = Ends { mouths: [true, true], ..Ends::default() };
    let ground: Vec<_> = along.iter().map(|&s| Some(hill(s))).collect();
    let t = Tunnel::new(along.clone(), &ground, both).unwrap();
    near(t.at(0., Some(500.)), 500., 1e-6);
    near(t.at(1e4, Some(500.)), 500., 1e-6);
    near(t.at(5000., Some(2000.)), 488., 1e-6);

    let flat = vec![Some(400.); along.len()];
    let t = Tunnel::new(along.clone(), &flat, Ends { mouths: [true, false], ..both }).unwrap();
    near(t.at(150., Some(400.)), 394., 1e-6);
    near(t.at(1e4, Some(400.)), 388., 1e-6);
    // Under a valley in its way it stays in the ground.
    assert!(t.at(5000., Some(390.)) <= 382.);
    // What is drawn open behind its mouth is as high as that.
    let t = Tunnel::new(along.clone(), &flat, Ends { open: 36., ..both }).unwrap();
    near(t.at(36., Some(400.)), 400., 1e-6);
    near(t.at(186., Some(400.)), 394., 1e-6);

    // Where the land is not known it goes by what is; where none is, nobody knows.
    let mut some = vec![None; along.len()];
    assert!(Tunnel::new(along.clone(), &some, both).is_none());
    assert!(Tunnel::new(vec![], &[], both).is_none());
    some[0] = Some(400.);
    near(Tunnel::new(along, &some, both).unwrap().at(0., None), 400., 1e-6);
}

/// From a bridge's end over the slope, and into a cut before the rock: without a step.
#[test]
fn it_begins_as_high_as_the_way_before_it() {
    let along: Vec<f64> = (0..=6).map(|i| f64::from(i) * 100.).collect();
    let mut ground = vec![Some(1150.); 7];
    ground[0] = Some(980.);
    let ends = Ends { mouths: [true, false], ways: [Some(1054.), Some(1.)], open: 0. };
    let t = Tunnel::new(along, &ground, ends).unwrap();
    for s in [50., 150., 300.] {
        assert!(t.at(s, Some(1150.)) > 1054. - 12. - 0.04 * s - 1e-6);
    }
    let ends = Ends { mouths: [true, true], ways: [Some(500.), Some(490.)], open: 0. };
    let t = Tunnel::new(vec![0., 100., 200.], &[Some(460.); 3], ends).unwrap();
    near(t.at(0., Some(460.)), 500., 1e-6);
    near(t.at(200., Some(460.)), 490., 1e-6);
    for i in 0..400 {
        let s = f64::from(i) * 0.5;
        near(t.at(s, Some(460.)), t.at(s + 0.5, Some(460.)), 0.5);
    }
}

/// Rails that rise by one metre in ten to the east, and a mountain that begins in a cliff some metres before the mouths.
fn rising(net: &Net, p: Point, open: f64) -> Option<f64> {
    let (_, portals) = net.portals(p)?;
    let x = |p: Point| (p[0] - 8.6) * METRES * 46.6_f64.to_radians().cos();
    let sea = |p: Point| 500. + x(p).clamp(0., 10_000.) / 10. + if x(p) > -5. && x(p) < 10_005. { 800. } else { 0. };
    net.height(p, &portals.iter().map(|q| sea(q.at)).collect::<Vec<_>>(), None, open)
}

#[test]
fn rails_go_straight_from_mouth_to_mouth_and_lie_a_little_deeper() {
    let net = Net::new(&[vec![at(0., 0.), at(4000., 0.), at(10_000., 0.)]]);
    for (x, deep) in [(0., 0.), (150., 6.), (1234., 12.), (4000., 12.), (9850., 6.), (10_000., 0.)] {
        near(rising(&net, at(x, 1.), 0.).unwrap(), 500. + x / 10. - deep, 0.5);
    }
    near(rising(&net, at(36., 0.), 36.).unwrap(), 503.6, 0.1);
    assert!(rising(&net, at(5000., 9.), 0.).is_none(), "beside it");
    assert!(rising(&net, at(10_020., 0.), 0.).is_none(), "past it");
    // Under a valley it stays in the ground.
    near(net.height(at(5000., 0.), &[500., 1500.], Some(700.), 0.).unwrap(), 692., 0.1);
    assert!(net.height(at(5000., 0.), &[500.], None, 0.).is_none(), "one mouth is not known");
}

/// Asked ten metres before the mouth, along the rails and not where their last metre points: there may be a bridge.
#[test]
fn the_height_is_that_of_the_way_before_the_mouth() {
    let net = Net::new(&[vec![at(0., 0.5), at(0.5, 0.), at(1000., 0.)]]);
    let mut ends = net.portals(at(500., 0.)).unwrap().1;
    ends.sort_by(|a, b| a.at[0].total_cmp(&b.at[0]));
    let off = |p: Point, q: Point| way(&[p, q])[1];
    assert!(ends.len() == 2 && off(ends[0].at, at(-10., 0.5)) < 0.1 && off(ends[1].at, at(1010., 0.)) < 0.1);
    assert!(ends[0].toward[0] < -0.99 && ends[1].toward[0] > 0.99);
}

/// Cut into three, one of them the other way round, the ends a metre or two apart.
#[test]
fn cut_pieces_are_one_tunnel() {
    let net = Net::new(&[
        vec![at(0., 0.), at(3000., 0.)],
        vec![at(7000., 1.), at(3001., 0.)],
        vec![at(7001., 0.), at(10_000., 0.)],
    ]);
    assert_eq!(net.portals(at(5000., 0.)).unwrap().1.len(), 2);
    near(rising(&net, at(5000., 0.), 0.).unwrap(), 988., 1.);
}

/// A second track joins in the middle, at a corner of the first: no mouth there.
#[test]
fn a_fork_is_no_mouth() {
    let net = Net::new(&[vec![at(0., 0.), at(5000., 0.), at(10_000., 0.)], vec![at(5000., 0.), at(10_000., 3000.)]]);
    assert_eq!(net.portals(at(5000., 0.)).unwrap().1.len(), 3);
    let fork = rising(&net, at(5000., 0.), 0.).unwrap() + 12.;
    assert!(fork > 1100. && fork < 1250., "between 500 and twice 1500: {fork}");
    near(rising(&net, at(2500., 0.), 0.).unwrap() + 12., (500. + fork) / 2., 1.);
}

#[test]
fn odd_lines_do_no_harm() {
    let ring = vec![at(100., 0.), at(200., 0.), at(200., 100.), at(100., 0.)];
    let net = Net::new(&[vec![], vec![at(0., 0.)], vec![at(5., 0.), at(5., 0.)], ring]);
    assert!(net.portals(at(150., 0.)).is_none(), "a ring has no mouth");
    assert!(net.portals(at(5., 0.)).is_none());
}

/// Switzerland's own: 2 km under the mountain, the rails of the Gotthard base tunnel are between the heights of its ends
/// (Erstfeld in the north at 460 m, Bodio in the south at 312 m).
#[test]
fn the_longest_of_all() {
    let net = Net::all(Track::Train);
    let mut seen = 0;
    for line in &file()[0] {
        let Some(&p) = line.iter().min_by(|a, b| (a[1] - 46.6).abs().total_cmp(&(b[1] - 46.6).abs())) else { continue };
        let Some((_, portals)) = net.portals(p) else { continue };
        let far = portals.iter().any(|q| q.at[1] > 46.8);
        if (p[1] - 46.6).abs() > 0.05 || p[0] < 8.68 || p[0] > 8.85 || !far {
            continue;
        }
        let heights: Vec<_> = portals.iter().map(|q| if q.at[1] > 46.6 { 460. } else { 312. }).collect();
        let h = net.height(p, &heights, Some(2500.), 0.).unwrap();
        assert!(h > 318. && h < 433., "{h} at {p:?}");
        seen += 1;
    }
    assert!(seen > 0);
}

#[test]
fn a_way_that_knows_its_tunnels_counts_them_as_the_map_does() {
    let along = [0., 100., 130., 200., 300., 320., 400.];
    // (no tunnel is as short as a bridge over the tracks is wide, and no gap in one)
    assert_eq!(known(&[1, 0, 1, 0, 0, 0, 0], &along), [] as [[f64; 2]; 0]);
    assert_eq!(known(&[0, 1, 0, 1, 2, 0, 0], &along), [[0., 200.]]);
    assert_eq!(known(&[0, 0, 0, 1, 0, 0, 1], &along), [[130., 200.], [320., 400.]]);
}
