//! Real files of swisstopo's. What Google's own decoder makes of their triangles was worked out once with `draco3d` 1.5.7.
use kante_house::cells::{around, finer, order, tilesets, Dataset, BASE};
use kante_house::mesh::{parts, FOOT};
use kante_house::tile::File;
use std::path::PathBuf;

fn file(name: &str) -> Vec<u8> {
    std::fs::read(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../../..").join(name)).unwrap()
}
const OLD: &str = "shared/fixtures/swissbuildings3d-sb2_0-9-388-299.b3dm";
const NEW: &str = "shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm";
const PHONE: &str = "apps/ios/SantiagoTests/Fixtures/";

/// All corners and owners in their order, in one number.
fn digest(m: &kante_house::draco::Mesh) -> u64 {
    m.faces.iter().enumerate().fold(0, |all: u64, (k, f)| {
        let corners = f.iter().flat_map(|&i| m.points[i as usize]).map(f32::to_bits);
        let one = corners
            .chain([m.owners[k]])
            .fold(0xcbf2_9ce4_8422_2325, |x: u64, w| (x ^ u64::from(w)).wrapping_mul(0x100_0000_01b3));
        all.wrapping_mul(31).wrapping_add(one)
    })
}

#[test]
fn every_corner_is_where_google_has_it() {
    for (name, want) in [
        (OLD.into(), vec![(2560, 16120229047671627438), (8176, 19853333440505914)]),
        (NEW.into(), vec![(588, 4357361254327922080), (688, 18257078402417037154)]),
        (format!("{PHONE}covered-bridge.b3dm"), vec![(952, 458618700901744160), (600, 18010156958410161016)]),
        (format!("{PHONE}open-roof-flat.b3dm"), vec![(48, 4263154750581826176), (112, 16277091567867360128)]),
        (format!("{PHONE}open-roof-gable.b3dm"), vec![(544, 2920595984542964352), (212, 12455089015739496732)]),
        (format!("{PHONE}roofs-of-their-own.b3dm"), vec![(2696, 11728571663697371968), (2968, 5652407506943245972)]),
        (format!("{PHONE}silos.b3dm"), vec![(464, 6474865813981736000), (424, 15484519546941876992)]),
    ] {
        let mut got: Vec<(usize, u64)> =
            File::read(&file(&name)).unwrap().meshes.iter().map(|m| (m.faces.len(), digest(m))).collect();
        let mut want = want;
        got.sort_unstable();
        want.sort_unstable();
        assert_eq!(got, want, "{name}");
    }
}

/// Of a file cut short, and of one with any byte wrong: nothing, or something, but never a panic or an endless loop.
#[test]
fn a_damaged_file_does_no_harm() {
    let whole = file(NEW);
    for n in (0..whole.len()).step_by(37) {
        assert!(File::read(&whole[..n]).is_none());
    }
    let mut seed = 1_u32;
    let mut read = 0;
    for name in [NEW, OLD] {
        let whole = file(name);
        for _ in 0..if name == NEW { 6000 } else { 600 } {
            let mut data = whole.clone();
            for _ in 0..3 {
                seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                let at = (seed >> 8) as usize % data.len();
                data[at] = seed as u8;
            }
            if let Some(tile) = File::read(&data).and_then(|f| f.at([8.5, 47.3])) {
                parts(&tile);
                read += 1;
            }
        }
    }
    assert!(read > 0);
}

#[test]
fn three_houses_of_zurich() {
    let (sb3, cell) = (datasets().remove(1), kante_house::cells::Cell { dataset: 1, x: 1320, y: 1630 });
    let [w, s, e, n] = sb3.ends(cell);
    let parts = parts(&File::read(&file(NEW)).unwrap().at([(w + e) / 2., (s + n) / 2.]).unwrap());
    let [part] = &parts[..] else { panic!() };
    assert_eq!(part.houses.len(), 3);
    assert!(part.indices.iter().all(|&i| usize::from(i) < part.vertices.len()));
    assert!(part.vertices.len() * 8 + part.indices.len() * 2 < 4 * 10_440);
    for (house, height) in part.houses.iter().zip([5.87, 24.16, 20.53]) {
        assert!((house.height - height).abs() < 0.15, "{}", house.height);
        assert!(house.key >> 32 != 0);
    }
    for (b, house) in part.houses.iter().enumerate().skip(1) {
        let is_foot = |v: &&[i16; 4]| v[3] == b as i16 + FOOT && v[2] == 0;
        let ground: Vec<_> =
            part.vertices.iter().filter(is_foot).map(|v| [v[0], v[1]].map(|v| f32::from(v) / 10.)).collect();
        for p in house.feet {
            assert!(ground.iter().any(|g| (g[0] - p[0]).abs() < 0.06 && (g[1] - p[1]).abs() < 0.06));
        }
        // On any slope the lowest of these is the lowest of all.
        for a in 0..8 {
            let (y, x) = (a as f32 * std::f32::consts::FRAC_PI_4).sin_cos();
            let low = |p: &[f32; 2]| -0.2 * (p[0] * x + p[1] * y);
            let of = |list: &[[f32; 2]]| list.iter().map(low).fold(f32::INFINITY, f32::min);
            assert!(of(&house.feet) - of(&ground) < 0.05);
        }
    }
}

fn datasets() -> Vec<Dataset> {
    let root = br#"{"root":{"boundingVolume":{},"children":[{"content":{"uri":"20261116/sb3_0/tileset.json"}},
        {"content":{"uri":"20261116/sb2_0/tileset.json"}},{"content":{"uri":"elsewhere/sb9_9/tileset.json"}},{}]}}"#;
    let regions = [
        "0.1124855278350822,0.7996693598163742,0.1688218613180878,0.8342953819889662,186.5,3705",
        "0.1040118274090453,0.8005554534866727,0.1831240027021035,0.8241716096914917,277.6,4563.2",
    ];
    let urls = tilesets(root).unwrap();
    assert_eq!(urls.len(), 2);
    let read = |(url, region): (&String, &str)| {
        Dataset::read(url, format!(r#"{{"root":{{"boundingVolume":{{"region":[{region}]}}}}}}"#).as_bytes()).unwrap()
    };
    let mut all: Vec<_> = urls.iter().zip(regions).map(read).collect();
    order(&mut all);
    all
}

#[test]
fn a_place_has_its_cells() {
    let all = datasets();
    let hb = [8.5402, 47.3782];
    let near = around(&all, hb, 300.);
    let here: Vec<_> = around(&all, hb, 0.).into_iter().map(|(c, _)| all[c.dataset as usize].url(c)).collect();
    assert_eq!(here, [format!("{BASE}20261116/sb3_0/11/1329/1610.b3dm")]);
    assert!((26..40).contains(&near.len()) && near.iter().all(|c| c.1 <= 300.));
    assert!(around(&all, [2., 47.], 1500.).is_empty() && around(&all, [8.5, 48.5], 500.).is_empty());
    let [w, s, e, n] = all[1].ends(near.iter().find(|c| c.1 == 0.).unwrap().0);
    for (got, want) in [w, s, e, n].into_iter().zip([8.539571, 47.377308, 8.541147, 47.378277]) {
        assert!((got - want).abs() < 1e-6);
    }
}

/// Lausanne has both: what lies in the large cell has its place in a small one too.
#[test]
fn the_coarser_dataset_tells_what_the_finer_one_lacks() {
    let all = datasets();
    let here = around(&all, [6.6355, 46.5235], 0.);
    let [(big, _), (small, _)] = here[..] else { panic!() };
    assert_eq!(all[0].url(big), format!("{BASE}20261116/sb2_0/9/76/247.b3dm"));
    assert_eq!(finer(&all, big, [6.6355, 46.5235]).collect::<Vec<_>>(), [small]);
    assert_eq!(finer(&all, small, [6.6355, 46.5235]).count(), 0);
}
