use super::*;
use glam::Vec3;

const FOLDER: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Landmarks/");

fn file(name: &str) -> Vec<u8> {
    std::fs::read(format!("{FOLDER}{name}")).unwrap()
}
fn list() -> List {
    List::read(&file("landmarks.json")).unwrap()
}

/// Every file is whole, stands where the list says, and within the box by which it is taken for seen.
#[test]
fn every_landmark_is_whole() {
    let list = list();
    let mut files: Vec<_> = std::fs::read_dir(FOLDER).unwrap().map(|f| f.unwrap().file_name()).collect();
    files.retain(|f| f.to_str().unwrap().ends_with(".slm"));
    assert_eq!(files.len(), list.landmarks.len());
    assert!(list.materials.len() <= MATERIALS);
    for e in &list.landmarks {
        let bytes = file(&format!("{}.slm", e.id));
        let mut before = usize::MAX;
        for level in 0..LEVELS {
            let m = Model::read(&bytes, level).unwrap_or_else(|| panic!("{} {level}", e.id));
            assert!(m.triangles.len() < before && m.errors.len() == LEVELS, "{}", e.id);
            before = m.triangles.len();
            assert!((f64::from(m.foot) - e.foot).abs() < 0.01);
            assert!(m.corners.iter().all(|c| usize::from(c.material) < list.materials.len()), "{}", e.id);
            let place = |c: &Corner| Vec3::from(m.middle) + m.step * Vec3::from(c.at.map(f32::from));
            let normal = |c: &Corner| Vec3::from(c.normal.map(f32::from)) / 127.;
            assert!(m.corners.iter().all(|c| (normal(c).length() - 1.).abs() < 0.14), "{}", e.id);
            // It fills its box and no more, and its faces look the way their corners do.
            let (mut top, mut against) = (f32::MIN, 0);
            for c in &m.corners {
                let p = place(c);
                top = top.max(p.z);
                assert!(p.x.abs().max(p.y.abs()) <= e.reach as f32 + 0.05 && p.z >= m.low - 0.05, "{}", e.id);
            }
            assert!(level > 0 || (f64::from(top) - e.top).abs() < 0.05, "{}: {top}", e.id);
            for t in m.triangles.chunks(3) {
                let [a, b, c] = [0, 1, 2].map(|i| m.corners[t[i] as usize]);
                let face = (place(&b) - place(&a)).cross(place(&c) - place(&a)) / m.step.powi(2);
                let seen = normal(&a) + normal(&b) + normal(&c);
                against += usize::from(face.dot(seen) < 0. && face.length() > 4000.);
            }
            assert!(against * 200 <= m.triangles.len() / 3, "{}: {against} faces inside out", e.id);
        }
    }
}

/// The same corners as `landmarkShape` of the website read from the same model.
#[test]
fn a_landmark_reads_as_it_always_did() {
    let bytes = file("zytglogge.slm");
    let m = Model::read(&bytes, 2).unwrap();
    let packed = m.pack(None).unwrap();
    let back = Packed::read(&packed).unwrap();
    assert_eq!(back.corners, bytemuck::cast_slice::<_, u8>(&m.corners));
    assert!(back.footprint.is_none() && back.head.triangles as usize == m.triangles.len());
    let mut h = 0xcbf2_9ce4_8422_2325_u64;
    let numbers: Vec<u8> = m.triangles.iter().flat_map(|i| (*i as u16).to_le_bytes()).collect();
    for b in back.corners.iter().chain(&numbers) {
        h = (h ^ u64::from(*b)).wrapping_mul(0x100_0000_01b3);
    }
    assert_eq!((m.corners.len(), m.triangles.len(), h), GOLD);
}
const GOLD: (usize, usize, u64) = (671, 1047, 0x3fb2_5f5f_3f41_853d);

#[test]
fn a_damaged_file_is_none() {
    let bytes = file("zytglogge.slm");
    assert!(Model::read(&bytes[..bytes.len() - 9], 0).is_none());
    assert!(Model::read(&bytes[..60], 2).is_none() && Model::read(b"SLM1", 0).is_none());
    let mut other = bytes.clone();
    other[4] = 3;
    assert!(Model::read(&other, 2).is_none());
    // (whatever its table says, no more is unpacked than there may be)
    let mut huge = bytes;
    huge[HEAD..HEAD + 4].fill(0xff);
    assert!(Model::read(&huge, 2).is_none());
}

#[test]
fn it_covers_what_it_stands_on() {
    let list = list();
    let e = list.landmarks.iter().find(|e| e.id == "zytglogge").unwrap();
    let f = Model::read(&file("zytglogge.slm"), 2).unwrap().footprint().unwrap();
    assert!(f.holds(DVec2::ZERO) && !f.holds(DVec2::splat(e.reach + 2.)) && !f.holds(DVec2::NAN));
    let all = f.squares.iter().filter(|s| **s == 1).count();
    assert!((40..400).contains(&all), "{all} square metres");
}

#[test]
fn tones_are_those_of_the_houses_unless_there_is_a_picture() {
    let list = list();
    let at = |name: &str| list.materials.iter().position(|m| m.name == name).unwrap();
    let (light, dark, photo) = (list.tones(false, false), list.tones(true, false), list.tones(true, true));
    let plaster = at("plaster");
    assert!(light[plaster].plain == 1. && dark[plaster] == light[plaster] && photo[plaster].plain == 0.);
    assert_eq!(photo[plaster].colour, [0xdd, 0xd9, 0xcf].map(|v| v as f32 / 255.));
    let glass = at("glass");
    assert!(light[glass].plain == 0. && dark[glass].colour[0] < light[glass].colour[0]);
    assert!(light[at("rail")].way == 2. && photo[at("rail")].way == 0.);
}
