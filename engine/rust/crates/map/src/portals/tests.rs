use super::*;
use crate::houses::tests::Town;

/// A place in Bern's tile, and a metre in it.
const TILE: TileId = TileId { z: 14, x: 8532, y: 5765 };
fn metre() -> f64 {
    let (low, side) = TILE.square();
    f64::from(EXTENT) / (metres_round(low + side / 2.) * side)
}

fn field(out: &mut Vec<u8>, number: u8, bytes: &[u8]) {
    out.push(number << 3 | 2);
    varint(out, bytes.len() as u32);
    out.extend(bytes);
}
fn varint(out: &mut Vec<u8>, mut v: u32) {
    while v > 127 {
        out.push(v as u8 | 128);
        v >>= 7;
    }
    out.push(v as u8);
}
type Way<'a> = (&'a str, bool, &'a [[f64; 2]]);
/// A tile with these streets: class, whether in a tunnel, and where.
fn file(ways: &[Way<'_>]) -> Vec<u8> {
    let mut layer = vec![0x78, 2];
    field(&mut layer, 1, b"transportation");
    let mut values = vec![];
    for (class, is_under, line) in ways {
        let mut tags = vec![];
        for (key, word) in [(0, *class), (1, if *is_under { "tunnel" } else { "bridge" })] {
            varint(&mut tags, key);
            varint(&mut tags, values.len() as u32);
            let mut value = vec![];
            field(&mut value, 1, word.as_bytes());
            values.push(value);
        }
        let (mut shape, mut last) = (vec![], [0, 0]);
        for (i, p) in line.iter().enumerate() {
            match i {
                0 => varint(&mut shape, 9),
                1 => varint(&mut shape, (line.len() as u32 - 1) << 3 | 2),
                _ => {}
            }
            let p = p.map(|v| v.round() as i32);
            for k in 0..2 {
                let d = p[k] - last[k];
                varint(&mut shape, (d << 1 ^ d >> 31) as u32);
            }
            last = p;
        }
        let mut feature = vec![];
        field(&mut feature, 2, &tags);
        feature.extend([0x18, 2]);
        field(&mut feature, 4, &shape);
        field(&mut layer, 2, &feature);
    }
    field(&mut layer, 3, b"class");
    field(&mut layer, 3, b"brunnel");
    values.iter().for_each(|v| field(&mut layer, 4, v));
    layer.extend([0x28, 0x80, 0x20]);
    let mut out = vec![];
    field(&mut out, 3, &layer);
    out
}
fn tunnels(id: TileId, ways: &[Way<'_>]) -> Vec<Tunnel> {
    read(id, tile::read(&file(ways), |_| true).unwrap().iter())
}
/// The mouths of what the tiles show, in units of the first.
fn found(tiles: &[(TileId, &[Way<'_>])]) -> Vec<[f64; 2]> {
    let all: Vec<_> = tiles.iter().map(|(id, ways)| (*id, tunnels(*id, ways))).collect();
    let all: Vec<_> = all.iter().map(|(id, t)| (*id, &**t)).collect();
    let (low, side) = tiles[0].0.square();
    let mut out: Vec<_> = mouths(&all).iter().map(|p| ((*p - low) / side * f64::from(EXTENT)).round().into()).collect();
    out.sort_by(|a: &[f64; 2], b| a[0].total_cmp(&b[0]).then(a[1].total_cmp(&b[1])));
    out
}

#[test]
fn a_tunnel_has_a_sign_where_it_begins_and_ends_and_nowhere_between() {
    let m = metre();
    let (a, b, c) = ([1000., 1000.], [1000. + 30. * m, 1000.], [1000. + 60. * m, 1000.]);
    let ends = vec![a, c.map(f64::round)];
    assert_eq!(found(&[(TILE, &[("primary", true, &[a, b]), ("primary", true, &[b, c])])]), ends);
    // An underpass, a bridge, a railway and a path are none, and a small road only if it is long.
    let one = |class, under| found(&[(TILE, &[(class, under, &[a, c])])]);
    assert_eq!(found(&[(TILE, &[("primary", true, &[a, b])])]), Vec::<[f64; 2]>::new());
    assert_eq!(one("trunk", true), ends);
    for (class, under) in [("trunk", false), ("rail", true), ("path", true), ("minor", true)] {
        assert_eq!(one(class, under), Vec::<[f64; 2]>::new(), "{class}");
    }
    let far = [1000. + 160. * m, 1000.];
    assert_eq!(found(&[(TILE, &[("minor", true, &[a, far])])]).len(), 2);
    // Another road joins it on its way; and one end is at the stairs of a station.
    let side = [b[0], 1000. + 80. * m];
    let joined: &[Way<'_>] = &[("primary", true, &[a, b, c]), ("tertiary", true, &[b, side])];
    assert_eq!(found(&[(TILE, joined)]).len(), 3);
    let track = [[a[0] - 90., a[1] + 5. * m], [a[0] + 90., a[1] + 5. * m]];
    assert_eq!(found(&[(TILE, &[("primary", true, &[a, c]), ("rail", false, &track)])]), ends[1..]);
    // Tiles from further out leave roads away.
    assert!(tunnels(TileId { z: 13, ..TILE }, &[("primary", true, &[a, c])]).is_empty());
}

#[test]
fn a_tunnel_that_tiles_cut_is_one() {
    let m = metre();
    let next = TileId { x: TILE.x + 1, ..TILE };
    let e = f64::from(EXTENT);
    // 25 metres in each; both show a little of the other's.
    let (from, to) = (e - 25. * m, e + 25. * m);
    let here: &[Way<'_>] = &[("primary", true, &[[from, 500.], [e + 40., 500.]])];
    let there: &[Way<'_>] = &[("primary", true, &[[-40., 500.], [to - e, 500.]])];
    assert_eq!(found(&[(TILE, here), (next, there)]), [[from.round(), 500.], [to.round(), 500.]]);
    // With one tile missing it is not known to be long enough yet; and where it is cut it does not end.
    assert_eq!(found(&[(TILE, here)]), Vec::<[f64; 2]>::new());
    let long: &[Way<'_>] = &[("primary", true, &[[e - 90. * m, 500.], [e + 40., 500.]])];
    assert_eq!(found(&[(TILE, long)]).len(), 1);
    // It goes on through a whole tile.
    let past = TileId { x: TILE.x + 2, ..TILE };
    let through: &[Way<'_>] = &[("primary", true, &[[-40., 500.], [e + 40., 500.]])];
    let small: &[Way<'_>] = &[("minor", true, &[[-40., 500.], [10. * m, 500.]])];
    assert_eq!(found(&[(TILE, here), (next, through), (past, small)]).len(), 2);
}

/// A tunnel that begins under the middle of the map.
fn town(address: &str) -> Option<Vec<u8>> {
    let far = 2048. + 100. * metre();
    address.contains("14/8532/5765").then(|| file(&[("primary", true, &[[2048., 2048.], [far, 2048.]])]))
}
#[test]
fn it_stands_on_the_map() {
    let (low, side) = TILE.square();
    let Some(mut town) = Town::over(low + side / 2., 500, "light", town) else { return };
    let pixel = |picture: &[u8], x: usize, y: usize| <[u8; 3]>::try_from(&picture[(y * 256 + x) * 4..][..3]).unwrap();
    let picture = town.rest();
    let grey = [0x76; 3];
    assert_eq!([pixel(&picture, 128, 124), pixel(&picture, 128, 131)], [grey, [255; 3]]);
    // Who looks at a journey as a whole has no use for it.
    town.map.camera.zoom = 15.;
    let is_there = |picture: &[u8]| (120..130).any(|y| pixel(picture, 128, y) == grey);
    assert!(is_there(&town.rest()));
    let ride = r#"{"route":[{"step":0,"kind":"ride","path":[[7.1,46.9],[7.2,46.9]],"calls":[{"at":[7.1,46.9],"name":"A","id":"1"}]}]}"#;
    assert!(town.map.update("transit", ride));
    assert!(!is_there(&town.rest()));
}
