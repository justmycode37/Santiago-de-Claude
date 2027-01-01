use super::rope::FINE;
use super::*;
use glam::{Vec3, Vec3Swizzles};
use kante_works::Frame;
use std::sync::LazyLock;

macro_rules! data {
    ($name:literal) => {
        concat!(env!("CARGO_MANIFEST_DIR"), "/../../../../apps/ios/Santiago/Resources/Data/Map/", $name)
    };
}
static FILE: &[u8] = include_bytes!(data!("cableways.bin"));
static WHOLE: LazyLock<File> = LazyLock::new(|| File::read(FILE).unwrap());
static ALL: LazyLock<Index> = LazyLock::new(|| Index::new(&WHOLE));
static FEET: LazyLock<Feet> = LazyLock::new(|| Feet::read(include_str!(data!("cableway-feet.txt"))));

fn there() -> Frame {
    Frame::new(DVec2::new(8.4015, 46.821))
}
/// A support in metres round `there` and above the sea: its place, the ground, the rope, and how far that hangs behind it.
fn stay(at: [f64; 2], ground: f64, rope: f64, on: On, sag: f64) -> Spot {
    let c = there().degrees(at.into()) * UNIT;
    let [x, y, ground, rope, sag] = [c.x, c.y, ground * 10., rope * 10., sag * 10.].map(|v| v.round() as i64);
    Spot { at: I64Vec3::new(x, y, ground), rope, on, sag, lean: 0, foot: ground }
}
fn file(lines: &[(Kind, f64, u8, &[Spot])]) -> File {
    let mut out = File::default();
    for (i, (kind, gauge, ropes, spots)) in lines.iter().enumerate() {
        let from = out.spots.len();
        out.spots.extend(*spots);
        let spots = from..out.spots.len();
        out.lines.push(Line { kind: *kind, id: i as u32 + 1, gauge: *gauge, ropes: *ropes, spots });
    }
    out
}
/// Up to the east over two masts, the second one where the line turns a little to the left.
fn slope() -> [Spot; 4] {
    [
        stay([0., 0.], 500., 505., On::Station, 2.),
        stay([200., 0.], 520., 535., On::Tube, 8.),
        stay([500., 0.], 600., 620., On::Tube, 1.),
        stay([700., 60.], 640., 645., On::Station, 0.),
    ]
}
/// A large one with two ropes for each direction over a tower.
fn tram() -> [Spot; 3] {
    [
        stay([0., 300.], 500., 508., On::Station, 10.),
        stay([400., 300.], 560., 610., On::Lattice, 30.),
        stay([1200., 300.], 900., 908., On::Station, 0.),
    ]
}
fn mesh(file: &File) -> Mesh {
    let all = Index::new(file);
    Mesh::new(&all.0.iter().collect::<Vec<_>>(), &[], [].iter(), &Feet::default(), there())
}

#[test]
fn all_of_switzerland_is_there() {
    let f = &*WHOLE;
    let count = |k| f.lines.iter().filter(|l| l.kind == k).count();
    assert!(count(Kind::Tram) > 200 && count(Kind::Gondola) > 120 && count(Kind::Chair) > 300);
    assert!(count(Kind::Drag) > 600 && count(Kind::Goods) > 900);
    assert_eq!(f.lines.last().map(|l| l.spots.end), Some(f.spots.len()));
    for l in &f.lines {
        let s = &f.spots[l.spots.clone()];
        assert!(s[0].on == On::Station && s[s.len() - 1].on == On::Station && s[s.len() - 1].sag == 0);
        for p in s {
            assert!(!p.on.is_mast() || (10..1200).contains(&(p.rope - p.at.z)), "{:x}: {p:?}", l.id);
            assert!(p.lean == 0 && p.foot == p.at.z || p.on.is_mast());
        }
    }
    // Some as `cableway_file.read` has them: on lines with a bend to either side, a mast that leans, a halt in the middle, a
    // drag lift and a ropeway for goods.
    for (id, at, units) in [
        (0x8848cc24, 28, [4_616_701, 23_422_635, 16_217, 16_306, 0, 1, 0, 16_217]),
        (0x7c38d503, 5, [4_478_760, 23_269_898, 15_728, 15_808, 5, 15, 0, 15_728]),
        (0x71d552bb, 3, [3_862_431, 23_002_514, 18_191, 18_259, 0, 0, 0, 18_191]),
        (0xae909bb1, 17, [3_989_802, 23_310_681, 16_074, 16_286, 0, 2, 0, 16_074]),
        (0xad6597c1, 1, [4_666_015, 23_626_121, 18_975, 19_660, 2, 60, 179, 19_102]),
        (0xacaf056c, 2, [4_007_519, 23_309_756, 10_022, 10_488, 2, 443, -39, 10_023]),
        (0xc75b7aab, 3, [3_051_826, 23_225_342, 12_156, 12_218, 1, 0, 0, 12_156]),
        (0x9f356eac_u32, 1, [3_593_185, 23_195_799, 17_097, 17_205, 1, 17, 0, 17_097]),
    ] {
        let s = f.spots[f.lines.iter().find(|l| l.id == id).unwrap().spots.start + at];
        assert_eq!([s.at.x, s.at.y, s.at.z, s.rope, s.on as i64, s.sag, s.lean, s.foot], units, "{id:x}");
    }
    let l = f.lines.iter().find(|l| l.id == 0xad65_97c1).unwrap();
    assert!(l.kind == Kind::Tram && l.gauge == 9.2 && l.ropes == 1 && l.spots.len() == 4, "{l:?}");
}

/// Cut off anywhere, or with a wrong byte: no file, or one whose numbers can be; never a crash.
#[test]
fn a_damaged_file_is_none() {
    assert!(File::read(&[]).is_none() && File::read(b"SNCW").is_none());
    assert!((13..FILE.len()).step_by(FILE.len() / 10).all(|n| File::read(&FILE[..n]).is_none()));
    let size = u32::from_le_bytes(FILE[8..12].try_into().unwrap()) as usize;
    let raw = crate::xz(&FILE[12..], size).unwrap();
    assert!(File::unpacked(&[&raw[..], &[0]].concat()).is_none());
    let mut random = 1_u64;
    let mut next = |n: usize| {
        random = random.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1);
        (random >> 33) as usize % n
    };
    for i in 0..20 {
        let mut d = raw.clone();
        d[if i % 2 == 0 { next(64) } else { next(raw.len()) }] = next(256) as u8;
        let Some(f) = File::unpacked(&d) else { continue };
        assert!(f.lines.iter().all(|l| l.spots.len() > 1 && l.spots.end <= f.spots.len()));
    }
    // Each column of numbers in turn full of the greatest, or the least, that there can be.
    let (mut columns, mut at) = (vec![], 8);
    while at < raw.len() {
        let long = u32::from_le_bytes(raw[at..at + 4].try_into().unwrap()) as usize;
        columns.push(raw[at + 4..at + 4 + long].to_vec());
        at += 4 + long;
    }
    let of = |all: &[Vec<u8>]| {
        let mut out = raw[..8].to_vec();
        for c in all {
            out.extend((c.len() as u32).to_le_bytes());
            out.extend(c);
        }
        File::unpacked(&out)
    };
    assert!(columns.len() == 25 && of(&columns).is_some());
    // (bytes, numbers of a fixed length and the names are none of these)
    for i in (0..25).filter(|i| ![1, 2, 6, 10, 20].contains(i)) {
        let mut c = columns.clone();
        let most = [if i % 2 == 0 { 0xfe } else { 0xff }, 0xff, 0xff, 0xff, 0x7f];
        c[i] = columns[i].iter().filter(|b| **b < 128).flat_map(|_| most).collect();
        assert!(of(&c).is_none(), "column {i}");
    }
}

#[test]
fn a_rope_goes_over_its_supports_and_hangs_between_them() {
    let f = file(&[(Kind::Gondola, 5., 1, &slope())]);
    let r = &Index::new(&f).0[0].rope;
    assert!((r.length() - 500. - 200_f64.hypot(60.)).abs() < 0.5);
    r.stays.iter().for_each(|s| assert!((r.at(s.along, 0.).z - s.rope).abs() < 0.01));
    for s in (200..=500).step_by(7).map(f64::from) {
        let t = (s - 200.) / 300.;
        assert!((r.at(s, 0.).z - (535. + 85. * t - 32. * t * (1. - t))).abs() < FINE + 0.05);
    }
    // (beyond a station it goes on level)
    assert!((r.at(-10., 0.) - DVec3::new(-10., 0., 505.)).length() < 0.4);
    // Up to the east the right one is the southern one; round the bend they are as far apart as on the straight.
    assert!((r.at(100., r.half).y + 2.5).abs() < 0.2);
    for s in [300., 499., 501., 600.] {
        let (d, t) = ((r.at(s, r.half) - r.at(s, -r.half)).xy(), r.toward(s));
        assert!((d.dot(DVec2::new(t.y, -t.x)) - 5.).abs() < 0.1);
    }
    let [along, away] = r.project(r.frame.metres(there().degrees(DVec2::new(350., 40.))));
    assert!((along - 350.).abs() < 0.5 && (away - 40.).abs() < 0.5);

    // Two supports at one place are one, and what hangs behind it is as round as elsewhere; what has no length is none.
    let at = |x, sag| stay([x, 0.], 520., 535., On::Tube, sag);
    let [first, .., last] = slope();
    let f =
        file(&[(Kind::Gondola, 5., 1, &[first, at(200., 0.), at(200.2, 20.), last]), (Kind::Tram, 0., 1, &[first; 2])]);
    let all = Index::new(&f).0;
    let s = &all[0].rope.stays;
    assert!(all.len() == 1 && s.len() == 3 && s[1].sag == 20. && s[1].pieces == 10);
}

/// Where a cabin hangs: on the right rope of its direction, whatever crosses it or carries nobody.
#[test]
fn a_cabin_finds_its_rope() {
    let across = [stay([350., -300.], 500., 700., On::Station, 0.), stay([350., 300.], 500., 700., On::Station, 0.)];
    let f = file(&[(Kind::Goods, 0., 1, &slope()), (Kind::Gondola, 5., 1, &slope()), (Kind::Chair, 5., 1, &across)]);
    let all = Index::new(&f);
    let at = |x, y| there().mercator(DVec2::new(x, y));
    let hung = |x, y, toward| all.hung(at(x, y), toward, 40.);
    let (up, down) = (hung(350., 10., DVec2::X).unwrap(), hung(350., 10., DVec2::NEG_X * 30.).unwrap());
    let apart = (up.place - down.place) / there().metre;
    assert!((apart.y - 5.).abs() < 0.1 && up.sea == down.sea && (up.sea - 569.5).abs() < 0.3, "{up:?} {down:?}");
    assert!(up.toward.dot(DVec2::X) > 0.99 && down.toward.dot(DVec2::X) < -0.99);
    assert!(hung(350., 10., DVec2::Y).is_some_and(|h| (h.sea - 700.).abs() < 0.1));
    assert!(hung(350., 60., DVec2::X).is_none() && hung(5000., 0., DVec2::ZERO).is_none());

    // Another map's line of a lift is the one most of it is beside, whatever hangs on that; one that only crosses it is none.
    let kind = |line: [[f64; 2]; 3]| all.lift(&line.map(|[x, y]| at(x, y))).map(|c| c.kind);
    assert_eq!(kind([[0., 12.], [300., 12.], [690., 14.]]), Some(Kind::Gondola));
    assert_eq!(kind([[330., -290.], [340., 0.], [350., 280.]]), Some(Kind::Chair));
    assert!(
        kind([[0., 60.], [300., 60.], [690., 60.]]).is_none()
            && kind([[0., -300.], [300., 0.], [700., 300.]]).is_none()
    );

    // Under it no tree is higher than the air below its floor; beside it, or under what pulls hay, each is as it is.
    let part = kante_works::Rect { low: at(0., 100.), high: at(700., -100.) };
    let lanes = all.lanes(&part);
    assert!(lanes.highest(at(300., 6.), 3.).is_some_and(|z| z < up.sea && z > up.sea - 25.));
    assert!(lanes.highest(at(300., 9.), 3.).is_none());
    assert!(Index::new(&file(&[(Kind::Goods, 0., 1, &slope())])).lanes(&part).highest(at(300., 0.), 3.).is_none());
}

fn ends(b: &Beam) -> [DVec3; 2] {
    [b.a, b.b].map(|p| Vec3::from(p).as_dvec3())
}
fn wide(b: &Beam) -> f64 {
    ends(b)[0].xy().distance(ends(b)[1].xy())
}

#[test]
fn a_mast_stands_in_the_ground_under_its_ropes() {
    let mut line = slope();
    let m = mesh(&file(&[(Kind::Gondola, 5., 1, &line), (Kind::Tram, 8., 2, &tram())]));
    // (the tram has no wheels at its ends)
    assert!(m.masts.len() == 5);
    let shaft = |m: &Mesh, i: usize| m.beams[m.masts[i].rounds.start];
    let [a, b] = ends(&shaft(&m, 2));
    assert!(a.xy().distance(b.xy()) < 0.01 && (a.x - 500.).abs() < 0.3 && a.z < 600. && b.z > 618.5 && b.z < 620.);
    let foot = ends(&m.beams[m.masts[2].boxes.start]);
    assert!(foot[0].z < 593. && foot[1].z > 600.);
    // (the crossarm halves the angle of the line; from near it is two bars, from far one as long as both)
    let arms = |r: std::ops::Range<usize>| -> Vec<Beam> {
        m.beams[r].iter().filter(|b| b.look & Beam::NEAR == 0 && wide(b) > 2.).copied().collect()
    };
    let (near, far) = (arms(m.masts[2].boxes.clone()), arms(m.masts[2].plain.clone()));
    assert!(near.len() == 2 && far.len() == 1 && (wide(&near[0]) + wide(&near[1]) - wide(&far[0])).abs() < 0.05);
    let turn = 60_f64.atan2(200.) / 2.;
    for b in &near {
        let way = (ends(b)[1] - ends(b)[0]).xy().normalize();
        assert!(way.dot(DVec2::new(turn.sin(), -turn.cos())).abs() > 0.998);
    }
    // (taller ones are stouter, and of a tower some bars are left out from afar)
    assert!(shaft(&m, 2).half[0] > shaft(&m, 1).half[0]);
    let t = &m.masts[4];
    assert!(t.near > 1. && (20..=60).contains(&t.plain.len()) && (60..=160).contains(&t.boxes.len()), "{t:?}");

    // One that leans has its foot up the line, on the land there, and its head where the rope is.
    (line[2].lean, line[2].foot) = (40, 6020);
    let m = mesh(&file(&[(Kind::Gondola, 5., 1, &line)]));
    let [a, b] = ends(&shaft(&m, 2)).map(|p| (p.xy() - DVec2::new(500., 0.)).dot(DVec2::from_angle(turn)).abs());
    let [low, high] = ends(&shaft(&m, 2)).map(|p| p.z);
    assert!(((a - b) / (high - low) - 4. / 18.).abs() < 0.01 && b < 0.4 && low > 600. && low < 602.);
}

/// Of all masts of the file: every leg of a tower stands on its own land, a bar is wide across itself, or it would have no shape
/// at all, and all of it lies where its line is said to be.
#[test]
fn every_mast_of_the_file_has_its_shape() {
    let all: Vec<_> = ALL.0.iter().collect();
    let halls = Hall::read(include_str!(data!("cableway-halls.txt")));
    assert!(halls.len() == 13 && halls.iter().map(|h| h.bars.len()).sum::<usize>() == 958);
    let m = Mesh::new(&all, &[], halls.iter(), &FEET, there());
    assert!(m.masts.len() > 14_000 && m.sets.len() == all.len() + 13, "{} {}", m.masts.len(), m.sets.len());
    let mut towers = 0;
    for (n, s) in m.sets.iter().enumerate() {
        for t in &m.masts[s.masts.clone()] {
            // (from this far away a place is only known to a few centimetres)
            assert!((t.low - s.low).min_element() > -0.05 && (s.high - t.high).min_element() > -0.05);
            let beams = &m.beams[t.boxes.start..t.plain.end];
            for b in beams {
                let d = ends(b)[1] - ends(b)[0];
                let turn = f64::from(b.turn) * std::f64::consts::PI / 256.;
                let shape = d.normalize().cross(DVec2::from_angle(turn).extend(0.)).length();
                assert!(shape > 0.8 || d.length() < 0.5, "{shape} {b:?}");
                assert!(b.reach == t.reach as u16 && (b.look & Beam::SLIM != 0) == s.is_slim);
            }
            if t.near <= 1. {
                continue;
            }
            towers += 1;
            let c = all[n];
            let place = |p: DVec2| (c.rope.frame.mercator(p) - m.frame.at) / m.frame.metre * DVec2::new(1., -1.);
            let middle = ((t.low + t.high) / 2.).as_dvec3().xy();
            let away = |s: &rope::Stay| place(s.p).distance(middle);
            let stay = c.rope.stays.iter().min_by(|a, b| away(a).total_cmp(&away(b))).unwrap();
            let under = FEET.under(c.rope.frame.degrees(stay.p)).unwrap();
            let blocks: Vec<_> = beams.iter().filter(|b| b.look & 15 == mast::CONCRETE).map(ends).collect();
            assert_eq!(blocks.len(), 4);
            for (up, [a, b]) in under.iter().zip(blocks) {
                let land = (stay.foot + up).min(stay.rope - 1.6);
                assert!((b.z - land - 0.5).abs() < 0.01 && (a.z - land + mast::FOOTING).abs() < 0.01);
            }
        }
    }
    assert!(towers > 700 && m.beams.iter().all(|b| b.look & 15 <= 2 || b.look & 15 == mast::STEEL), "{towers}");
}

#[test]
fn ropes_are_drawn_where_they_are_said_to_be() {
    let f = file(&[(Kind::Gondola, 5., 1, &slope()), (Kind::Drag, 5., 1, &slope()), (Kind::Goods, 5., 1, &slope())]);
    let m = mesh(&f);
    let index = Index::new(&f);
    assert!(!m.sets[0].mark.is_empty() && m.sets[1..].iter().all(|s| s.mark.is_empty()));
    for (s, c) in m.sets.iter().zip(&index.0) {
        for (groups, is_mark) in [(s.ropes.clone(), false), (s.mark.clone(), true)] {
            for g in &m.groups[groups] {
                for p in &m.pieces[g.pieces.clone()] {
                    assert!([p.a, p.b].iter().all(|q| Vec3::from(*q).distance(g.at) < g.reach + 0.01));
                    assert!((p.look & Piece::MARK != 0) == is_mark && (p.look & Piece::SLIM != 0) == s.is_slim);
                    let q = Vec3::from(p.a).as_dvec3();
                    let [along, away] = c.rope.project(c.rope.frame.metres(m.frame.degrees(q.xy())));
                    assert!(away < if is_mark { 0.5 } else { 3.2 }, "{away}");
                    let off = q.z - c.rope.at(along, 0.).z;
                    assert!(off.abs() < 0.5, "{off}");
                }
            }
        }
    }
    // (there and back round the wheels, with no gap: each direction one rope, and what goes round it is closed)
    let own: Vec<_> = m.groups[m.sets[0].ropes.clone()].iter().flat_map(|g| &m.pieces[g.pieces.clone()]).collect();
    let gaps = own.windows(2).filter(|w| w[0].b != w[1].a).count();
    let near = |a: [f32; 3], b: [f32; 3]| Vec3::from(a).distance(Vec3::from(b)) < 0.01;
    let (first, last) = (own[0], own[own.len() - 1]);
    let turn = own.windows(2).position(|w| w[0].b != w[1].a).unwrap();
    assert!(gaps == 1 && near(own[turn].b, last.b) && near(own[turn + 1].a, first.a));

    // Round a place there is what is near it, and the line of what is far; nothing of a ropeway for goods.
    let round = |y| Mesh::round(&index, &[], &Feet::default(), there().mercator(DVec2::new(0., y)));
    assert!(round(0.).sets.len() == 3 && round(0.).masts.len() == 10);
    let far = round(-12_000.);
    assert!(far.masts.is_empty() && far.sets.len() == 1 && round(-20_000.).sets.is_empty());
}
