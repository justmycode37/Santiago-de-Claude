//! Trips on a fresh install: the session as a phone has it, an empty shelf and a release's files, against the same trips with every file allowed.
//!   cargo run --release -p kante-client --example fresh -- 127.0.0.1:8080 WORK [UNIX TIME]
//! The first is a server (HTTP, without TLS) with the files of `client/`; `WORK`: a folder for what is unpacked. It says what was asked of the server, how
//! many journeys there are, and the rides and the first walk of the first one.
use kante_answer::pb::{self, leg::Kind, plan_request::Start};
use kante_client::ffi::*;
use prost::Message;
use std::collections::HashMap;
use std::io::{Read, Write};
use std::time::Instant;

struct Phone {
    s: *mut Whole,
    server: String,
    started: Instant,
    /// What it keeps, by path.
    shelf: HashMap<String, Vec<u8>>,
    asked: Vec<String>,
    ids: u64,
    /// Files that do not come.
    lacks: &'static str,
}
enum Said {
    Done(Vec<u8>),
    No(String),
}

fn fetch(server: &str, path: &str) -> (u32, Vec<u8>) {
    let get = || -> std::io::Result<(u32, Vec<u8>)> {
        let mut c = std::net::TcpStream::connect(server)?;
        write!(c, "GET /{path} HTTP/1.0\r\nHost: {server}\r\n\r\n")?;
        let mut all = Vec::new();
        c.read_to_end(&mut all)?;
        let at = all.windows(4).position(|w| w == b"\r\n\r\n").unwrap_or(0);
        let status = String::from_utf8_lossy(&all[..at]).split(' ').nth(1).and_then(|s| s.parse().ok()).unwrap_or(0);
        Ok((status, all.split_off((at + 4).min(all.len()))))
    };
    get().unwrap_or_default()
}

impl Phone {
    fn new(server: &str, folder: &str, ways: usize, shelf: HashMap<String, Vec<u8>>) -> Phone {
        let _ = std::fs::remove_dir_all(folder);
        std::fs::create_dir_all(folder).unwrap();
        let path = std::ffi::CString::new(folder).unwrap();
        let s = unsafe { kante_session_new(path.as_ptr(), std::ptr::null(), 0, 4, ways, 0) };
        Phone { s, server: server.into(), started: Instant::now(), shelf, asked: vec![], ids: 0, lacks: "none" }
    }
    fn now(&self) -> i64 {
        self.started.elapsed().as_millis() as i64
    }
    /// Does what it is told until `id` is answered; without one until there is nothing more to do.
    fn go(&mut self, id: Option<u64>) -> Option<Said> {
        loop {
            let t = unsafe { kante_session_next(self.s, self.now()) };
            let data = unsafe { t.data() }.to_vec();
            let (kind, code, of, ms) = t.what();
            unsafe { kante_task_free(t) };
            match kind {
                0 if id.is_none() => return None,
                0 => std::thread::sleep(std::time::Duration::from_millis((ms - self.now()).clamp(1, 200) as u64)),
                2 => {
                    let text = String::from_utf8(data).unwrap();
                    let path = text.split('\n').next().unwrap().to_owned();
                    let (status, file) = match self.shelf.get(&path) {
                        Some(f) => (200, f.clone()),
                        None if code == 1 => (0, vec![]),
                        None if path.starts_with("live/") => (404, vec![]),
                        None if path.contains(self.lacks) => (503, vec![]),
                        None => {
                            self.asked.push(path.clone());
                            let got = fetch(&self.server, &path);
                            if got.0 == 200 && path.ends_with(".bin") {
                                self.shelf.insert(path, got.1.clone());
                            }
                            got
                        }
                    };
                    let now = self.now();
                    unsafe {
                        kante_session_got(self.s, of, status, file.as_ptr(), file.len(), c"".as_ptr(), 0, now, now)
                    };
                }
                5 => unsafe { kante_session_room(self.s, true, true) },
                6 if Some(of) == id => return Some(Said::Done(data)),
                7 if Some(of) == id => {
                    return Some(Said::No(format!("refused {code}: {}", String::from_utf8_lossy(&data))))
                }
                8 if Some(of) == id => {
                    return Some(Said::No(if code == 1 { "not ready yet" } else { "nothing" }.into()))
                }
                9 if Some(of) == id => return Some(Said::No("only the server".into())),
                12 => eprintln!("  log: {}", String::from_utf8_lossy(&data)),
                13 => panic!("it broke"),
                _ => {}
            }
        }
    }
    fn front(&mut self) {
        unsafe { kante_session_front(self.s, true, self.now()) };
    }
    fn ask(&mut self, method: &str, request: &[u8]) -> Said {
        self.ids += 1;
        let (id, name) = (self.ids, std::ffi::CString::new(method).unwrap());
        unsafe { kante_session_ask(self.s, id, name.as_ptr(), request.as_ptr(), request.len(), true, self.now()) };
        self.go(Some(id)).unwrap()
    }
}
impl Drop for Phone {
    fn drop(&mut self) {
        unsafe { kante_session_free(self.s) };
    }
}

type At = (f64, f64);
fn place((lat, lon): At, name: &str) -> pb::PlaceRef {
    let pos = pb::Coord { lat_e7: (lat * 1e7) as i32, lon_e7: (lon * 1e7) as i32 };
    pb::PlaceRef { pos: Some(pos), name: Some(name.into()), ..Default::default() }
}
fn request(from: At, to: At, time: u32, stairs: pb::Stairs) -> Vec<u8> {
    pb::PlanRequest {
        start: Some(Start::From(place(from, "From"))),
        to: Some(place(to, "To")),
        time: Some(time),
        options: Some(pb::PlanOptions { stairs: stairs as i32, ..Default::default() }),
        ..Default::default()
    }
    .encode_to_vec()
}
fn rides(j: &pb::Journey) -> String {
    let one = |r: &pb::RideLeg| {
        let at = |c: &Option<pb::StopCall>, dep| c.as_ref().and_then(|c| if dep { c.dep } else { c.arr }).unwrap_or(0);
        let clock = |t: u32| format!("{:02}:{:02}", (t / 3600 + 1) % 24, t / 60 % 60);
        let line = r.line.as_ref().map_or_else(String::new, |l| l.name.clone());
        format!("{line} {}-{}", clock(at(&r.from, true)), clock(at(&r.to, false)))
    };
    let legs = j.legs.iter().filter_map(|l| if let Some(Kind::Ride(r)) = &l.kind { Some(one(r)) } else { None });
    legs.collect::<Vec<_>>().join(", ")
}
fn tell(what: &str, said: &Said, ms: u128, asked: usize) -> Vec<String> {
    let r = match said {
        Said::No(why) => {
            println!("{what:<34} {why} ({ms} ms, {asked} files)");
            return vec![];
        }
        Said::Done(m) => pb::PlanResponse::decode(&m[..]).unwrap(),
    };
    let walks = |j: &pb::Journey| -> Vec<pb::Walk> {
        j.legs.iter().filter_map(|l| if let Some(Kind::Walk(w)) = &l.kind { Some(w.clone()) } else { None }).collect()
    };
    let all: Vec<pb::Walk> = r.journeys.iter().flat_map(walks).collect();
    let guessed = all.iter().filter(|w| w.approximate).count();
    let first = r.journeys.first().map(|j| {
        let w = walks(j);
        format!("{}; first walk {} s", rides(j), w.first().map_or(0, |w| w.duration_s))
    });
    println!(
        "{what:<34} {} journeys, {guessed} of {} walks estimated ({ms} ms, {asked} files): {}",
        r.journeys.len(),
        all.len(),
        first.unwrap_or_default()
    );
    r.journeys.iter().map(rides).collect()
}
fn timed(p: &mut Phone, what: &str, method: &str, q: &[u8]) -> Vec<String> {
    let (t, had) = (Instant::now(), p.asked.len());
    let said = p.ask(method, q);
    let ms = t.elapsed().as_millis();
    tell(what, &said, ms, p.asked.len() - had)
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let (server, work) = (&args[0], &args[1]);
    let time: u32 = args.get(2).map_or(1_798_614_000, |t| t.parse().unwrap());
    let only = std::env::var("ONLY").unwrap_or_default();
    let folder = |n: &str| format!("{work}/{n}");
    let (bern, zurich, lausanne, basel, geneva) =
        ((46.9465, 7.4445), (47.3725, 8.5385), (46.5205, 6.6310), (47.5560, 7.5880), (46.2040, 6.1430));
    let towns: [(&str, At, At); 7] = [
        ("Langnau - Bern", (46.9425, 7.7870), bern),
        ("Olten - Zürich", (47.3560, 7.9010), zurich),
        ("Chur - Zürich", (46.8480, 9.5330), zurich),
        ("Sion - Lausanne", (46.2330, 7.3600), lausanne),
        ("Lugano - Zürich", (46.0040, 8.9520), zurich),
        ("St. Gallen - Zürich", (47.4250, 9.3760), zurich),
        ("Langnau - address in Thun", (46.9425, 7.7870), (46.7605, 7.6240)),
    ];
    // The first minute: asked before anything is there.
    let mut fresh = Phone::new(server, &folder("fresh"), 0, HashMap::new());
    fresh.front();
    let q = |from, to| request(from, to, time, pb::Stairs::Unspecified);
    timed(&mut fresh, "first minute: Langnau - Bern", "CachedPlan", &q(towns[0].1, towns[0].2));
    fresh.go(None);
    let set: Vec<_> = fresh.asked.iter().map(|p| p.split('/').skip(2).collect::<Vec<_>>().join("/")).collect();
    println!("asked in all: {} files, first {:?}", set.len(), &set[..5.min(set.len())]);
    let shelf = fresh.shelf.clone();
    let mut whole = Phone::new(server, &folder("whole"), 0, shelf.clone());
    whole.front();
    whole.go(None);
    let compare = |fresh: &mut Phone, whole: &mut Phone, name: &str, q: &[u8]| {
        let guessed = timed(fresh, &format!("{name}, estimated"), "CachedPlan", q);
        let real = timed(whole, &format!("{name}, all files"), "Plan", q);
        println!("{:<34} {} of {} the same rides", "", real.iter().filter(|r| guessed.contains(r)).count(), real.len());
    };
    if only.is_empty() || only == "towns" {
        for (name, from, to) in towns {
            compare(&mut fresh, &mut whole, name, &q(from, to));
        }
    }
    if only.is_empty() || only == "stairs" {
        for (name, stairs) in [("step-free", pb::Stairs::Never), ("few stairs", pb::Stairs::Avoid)] {
            compare(
                &mut fresh,
                &mut whole,
                &format!("Olten - Zürich {name}"),
                &request(towns[1].1, zurich, time, stairs),
            );
        }
    }
    if only.is_empty() || only == "missing" {
        // Without the footpath files there is no such answer, and it says so when its time is up (55 s).
        let mut files = shelf.clone();
        files.retain(|p, _| !p.contains("footpaths/"));
        let mut p = Phone::new(server, &folder("missing"), 0, files);
        p.lacks = "footpaths/";
        p.front();
        timed(
            &mut p,
            "step-free without its file",
            "CachedPlan",
            &request(towns[1].1, zurich, time, pb::Stairs::Never),
        );
    }
    if only.is_empty() || only == "cities" {
        let cities = [
            ("Zürich - Basel", zurich, basel),
            ("Zürich - Genève", zurich, geneva),
            ("Bern - Zürich", bern, zurich),
            ("Lausanne - Genève", lausanne, geneva),
        ];
        for (name, from, to) in cities {
            let real = timed(&mut whole, &format!("{name}, all files"), "Plan", &q(from, to));
            // A phone with 4 GB, with every square of it kept.
            let mut small = Phone::new(server, &folder("small"), 150_000, whole.shelf.clone());
            small.front();
            small.go(None);
            let few = timed(&mut small, &format!("{name}, 150,000 ways"), "CachedPlan", &q(from, to));
            println!("{:<34} {} of {} the same rides", "", real.iter().filter(|r| few.contains(r)).count(), real.len());
        }
    }
    let map = fresh.asked.iter().filter(|p| p.contains("/ground/") || p.contains("/near/")).count();
    println!("the fresh one asked for {map} pieces of the map, {} files in all", fresh.asked.len());
}
