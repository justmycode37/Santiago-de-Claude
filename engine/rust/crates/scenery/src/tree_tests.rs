use super::*;
use crate::tree_shape::FINENESSES;

/// A real tile of trees, and the tile of swisstopo's map it lies in.
const FILE: &[u8] = include_bytes!("../../../../../shared/fixtures/swisstopo-trees-10-440-399.i3dm");
const HERE: Square = Square { x: 440, y: 399 };
const MAP: &[u8] = include_bytes!("../../../../../shared/fixtures/swisstopo-vt-14-8551-5789.pbf");

fn size() -> DVec2 {
    let [low, high] = HERE.ends();
    (high - low) / metre((low.y + high.y) / 2.)
}

/// (as asked of the server on 23 December 2026)
#[test]
fn the_tile_of_a_place() {
    assert_eq!(Square::of([7.4442, 46.9466]), Some(Square { x: 336, y: 580 }));
    assert_eq!(Square::of([7.41, 46.963]), Some(Square { x: 328, y: 589 }));
    assert_eq!(Square::of([2.35, 48.85]), None);
    assert_eq!(HERE.tiles(14), [[8551, 5789]]);
}

/// (the sums are what the website's own decoder made of the file)
#[test]
fn every_tree_of_a_file_is_where_it_was() {
    let found = read(FILE, HERE).unwrap();
    assert_eq!(found.len(), 181);
    let size = size();
    let sum = found.iter().fold([0.; 4], |[x, y, g, t], f| {
        [x + (f.at.x - 0.5) * size.x, y + (0.5 - f.at.y) * size.y, g + f.ground, t + f.tall]
    });
    for (got, want) in sum.into_iter().zip([-9610.9, -6773.3, 153667.2, 3718.3]) {
        assert!((got - want).abs() < 181. * 0.3, "{sum:?}");
    }
    assert!(found.is_sorted_by_key(|t| std::cmp::Reverse(t.seed)));
}

#[test]
fn damaged_files_have_no_trees() {
    for n in (0..FILE.len()).step_by(97) {
        assert!(read(&FILE[..n], HERE).is_none(), "{n}");
    }
    for i in (0..FILE.len()).step_by(41) {
        let mut d = FILE.to_vec();
        d[i] ^= 0x55;
        read(&d, HERE);
    }
}

#[test]
fn the_middle_form_is_what_the_website_had() {
    let mesh = FINENESSES[1].mesh();
    let sum = mesh.points.iter().map(|p| p.at.abs()).sum::<glam::Vec3>();
    assert!((mesh.each, mesh.triangles.len()) == (60, 318));
    assert!((sum - glam::Vec3::new(168.28377, 167.37512, 230.18426)).length() < 1e-2, "{sum}");
}

fn away_from(edges: &[[DVec2; 2]], p: DVec2) -> f64 {
    edges.iter().map(|e| p.distance(nearest(p, *e))).fold(f64::MAX, f64::min)
}

#[test]
fn no_crown_grows_into_a_house_or_over_a_road() {
    let (size, metre) = (size(), metre(HERE.ends()[0].y));
    let near = Near::of(&[([8551, 5789], MAP)], HERE.ends()[0], size, metre);
    assert!(near.houses.len() > 10 && near.roads.len() > 20, "{} {}", near.houses.len(), near.roads.len());
    let found = read(FILE, HERE).unwrap();
    let trees = grove(FILE, HERE, &[([8551, 5789], MAP)], (16, &[]));
    assert!(trees.len() > found.len() / 2 && trees.len() <= found.len(), "{} of {}", trees.len(), found.len());
    // And where many stand in and round every one of the houses and roads.
    let many: Vec<_> = (0..4000)
        .map(|i| Found {
            at: DVec2::new(f64::from(i * 7919 % 4000) / 4000., f64::from(i) / 4000.),
            ground: 800.,
            tall: f64::from(i % 30) + 2.,
            seed: 0,
        })
        .collect();
    let placed = place(&many, size, &near);
    assert!(placed.len() > 2000);
    for t in trees.iter().chain(&placed) {
        let p = DVec2::new(f64::from(t.at[0]) + size.x / 2., size.y / 2. - f64::from(t.at[1]));
        // (one that was pushed over the edge of the square came back)
        if p.min_element() < 0.01 || (size - p).min_element() < 0.01 {
            continue;
        }
        let broad = f64::from(t.broad) - 0.02;
        assert!(near.wall(p, broad).is_none(), "{t:?}");
        assert!(away_from(&near.roads, p) > broad, "{t:?}");
    }
}

#[test]
fn a_tree_stands_on_the_lower_side_of_a_slope() {
    let near = Near::default();
    let one = |tall| {
        let found = [Found { at: DVec2::splat(0.5), ground: 600., tall, seed: 9 }];
        place(&found, size(), &near)[0]
    };
    let foot = |s: Stand| 500. + f64::from(s.foot) / 50.;
    let tree = one(20.);
    let flat = stand(&tree, 600., [0., 0.], None, 500.).unwrap();
    assert!(foot(flat) == 600. && flat.tall == 2000 && flat.lean == [0, 0] && flat.at == [0, 0], "{flat:?}");
    let slope = stand(&tree, 600., [0.5, 0.], None, 500.).unwrap();
    assert!(foot(slope) < 600. && foot(slope) > 595. && slope.lean[0] == -56, "{slope:?}");
    assert!((600. - foot(slope) - f64::from(slope.deep) / 16.).abs() < 0.1);
    assert_eq!(stand(&tree, 600., [2., 0.], None, 500.), None);
    // Under a cabin.
    assert_eq!(stand(&tree, 600., [0., 0.], Some(611.), 500.).unwrap().tall, 1100);
    assert_eq!(stand(&tree, 600., [0., 0.], Some(601.), 500.), None);
}

#[test]
fn a_tree_has_the_colour_of_the_ground_it_stands_on() {
    let at = (HERE.ends()[0] + HERE.ends()[1]) / 2.;
    let tile = (at * 65536.).as_uvec2().to_array();
    let photo = vec![(tile, [40, 90, 30, 255].repeat(PHOTO * PHOTO))];
    assert_eq!(colour(at, (16, &photo)), Some([40, 90, 30]));
    assert_eq!(colour(at + 0.001, (16, &photo)), None);
}
