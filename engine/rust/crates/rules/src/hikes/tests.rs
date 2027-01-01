use super::gpx::{cleaned, decode, file_name, read as gpx, write as to_gpx};
use super::trail::*;
use super::walk::{follow, Point as On, Says, Walk as Walked};
use super::wire::*;
use super::{swisstopo, trail};
use crate::geo::{offset, Place};
use crate::sports::wire::Ll;
use base64::Engine;
use serde_json::{json, Value};
use std::sync::atomic::{AtomicU32, Ordering};

const TWO: &str = r#"<trkpt lat="47" lon="8"/><trkpt lat="47.01" lon="8.01"/>"#;
/// 2026-07-04, noon in Switzerland.
const NOON: f64 = 1_783_159_200_000.;

fn p(lon: f64, lat: f64) -> Ll {
    Ll([lon, lat])
}
fn at(east: f64, north: f64) -> Ll {
    let p = offset(Place { lat: 47., lon: 8. }, east, north);
    Ll([p.lon, p.lat])
}
fn pt(ll: Ll, height: Option<f64>) -> Point {
    Point { ll, height }
}
fn bare(points: Vec<Point>) -> Trail {
    Trail { points, ..Trail::default() }
}
fn line(n: usize, lat: f64) -> Vec<Point> {
    (0..n).map(|i| pt(p(8., lat + i as f64 / 1e5), None)).collect()
}
fn with(heights: &[Option<f64>]) -> Trail {
    bare(heights.iter().enumerate().map(|(i, h)| pt(p(8., 47. + i as f64 / 1e3), *h)).collect())
}
fn near(a: f64, b: f64, within: f64) -> bool {
    (a - b).abs() <= within
}
fn in_gpx(body: &str) -> Option<super::gpx::Gpx> {
    gpx(&format!("<gpx>{body}</gpx>"))
}
fn name(xml: &str) -> String {
    gpx(xml).expect("a track").name
}

// MARK: GPX files

#[test]
fn tracks_and_routes() {
    let t = gpx(r#"<?xml version="1.0"?><gpx><metadata><name>File</name></metadata><trk><name>Gurten &amp; back</name><trkseg><trkpt lat="46.919" lon="7.439"><ele>560.5</ele></trkpt><trkpt lon='7.440' lat='46.920'/></trkseg><trkseg><trkpt lat="46.921" lon="7.441"><ele>600</ele><time>x</time></trkpt></trkseg></trk></gpx>"#).unwrap();
    assert_eq!(t.name, "Gurten & back");
    assert_eq!(t.trail.points.iter().map(|p| p.height).collect::<Vec<_>>(), [Some(560.5), None, Some(600.)]);
    assert!(t.trail.points[1].ll == p(7.44, 46.92) && t.trail.starts == [2]);
    let r = in_gpx(r#"<metadata><name><![CDATA[Rundweg]]></name></metadata><rte><rtept lat="47" lon="8"/><rtept lat="47.01" lon="8.01"/></rte>"#).unwrap();
    assert!(r.name == "Rundweg" && r.trail.points.len() == 2);
    let both = r#"<gpx><trk><name>Rec</name><trkseg/></trk><rte><name>Plan</name><rtept lat="47" lon="8"/><rtept lat="47.1" lon="8.1"/></rte></gpx>"#;
    assert_eq!(name(both), "Plan");
    for none in [r#"<wpt lat="47" lon="8"/>"#, r#"<trkpt lat="91" lon="8"/><trkpt lat="x" lon="8"/>"#, ""] {
        assert!(in_gpx(none).is_none());
    }
    assert!(gpx("not xml").is_none() && gpx("").is_none());
}

#[test]
fn comments_cdata_and_prefixes() {
    let c = in_gpx(&format!(r#"<!-- <name>Old</name> <trkpt lat="10" lon="10"/> --><trk><name>Real</name><trkseg>{TWO}</trkseg></trk>"#)).unwrap();
    assert!(c.name == "Real" && c.trail.points.len() == 2);
    let g = gpx(r#"<gpx:gpx xmlns:gpx="x"><gpx:trk><gpx:name><![CDATA[A &amp; B]]></gpx:name><gpx:trkseg><gpx:trkpt lat="47" lon="8"><gpx:ele >1000,5</gpx:ele ></gpx:trkpt ><gpx:trkpt lat="0" lon="0"/><gpx:trkpt lat="47.1" lon="8.1"/></gpx:trkseg></gpx:trk></gpx:gpx>"#).unwrap();
    assert!(g.name == "A &amp; B" && g.trail.points.iter().map(|p| p.height).eq([Some(1000.5), None]));
    // CDATA with points in it, and a file cut off inside one
    let d = gpx(concat!(
        r#"<gpx><metadata><desc><![CDATA[<trkpt lat="10" lon="10"/>]]></desc></metadata><trk><name><![CDATA[Real]]></name><trkseg>"#,
        r#"<trkpt lat="47" lon="8"><desc><![CDATA[<p>see <trkpt lat="40" lon="2"></trkpt></p>]]></desc></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>"#,
        r#"<extensions><![CDATA[<trkpt lat="45" lon="5"/><trkpt lat="45.1" lon="5.1"/>"#
    ));
    let d = d.unwrap();
    assert!(d.name == "Real" && d.trail.points.iter().map(|p| p.ll[1]).eq([47., 47.01]));
    let e = in_gpx(r#"<metadata><desc><![CDATA[<trk><name>Old</name>]]></desc></metadata><trk><name>Real</name><trkseg><trkpt lat="47" lon="8"><ele>5<![CDATA[00]]></ele></trkpt><trkpt lat="47.01" lon="8.01"/></trkseg></trk>"#).unwrap();
    assert!(e.name == "Real" && e.trail.points[0].height == Some(500.));
    let n = in_gpx(r#"<trk><trkseg><trkpt lat="47" lon="8"><name>Bench</name></trkpt><trkpt lat="" lon=""/><trkpt lat="47.01" lon="8.01"/></trkseg></trk><metadata><name>A &#9999999; &toString; b</name></metadata>"#).unwrap();
    assert!(n.trail.points.len() == 2 && n.name == "A &#9999999; &toString; b", "{}", n.name);
}

#[test]
fn names() {
    for (body, want) in [
        ("<metadata><author><name>Max</name></author></metadata>", ""),
        (r#"<metadata><link href="a"/><name>Gurten</name><link href="b"><text>B</text></link></metadata>"#, "Gurten"),
        (r#"<metadata/><wpt lat="47" lon="8"><name>Parking</name></wpt>"#, ""),
        (r#"<metadata><time>t</time></metadata ><wpt lat="47" lon="8"><name>Parking</name></wpt>"#, ""),
        ("<metadata><desc><![CDATA[Note <!-- unfinished]]></desc><name>Rigi</name></metadata>", "Rigi"),
        ("<metadata><name>Tour: <![CDATA[A & B]]> &amp; C</name></metadata>", "Tour: A & B & C"),
        ("<metadata><x:name-en>Wrong</x:name-en><name>Right</name></metadata>", "Right"),
        ("<metadata><desc><![CDATA[<trk><name>Old</name>]]></desc></metadata>", ""),
    ] {
        assert_eq!(in_gpx(&format!("{body}<trk><trkseg>{TWO}</trkseg></trk>")).unwrap().name, want, "{body}");
    }
    let seg = format!("<trkseg>{TWO}</trkseg>");
    for (xml, want) in [
        (format!("<gpx><trk><extensions><x:c>M</x:c></extensions><name>Garmin</name>{seg}</trk></gpx>"), "Garmin"),
        (format!(r#"<gpx version="1.0"><name>Napf</name><trk>{seg}</trk></gpx>"#), "Napf"),
        (format!("<g:gpx><g:metadata><g:author><g:name>Max</g:name></g:author></g:metadata><g:trk>{seg}</g:trk></g:gpx>"), ""),
        (format!(r#"<g:gpx version="1.0"><g:wpt lat="47" lon="8"><g:name>Parking</g:name></g:wpt><g:trk>{seg}</g:trk></g:gpx>"#), ""),
        (format!("<gpx><trk><link href=\"x\"><text>no</text></link ><author/><extensions><name>no</name></extensions><name>Yes</name >{seg}</trk></gpx>"), "Yes"),
        (format!("<gpx><trk><name>Gr&#xFC;ebli &#48;</name>{seg}</trk></gpx>"), "Grüebli 0"),
    ] {
        assert_eq!(name(&xml), want, "{xml}");
    }
}

#[test]
fn the_gaps_are_not_walked() {
    let pt = |lat: f64| format!(r#"<trkpt lat="{lat}" lon="8"/>"#);
    let seg = |lats: &[f64]| format!("<trkseg>{}</trkseg>", lats.iter().map(|l| pt(*l)).collect::<String>());
    let (a, b) = (seg(&[47., 47.01]), seg(&[47.11, 47.12]));
    for body in [
        format!("<trk>{a}{b}</trk>"),
        format!("<trk>{a}</trk><trk>{b}</trk>"),
        format!("<trk>{}</trk>", seg(&[47., 47.01, 47.02])),
        format!(r#"<trk>{a}<trkseg><trkpt lat="0" lon="0"/>{}{}</trkseg></trk>"#, pt(47.11), pt(47.12)),
        r#"<rte><rtept lat="47" lon="8"/><rtept lat="47.02" lon="8"/></rte>"#.into(),
    ] {
        assert!(near(in_gpx(&body).unwrap().trail.km(), 2.224, 0.01), "{body}");
    }
}

/// Whatever is in them: no file takes more than a few times longer than another of its size.
#[test]
fn broken_and_long_files_are_read_in_one_pass() {
    let start = std::time::Instant::now();
    assert!(in_gpx(&format!("<trk><trkseg>{}</trkseg></trk>", "<trkpt ".repeat(100_000))).is_none());
    let ele = "<ele ".repeat(100_000);
    assert!(in_gpx(&format!(r#"<trk><trkseg><trkpt lat="47" lon="8.1">{ele}</trkpt>{TWO}</trkseg></trk>"#)).is_some());
    assert!(in_gpx(&r#"<trkpt lat="47" lon="8">"#.repeat(40_000)).is_none());
    let point = |i: i32| format!(r#"<!-- c {i} --><trkpt lat="47.{i}" lon="8"><desc><![CDATA[d]]></desc></trkpt>"#);
    let points: String = (0..4000).map(point).collect();
    let many = in_gpx(&format!("<trk><trkseg>{points}{}</trkseg></trk>", "<!-- x -->".repeat(60_000)));
    assert_eq!(many.unwrap().trail.points.len(), 4000);
    for piece in ["<name>", "<link ", "<link>", "<author><name>", "</link ", "<name ", "&#", "(", " - ", " "] {
        let many = piece.repeat(20_000 / piece.len());
        in_gpx(&format!("<trk>{many}<trkseg>{TWO}</trkseg></trk>"));
        title(&format!("A (b - c{many}d)"));
    }
    // text in CDATA is escaped, but that does not make a large file many times as large
    let desc = format!("<desc><![CDATA[{}]]></desc>", "&<trkpt>".repeat(200_000));
    assert!(cleaned(&desc).len() < desc.len() + 1_000_010);
    assert!(start.elapsed().as_secs() < 20);
}

#[test]
fn encodings() {
    let s = "<gpx><trk><name>Grüebli</name></trk></gpx>";
    let old = |s: &str| s.chars().map(|c| c as u8).collect::<Vec<_>>();
    let wide = |mark: [u8; 2], of: fn(u16) -> [u8; 2]| [mark.to_vec(), s.encode_utf16().flat_map(of).collect()].concat();
    assert_eq!(decode(&wide([0xff, 0xfe], u16::to_le_bytes)), s);
    assert_eq!(decode(&wide([0xfe, 0xff], u16::to_be_bytes)), s);
    let (latin, lying) = (r#"<?xml version="1.0" encoding="ISO-8859-1"?>"#, r#"<?xml version="1.0" encoding="utf-16"?>"#);
    assert_eq!(decode(&old(&format!("{latin}{s}"))), format!("{latin}{s}"));
    assert_eq!(decode(&old(s)), s);
    assert_eq!(decode(format!("{lying}{s}").as_bytes()), format!("{lying}{s}"));
    assert_eq!(decode(&[&[0xef, 0xbb, 0xbf], s.as_bytes()].concat()), s);
    assert_eq!(decode(&[0x80, 0x20, 0xe9]), "€ é");
}

/// A winding way of points about 2.5 m apart, and a file of parts of it.
fn winding(count: usize) -> Vec<Point> {
    let at = |i: usize| (i as f64, 46.5 + i as f64 * 1e-5);
    (0..count).map(at).map(|(n, lat)| pt(p(8. + (n / 40.).sin() * 1e-3, lat), Some(1000. + 200. * (n / 500.).sin()))).collect()
}
fn in_parts(parts: &[&[Point]]) -> Trail {
    let point = |p: &Point| format!("<trkpt lat=\"{}\" lon=\"{}\"><ele>{}</ele></trkpt>", p.ll[1], p.ll[0], p.height.unwrap_or(0.));
    let part = |part: &&[Point]| format!("<trkseg>{}</trkseg>", part.iter().map(point).collect::<String>());
    in_gpx(&format!("<trk>{}</trk>", parts.iter().map(part).collect::<String>())).unwrap().trail
}

/// Pauses, each going on `gap` points further; and segments that go on where the last one ended (gap 0).
#[test]
fn a_hike_with_many_parts_stays_as_long() {
    for (count, size, gap) in [(61, 100, 8), (201, 40, 0), (201, 40, 8), (500, 40, 0), (500, 10, 8), (1920, 15, 0), (1920, 15, 4)] {
        let what = format!("{count} parts of {size}, {gap} apart");
        let way = winding(count * (size + gap) + 1);
        let last = if gap == 0 { size } else { size - 1 };
        let parts: Vec<&[Point]> = (0..count).map(|n| n * (size + gap)).map(|from| &way[from..=from + last]).collect();
        let walked: f64 = parts.iter().map(|p| bare(p.to_vec()).km()).sum();
        let hike = in_parts(&parts).kept();
        assert_eq!(hike.points.len(), MAX_POINTS, "{what}");
        assert!(near(hike.km(), walked, walked * 0.01), "{what}");
        assert_eq!(hike.starts.len(), if gap == 0 { 0 } else { count.min(500) - 1 }, "{what}");
        // (1920 parts are more than are kept: the smallest gaps among them count as walked)
        let about = walked * if count == 1920 && gap > 0 { 0.35 } else { 0.03 };
        assert!(near(hike.parts().map(|p| bare(p.to_vec()).km()).sum(), walked, about), "{what}");
        let back = gpx(&to_gpx("A", "", &hike)).unwrap().trail.kept();
        assert!(near(back.km(), walked, about), "exported: {what}");
        let (profile, _) = hike.own_heights().unwrap();
        assert!(profile.samples.len() <= 300 && near(profile.samples.last().unwrap().km, walked, about), "{what}");
    }
}

#[test]
fn written_and_read_again() {
    let trail = Trail { points: vec![pt(p(8., 47.), Some(800.04)), pt(p(8., 47.01), None), pt(p(8., 47.02), None), pt(p(8., 47.03), None)], gap: 1.112, starts: vec![2] };
    let text = to_gpx("A < B & C\u{7}", "Trub – Napf", &trail);
    assert!(text.contains("<name>A &lt; B &amp; C (Trub - Napf)</name>") && text.matches("<trkseg>").count() == 2);
    assert!(text.contains(r#"<trkpt lat="47.000000" lon="8.000000"><ele>800.0</ele></trkpt>"#), "{text}");
    let back = gpx(&text).unwrap();
    assert!(title(&back.name) == ("A < B & C".into(), "Trub – Napf".into()) && back.trail.starts == [2]);
    assert_eq!(file_name("Weg 3: Bern/Thun"), "Weg 3 Bern Thun.gpx");
    assert_eq!((file_name("..hidden"), file_name(" / ")), ("hidden.gpx".into(), "Hike.gpx".into()));
}

// MARK: Lines and heights

#[test]
fn signs_and_titles() {
    let tier = |id: &str| sign(id).map(|s| (s.number, s.tier));
    assert_eq!(tier("s:2.09"), Some((2, Tier::National)));
    assert_eq!((tier("s:38.01"), tier("s:379.00")), (Some((38, Tier::Regional)), Some((379, Tier::Local))));
    assert!(tier("g:abc").is_none() && tier("s:x").is_none() && tier("s:0.1").is_none());
    for (label, name, stretch) in [
        ("Gantrisch-Panoramaweg (Plaffeien (Zollhaus) - Gurnigelbad)", "Gantrisch-Panoramaweg", "Plaffeien (Zollhaus) – Gurnigelbad"),
        ("Aareweg", "Aareweg", ""),
        ("(Only brackets)", "(Only brackets)", ""),
        ("Säntis (2502 m)", "Säntis (2502 m)", ""),
        ("Track (1)", "Track (1)", ""),
        ("N (A  -  B - C-D - )", "N", "A – B – C-D – "),
    ] {
        assert_eq!(title(label), (name.into(), stretch.into()));
    }
}

#[test]
fn thinning() {
    let all: Vec<usize> = (0..1000).collect();
    let few = thin(&all, 10);
    assert!(few.len() == 10 && few[0] == 0 && few[9] == 999);
    assert_eq!(thin(&[1, 2], 10), [1, 2]);
    assert!(thinned(&line(2, 47.), 1).len() == 1 && thinned(&line(1, 47.), 0).is_empty());
    let points: Vec<_> = line(8995, 47.).into_iter().enumerate().map(|(i, p)| pt(p.ll, (i % 6 != 0).then_some(500. + i as f64 / 10.))).collect();
    let kept = thinned(&points, 1500);
    assert!(kept.len() == 1500 && kept[0].ll == points[0].ll && kept[1499].ll == points[8994].ll);
    for p in kept {
        assert!(near(p.height.unwrap(), 500. + (p.ll[1] - 47.) * 1e4, 1.), "a height from beside it");
    }
    assert!(thinned(&line(3000, 47.), 1500).iter().all(|p| p.height.is_none()));
    // hikes of the web and Android have the gap but not where it is
    let long = Trail { points: [line(3000, 47.), line(3, 47.5)].concat(), gap: 0.47 * 111.195, starts: vec![] };
    assert!(near(long.kept().km(), long.km(), 0.05));
}

#[test]
fn the_parts_share_the_points() {
    // the first and last of each stay; the longer one gets more, a short one no more than it has
    let parts = [line(3000, 47.), line(3, 47.5), line(1000, 47.6), line(1, 47.8)];
    let all = parts.concat();
    let fewer = |all: &[Point], starts: &[usize], max| thin_in_parts(all, starts, max, |p| p.ll, thin);
    let (few, starts) = fewer(&all, &[3000, 3003, 4003], 100);
    let t = Trail { points: few, gap: 0., starts: starts.clone() };
    let ends = |p: &[Point]| [p[0], p[p.len() - 1]];
    assert_eq!(t.parts().map(ends).collect::<Vec<_>>(), parts.iter().map(|p| ends(p)).collect::<Vec<_>>());
    assert!(t.points.len() == 100 && starts[1] - starts[0] == 2 && starts[0] > 2 * (starts[2] - starts[1]));
    assert_eq!(fewer(&all, &[3000, 3003, 4003], 9).1.len(), 2, "the widest gaps stay");
    assert_eq!(fewer(&vec![pt(p(8., 47.), None); 50], &[20], 10).0.len(), 10, "all in one place");
}

#[test]
fn joins_the_parts() {
    let of = |parts: &[&[f64]]| {
        let parts = parts.iter().map(|l| l.iter().map(|x| p(*x, 0.)).collect()).collect();
        join(parts).iter().map(|p| p[0]).collect::<Vec<_>>()
    };
    assert_eq!(of(&[&[0., 1.], &[2., 1.], &[-1., 0.]]), [-1., 0., 0., 1., 1., 2.]);
    assert_eq!(of(&[&[0., 1.], &[], &[2., 3.], &[1., 2.]]), [0., 1., 1., 2., 2., 3.]);
    assert!(of(&[]).is_empty());
}

#[test]
fn figures() {
    assert_eq!(climb([500., 501., 500., 501., 500.]), (0, 0));
    assert_eq!(climb([500., 600., 550., 700.]), (250, 50));
    assert_eq!((minutes(8., 0, 0), minutes(4., 600, 0)), (120., 150.));
    assert_eq!([152., 120., 2.].map(rounded), [150, 120, 5]);
    assert!(near(bare(vec![pt(p(7.44, 46.95), None), pt(p(7.44, 46.96), None)]).km(), 1.112, 0.01));
    let c = swisstopo::lv95(p(7.438632495, 46.951082877));
    assert!(near(c[0], 2_600_000., 2.) && near(c[1], 1_200_000., 2.));
}

#[test]
fn profiles() {
    for none in [&[Some(0.); 3][..], &[Some(512.); 2], &[]] {
        assert!(with(none).own_heights().is_none(), "heights all the same are no heights");
    }
    let (p, _) = with(&[Some(0.), Some(0.), None, Some(5.)]).own_heights().unwrap();
    let all = |p: &Profile| p.samples.iter().map(|s| s.height).collect::<Vec<_>>();
    assert!(all(&p) == [0., 0., 5.] && near(p.samples[2].km, 0.3336, 0.001) && near(p.end, 0.3336, 0.001));
    assert!(all(&p.reversed()) == [5., 0., 0.] && near(p.reversed().samples[1].km, 0.2224, 0.001));
    assert_eq!((p.up, p.reversed().up, p.reversed().down), (5, 0, 5));
    let holes: Vec<_> = (0..1496).map(|i| (i == 0 || i % 5 != 0).then_some(500. + f64::from(i))).collect();
    assert_eq!(with(&holes).own_heights().unwrap().0.samples.len(), 300);
    let enough = |missing: usize| with(&[vec![Some(1.); 4], vec![Some(5.); 5 - missing], vec![None; missing]].concat()).own_heights().unwrap().1;
    assert!(enough(1) && !enough(2));
    let m = with(&[None; 3]).heights(&[(0., 500.), (0.5, 520.), (1., 510.)]).unwrap();
    assert!(near(m.samples[1].ll[1], 47.001, 1e-6) && (m.low, m.high, m.up, m.down) == (500., 520., 20, 10));
    assert!(with(&[None; 2]).heights(&[(0., 500.)]).is_none());
}

/// 1 km straight in 2 points, then 1 km of bends in 598 that the line swisstopo is asked along cuts short.
#[test]
fn heights_are_where_they_were_measured() {
    let bend = |i: usize| pt(at((i % 2) as f64 * 1.5, 1000. + i as f64 * 0.7), Some(500. + i as f64));
    let hike = bare(std::iter::once(pt(p(8., 47.), None)).chain((0..598).map(bend)).collect());
    let all = 1000. + 597. * 0.7;
    let m = hike.heights(&[0., 500., 1000., all].map(|d| (d / all, 500.))).unwrap();
    let (own, _) = hike.own_heights().unwrap();
    assert!(hike.km() > 1.9);
    for (s, want) in m.samples.iter().zip([0., 0.5, 1., hike.km()]) {
        assert!(near(s.km, want, 0.02), "{} {want}", s.km);
    }
    assert!(near(m.samples[3].km, hike.km(), 1e-9) && near(own.samples[0].km, 1., 0.01));
    assert!(near(own.samples.last().unwrap().km, hike.km(), 1e-9));
}

/// Two parts of 10 km, 30 km and 500 m of height apart.
#[test]
fn a_gap_is_not_in_the_profile() {
    let part = |lat: f64, h: f64| -> Vec<Point> { (0..=100).map(f64::from).map(|i| pt(p(8., lat + i * 9e-4), Some(h + i))).collect() };
    let hike = in_parts(&[&part(46., 500.), &part(46.36, 1100.)]).kept();
    assert!(near(hike.km(), 20., 0.1));
    let (own, _) = hike.own_heights().unwrap();
    // (as swisstopo answers: along the whole line, the gap too)
    let share = |i: i32| f64::from(i) / 299.;
    let height = |s: f64| if s < 0.2 { 500. + s * 500. } else if s > 0.8 { 1100. + (s - 0.8) * 500. } else { 3000. };
    let measured = hike.heights(&(0..300).map(share).map(|s| (s, height(s))).collect::<Vec<_>>()).unwrap();
    for p in [&own, &own.reversed(), &measured, &measured.reversed()] {
        assert!(near(p.samples.last().unwrap().km, 20., 0.3) && p.high < 1201. && p.starts.len() == 1);
        assert!(near(f64::from(p.up + p.down), 200., 12.) && p.up.min(p.down) == 0);
        assert!(p.samples.windows(2).all(|s| s[0].km <= s[1].km));
    }
    assert_eq!(own.reversed().reversed().starts, own.starts);
    // (kept before the apps wrote where the parts begin: as before)
    let old = Trail { starts: vec![], ..hike };
    let (p, _) = old.own_heights().unwrap();
    assert!(near(p.samples.last().unwrap().km, 50., 0.2) && p.up > 600);
}

/// Many short pauses do not eat the climb: what is less than the noise goes on into the next part.
#[test]
fn pauses_keep_the_climb() {
    let points: Vec<_> = (0..200).map(f64::from).map(|i| pt(p(8., 47. + i / 1e4), Some(500. + i))).collect();
    let up = |starts: Vec<usize>| f64::from(Trail { points: points.clone(), gap: 0., starts }.own_heights().unwrap().0.up);
    assert!(near(up(vec![]), 198., 2.));
    assert!(near(up((2..200).step_by(2).collect()), 99., 3.), "each of the 99 pauses hides one metre");
}

/// Heights there are not on Earth are none: they would not fit the figures.
#[test]
fn heights_off_the_earth() {
    for odd in ["1e20", "-1e20", "1e308", "1e400", "10000.1", "-501"] {
        let points = [("47", odd), ("47.01", "500"), ("47.02", "650"), ("47.03", odd)];
        let points = points.map(|(lat, h)| format!("<trkpt lat=\"{lat}\" lon=\"8\"><ele>{h}</ele></trkpt>")).concat();
        let t = in_gpx(&format!("<trk><trkseg>{points}</trkseg></trk>")).unwrap().trail.kept();
        assert!(t.points.iter().map(|p| p.height).eq([None, Some(500.), Some(650.), None]), "{odd}");
        let (p, _) = t.own_heights().unwrap();
        assert_eq!((p.up, p.down, p.low, p.high), (150, 0, 500., 650.));
    }
    // one kept by a version that let them in
    for odd in ["1e20", "-1e308"] {
        let (hikes, is_whole) = trail::read(&format!(r#"[{{"id":"g:1","name":"A","stretch":"","gapKm":-1e300,"points":[[8,47,{odd}],[8,47.01,500],[8,47.02,650]]}}]"#));
        assert!(is_whole && hikes[0].trail.points[0].height.is_none());
        assert_eq!(minutes(hikes[0].trail.km(), 0, 0), 33.);
    }
}

#[test]
fn kept_hikes_of_all_versions() {
    let text = r#"[{"id":"g:1","name":"A","stretch":"X – Y","gapKm":0.3,"starts":[2],"points":[[8.0,47.0],[8.0,47.1,500.0],[8.0,47.2],[8.0,47.3]]}]"#;
    let (hikes, is_whole) = trail::read(text);
    assert!(is_whole && hikes[0].trail.starts == [2] && hikes[0].trail.gap == 0.3);
    assert_eq!(serde_json::from_str::<Value>(&trail::write(hikes.iter())).unwrap(), serde_json::from_str::<Value>(text).unwrap());
    let damaged = r#"[{"id":"g:1","name":"A","stretch":"","points":[[8,47],[8,47.1,500]]},{"id":"s:1","name":"A","stretch":"","points":[[8,47],[8,47.1]]},{"id":"g:2","name":"A","stretch":"","points":[[8,97],[8,47.1]]},5]"#;
    let (hikes, is_whole) = trail::read(damaged);
    assert!(hikes.iter().map(|h| h.id.as_str()).eq(["g:1"]) && !is_whole);
    assert!(!trail::read("{}").1 && !trail::read("[").1 && trail::read("").1);
    let odd = r#"[{"id":"g:1","name":"A","stretch":"","starts":[5],"points":[[8,47],[8,47.1]]}]"#;
    assert!(trail::read(odd).0[0].trail.starts.is_empty(), "no such part");
}

// MARK: swisstopo

#[test]
fn what_swisstopo_is_asked_and_answers() {
    let view = swisstopo::in_view(&crate::sports::wire::Bounds([7.4, 46.7, 7.5, 46.8]), "en");
    assert!(view.starts_with("https://api3.geo.admin.ch/rest/services/api/MapServer/identify?geometry=7.40000%2C46.70000%2C7.50000%2C46.80000&"), "{view}");
    assert!(swisstopo::by_name("Säntis & co", "de").contains("searchText=S%C3%A4ntis+%26+co") && swisstopo::by_name("x", "de").ends_with("lang=de"));
    assert!(swisstopo::route("4.12", "en").contains("/api/MapServer/ch.astra.wanderland/4.12?geometryFormat=geojson"));
    let (url, form) = swisstopo::heights(&with(&[None; 2]));
    assert!(url.ends_with("/profile.json") && form.starts_with("geom=%7B%22") && form.ends_with("&sr=2056&nb_points=300"));
    let rows = |text: &str| swisstopo::rows(text).unwrap();
    let found = rows(r#"{"results":[{"featureId":"4.12","attributes":{"label":"ViaJacobi (Wattenwil - Schwarzenburg)"}},{"featureId":"4.12","attributes":{"label":"x"}},{"featureId":"../x","attributes":{"label":"x"}}]}"#);
    assert_eq!(found.iter().map(|r| (r.id.as_str(), r.name.as_str(), r.stretch.as_str())).collect::<Vec<_>>(), [("s:4.12", "ViaJacobi", "Wattenwil – Schwarzenburg")]);
    assert_eq!(rows(r#"{"results":[{"attrs":{"featureId":38.5,"label":"<b>Aareweg</b>"}}]}"#)[0].name, "Aareweg");
    assert!(swisstopo::rows("<html>").is_none());
    let route = swisstopo::hike(r#"{"feature":{"geometry":{"type":"MultiLineString","coordinates":[[[8,47],[8,47.1]],[[8,47.2,5],[8,47.1,5]]]},"properties":{"label":"A (B - C)"}}}"#, "1.01").unwrap();
    assert!(route.trail.points.iter().map(|p| p.ll[1]).eq([47., 47.1, 47.1, 47.2]) && route.id == "s:1.01");
    assert!(swisstopo::hike(r#"{"feature":{"geometry":{"type":"LineString","coordinates":[]},"properties":{"label":"A"}}}"#, "1").is_none());
    let heights = swisstopo::heights_read(r#"[{"alts":{"COMB":555.5},"dist":0},{"alts":{"DTM25":497.5},"dist":500},{"alts":{},"dist":700},{"alts":{"COMB":1e20},"dist":800},{"alts":{"COMB":559.6},"dist":1000}]"#);
    assert_eq!(heights.unwrap(), [(0., 555.5), (0.5, 497.5), (1., 559.6)]);
}

// MARK: Along the trail

/// A trail through corners in kilometres east and north of 8, 47, with a point each 20 m.
struct Path {
    line: Vec<On>,
}
impl Path {
    fn new(corners: &[[f64; 2]]) -> Self {
        let corners = corners.iter().map(|c| pt(at(c[0] * 1000., c[1] * 1000.), None)).collect();
        let whole = Self::of(&bare(corners));
        let n = (whole.total() / 0.02).round();
        let points = (0..=n as i32).map(|i| pt(whole.at(whole.total() * f64::from(i) / n), None)).collect();
        Self::of(&bare(points))
    }
    fn of(t: &Trail) -> Self {
        Self { line: t.points.iter().zip(t.walked()).map(|(p, km)| [p.ll[0], p.ll[1], km]).collect() }
    }
    fn total(&self) -> f64 {
        self.line[self.line.len() - 1][2]
    }
    fn at(&self, km: f64) -> Ll {
        let i = self.line.partition_point(|p| p[2] < km).clamp(1, self.line.len() - 1);
        let (a, b) = (self.line[i - 1], self.line[i]);
        let t = ((km - a[2]) / (b[2] - a[2])).clamp(0., 1.);
        p(a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t)
    }
}
fn beside(ll: Ll, east: f64, north: f64) -> Ll {
    let o = offset(Place { lat: ll[1], lon: ll[0] }, east, north);
    p(o.lon, o.lat)
}
struct Going<'a> {
    path: &'a Path,
    walk: Option<Walked>,
    steps: i32,
    /// Kilometres left after each fix, negative towards the start.
    seen: Vec<Option<f64>>,
}
impl<'a> Going<'a> {
    fn new(path: &'a Path) -> Self {
        Self { path, walk: None, steps: 0, seen: vec![] }
    }
    fn seen(&self) -> f64 {
        self.walk.as_ref().map_or(1e12, |w| w.seen)
    }
    fn fix(&mut self, ll: Ll, acc: f64, after: f64) -> &mut Self {
        let t = self.seen() + after * 1000.;
        self.walk = follow(&self.path.line, self.path.total(), self.walk.take(), Fix { t, ll, acc });
        let now = self.left();
        self.seen.push(now);
        self
    }
    fn says(&self) -> Option<Says> {
        self.walk.as_ref().map(|w| w.says(self.path.total(), w.seen))
    }
    fn left(&self) -> Option<f64> {
        match self.says()? {
            Says::At { left, reverse, .. } => Some(if reverse { -left } else { left }),
            _ => None,
        }
    }
    fn is_off(&self) -> bool {
        matches!(self.says(), Some(Says::At { off: true, .. } | Says::Somewhere(true)))
    }
    /// 4 km/h, a fix every 10 s and a few metres off. `gap`: how long the phone was away before (s).
    fn go(&mut self, from: f64, to: f64, gap: f64) -> &mut Self {
        let n = ((to - from).abs() / (4. / 360.)).round().max(1.);
        for k in 0..=n as i32 {
            self.steps += 1;
            let i = f64::from(self.steps);
            let ll = beside(self.path.at(from + (to - from) * f64::from(k) / n), 6. * i.sin(), 6. * (i * 1.7).cos());
            self.fix(ll, 10., if k == 0 { gap } else { 10. });
        }
        self
    }
    fn text(&self) -> String {
        match self.left() {
            None => "unsure".into(),
            Some(left) => format!("{:.1} {}{}", left.abs() + 0., if left.is_sign_negative() { "back" } else { "on" }, if left.abs() < 0.05 { ", there" } else { "" }),
        }
    }
}
fn after(path: &Path, ways: &[(f64, f64, f64)]) -> String {
    let mut g = Going::new(path);
    for &(from, to, gap) in ways {
        g.go(from, to, gap);
    }
    g.text()
}
fn round_trip() -> Path {
    Path::new(&[[0., 0.], [2., 0.], [2., 2.], [0., 2.], [0., 0.]]) // 8 km
}
fn there_and_back() -> Path {
    Path::new(&[[0., 0.], [4., 0.], [0., 0.]]) // 4 km each
}

#[test]
fn what_is_left_on_a_loop_there_and_back_and_between_hairpins() {
    let (round, back) = (round_trip(), there_and_back());
    let hairpin = Path::new(&[[0., 0.], [1., 0.], [1., 0.03], [0., 0.03], [0., 0.06], [1., 0.06]]); // 3 legs 30 m apart
    let legs = [[-0.5, 0.], [0.15, 0.], [0.15, 0.015], [0., 0.015], [0., 0.03], [0.15, 0.03], [0.15, 0.045], [0., 0.045], [0., 0.06], [0.5, 0.06]];
    let zigzag = Path::new(&legs); // legs 150 m long, 15 m apart
    for (from, to, want) in [(0., 0., "8.0 on"), (0., 3., "5.0 on"), (0., 8., "0.0 on, there"), (8., 7., "7.0 back"), (5., 6., "2.0 on"), (6., 5., "5.0 back"),
        // halfway, both ways have the same way left, but not the same climb: not said before they move
        (4., 4., "unsure"), (4., 4.2, "3.8 on"), (4., 3.8, "3.8 back")] {
        assert_eq!(after(&round, &[(from, to, 10.)]), want, "{from} to {to}");
    }
    for (from, to, want) in [(0., 0., "8.0 on"), (0., 3., "5.0 on"), (0., 5., "3.0 on"), (0., 8., "0.0 on, there"), (2., 2., "unsure"), (2., 2.2, "5.8 on"), (6., 6.2, "1.8 on")] {
        assert_eq!(after(&back, &[(from, to, 10.)]), want, "{from} to {to}");
    }
    // at the far end of the trail, then back the way they came
    let mut g = Going::new(&round);
    g.go(4., 8., 10.).go(8., 8., 10.).go(8., 7.8, 10.);
    let there = g.seen.iter().position(|l| l.is_some_and(|l| l.abs() < 0.05)).unwrap();
    assert!(g.seen[there..].iter().flatten().all(|l| l.is_sign_negative() || *l < 0.15) && g.text() == "7.8 back");
    // turned round before the far end: what is left is the way back, not the way on
    assert_eq!(after(&back, &[(0., 3., 10.), (3., 2., 10.)]), "2.0 back");
    assert_eq!((after(&hairpin, &[(0., 1.56, 10.)]), after(&hairpin, &[(0., 2.56, 10.)])), ("1.5 on".into(), "0.5 on".into()));
    // never a wrong number on the way
    for (path, to) in [(&round, 8.), (&back, 8.), (&hairpin, 3.06), (&zigzag, 1.66)] {
        let mut g = Going::new(path);
        g.go(0., to, 10.);
        let n = (g.seen.len() - 1) as f64;
        let wrong = g.seen.iter().enumerate().filter(|(k, l)| l.is_some_and(|l| (path.total() - to * *k as f64 / n - l).abs() > 0.12));
        assert!(wrong.count() == 0 && g.seen.iter().flatten().count() > g.seen.len() * 9 / 10);
    }
}

#[test]
fn out_of_the_pocket() {
    let (round, back) = (round_trip(), there_and_back());
    let gone = |path: &Path, from: f64, to: f64, then: f64, end: f64, gap: f64| after(path, &[(from, to, 10.), (then, end, gap)]);
    // away for 45 min: 3 km on, past the far end; or for 5 min only: 300 m on, still before it
    assert_eq!(gone(&back, 0., 1., 4., 4., 2700.), "4.0 on");
    assert_eq!(gone(&back, 0., 2.8, 5.8, 5.8, 2700.), "2.2 on");
    assert_eq!(gone(&back, 0., 3.4, 3.7, 3.7, 270.), "4.3 on");
    // ten minutes later at a place passed both ways: on after a rest, or on the way back? Not said until they walk on
    assert_eq!(gone(&back, 0., 3.5, 3.6, 3.6, 600.), "unsure");
    assert_eq!(gone(&back, 0., 3.5, 3.6, 3.8, 600.), "4.2 on");
    assert_eq!(gone(&back, 0., 3.5, 4.4, 4.6, 600.), "3.4 on");
    // opened at a loop's start, then in the pocket: walked the other way, or fast the signed way?
    assert_eq!(gone(&round, 0., 0., 5., 5., 3600.), "unsure");
    assert_eq!(gone(&round, 0., 0., 5., 4.8, 3600.), "4.8 back");
    assert_eq!(gone(&round, 0., 0., 3., 3.2, 3600.), "4.8 on");
    // ... also where the loop ends 20 m or 70 m from its start, or is a small one at the far end
    let open = Path::new(&[[0., 0.], [2., 0.], [2., 2.], [0., 2.], [0., 0.02]]);
    let summit = Path::new(&[[0., 0.], [4., 0.], [4.3, 0.3], [4.6, 0.], [4.3, -0.3], [4., 0.], [0., 0.]]);
    let wide = Path::new(&[[0., 0.], [2., 0.], [2., 2.], [0., 2.], [0., 0.07]]);
    for path in [&open, &summit, &wide] {
        assert_eq!(gone(path, 0., 0., 5., 5., 3600.), "unsure");
    }
    assert_eq!(gone(&wide, 0., 0., 5., 4.8, 3600.), "4.8 back");
    // going on to the start (or, the other way round, to the end) is not setting off again
    let whole = wide.total();
    for (from, to, y0, y1) in [(whole - 1., whole, 70., 0.), (1., 0., 0., 70.)] {
        let mut g = Going::new(&wide);
        g.go(from, to, 10.);
        for i in 0..=12 {
            g.fix(at(0., y0 + (y1 - y0) * (f64::from(i) / 7.).min(1.)), 10., 10.);
        }
        assert!(g.text().ends_with("there"), "{}", g.text());
    }
}

#[test]
fn breaks_and_off_the_trail() {
    let (round, back) = (round_trip(), there_and_back());
    // an hour later at the very place they were last seen at: on the way back by now? But a rest seen all along is no time to have walked in
    let mut later = Going::new(&back);
    later.go(0., 3.5, 10.);
    let hut = later.walk.as_ref().unwrap().at.ll;
    later.fix(hut, 10., 3600.);
    assert_eq!(later.text(), "unsure");
    let mut rest = Going::new(&back);
    rest.go(0., 3.5, 10.);
    for _ in 0..60 {
        rest.fix(hut, 10., 10.);
    }
    assert_eq!(rest.text(), "4.5 on");
    rest.seen.clear();
    rest.go(3.5, 3.7, 10.);
    assert!(rest.seen.iter().all(|l| l.is_some_and(|l| l > 4.2)));
    // an hour on a bench by the trail changes nothing
    let mut bench = Going::new(&round);
    bench.go(0., 3., 10.);
    for _ in 0..180 {
        bench.go(3., 3., 10.);
    }
    assert!(bench.seen[bench.seen.len() - 300..].iter().all(|l| l.is_some_and(|l| (l - 5.).abs() < 0.05)));
    let to_hut = |after: f64| {
        let mut g = Going::new(&round);
        g.go(0., 3., 10.).fix(beside(round.at(3.), 200., 0.), 10., after);
        g
    };
    let mut off = to_hut(300.);
    assert!(near(off.walk.as_ref().unwrap().off.unwrap(), 200., 15.) && off.is_off() && off.left().is_none());
    off.go(3.1, 3.2, 1800.);
    assert!(off.text() == "4.8 on" && !off.is_off());
    // out of the pocket beside the trail: not where they were last seen
    let unseen = |g: &Going| g.walk.as_ref().unwrap().unseen > 0.;
    let (hut, mut seen) = (to_hut(300.), to_hut(30.));
    assert!(unseen(&hut) && !unseen(&seen));
    assert!(unseen(seen.fix(beside(round.at(3.2), 200., 0.), 10., 870.)));
    // a quarter of an hour beside the trail, seen all along, then back on it 90 m earlier: not on the way back
    let mut g = Going::new(&back);
    g.go(0., 3.5, 10.);
    let ll = beside(g.walk.as_ref().unwrap().at.ll, 0., 70.);
    for _ in 0..90 {
        g.fix(ll, 10., 10.);
    }
    assert!(g.walk.as_ref().unwrap().off.unwrap() > 60.);
    g.seen.clear();
    g.go(3.41, 3.6, 10.);
    assert!(!g.is_off() && g.text() == "4.4 on" && g.seen.iter().flatten().all(|l| *l > 4.2));
    // too coarse to use, or never on the trail: nothing
    let before = g.seen();
    assert_eq!(g.fix(back.at(5.), 200., 10.).seen(), before);
    assert!(Going::new(&round).fix(beside(round.at(3.), 900., 0.), 5., 10.).walk.is_none());
}

// MARK: A session

struct App {
    id: u32,
    q: Value,
    /// What swisstopo answers. Nothing: it does not.
    web: Vec<(&'static str, String)>,
    asked: Vec<String>,
    stored: Option<String>,
    /// The device has no room.
    full: bool,
    said: Vec<String>,
    list: Value,
    hike: Value,
    last: Value,
}
fn call(q: Value) -> Value {
    serde_json::from_str(&crate::answer(&json!({"hikes":q}).to_string())).unwrap()
}
impl Drop for App {
    fn drop(&mut self) {
        call(json!({"stop":{"id":self.id}}));
    }
}
impl App {
    fn new() -> Self {
        static LAST: AtomicU32 = AtomicU32::new(80_000);
        let id = LAST.fetch_add(1, Ordering::Relaxed);
        let (last, list, hike) = (Value::Null, Value::Null, Value::Null);
        Self { id, q: json!({"id":id,"now":NOON,"speed":4.7}), web: vec![], asked: vec![], stored: None, full: false, said: vec![], list, hike, last }
    }
    fn step(&mut self, did: Value) -> &Value {
        self.q["did"] = did;
        let reply = call(json!({"step":self.q}));
        let r = reply["is"].clone();
        assert!(r.is_object(), "{reply}");
        self.q["kept"] = Value::Null;
        let fails = r["keep"].is_string() && self.full;
        if let Some(text) = r["keep"].as_str().filter(|_| !self.full) {
            self.stored = Some(text.into());
        }
        if let Some(open) = r["open"].as_str() {
            self.q["show"] = if open.is_empty() { Value::Null } else { json!(open) };
        }
        self.said.extend(r["say"].as_str().map(String::from));
        for (mine, new) in [(&mut self.list, &r["list"]), (&mut self.hike, &r["hike"])] {
            if !new.is_null() {
                *mine = new.clone();
            }
        }
        self.last = r.clone();
        if fails {
            self.step(json!({"failed":true}));
        }
        for a in r["ask"].as_array().unwrap() {
            let url = a["url"].as_str().unwrap();
            self.asked.push(url.into());
            let text = self.web.iter().find(|w| url.contains(w.0)).map(|w| w.1.clone());
            self.step(json!({"file":{"id":a["id"],"text":text}}));
        }
        if r["open"].is_string() {
            self.step(json!({}));
        }
        &self.last
    }
    fn go(&mut self) -> &Value {
        self.step(json!({}))
    }
    fn open(&mut self, id: Option<&str>) {
        self.q["show"] = json!(id);
        self.go();
    }
    fn import(&mut self, name: &str, xml: &str) {
        let bytes = base64::engine::general_purpose::STANDARD.encode(xml);
        self.step(json!({"import":{"name":name,"bytes":bytes}}));
    }
    fn names(&self, of: &str) -> String {
        self.list[of].as_array().unwrap().iter().map(|r| r["name"].as_str().unwrap()).collect::<Vec<_>>().join(", ")
    }
    fn page(&self) -> &str {
        self.last["page"].as_str().unwrap()
    }
    /// A fix so many seconds after noon, with the clock there too.
    fn fix(&mut self, ll: Ll, s: f64) -> Value {
        self.q["now"] = json!(NOON + s * 1000.);
        self.step(json!({"fixes":[{"t":NOON + s * 1000.,"ll":ll,"acc":10}]}))["walk"].clone()
    }
}
const NAPF: &str = r#"<gpx><trk><name>Napf (Trub - Napf)</name><trkseg><trkpt lat="47.00000049" lon="8"><ele>800.04</ele></trkpt><trkpt lat="47.01" lon="8"/></trkseg><trkseg><trkpt lat="47.02" lon="8"/><trkpt lat="47.03" lon="8"/></trkseg></trk></gpx>"#;
/// 1 km to the east, 2 km that nobody walked, 1 km on; 100 m up in each part and 500 m in the gap.
fn parts() -> (String, Path) {
    let part = |from: f64, low: f64| (0..=50).map(f64::from).map(move |i| pt(at(from + i * 20., 0.), Some(low + i * 2.)));
    let trail = Trail { points: part(0., 500.).chain(part(3000., 1100.)).collect(), gap: 2., starts: vec![51] };
    let path = Path::of(&trail);
    let hike = trail::Hike { id: "g:parts".into(), name: "Parts".into(), stretch: String::new(), trail };
    (trail::write([&hike].into_iter()), path)
}

#[test]
fn a_file_is_kept_opened_turned_and_deleted() {
    let mut a = App::new();
    a.import("x.gpx", NAPF);
    assert!(a.said.is_empty() && a.page() == "open" && a.names("mine") == "Napf");
    assert!(a.asked.is_empty(), "nobody is sent their track");
    let id = a.hike["id"].as_str().unwrap().to_string();
    assert!(id.starts_with("g:") && a.hike["stretch"] == "Trub – Napf" && near(a.hike["km"].as_f64().unwrap(), 2.22, 0.01));
    assert!(a.hike["parts"].as_array().unwrap().len() == 2 && a.hike["profile"].is_null() && a.hike["measuring"] == false);
    let text = call(json!({"gpx":{"id":a.id,"hike":id}}));
    assert!(text["is"]["name"] == "Napf.gpx" && text["is"]["text"].as_str().unwrap().contains("<ele>800.0</ele>"));
    a.step(json!({"tap":"reverse"}));
    assert!(a.hike["stretch"] == "Napf – Trub" && a.hike["parts"][0][0] == json!([8.0, 47.03]));
    a.step(json!({"rename":{"name":" Home ","stretch":""}}));
    // ended and opened again, it is as they left it
    let mut b = App::new();
    b.q["kept"] = json!(a.stored);
    b.import("Sunday.GPX", &NAPF.replace("Napf (Trub - Napf)", ""));
    assert_eq!((b.names("mine"), b.hike["name"].as_str()), ("Sunday, Home".into(), Some("Sunday")));
    b.open(Some(&id));
    assert!(b.hike["name"] == "Home" && b.hike["parts"][0][0] == json!([8.0, 47.03]));
    b.q["query"] = json!("sun");
    b.go();
    assert_eq!(b.names("mine"), "Sunday");
    b.step(json!({"delete":id}));
    assert!(b.page() == "none" && !b.stored.as_ref().unwrap().contains("Home"));
}

#[test]
fn files_that_cannot_be_kept() {
    let mut a = App::new();
    a.import("x.gpx", "<html>");
    a.step(json!({"import":{"name":"x.gpx","bytes":"?"}}));
    a.q["room"] = json!(100);
    a.import("x.gpx", NAPF);
    assert!(a.said == ["noTrack", "noTrack", "noRoom"] && a.stored.is_none() && a.page() == "none");
    a.q["room"] = Value::Null;
    a.import("x.gpx", NAPF);
    let (id, kept) = (a.hike["id"].as_str().unwrap().to_string(), a.stored.clone());
    a.full = true;
    a.step(json!({"tap":"reverse"}));
    assert!(a.said.last().unwrap() == "notSaved" && a.hike["stretch"] == "Trub – Napf", "as before");
    a.step(json!({"delete":id}));
    assert!(a.said.last().unwrap() == "notDeleted" && a.names("mine") == "Napf");
    a.import("y.gpx", &NAPF.replace("Napf (", "Rigi ("));
    assert!(a.said.last().unwrap() == "notKept" && a.hike["name"] == "Rigi" && a.list["mine"][0]["unsaved"] == true);
    // (it can be turned all the same, and goes with the app)
    a.step(json!({"tap":"reverse"}));
    assert!(a.said.len() == 6 && a.hike["stretch"] == "Napf – Trub" && a.stored == kept);
    a.full = false;
    a.open(Some(&id));
    a.step(json!({"tap":"reverse"}));
    assert!(!a.stored.as_ref().unwrap().contains("Rigi") && a.names("mine") == "Rigi, Napf");
    // another tab deletes all: what is only here stays
    a.q["kept"] = json!("[]");
    a.go();
    assert_eq!(a.names("mine"), "Rigi");
    // more than one could read of what is stored is put aside before it is written over
    let mut b = App::new();
    b.q["kept"] = json!("[5]");
    b.step(json!({"import":{"name":"x.gpx","bytes":base64::engine::general_purpose::STANDARD.encode(NAPF)}}));
    assert!(b.stored.is_some());
}

#[test]
fn a_damaged_list_is_told_with_the_text_that_replaces_it() {
    let id = App::new().id + 9000;
    let bytes = base64::engine::general_purpose::STANDARD.encode(NAPF);
    let r = call(json!({"step":{"id":id,"now":NOON,"kept":"[5]","did":{"import":{"name":"x","bytes":bytes}}}}));
    assert!(r["is"]["keep"].is_string() && r["is"]["damaged"] == true);
    let r = call(json!({"step":{"id":id,"now":NOON,"show":r["is"]["open"],"did":{"rename":{"name":"Y","stretch":""}}}}));
    assert!(r["is"]["damaged"] == false, "{r}");
    call(json!({"stop":{"id":id}}));
}

#[test]
fn the_routes_in_view_and_by_name() {
    let rows = |name: &str| json!({"results":[{"featureId":"4.12","attributes":{"label":name}}]}).to_string();
    let mut a = App::new();
    a.web = vec![("identify", rows("Here")), ("SearchServer", json!({"results":[{"attrs":{"featureId":"2.01","label":"Named"}}]}).to_string())];
    a.go();
    assert!(a.asked.is_empty(), "the list is not open");
    a.q["list"] = json!(true);
    a.q["view"] = json!({"bounds":[7.0,46.0,9.0,48.0],"zoom":8});
    a.go();
    assert!(a.asked.is_empty() && a.list["state"] == "far");
    a.q["view"] = json!({"bounds":[7.4,46.7,7.5,46.8],"zoom":12});
    a.go();
    a.go();
    assert!(a.asked.len() == 1 && a.names("found") == "Here" && a.list["state"] == "ready");
    // typed: asked for once they pause
    for text in ["n", "na", "nam"] {
        a.q["query"] = json!(text);
        a.go();
    }
    assert!(a.asked.len() == 1 && a.list["state"] == "looking" && near(a.last["wait"].as_f64().unwrap(), 0.3, 1e-9));
    a.q["now"] = json!(NOON + 300.);
    a.go();
    assert!(a.asked.len() == 2 && a.asked[1].contains("searchText=nam&") && a.names("found") == "Named");
    a.web.clear();
    a.q["query"] = json!("other");
    a.step(json!({"tap":"again"}));
    assert!(a.list["state"] == "lost" && a.asked.len() == 3, "at once");
    a.go();
    assert_eq!(a.asked.len(), 3);
    a.step(json!({"tap":"again"}));
    assert_eq!(a.asked.len(), 4);
}

#[test]
fn a_signed_route_and_its_heights() {
    let line: Vec<_> = (0..11).map(|i| json!([8.0, 47. + f64::from(i) / 1000.])).collect();
    let route = json!({"feature":{"geometry":{"type":"LineString","coordinates":line},"properties":{"label":"A (B - C)"}}}).to_string();
    let heights = json!([{"alts":{"COMB":500},"dist":0},{"alts":{"COMB":800},"dist":1111}]).to_string();
    let mut a = App::new();
    a.open(Some("s:2.01"));
    assert_eq!(a.page(), "lost");
    a.web = vec![("wanderland/2.01", route)];
    a.step(json!({"tap":"again"}));
    assert!(a.page() == "open" && a.hike["sign"] == json!({"number":2,"tier":"national"}) && a.hike["profile"].is_null());
    assert!(a.hike["minutes"] == 15 && a.hike["measuring"] == false);
    a.open(None);
    a.web.push(("profile.json", heights));
    a.open(Some("s:2.01"));
    assert!(a.hike["profile"]["up"] == 300 && a.hike["minutes"] == 70, "{}", a.hike);
    a.step(json!({"tap":"reverse"}));
    assert!(a.hike["profile"]["down"] == 300 && a.hike["stretch"] == "C – B" && a.stored.is_none());
    a.open(Some("s:../x"));
    assert!(a.page() == "lost" && a.asked.iter().all(|u| !u.contains("..")));
    // an answer that comes after they went on is none
    let r = call(json!({"step":{"id":a.id,"now":NOON,"show":"s:2.01"}}));
    let late = r["is"]["ask"][0]["id"].clone();
    a.open(None);
    a.step(json!({"file":{"id":late,"text":a.web[0].1}}));
    assert_eq!(a.page(), "none");
}

#[test]
fn how_far_they_are() {
    let (kept, path) = parts();
    let mut a = App::new();
    a.q["kept"] = json!(kept);
    assert!(a.fix(path.at(0.2), -200.).is_null(), "no hike is open");
    // opened on the trail, the fixes of the last minutes say at once how far it is
    a.q["now"] = json!(NOON);
    a.q["show"] = json!("g:parts");
    let recent: Vec<_> = (0..=10).map(f64::from).map(|i| json!({"t":NOON + (i - 10.) * 10_000.,"ll":path.at(0.5 + i * 0.01),"acc":10})).collect();
    a.step(json!({"fixes":recent}));
    let w = a.last["walk"].clone();
    assert!(w["stage"] == "on" && near(w["left"].as_f64().unwrap(), 1.4, 0.02) && near(w["gone"].as_f64().unwrap(), 0.6, 0.02));
    assert!(w["up"] == 140 && w["down"] == 0 && w["reverse"] == false && near(w["height"].as_f64().unwrap(), 560., 1.), "{w}");
    assert!(w["minutes"] == 40 && w["arrival"] == json!(NOON + 40. * 60_000.) && a.last["around"] == true && a.last["wait"] == 30.);
    a.q["speed"] = json!(2.35);
    a.go();
    assert_eq!(a.last["walk"]["minutes"], 75);
    a.q["speed"] = json!(4.7);
    // closed and opened again it goes on
    a.open(None);
    assert!(a.last["walk"].is_null() && a.last["around"] == false);
    a.open(Some("g:parts"));
    assert!(near(a.last["walk"]["left"].as_f64().unwrap(), 1.4, 0.02));
    a.q["now"] = json!(NOON + 600_000.);
    a.go();
    assert_eq!(a.last["walk"]["stage"], "waiting");
    // the other way: another walk
    a.step(json!({"tap":"reverse"}));
    assert!(a.last["walk"].is_null());
    a.fix(path.at(0.65), 600.);
    let w = a.fix(path.at(0.6), 645.);
    assert!(near(w["left"].as_f64().unwrap(), 0.6, 0.03) && w["reverse"] == false && w["down"] == 60, "{w}");
    a.fix(beside(path.at(0.), -5000., 0.), 4000.);
    assert_eq!(a.last["around"], false, "far from it the usual position is enough, for the battery");
    // no arrival on another day
    let late = 11. * 3600. + 50. * 60.;
    a.fix(path.at(0.65), late);
    let w = a.fix(path.at(0.6), late + 45.);
    assert!(w["arrival"].is_null() && w["minutes"].is_u64(), "{w}");
    // the permission taken away: what was known of the walk is gone
    a.q["blind"] = json!(true);
    a.go();
    assert!(a.last["walk"].is_null() && a.last["wait"].is_null());
    assert!(a.fix(path.at(0.5), late + 60.).is_null());
    a.q["blind"] = json!(false);
    a.go();
    assert!(a.last["walk"].is_null());
}

#[test]
fn the_end_of_the_trail_and_the_gap() {
    let (kept, path) = parts();
    for (from, to, up, down, left) in [(0.1, 0.5, 150, 0, 1.5), (1.9, 1.5, 0, 150, 1.5), (0.6, 1.0, 100, 0, 1.0), (1.4, 1.0, 0, 100, 1.0)] {
        let mut a = App::new();
        (a.q["kept"], a.q["show"]) = (json!(kept), json!("g:parts"));
        a.fix(path.at(from), 0.);
        let w = a.fix(path.at(to), 200.);
        let is = |k: &str, v: i32| near(w[k].as_f64().unwrap(), f64::from(v), 3.);
        assert!(is("up", up) && is("down", down) && near(w["left"].as_f64().unwrap(), left, 0.02), "{from} {to} {w}");
    }
    let mut a = App::new();
    (a.q["kept"], a.q["show"]) = (json!(kept), json!("g:parts"));
    a.fix(path.at(1.7), 0.);
    let w = a.fix(path.at(2.), 300.);
    assert!(w["stage"] == "arrived" && w["reverse"] == false && a.last["wait"].is_null(), "{w}");
    // how large the gaps are, but not where: what is left is not known, unless they are short
    for (gap, is_known) in [(2., false), (0.1, true)] {
        let mut old: Value = serde_json::from_str(&kept).unwrap();
        (old[0]["starts"], old[0]["gapKm"]) = (Value::Null, json!(gap));
        let mut a = App::new();
        (a.q["kept"], a.q["show"]) = (json!(old.to_string()), json!("g:parts"));
        a.fix(path.at(0.1), 0.);
        assert_eq!(a.fix(path.at(0.5), 200.).is_object(), is_known);
    }
}

#[test]
fn a_message_that_cannot_be_read_changes_nothing() {
    let (kept, path) = parts();
    let mut a = App::new();
    (a.q["kept"], a.q["show"]) = (json!(kept), json!("g:parts"));
    a.fix(path.at(0.2), 0.);
    a.fix(path.at(0.3), 90.);
    let wrong = call(json!({"step":{"id":a.id,"now":NOON,"did":{"fixes":[{"ll":[8.0054,47.0],"acc":"?"}]}}}))["wrong"].to_string();
    assert!(!wrong.contains("8.0") && !wrong.contains("47"), "{wrong}");
    assert!(near(a.fix(path.at(0.35), 120.)["left"].as_f64().unwrap(), 1.65, 0.02));
}
