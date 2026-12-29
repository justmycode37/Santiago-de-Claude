//! The picture of a shared trip in a message app: its line as the apps draw it, large enough to read in a chat.
use resvg::tiny_skia;
use std::{collections::HashMap, fmt::Write, sync::LazyLock};

pub const W: u32 = 1200;
pub const H: u32 = 630;
/// With more rides than this, the changes in between are only counted.
const MOST_RIDES: usize = 4;
const GROUND: &str = "#151719";
const PETROL: &str = "176B87";
const VBZ: &str = "verkehrsbetriebe zürich";
const VBZ_INFO: &str = "verkehrsbetriebe zürich info+";
const VBG: &str = "verkehrsbetriebe glattal";

pub struct Ride {
    /// "IC 1", "S3", "9"
    pub label: String,
    /// Of its badge, and of the text on it.
    pub color: (String, String),
}
/// Where one gets on, at the time it leaves, and at last where one gets off, at the time it arrives.
pub struct Stop {
    pub time: String,
    pub name: String,
}
pub struct Card {
    pub day: String,
    pub stops: Vec<Stop>,
    pub rides: Vec<Ride>,
}

/// apps/web/src/line-color-data.ts as `npm run shared` writes it.
static COLORS: LazyLock<HashMap<String, HashMap<String, String>>> =
    LazyLock::new(|| serde_json::from_str(include_str!("line-colors.json")).expect("the line colours"));
static FONTS: LazyLock<usvg::FontdbResolver> = LazyLock::new(|| {
    usvg::FontdbResolver::new(|| {
        let mut fonts = usvg::fontdb::Database::new();
        fonts.load_font_data(include_bytes!("../fonts/Geist-Medium.ttf").to_vec());
        fonts.load_font_data(include_bytes!("../fonts/Geist-SemiBold.ttf").to_vec());
        fonts
    })
});
fn tree(svg: &str) -> Option<usvg::Tree> {
    let with = usvg::Resolvers { font: &*FONTS, ..Default::default() };
    usvg::Tree::from_str(svg, &usvg::Options::default(), &with).ok()
}

fn channels(hex: &str) -> [f64; 3] {
    let n = u32::from_str_radix(hex, 16).unwrap_or(0);
    [16, 8, 0].map(|s| f64::from(n >> s & 255) / 255.0)
}
fn contrast(a: &str, b: &str) -> f64 {
    let light = |hex: &str| {
        let [r, g, b] = channels(hex).map(|v| if v <= 0.03928 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) });
        0.2126 * r + 0.7152 * g + 0.0722 * b + 0.05
    };
    let (a, b) = (light(a), light(b));
    a.max(b) / a.min(b)
}
/// `hex` as a line on the dark ground: lighter, until it is seen there (`onGround` of line-colors.ts).
fn on_dark(hex: &str) -> String {
    let c = channels(hex);
    (0..=10)
        .map(|t| {
            let [r, g, b] = c.map(|v| ((v + (0.95 - v) * f64::from(t) / 10.0) * 255.0).round() as u8);
            format!("{r:02X}{g:02X}{b:02X}")
        })
        .find(|h| contrast(h, "16191E") >= 2.6)
        .unwrap_or_else(|| "F2F3F5".into())
}

/// The colour a line is known by, and that of the text on it: `lineColorOf` of apps/web/src/line-colors.ts.
pub fn color_of(operator: &str, category: &str, number: &str, tram: bool, to: &str) -> (String, String) {
    let op = operator.trim().to_lowercase();
    let plain = |s: &str| {
        let s: String = s.split_whitespace().collect::<String>().to_uppercase();
        let cut = s.trim_start_matches('0');
        if cut.starts_with(|c: char| c.is_ascii_digit()) {
            cut.to_owned()
        } else {
            s
        }
    };
    let of = |op: &str, line: &str| COLORS.get(op).and_then(|lines| lines.get(line)).map(String::as_str);
    let zurich = || {
        if !tram || ![VBZ, VBZ_INFO, VBG].contains(&op.as_str()) {
            return None;
        }
        let (n, current) = (plain(number), if plain(number) == "12" { VBG } else { VBZ });
        match () {
            _ if n == "6" && op != VBG => Some("D89D3E"),
            _ if op == current => of(VBZ_INFO, &n),
            _ if op == VBZ_INFO => of(current, &n),
            _ => None,
        }
    };
    let mut entry = zurich()
        .or_else(|| of(&op, &plain(&format!("{category}{number}"))))
        .or_else(|| of(&op, &plain(number)))
        .filter(|_| !number.is_empty());
    if let Some(several) = entry.filter(|e| e.contains('@')) {
        entry = several
            .split('|')
            .filter_map(|l| l.split_once('@'))
            .find(|(_, ends)| ends.split(';').any(|e| e == to))
            .map(|l| l.0);
    }
    let entry = entry.or_else(|| of(&op, "*")).unwrap_or(PETROL);
    let (bg, text) = entry.split_once(' ').unwrap_or((entry, ""));
    let fg =
        [text, "FFFFFF", "14161A"].into_iter().find(|t| !t.is_empty() && contrast(bg, t) >= 4.5).unwrap_or("000000");
    (bg.into(), fg.into())
}

pub fn escape(s: &str) -> String {
    s.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;").replace('"', "&quot;")
}
fn text(x: f32, y: f32, size: f32, weight: u16, fill: &str, s: &str) -> String {
    format!(r#"<text x="{x}" y="{y}" font-size="{size}" font-weight="{weight}" fill="{fill}">{}</text>"#, escape(s))
}
fn width(size: f32, weight: u16, s: &str) -> f32 {
    let svg = format!(
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="9" height="9" font-family="Geist">{}</svg>"#,
        text(0.0, 0.0, size, weight, "#fff", s)
    );
    tree(&svg).and_then(|t| t.root().abs_bounding_box()).map_or(0.0, |b| b.right())
}
/// `s` in at most `room`: smaller down to three quarters, then cut short.
fn fitted(s: &str, size: f32, weight: u16, room: f32) -> (f32, String) {
    let wide = width(size, weight, s);
    if wide <= room {
        return (size, s.into());
    }
    let small = (size * room / wide).max(size * 0.75);
    let mut cut: Vec<char> = s.chars().collect();
    let mut said = s.to_owned();
    while cut.len() > 1 && width(small, weight, &said) > room {
        cut.pop();
        said = format!("{}…", cut.iter().collect::<String>().trim_end_matches([' ', ',', '-', '(']));
    }
    (small, said)
}

pub fn svg(card: &Card) -> Option<String> {
    let (first, last) = (card.stops.first()?, card.stops.last()?);
    if card.rides.is_empty() || card.stops.len() != card.rides.len() + 1 {
        return None;
    }
    let many = card.rides.len() > MOST_RIDES;
    // Each row: its time, its name, and the ride that leaves there.
    let count = format!("{} changes", card.rides.len() - 1);
    let mut rows: Vec<(&str, &str, Option<&Ride>)> = vec![];
    if many {
        rows.extend([
            (&*first.time, &*first.name, card.rides.first()),
            ("", &count, card.rides.last()),
            (&last.time, &last.name, None),
        ]);
    } else {
        rows.extend(card.stops.iter().enumerate().map(|(i, s)| (&*s.time, &*s.name, card.rides.get(i))));
    }
    const LEFT: f32 = 72.0;
    const RAIL: f32 = 322.0;
    const NAME: f32 = 384.0;
    let (top, bottom) = (196.0_f32, 540.0_f32);
    let step = (bottom - top) / (rows.len() - 1) as f32;
    let y = |i: usize| top + step * i as f32;
    let mut out = format!(
        r##"<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" viewBox="0 0 {W} {H}" font-family="Geist"><rect width="{W}" height="{H}" fill="{GROUND}"/>"##
    );
    out += &text(LEFT, 92.0, 38.0, 500, "#A9AFB8", &card.day);
    // The app's sign (apps/web/icons/icon.svg), without its tile.
    out += r##"<g transform="translate(1036 38) scale(1.1)" fill="#fff"><path fill-rule="evenodd" d="M20 26H44C59 26 65 31 73 41L81 52C86 59 84 64 75 64H20Q14 64 14 58V56Q14 50 20 50H32A4 4 0 0 0 32 42H20Q14 42 14 36V32Q14 26 20 26ZM44 40V46Q44 50 48 50H64Q68 50 65 46L62 42Q57 35 48 35Q44 35 44 40Z"/><rect x="14" y="70" width="70" height="6" rx="3"/></g>"##;
    for (i, (.., ride)) in rows.iter().enumerate() {
        let Some(ride) = ride else { continue };
        let _ = write!(
            out,
            r##"<path d="M{RAIL} {}V{}" stroke="#{}" stroke-width="22"/>"##,
            y(i),
            y(i + 1),
            on_dark(&ride.color.0)
        );
    }
    let last_row = rows.len() - 1;
    for (i, (time, name, ride)) in rows.iter().enumerate() {
        let end = i == 0 || i == last_row;
        let (size, weight, fill) = if end { (64.0, 600, "#FFFFFF") } else { (44.0, 500, "#C9CED6") };
        let base = y(i) + size * 0.355;
        out += &text(LEFT, base, size, weight, fill, time);
        let (r, ring) = if end { (22.0, 10.0) } else { (15.0, 7.0) };
        let _ = write!(
            out,
            r##"<circle cx="{RAIL}" cy="{}" r="{r}" fill="{GROUND}" stroke="#fff" stroke-width="{ring}"/>"##,
            y(i)
        );
        // Between two changes there is no room for a line's badge below the name: it stands behind it.
        let beside = rows.len() > 3;
        let badge = ride.map(|r| (r, fitted(&r.label, 38.0, 600, 260.0).1));
        let badge_w = badge.as_ref().map_or(0.0, |(_, l)| width(38.0, 600, l) + 40.0);
        let room = W as f32 - LEFT - NAME - if beside && badge.is_some() { badge_w + 28.0 } else { 0.0 };
        let (size, name) = fitted(name, size, weight, room);
        out += &text(NAME, y(i) + size * 0.355, size, weight, fill, &name);
        if let Some((ride, label)) = badge {
            let (x, cy) = if beside { (W as f32 - LEFT - badge_w, y(i)) } else { (NAME, y(i) + step / 2.0) };
            let (bg, fg) = &ride.color;
            let edge = if contrast(bg, "151719") < 1.6 { r##" stroke="#8B929C" stroke-width="2""## } else { "" };
            let _ = write!(
                out,
                r##"<rect x="{x}" y="{}" width="{badge_w}" height="56" rx="14" fill="#{bg}"{edge}/>"##,
                cy - 28.0
            );
            out += &text(x + 20.0, cy + 13.5, 38.0, 600, &format!("#{fg}"), &label);
        }
    }
    Some(out + "</svg>")
}

pub fn png(card: &Card) -> Option<Vec<u8>> {
    let tree = tree(&svg(card)?)?;
    let mut picture = tiny_skia::Pixmap::new(W, H)?;
    resvg::render(&tree, tiny_skia::Transform::identity(), &mut picture.as_mut());
    picture.encode_png().ok()
}

#[cfg(test)]
mod tests {
    use super::*;

    fn card(day: &str, stops: &[(&str, &str)], rides: &[(&str, &str, &str, bool)]) -> Card {
        Card {
            day: day.into(),
            stops: stops.iter().map(|&(time, name)| Stop { time: time.into(), name: name.into() }).collect(),
            rides: rides
                .iter()
                .map(|&(label, operator, line, tram)| {
                    let at = line.find(|c: char| c.is_ascii_digit()).unwrap_or(line.len());
                    Ride { label: label.into(), color: color_of(operator, &line[..at], &line[at..], tram, "") }
                })
                .collect(),
        }
    }
    const SBB: &str = "Schweizerische Bundesbahnen SBB";
    const BERN: &str = "Städtische Verkehrsbetriebe Bern";

    #[test]
    fn cards_of_every_length_are_drawn() {
        let one = card("Tue 29 Dec", &[("14:02", "Bern"), ("14:58", "Zürich HB")], &[("IC 1", SBB, "IC1", false)]);
        let two = card(
            "Tue 29 Dec",
            &[("13:47", "Bern, Zytglogge"), ("14:02", "Bern"), ("14:58", "Zürich HB")],
            &[("9", BERN, "T9", true), ("IC 1", SBB, "IC1", false)],
        );
        let four = card(
            "Tue 29 Dec",
            &[
                ("13:47", "Bern, Zytglogge"),
                ("14:02", "Bern"),
                ("15:09", "Zürich HB"),
                ("16:31", "Landquart, Bahnhof & Post <Süd>"),
                ("17:20", "Klosters-Serneus, Madrisa Talstation"),
            ],
            &[
                ("9", BERN, "T9", true),
                ("IC 1", SBB, "IC1", false),
                ("IC 3", SBB, "IC3", false),
                ("RE 13", "Rhätische Bahn", "RE13", false),
            ],
        );
        let many = card("Tue 29 Dec", &[("08:00", "Genève, gare Cornavin"); 7], &[("IC 1", SBB, "IC1", false); 6]);
        for (name, c) in [("one", one), ("two", two), ("four", four), ("many", many)] {
            let png = png(&c).unwrap();
            assert!(png.starts_with(b"\x89PNG") && png.len() < 300_000, "{name}: {}", png.len());
            if let Ok(dir) = std::env::var("CARDS") {
                std::fs::write(format!("{dir}/{name}.png"), png).unwrap();
            }
        }
        assert!(svg(&card("", &[("08:00", "Bern")], &[])).is_none());
    }

    #[test]
    fn a_line_has_the_colour_it_is_known_by() {
        assert_eq!(color_of(BERN, "T", "9", true, ""), ("FDC300".into(), "14161A".into()));
        assert_eq!(color_of(SBB, "IC", "1", false, "").0, "DD3327");
        assert_eq!(color_of("Nobody", "B", "1", false, "").0, PETROL);
        assert_eq!(color_of("PostAuto AG", "B", "1", false, "Delémont, gare").0, "305FEF");
    }
}
