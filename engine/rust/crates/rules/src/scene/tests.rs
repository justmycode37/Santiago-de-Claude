use super::*;
use serde_json::json;

fn batch(op: u32) -> Writer {
    let mut b = Writer::default();
    b.u32(op);
    b
}
fn doubles(b: &mut Writer, values: &[f64]) {
    for &v in values {
        b.f64(v);
    }
}

#[test]
fn same_indices_through_json_pipe_and_binary_abi() {
    let mut q = batch(2);
    q.u32(1);
    let direct = crate::answer_bytes(&[b"\0SC1".as_slice(), &q.0].concat());
    let pipe = json!({"scene":{"buffer":STANDARD.encode(&q.0)}});
    let answer: Value = serde_json::from_str(&crate::answer(&pipe.to_string())).unwrap();
    assert_eq!(answer["is"], STANDARD.encode(&direct));
    assert_eq!(direct.len(), 5 * 6 * 2);
    assert_eq!(&direct[..6], &[0, 0, 2, 0, 1, 0]);
    let mut q = batch(1);
    q.u32(1);
    doubles(&mut q, &[0., 1., 1., 0., 3., 3., 3., 3.]);
    let vertices = prepare(&q.0).unwrap();
    assert_eq!(vertices.len(), 12 * 8 * 4);
    let mut data = Reader(&vertices);
    for i in 0..12 {
        let vertex: Vec<_> = (0..8).map(|_| data.f32().unwrap()).collect();
        assert_eq!(&vertex[5..], &[0., 0., 1.]);
        assert_eq!(vertex[2], if i < 4 { 3. } else { -7. });
    }
}

#[test]
fn terrarium_averages_after_validation() {
    let mut q = batch(13);
    q.u32(4);
    q.u32(2);
    for i in 0..16 {
        q.u32(0xff80_0000 + (i << 8));
    }
    let result = prepare(&q.0).unwrap();
    let mut r = Reader(&result);
    assert_eq!(r.u32(), Some(2));
    assert_eq!(r.f32(), Some(2.5));
    assert_eq!(r.f32(), Some(4.5));
    *q.0.last_mut().unwrap() = 0;
    assert!(prepare(&q.0).is_none());
}

#[test]
fn quantized_mesh_checks_high_water_and_deltas() {
    let mut q = batch(5);
    q.0.resize(4 + 88, 0);
    q.u32(3);
    for d in [0, 65534, 65533, 0, 0, 65534, 0, 0, 0] {
        q.u16(d);
    }
    q.u32(1);
    let start = q.0.len();
    for _ in 0..3 {
        q.u16(0);
    }
    for _ in 0..4 {
        q.u32(0);
    }
    q.0.push(1);
    q.u32(6);
    q.0.extend([128, 128, 255, 128, 0, 0]);
    let out = prepare(&q.0).unwrap();
    let mut r = Reader(&out);
    r.take(24).unwrap();
    assert_eq!(r.u16(), Some(0));
    assert_eq!(r.u16(), Some(32767));
    assert_eq!(r.u16(), Some(0));
    r.take(12).unwrap();
    assert_eq!([r.u32(), r.u32(), r.u32(), r.u32(), r.u32()], [Some(3), Some(0), Some(1), Some(2), Some(3)]);
    r.take(8).unwrap();
    assert!(r.f32().unwrap() > 0.99);
    q.0[start] = 1;
    assert!(prepare(&q.0).is_none());
    q.0[start] = 0;
    q.0[96] = 1;
    assert!(prepare(&q.0).is_none());
}

#[test]
fn stable_spatial_ranges_for_decks_and_land() {
    let mut q = batch(3);
    q.u32(1);
    q.u32(2);
    for v in [-2, 0, 0, 0, 1, 1, 2, 0] {
        q.i32(v);
    }
    let out = prepare(&q.0).unwrap();
    let mut r = Reader(&out);
    for v in [-1, 0, 3, 1, 4, 0, 1, 3, 4, 0, 0, 1, 1] {
        assert_eq!(r.i32(), Some(v));
    }
    let mut q = batch(4);
    for v in [3, 9, 1, 1] {
        q.u32(v);
    }
    for (x, y) in [(0, 0), (32767, 0), (0, 32767)] {
        q.u16(x);
        q.u16(y);
        q.u32(0);
    }
    for k in 0..3 {
        q.u16(k);
    }
    let out = prepare(&q.0).unwrap();
    let mut r = Reader(&out);
    assert_eq!(r.u32(), Some(4));
    assert_eq!(r.u32(), Some(16));
    for i in 0..=16 {
        assert_eq!(r.u32(), Some(i));
    }
    for _ in 0..16 {
        assert_eq!(r.u32(), Some(9));
    }
    q.0.truncate(q.0.len() - 2);
    q.u16(3);
    assert!(prepare(&q.0).is_none());
}

#[test]
fn projected_tiles_preserve_owners_and_remove_duplicate_faces() {
    for mode in [0, 1, 2] {
        let mut q = batch(6);
        q.u32(mode);
        doubles(&mut q, &[0., 0., 6378137., 0., 0.]);
        q.u32(1);
        for k in 0..16 {
            q.f64(if k % 5 == 0 { 1. } else { 0. });
        }
        q.u32(3);
        q.u32(6);
        q.u32([6, 3, 0][mode as usize]);
        for v in [0., 0., 0., 0., 0., -5., 8., 0., 0.] {
            q.f32(v);
        }
        for v in [0, 1, 2, 2, 1, 0] {
            q.u32(v);
        }
        match mode {
            0 => {
                for _ in 0..6 {
                    q.u32(3);
                }
                q.0.extend(br#"{"ground":[null,null,null,340],"top":[],"kind":[null,null,null,"Flugdach"],"name":[null,null,null,"ID_{0A1B2C3D-4E5F-6789}"]}"#);
            }
            1 => {
                for _ in 0..3 {
                    q.f32(0.);
                }
                q.0.extend(br#"{"keys":[12]}"#);
            }
            _ => {}
        }
        let out = prepare(&q.0).unwrap();
        let mut r = Reader(&out);
        match mode {
            0 => {
                assert_eq!([r.u32(), r.u32(), r.u32()], [Some(3), Some(2), Some(1)]);
                assert_eq!(r.f64(), Some(-12.));
                r.take(3 * 32 + 3 * 16 + 24).unwrap();
                for v in [0, 2, 1] {
                    assert_eq!(r.u32(), Some(v));
                }
                assert_eq!(r.take(8), Some(&0x0a1b_2c3d_4e5fu64.to_le_bytes()[..]));
                assert!(r.f64().unwrap().is_nan());
                assert_eq!(r.f64(), Some(340.));
                assert_eq!([r.u32(), r.u32()], [Some(0), Some(1)]);
            }
            1 => {
                assert_eq!([r.u32(), r.u32()], [Some(1), Some(1)]);
                assert_eq!(r.f64(), Some(8.));
                assert_eq!([r.u32(), r.u32(), r.u32()], [Some(3), Some(3), Some(1)]);
            }
            _ => assert_eq!([r.u32(), r.u32(), r.u32()], [Some(3), Some(3), Some(1)]),
        }
        for i in 0..q.0.len() {
            assert!(prepare(&q.0[..i]).is_none());
        }
    }
}

#[test]
fn bridge_samples_and_mesh_use_the_same_sections() {
    for kind in 0..=4 {
        for web in [false, true] {
            let mut q = batch(8);
            q.u32(kind);
            q.u32(if web { 9 } else { 1 });
            q.u32(2);
            doubles(&mut q, &[5., 0., 0., 1., 0., 0., 0., 120., 120., 0.]);
            let samples = prepare(&q.0).unwrap();
            let count = (samples.len() - 32) / 24;
            q.0[0] = 9;
            for _ in 0..count {
                doubles(&mut q, &[430., 400.]);
            }
            doubles(&mut q, &[f64::NAN, f64::NAN]);
            let out = prepare(&q.0).unwrap();
            let mut r = Reader(&out);
            let faces = r.u32().unwrap();
            let lines = r.u32().unwrap();
            assert_eq!(faces % if web { 24 } else { 36 }, 0);
            assert!(faces > 0);
            assert_eq!(kind >= 2, lines > 0);
            assert_eq!(r.0.len(), (faces + lines) as usize * 4);
            r.take(8).unwrap();
            assert_eq!(r.f32(), Some(430.));
            if web {
                assert_eq!(r.f32(), Some(400.));
            } else {
                r.take(8).unwrap();
                assert_eq!(r.f32(), Some(1.));
            }
            while !r.0.is_empty() {
                assert!(r.f32().unwrap().is_finite());
            }
        }
    }
}

#[test]
fn cell_discovery_respects_frustum_and_distance() {
    for mode in [0, 1, 2, 3] {
        let mut q = batch(12);
        q.u32(mode);
        q.u32(1);
        doubles(&mut q, &[0.5, 0.5, 100.]);
        if mode == 3 {
            q.u32(3);
            doubles(&mut q, &[0.2, 0.2, 0.8, 0.8, 1.5, 0.5]);
        } else {
            q.u32(0);
        }
        doubles(&mut q, &[0., 0., 1., 1.]);
        q.u32(10);
        let out = prepare(&q.0).unwrap();
        let mut r = Reader(&out);
        assert_eq!(r.u32(), Some(if mode == 3 { 2 } else { 1 }));
        for v in [0, 0, 0] {
            assert_eq!(r.u32(), Some(v));
        }
        if mode == 3 {
            for v in [0, 1, 0] {
                assert_eq!(r.u32(), Some(v));
            }
        }
    }
}

#[test]
fn sparse_deck_index_keeps_ids_unique_across_adjacent_segments() {
    let mut q = batch(14);
    q.u32(2);
    for _ in 0..2 {
        q.u32(3);
        doubles(&mut q, &[8.0004, 8.0005, 8.0006, 47.0004, 47.0005, 47.0006]);
    }
    let out = prepare(&q.0).unwrap();
    let mut r = Reader(&out);
    assert_eq!(r.f64(), Some(0.002));
    for v in [1, 4000, 23500, 2, 0, 1] {
        assert_eq!(r.u32(), Some(v));
    }
}

#[test]
fn survey_respects_heading_class_and_minimum_support() {
    let mut q = batch(15);
    q.f64(111320.);
    q.u32(2);
    for rail in [0, 1] {
        q.u32(rail);
        q.u32(rail + 1);
        q.u32(2);
        doubles(&mut q, &[8., 47., 100. + rail as f64, 8.002, 47., 110. + rail as f64]);
    }
    q.u32(3);
    for rail in [0, 1] {
        q.u32(rail);
        q.u32(3);
        doubles(&mut q, &[8., 47., 0., 8.001, 47., 70., 8.002, 47., 140.]);
    }
    q.u32(1);
    q.u32(2);
    doubles(&mut q, &[8., 47., 0., 8., 47.001, 111.]);
    let out = prepare(&q.0).unwrap();
    let mut r = Reader(&out);
    for rail in [0, 1] {
        assert_eq!(r.u32(), Some(rail + 1));
        for v in [100., 105., 110.] {
            assert!((r.f64().unwrap() - v - rail as f64).abs() < 1e-7);
        }
    }
    assert_eq!(r.i32(), Some(-1));
}

#[test]
fn deck_profile_keeps_floor_crossings_and_missing_terrain() {
    let mut q = batch(16);
    q.u32(2);
    q.u32(3);
    doubles(&mut q, &[0., 10., 20., 20., 10., 30., 10.]);
    let out = prepare(&q.0).unwrap();
    let mut r = Reader(&out);
    assert_eq!(r.u32(), Some(0));
    assert_eq!(r.u32(), Some(5));
    for v in [0., 2.375, 5., 7.625, 10., 20., 20., 30.5, 20., 20.] {
        assert_eq!(r.f64(), Some(v));
    }
    let mut q = batch(16);
    q.u32(2);
    q.u32(2);
    doubles(&mut q, &[0., 10., 20., 20., 21., f64::NAN]);
    let out = prepare(&q.0).unwrap();
    let mut r = Reader(&out);
    assert_eq!(r.u32(), Some(5));
}

#[test]
fn drape_wraps_longitude_and_clips_polar_rows() {
    let plan = terrain::drape(16., [0., 0.], 0., vec![[0., 13., 512.]]);
    let tiles = plan["tiles"].as_array().unwrap();
    assert!(tiles.contains(&json!([0, 13, 8191, 0])));
    assert!(tiles.contains(&json!([0, 5, 0, 0])));
    assert!(tiles.iter().all(|row| row[3].as_i64().unwrap() >= 0));
    assert_eq!(crate::answer(r#"{"scene":{"mesh-size":{"zoom":15}}}"#), r#"{"is":16}"#);
}

#[test]
fn irregular_tile_builds_metal_cache_layout_from_cesium() {
    let mut q = batch(17);
    for v in [0, 13, 8530, 6232] {
        q.u32(v)
    }
    q.0.resize(q.0.len() + 24, 0);
    q.f32(300.);
    q.f32(420.);
    q.0.resize(q.0.len() + 56, 0);
    q.u32(4);
    for v in [0, 65534, 65533, 65534, 0, 0, 65534, 0, 0, 65534, 65533, 65534] {
        q.u16(v)
    }
    q.u32(2);
    for c in [0, 0, 0, 2, 0, 2] {
        q.u16(c)
    }
    for _ in 0..4 {
        q.u32(0)
    }
    q.0.push(1);
    q.u32(8);
    q.0.extend([255, 127].repeat(4));
    let data = prepare(&q.0).unwrap();
    let mut r = Reader(&data);
    assert_eq!(r.f32(), Some(300.));
    assert_eq!(r.f32(), Some(120.));
    assert_eq!([r.u32(), r.u32(), r.u32()], [Some(12), Some(30), Some(0)]);
    let mut drawn = 0;
    for _ in 0..16 {
        assert_eq!(r.u32(), Some(drawn));
        drawn += r.u32().unwrap();
        r.take(24).unwrap();
    }
    assert_eq!(drawn, 6);
    assert_eq!(r.u32(), Some(6));
    assert_eq!(r.u32(), Some(24));
    r.take(24).unwrap();
    for (x, y, h) in [(0, 32767, 0), (32767, 32767, 65535), (0, 0, 0), (32767, 0, 65535)] {
        assert_eq!((r.u16(), r.u16(), r.u16()), (Some(x), Some(y), Some(h)));
        r.take(2).unwrap();
    }
    for _ in 0..8 {
        assert!(r.u16().unwrap() >= 32768);
        r.take(6).unwrap();
    }
    for _ in 0..30 {
        assert!(r.u32().unwrap() < 12)
    }
    assert!(r.0.is_empty());
}

#[test]
fn tunnel_ceiling_splits_skirt_and_preserves_hidden_lid_and_quays() {
    let mut q = batch(17);
    q.u32(2);
    q.f32(0.);
    q.f32(100.);
    q.u32(3);
    for (x, y) in [(0, 0), (32767, 0), (10000, 10000)] {
        q.u16(x);
        q.u16(y);
        q.u16(65535);
        q.u16(0);
    }
    for v in [3, 0, 1, 2] {
        q.u32(v)
    }
    q.0.resize(q.0.len() + 16 * 32, 0);
    q.u32(1);
    q.u32(0);
    q.u32(1);
    doubles(&mut q, &[50., 0., 0., 0., 0.]);
    q.u32(4);
    doubles(&mut q, &[8000., -10., 16000., -10., 16000., 10., 8000., 10.]);
    q.u32(3);
    q.0.resize(q.0.len() + 3 * 8, 0);
    for v in [3, 0, 1, 2] {
        q.u32(v)
    }
    let data = prepare(&q.0).unwrap();
    let mut r = Reader(&data);
    r.take(8).unwrap();
    assert_eq!([r.u32(), r.u32(), r.u32()], [Some(20), Some(24), Some(2)]);
    r.take(16 * 32).unwrap();
    assert_eq!(r.u32(), Some(3));
    assert_eq!(r.u32(), Some(18));
    r.take(24).unwrap();
    r.take(10 * 8).unwrap();
    for x in [8000, 16000] {
        assert_eq!(r.u16(), Some(x));
        r.take(2).unwrap();
        assert_eq!(r.u16(), Some(32768));
        r.take(10).unwrap();
    }
    r.take(6 * 8 + 21 * 4).unwrap();
    for i in [17, 18, 19, 0, 3] {
        assert_eq!(r.u32(), Some(i))
    }
    assert!(r.0.is_empty());
}

#[test]
fn vertical_quay_marks_only_the_foot_and_matches_adjacent_tiles() {
    fn column(left: u16) -> Vec<u8> {
        let mut q = batch(17);
        q.u32(3);
        q.f32(0.);
        q.f32(100.);
        q.u32(65 * 65);
        for y in 0..65 {
            for x in 0..65 {
                q.u16((x as f64 * 32767. / 64.).round() as u16);
                q.u16((y as f64 * 32767. / 64.).round() as u16);
                q.u16(if x <= 32 { left + 6554 } else { left });
                q.u16(0)
            }
        }
        q.u32(64 * 64 * 6);
        for y in 0..64 {
            for x in 0..64 {
                let i = y * 65 + x;
                for v in [i, i + 1, i + 65, i + 1, i + 66, i + 65] {
                    q.u32(v)
                }
            }
        }
        doubles(&mut q, &[52., 76.]);
        let out = prepare(&q.0).unwrap();
        let wall = |x: usize, y: usize| {
            let i = (y * 65 + x) * 8;
            (out[i + 6] & 1) * 2 + (out[i + 7] & 1)
        };
        for y in 1..64 {
            assert_eq!(wall(32, y), 0);
            assert_eq!(wall(33, y), 3)
        }
        (0..65).map(|x| wall(x, 0)).collect()
    }
    let edge = column(0);
    assert!(edge.contains(&3));
    assert_eq!(edge, column(30000));
    assert_eq!(edge[0], 0);
    assert_eq!(edge[64], 0);
}

#[test]
fn floor_and_lighting_are_carried_by_each_gles_vertex() {
    let mut q = batch(7);
    for n in [3, 3, 1] {
        q.u32(n)
    }
    doubles(&mut q, &[0.5, 6., 0., 1., 0., 0., 0., 0., 500., 500., 510., 500., 10.]);
    for id in [0, 0, 0, 0, 1, 2] {
        q.u32(id)
    }
    let data = prepare(&q.0).unwrap();
    let mut r = Reader(&data);
    for h in [0., 0., 16.] {
        r.take(8).unwrap();
        assert_eq!(r.f32(), Some(504.));
        assert_eq!(r.f32(), Some(h));
        assert!((0.62..=1.).contains(&r.f32().unwrap()));
    }
    assert!(r.0.is_empty());
}

#[test]
fn measured_posts_are_preserved_and_lanes_stay_free() {
    let mut q = batch(10);
    q.u32(0);
    q.u32(4 | 16);
    doubles(&mut q, &[200., 8., 30., 0., 20., 180.]);
    q.u32(4);
    doubles(&mut q, &[10., 100., 100.2, 190.]);
    let data = prepare(&q.0).unwrap();
    let mut r = Reader(&data);
    assert_eq!(r.u32(), Some(1));
    assert_eq!(r.f64(), Some(3.2));
    assert_eq!(r.f64(), Some(100. / 17.));
    assert_eq!(r.u32(), Some(2));
    for (i, s) in [(1, 100.), (2, 100.2)] {
        assert_eq!(r.u32(), Some(i));
        assert_eq!(r.f64(), Some(s));
    }
    assert_eq!(r.u32(), Some(3));
    assert_eq!(r.doubles(), Some([0., 100., 200.]));
}
