use super::*;

fn near(a: f64, b: f64) {
    assert!((a - b).abs() < 1e-6, "{a} is not {b}")
}
fn apart(a: [f64; 3], b: [f64; 3]) -> f64 {
    (a[0] - b[0]).hypot(a[1] - b[1]).hypot(a[2] - b[2])
}
/// Coaches of 25 m from west to east, with 0.9 m between two.
fn train(n: usize) -> (Make, Vec<[[f64; 2]; 2]>) {
    let make = Make { parts: vec![25.; n], gap: 0.9, width: 3., cabs: 2, ..Default::default() };
    let cars = (0..n).map(|i| [[i as f64 * 25.9, 5.], [i as f64 * 25.9 + 25., 5.]]).collect();
    (make, cars)
}
fn look(car: i64, width: f64, height: f64) -> Look {
    Look { car, width, height, joined: true, ..Default::default() }
}
fn lie<'a>(make: &'a Make, cars: &'a [[[f64; 2]; 2]], seas: Option<&'a [[Option<f64>; 2]]>) -> Lie<'a> {
    let (mode, seen) = (1, [0, cars.len()]);
    Lie { mode, make, cars, seen, seas, roped: false, before: None, survey: None, wider: 1., doors: false }
}

#[test]
fn from_far_away_one_is_drawn_wider_but_not_into_the_next_lane() {
    let bus = Make { width: 2.55, road: true, ..Default::default() };
    let points = |zoom: f64, scale: f64| bus.wider(zoom, scale) * bus.width * scale;
    near(points(15., 0.6), 2.5);
    near(points(17., 2.4), 3.3 * 2.4);
    near(points(19., 10.), 25.5);
    let track = |width: f64| Make { width, ..Default::default() }.wider(15., 1.) * width;
    near(track(2.9), 4.);
    near(track(2.3), 2.7);
    near(points(15., 0.01), 2.5);
    let far = bus.size(3, 0, 100.);
    near(far.height, 6.2);
}

#[test]
fn a_slope_makes_nothing_longer() {
    for slopes in [&[0., 0., 0.][..], &[0.45], &[1.1], &[0., 0.2, 0.45, 1., 1.1], &[-0.45, 0.45], &[-1.; 4]] {
        let (make, cars) = train(slopes.len());
        let mut sea = 500.;
        let seas: Vec<_> = slopes
            .iter()
            .enumerate()
            .map(|(i, s)| {
                sea += if i > 0 { 0.9 * s } else { 0. };
                let rear = sea;
                sea += 25. * s;
                [Some(rear), Some(sea)]
            })
            .collect();
        let c = lie(&make, &cars, Some(&seas)).stand().coaches;
        for (i, one) in c.iter().enumerate() {
            near(apart(one.rear, one.front), 25.);
            near((one.front[2] - one.rear[2]) / (one.front[0] - one.rear[0]), slopes[i]);
            if i > 0 {
                near(c[i - 1].link, 0.9)
            }
        }
        let k = c.len() / 2;
        near(c[k].rear[0] + c[k].front[0], cars[k][0][0] + cars[k][1][0]);
        near(c[k].rear[2] + c[k].front[2], seas[k][0].unwrap() + seas[k][1].unwrap());
    }
}

#[test]
fn a_step_in_the_ground_moves_no_car() {
    for (slope, step) in [(0., 1.5), (0., -2.), (0.45, 1.5), (0.45, -1.5)] {
        let (make, cars) = train(4);
        let sea = |i: usize, x: f64| {
            Some(500. + x * slope + if i == 3 { step } else { 0. } + if i == 0 { -step } else { 0. })
        };
        let seas: Vec<_> = cars.iter().enumerate().map(|(i, c)| [sea(i, c[0][0]), sea(i, c[1][0])]).collect();
        let c = lie(&make, &cars, Some(&seas)).stand().coaches;
        let flat = 1. / f64::hypot(1., slope);
        for i in 1..4 {
            near(c[i].rear[0] - c[i - 1].front[0], 0.9 * flat);
            near(c[i].rear[2] - c[i - 1].front[2], 0.9 * slope * flat + if i == 2 { 0. } else { step });
        }
    }
}

#[test]
fn where_the_land_is_not_known_it_is_as_high_as_what_is_next_to_it() {
    let (make, cars) = train(3);
    let seas = [[None, None], [Some(500.), None], [Some(500.), Some(500.)]];
    let stood = lie(&make, &cars, Some(&seas)).stand();
    assert!(stood.coaches.len() == 3 && stood.coaches.iter().all(|c| c.rear[2] == 500. && c.front[2] == 500.));
    assert_eq!(stood.seas, seas, "what is not known is not told to be");
    assert!(lie(&make, &cars, Some(&[[None; 2]; 3])).stand().coaches.is_empty());
    assert!(lie(&make, &cars, None).stand().coaches.iter().all(|c| c.rear[2] == 0.), "a map that lies flat");
}

#[test]
fn cabs_lamps_doors_and_what_joins_them() {
    let (mut make, cars) = train(3);
    make.doors = vec![2., 28., 40., 60.];
    make.looks = (0..3).map(|i| look(i, 3., 4.)).collect();
    make.looks[0].join = Some([1.8, 0.9, 3.2]);
    make.looks[1].join = Some([1.6, 1.1, 3.]);
    make.looks[1].joined = false;
    let mut l = lie(&make, &cars, None);
    (l.doors, l.wider) = (true, 1.2);
    let c = l.stand().coaches;
    assert_eq!(c.iter().map(|c| c.flags).collect::<Vec<_>>(), [CAB_REAR | TAIL, 0, CAB_FRONT]);
    assert_eq!(c.iter().map(|c| c.doors.len()).collect::<Vec<_>>(), [1, 2, 1]);
    near(c[1].doors[0], 28. - 25.9);
    let joint = c[0].joint.clone().unwrap();
    near(joint.width, 1.6 * 1.2);
    near(joint.rear[2], 1.1 * 1.2);
    near(joint.height, 1.9 * 1.2);
    near(joint.rear[0], -0.3);
    near(joint.front[0], 0.3);
    assert!(c[1].joint.is_none() && c[1].link == 0., "one cannot walk on there");
    // Of a long train some may not be there: what is left has its own ends.
    l.seen = [1, 3];
    let c = l.stand().coaches;
    assert_eq!((c[0].part, c[0].flags, c[1].flags), (1, CAB_REAR | TAIL, CAB_FRONT));
    near(c[1].doors[0], 60. - 51.8);
}

#[test]
fn plain_ones_are_joined_where_there_is_a_gap_and_not_too_far_from_each_other() {
    let (make, mut cars) = train(2);
    let joint = lie(&make, &cars, None).stand().coaches[0].joint.clone().unwrap();
    near(joint.width, 0.72 * 3.);
    near(joint.height, 0.76 * 4.1);
    let mut one = make.clone();
    one.gap = 0.;
    assert!(lie(&one, &cars, None).stand().coaches[0].joint.is_none());
    for end in &mut cars[1] {
        end[0] += 5.
    }
    assert!(lie(&make, &cars, None).stand().coaches[0].link == 0.);
}

#[test]
fn a_funicular_looks_uphill_also_where_its_track_is_nearly_level() {
    assert!(climbs([410., 412.], 8.8, false) && !climbs([412., 410.], 8.8, true));
    assert!(!climbs([410., 410.1], 8.8, false) && climbs([410.1, 410.], 8.8, true));
    let make = Make { parts: vec![8.8], faces_up: true, looks: vec![look(4, 2.4, 3.)], ..Default::default() };
    let cars = [[[0., 0.], [8.8, 0.]]];
    let stand = |seas: Option<&[[Option<f64>; 2]]>, before: Option<bool>, survey: Option<bool>| {
        let s = Lie { before, survey, ..lie(&make, &cars, seas) }.stand();
        assert_eq!(s.coaches[0].flags & TURNED == 0, s.up.unwrap());
        s.up.unwrap()
    };
    let level = [[Some(500.); 2]];
    assert!(!stand(Some(&[[Some(500.), Some(497.)]]), Some(true), Some(true)), "its heights are what is seen");
    assert!(!stand(Some(&level), Some(false), Some(true)), "it does not turn round in a station");
    assert!(!stand(Some(&level), None, Some(false)) && stand(Some(&level), None, None));
    assert!(!stand(None, Some(true), Some(false)) && !stand(None, Some(false), None));
}

#[test]
fn a_cabin_hangs_level_under_its_rope() {
    let make = Make { parts: vec![4.], width: 3., hangs: true, arm: 6.4, ..Default::default() };
    let cars = [[[0., 0.], [0., 4.]]];
    let seas = [[Some(500.), Some(503.)]];
    let mut l = Lie { mode: 7, ..lie(&make, &cars, Some(&seas)) };
    let s = l.stand();
    assert_eq!(s.seas, [[Some(503.); 2]]);
    assert!(s.bar.is_none() && s.coaches[0].flags & HANGS != 0);
    // Twice as large it has its grip on the rope still.
    let level = [[Some(500.); 2]];
    (l.seas, l.roped, l.wider) = (Some(level.as_slice()), true, 3.);
    let s = l.stand();
    near(s.coaches[0].rear[2], 500. - 6.4);
    let bar = s.bar.unwrap();
    near(bar.rear[2] + bar.height, 506.4);
    near(bar.front[1] - bar.rear[1], 0.16);
    // A chair is higher than its arm is long, or its model has one of its own.
    let short = Make { arm: 2., ..make.clone() };
    l.make = &short;
    assert!(l.stand().bar.is_none());
}

#[test]
fn one_whose_way_is_not_known_is_a_disc() {
    let c = Lie::disc(3, &Make { width: 2.5, ..Default::default() }, [10., 20.], 400., 2.);
    assert_eq!((c.flags, c.width, c.height), (DISC, 8., 3.1));
    assert_eq!((c.rear, c.front), ([6., 20., 400.], [14., 20., 400.]));
}

#[test]
fn it_is_read_as_the_roster_writes_it() {
    let make: Make = serde_json::from_str(
        r#"{"parts":[8.8],"width":2.4,"cabs":2,"gap":0,"rail":true,"facesUp":true,"design":"TRAIN","joints":[4.4],
            "looks":[{"car":7,"model":"a/b","turned":true,"width":2.4,"height":3,"colour":1,"joined":true,"join":[1,2,3]}]}"#,
    )
    .unwrap();
    assert!(make.faces_up && make.looks[0].join == Some([1., 2., 3.]) && make.length() == 8.8);
}
