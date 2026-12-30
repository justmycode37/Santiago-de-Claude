//! The map for the browser: a canvas, and a worker that builds the tiles (apps/web/src/map-engine).
use crate::build::Built;
use crate::camera::{lon_lat, mercator, Camera, TileId};
use crate::gpu::Gpu;
use crate::map::{Answer, Ask, Job, Map};
use crate::screen::Screen;
use crate::style::Style;
use crate::touch::{Event, Tilt};
use glam::DVec2;
use js_sys::{Array, Object, Reflect, Uint8Array};
use std::sync::Arc;
use wasm_bindgen::prelude::*;

#[wasm_bindgen]
pub struct WebMap {
    map: Map,
    screen: Screen,
    /// The signs, over what the page draws on the ground.
    upper: Option<Screen>,
    now: f64,
}

async fn show(canvas: web_sys::HtmlCanvasElement, size: [u32; 2], clear: bool) -> Result<(Screen, Gpu), String> {
    let mut how = wgpu::InstanceDescriptor::new_without_display_handle();
    how.backends = wgpu::Backends::GL;
    let instance = wgpu::Instance::new(how);
    let surface = instance.create_surface(wgpu::SurfaceTarget::Canvas(canvas)).map_err(|e| e.to_string())?;
    Screen::new(&instance, surface, size, clear).await
}

fn thing(fields: &[(&str, JsValue)]) -> JsValue {
    let out = Object::new();
    for (key, value) in fields {
        // (a plain object takes every key)
        let _ = Reflect::set(&out, &(*key).into(), value);
    }
    out.into()
}

#[wasm_bindgen]
impl WebMap {
    /// - `ratio`: pixels a point; `width` and `height` are points
    /// - `upper`: a second canvas, for the signs
    pub async fn start(
        canvas: web_sys::HtmlCanvasElement,
        upper: Option<web_sys::HtmlCanvasElement>,
        style: String,
        camera: Vec<f64>,
        width: f64,
        height: f64,
        ratio: f64,
    ) -> Result<WebMap, JsValue> {
        let size = [width, height].map(|v| (v * ratio).round() as u32);
        let (screen, gpu) = show(canvas, size, false).await?;
        let mut at = Camera {
            middle: DVec2::ZERO,
            zoom: 0.,
            bearing: 0.,
            pitch: 0.,
            size: DVec2::new(width, height),
            covered: [0.; 4],
        };
        lay(&mut at, &camera);
        let mut map = Map::new(&style, at, ratio, gpu).map_err(|e| format!("{e:?}"))?;
        let upper = match upper {
            Some(canvas) => {
                let (screen, gpu) = show(canvas, size, true).await?;
                map.set_upper(Some(gpu));
                Some(screen)
            }
            None => None,
        };
        Ok(Self { map, screen, upper, now: 0. })
    }

    pub fn update(&mut self, channel: &str, json: &str) -> bool {
        self.map.update(channel, json)
    }
    pub fn hit(&mut self, channel: &str, x: f64, y: f64) -> Option<String> {
        self.map.hit(channel, DVec2::new(x, y))
    }

    pub fn resize(&mut self, width: f64, height: f64, ratio: f64) {
        self.map.resize(width, height, ratio);
        let size = [width, height].map(|v| (v * ratio).round() as u32);
        self.screen.resize(size);
        if let Some(upper) = &mut self.upper {
            upper.resize(size);
        }
    }
    pub fn style(&mut self, style: &str) -> Result<(), JsValue> {
        Ok(self.map.set_style(style).map_err(|e| format!("{e:?}"))?)
    }

    /// Goes on to `now` (seconds) and draws. - Returns: whether another frame has to follow though nothing happens.
    pub fn frame(&mut self, now: f64) -> bool {
        self.now = now;
        let moves = self.map.step(now);
        let moves = self.screen.draw(|to, size| self.map.draw(to, size)) || moves;
        if let Some(upper) = &mut self.upper {
            upper.draw(|to, size| {
                self.map.draw_upper(to, size);
                false
            });
        }
        moves
    }

    /// `{id, address}`: to be fetched; without an address: nobody waits for it any more.
    pub fn asks(&mut self) -> Array {
        let ask = |a: Ask| match a {
            Ask::Fetch { id, address } => thing(&[("id", id.into()), ("address", address.into())]),
            Ask::Drop { id } => thing(&[("id", id.into())]),
        };
        self.map.asks().into_iter().map(ask).collect()
    }
    /// - `file`: `undefined` if there is none. `failed`: it could not be had now.
    pub fn answer(&mut self, id: u32, file: Option<Vec<u8>>, failed: bool) {
        let answer = match file {
            _ if failed => Answer::Failed,
            Some(f) => Answer::File(f),
            None => Answer::Nothing,
        };
        self.map.answer(id, answer);
    }

    /// `{stamp, z, x, y, files}` for the worker (`WebTiles::build`), whose answer comes back in `built`.
    pub fn job(&mut self) -> Option<Object> {
        let Job { stamp, id, files, what, .. } = self.map.job()?;
        let files: Array =
            files.iter().map(|f| f.as_ref().map_or(JsValue::NULL, |f| Uint8Array::from(&f[..]).into())).collect();
        let numbers = [("stamp", stamp), ("z", id.z.into()), ("x", id.x), ("y", id.y)];
        let mut fields: Vec<(&str, JsValue)> = numbers.map(|(k, v)| (k, v.into())).into();
        fields.push(("files", files.into()));
        fields.push(("what", (what as u8).into()));
        Some(thing(&fields).unchecked_into())
    }
    #[allow(clippy::too_many_arguments)] // (what crosses to the worker and back is numbers and bytes)
    pub fn built(&mut self, stamp: u32, z: u8, x: u32, y: u32, vertices: &[u8], indices: &[u8], rest: &[u8]) {
        match Built::unpack(vertices, indices, rest) {
            Some(b) => self.map.built(stamp, TileId { z, x, y }, b),
            None => log::error!("the worker's tile {z}/{x}/{y} cannot be read"),
        }
    }

    /// - `kind`: 0 down, 1 moved, 2 up, 3 taken away by the system. `turns`: with the button that turns the map
    pub fn pointer(&mut self, kind: u8, id: f64, x: f64, y: f64, now: f64, turns: bool) {
        let (at, id, m) = (DVec2::new(x, y), id as i64, &mut self.map);
        match kind {
            0 => m.touch.down(&m.camera, id, at, now, turns),
            1 => m.touch.moved(&mut m.camera, id, at, now),
            2 => m.touch.up(&mut m.camera, id, now),
            _ => m.touch.cancel(),
        }
    }
    /// - `turns`: a trackpad's swipe, which sideways turns the map
    #[allow(clippy::too_many_arguments)]
    pub fn wheel(&mut self, x: f64, y: f64, dx: f64, dy: f64, now: f64, turns: bool) {
        self.map.touch.wheel(&self.map.camera, DVec2::new(x, y), DVec2::new(dx, dy), turns, now);
    }

    /// Metres above the sea of the ground the camera turns about; 0 while the map is flat.
    pub fn elevation(&self) -> f64 {
        self.map.elevation()
    }
    /// Longitude, latitude, zoom, bearing, pitch.
    pub fn camera(&self) -> Vec<f64> {
        let c = &self.map.camera;
        let [lon, lat] = lon_lat(c.middle);
        vec![lon, lat, c.zoom, c.bearing, c.pitch]
    }
    /// - `takes`: seconds; 0: at once
    pub fn go(&mut self, camera: &[f64], takes: f64) {
        let m = &mut self.map;
        let mut to = m.camera;
        lay(&mut to, camera);
        m.touch.pose(&mut m.camera, to, takes);
    }
    pub fn tilt(&mut self, on: bool) {
        self.map.touch.set_tilt(on.then(Tilt::default));
    }
    /// The pitch the map was chosen to have at a zoom.
    pub fn lies(&self, zoom: f64) -> f64 {
        self.map.touch.lies(zoom)
    }
    pub fn calm(&mut self, calm: bool) {
        self.map.touch.calm = calm;
    }

    /// What fingers did: `["tap", x, y]`, `["taken"]`, `["tilted", on]`.
    pub fn events(&mut self) -> Array {
        let event = |e: Event| match e {
            Event::Tap(at) => Array::of3(&"tap".into(), &at.x.into(), &at.y.into()),
            Event::Taken => Array::of1(&"taken".into()),
            Event::Tilted(on) => Array::of2(&"tilted".into(), &on.into()),
        };
        self.map.touch.events().into_iter().map(event).collect()
    }
    /// All that is in sight is drawn as it stays.
    pub fn whole(&self) -> bool {
        self.map.is_whole()
    }
    pub fn numbers(&self) -> Vec<usize> {
        self.map.numbers().into()
    }
}

fn lay(c: &mut Camera, to: &[f64]) {
    if let &[lon, lat, zoom, bearing, pitch] = to {
        let new = Camera { middle: mercator(lon, lat), zoom, bearing, pitch, ..*c };
        if new.is_valid() {
            *c = new;
        }
    }
}

/// What the worker does.
#[wasm_bindgen]
pub struct WebTiles(Arc<Style>);

#[wasm_bindgen]
impl WebTiles {
    #[wasm_bindgen(constructor)]
    pub fn new(style: &str) -> Result<WebTiles, JsValue> {
        Ok(Self(Arc::new(Style::read(style).map_err(|e| format!("{e:?}"))?)))
    }
    /// Three packed parts, for `WebMap::built`.
    pub fn build(&self, z: u8, x: u32, y: u32, files: Array, what: u8) -> Array {
        let files = files.iter().map(|f| f.dyn_ref::<Uint8Array>().map(Uint8Array::to_vec)).collect();
        let job = Job { style: self.0.clone(), stamp: 0, id: TileId { z, x, y }, files, what: what.into() };
        job.run().pack().iter().map(|p| JsValue::from(Uint8Array::from(&p[..]))).collect()
    }
}

/// Says in the browser's console what went wrong, once for each instance of the program.
#[wasm_bindgen(start)]
fn begin() {
    struct Console;
    impl log::Log for Console {
        fn enabled(&self, m: &log::Metadata) -> bool {
            m.level() <= log::Level::Warn || m.target().starts_with("kante")
        }
        fn log(&self, r: &log::Record) {
            if self.enabled(r.metadata()) {
                match r.level() {
                    log::Level::Error => error(&r.args().to_string()),
                    _ => info(&r.args().to_string()),
                }
            }
        }
        fn flush(&self) {}
    }
    std::panic::set_hook(Box::new(|p| error(&p.to_string())));
    if log::set_logger(&Console).is_ok() {
        log::set_max_level(log::LevelFilter::Info);
    }
}
#[wasm_bindgen]
extern "C" {
    #[wasm_bindgen(js_namespace = console)]
    fn error(s: &str);
    #[wasm_bindgen(js_namespace = console)]
    fn info(s: &str);
}
