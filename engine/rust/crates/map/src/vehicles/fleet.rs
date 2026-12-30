//! The operators' own vehicles from above. A kind's file (apps/ios/docs/vehicles.md, "The file") has them among its
//! models; only its head and those pictures are read here.
use super::*;

/// Metres of nothing all round a car in its picture.
pub(super) const ROOM: f64 = 0.45;
/// Seconds until a file that could not be had, or had no room, is asked for again.
const AGAIN: f64 = 30.;

#[derive(Default)]
pub(super) struct Fleet {
    /// Not before: when to ask for a file again. Endless while it is on its way.
    asked: FxHashMap<String, f64>,
    age: u32,
}

#[derive(Deserialize)]
struct Head {
    cars: Vec<Car>,
}
#[derive(Deserialize)]
struct Car {
    name: String,
    /// Where it lies behind the head, and how long it is.
    top: Vec<usize>,
}

fn tops(file: &[u8]) -> Option<Vec<(String, crate::art::Pixels)>> {
    let rest = file.strip_prefix(b"SVM2")?;
    let (size, rest) = rest.split_first_chunk::<4>()?;
    let (head, parts) = rest.split_at_checked(u32::from_le_bytes(*size) as usize)?;
    let head: Head = serde_json::from_slice(head).ok()?;
    let cars = head.cars.into_iter().map(|c| {
        let &[at, size, ..] = c.top.as_slice() else { return None };
        Some((c.name, crate::art::read(parts.get(at..at.checked_add(size)?)?)?))
    });
    cars.collect()
}

impl Fleet {
    /// Whether all of a vehicle is there. A train is one thing: it is never half its own and half a plain shape.
    pub fn has(&mut self, base: Option<&str>, make: &Make, canvas: &mut impl Canvas) -> bool {
        let Some(base) = base else { return false };
        let mut whole = make.looks.len() == make.parts.len() && !make.looks.is_empty();
        for look in &make.looks {
            let (is_here, age) = canvas.art(&look.model);
            if age != self.age {
                self.age = age;
                self.asked.retain(|_, until| *until == f64::INFINITY);
            }
            whole &= is_here;
            let Some((file, _)) = look.model.split_once('/').filter(|_| !is_here) else { continue };
            let address = format!("{base}{file}.svm");
            if self.asked.get(&address).is_none_or(|until| canvas.time() >= *until) {
                canvas.ask(address.clone());
                self.asked.insert(address, f64::INFINITY);
            }
        }
        whole
    }

    pub fn came(&mut self, address: &str, file: Option<&[u8]>, art: &mut Art, now: f64) {
        let Some(until) = self.asked.get_mut(address) else { return };
        *until = now + AGAIN;
        let name = address.rsplit('/').next().unwrap_or(address).trim_end_matches(".svm");
        for (car, picture) in file.and_then(tops).unwrap_or_default() {
            art.add(&format!("{name}/{car}"), picture, now);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file() -> Vec<u8> {
        let mut top = vec![];
        let mut png = png::Encoder::new(&mut top, 40, 20);
        png.set_color(png::ColorType::Rgba);
        png.write_header().unwrap().write_image_data(&[255; 40 * 20 * 4]).unwrap();
        let head = serde_json::json!({"cars": [{"name": "end", "top": [3, top.len(), 1]}]}).to_string();
        [b"SVM2", &(head.len() as u32).to_le_bytes()[..], head.as_bytes(), &[0; 3], &top].concat()
    }

    #[test]
    fn the_view_from_above_is_cut_out_and_damage_is_refused() {
        let file = file();
        let all = tops(&file).unwrap();
        assert_eq!((all[0].0.as_str(), all[0].1.size), ("end", [40, 20]));
        for n in 0..file.len() {
            assert!(tops(&file[..n]).is_none());
        }
        assert!(tops(b"SVM2\xff\xff\xff\xff{}").is_none());
    }

    #[test]
    fn a_file_is_asked_for_once_and_again_after_a_while() {
        let mut fleet = Fleet::default();
        let mut art = Art::default();
        let mut pic = super::super::tests::Picture::new(18.);
        let make: Make = serde_json::from_value(serde_json::json!({"parts": [20.],
            "looks": [{"width": 2.8, "height": 4., "joined": true, "model": "neutral/end"}]}))
        .unwrap();
        assert!(!fleet.has(None, &make, &mut pic) && pic.asked.is_empty());
        for _ in 0..2 {
            assert!(!fleet.has(Some("app:/"), &make, &mut pic));
            assert_eq!(pic.asked, ["app:/neutral.svm"]);
        }
        fleet.came("app:/neutral.svm", None, &mut art, 1.);
        pic.now = 30.;
        assert!(!fleet.has(Some("app:/"), &make, &mut pic) && pic.asked.len() == 1);
        pic.now = 31.;
        assert!(!fleet.has(Some("app:/"), &make, &mut pic) && pic.asked.len() == 2);
        fleet.came("app:/neutral.svm", Some(&file()), &mut art, 31.);
        assert!(art.has("neutral/end"));
        pic.here.push("neutral/end".into());
        assert!(fleet.has(Some("app:/"), &make, &mut pic));
        fleet.came("app:/other.svm", Some(&file()), &mut art, 31.);
        assert!(!art.has("other/end"));
    }
}
