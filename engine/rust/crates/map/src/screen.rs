//! What the map is seen on: a canvas, an Android window, a Metal layer. The host gives it its surface and its size.
use crate::gpu::{wanted, Gpu};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering::Relaxed};
use std::sync::Arc;

/// So many frames in a row without a picture to draw in, and something is wrong that waiting does not mend.
const MISSES: u32 = 90;
/// So many frames may be with the chip at once, each with a megabyte of what only it needs. A screen that waits for its
/// pictures sees to that itself, the iPhone simulator's does not.
const AT_ONCE: u32 = 3;

pub struct Screen {
    surface: Option<wgpu::Surface<'static>>,
    adapter: wgpu::Adapter,
    device: wgpu::Device,
    queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    size: [u32; 2],
    /// The graphics chip is gone.
    is_lost: Arc<AtomicBool>,
    /// Frames that the chip has not finished.
    unfinished: Arc<AtomicU32>,
    misses: u32,
    /// A test's, in place of a surface.
    #[cfg(test)]
    canvas: Option<wgpu::Texture>,
}

impl Screen {
    pub async fn new(
        instance: &wgpu::Instance,
        surface: wgpu::Surface<'static>,
        size: [u32; 2],
    ) -> Result<(Self, Gpu), String> {
        let options = wgpu::RequestAdapterOptions { compatible_surface: Some(&surface), ..Default::default() };
        let adapter = instance.request_adapter(&options).await.map_err(|e| e.to_string())?;
        log::info!("the map draws with {:?}", adapter.get_info());
        let (device, queue) = adapter.request_device(&wanted(&adapter)).await.map_err(|e| e.to_string())?;
        let is_lost = Arc::new(AtomicBool::new(false));
        let lost = is_lost.clone();
        device.set_device_lost_callback(move |why, how| {
            // (it is told of its own end too)
            if why != wgpu::DeviceLostReason::Destroyed {
                log::error!("the graphics chip is gone: {how}");
            }
            lost.store(true, Relaxed);
        });
        // Without sRGB, or colours that shine through each other would mix unlike those of the page and the app.
        let formats = surface.get_capabilities(&adapter).formats;
        let format = formats.iter().copied().find(|f| f.remove_srgb_suffix() == *f && f.components() == 4);
        let format = format.ok_or_else(|| format!("no format to draw in: {formats:?}"))?;
        let gpu = Gpu::new(device.clone(), queue.clone(), format);
        let mut out = Self {
            surface: Some(surface),
            adapter,
            device,
            queue,
            format,
            size,
            is_lost,
            unfinished: Arc::default(),
            misses: 0,
            #[cfg(test)]
            canvas: None,
        };
        out.lay();
        Ok((out, gpu))
    }

    /// Another surface in place of the one before, or none while the app is not seen.
    pub fn show_on(&mut self, surface: Option<wgpu::Surface<'static>>) {
        (self.surface, self.misses) = (surface, 0);
        self.lay();
    }

    /// Something that is drawn without a surface, for tests; `None`: this computer has nothing to draw with.
    #[cfg(test)]
    pub fn blind(size: [u32; 2]) -> Option<(Self, Gpu)> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle_from_env());
        let adapter = pollster::block_on(instance.request_adapter(&Default::default())).ok()?;
        let (device, queue) = pollster::block_on(adapter.request_device(&wanted(&adapter))).ok()?;
        let format = wgpu::TextureFormat::Rgba8Unorm;
        let gpu = Gpu::new(device.clone(), queue.clone(), format);
        let canvas = Some(device.create_texture(&wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d { width: size[0], height: size[1], depth_or_array_layers: 1 },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
            view_formats: &[],
            texture_binding_view_dimension: None,
        }));
        let is_lost = Arc::default();
        let unfinished = Arc::default();
        let out = Self { surface: None, adapter, device, queue, format, size, is_lost, unfinished, misses: 0, canvas };
        Some((out, gpu))
    }
    #[cfg(not(target_arch = "wasm32"))]
    pub fn is_lost(&self) -> bool {
        self.is_lost.load(Relaxed)
    }
    #[cfg(test)]
    pub fn lose(&self) {
        self.is_lost.store(true, Relaxed);
    }

    pub fn resize(&mut self, size: [u32; 2]) {
        if size != self.size {
            self.size = size;
            self.lay();
        }
    }

    #[cfg(target_arch = "wasm32")]
    pub fn size(&self) -> [u32; 2] {
        self.size
    }

    fn lay(&mut self) {
        let Some(surface) = &self.surface else { return };
        let most = self.device.limits().max_texture_dimension_2d;
        self.size = self.size.map(|s| s.clamp(1, most));
        let Some(mut c) = surface.get_default_config(&self.adapter, self.size[0], self.size[1]) else {
            return log::error!("the surface does not fit the graphics chip");
        };
        (c.format, c.present_mode) = (self.format, wgpu::PresentMode::AutoVsync);
        surface.configure(&self.device, &c);
    }

    /// Shows what `paint` draws, which gets the picture and its size in pixels. - Returns: what `paint` does; whether
    /// another frame has to follow. An error: nothing can be shown any more, all of it has to be made anew.
    pub fn draw(&mut self, paint: impl FnOnce(&wgpu::TextureView, [u32; 2]) -> bool) -> Result<bool, String> {
        use wgpu::CurrentSurfaceTexture::{Lost, Occluded, Outdated, Suboptimal, Success};
        if self.is_lost.load(Relaxed) {
            return Err("the graphics chip is gone".into());
        }
        #[cfg(test)]
        if let Some(c) = &self.canvas {
            return Ok(paint(&c.create_view(&Default::default()), self.size));
        }
        let Some(surface) = &self.surface else { return Ok(false) };
        // (a browser paces its pages, and tells late what is finished)
        if cfg!(not(target_arch = "wasm32")) && self.unfinished.load(Relaxed) >= AT_ONCE {
            let _ = self.device.poll(wgpu::PollType::Poll);
            if self.unfinished.load(Relaxed) >= AT_ONCE {
                return Ok(true);
            }
        }
        let image = match surface.get_current_texture() {
            Success(t) | Suboptimal(t) => t,
            state => {
                let how = format!("{state:?}");
                if matches!(state, Outdated | Lost) {
                    self.lay();
                }
                self.misses += 1;
                if self.misses > MISSES {
                    // (behind something: whoever uncovers it has a frame drawn)
                    if matches!(state, Occluded) {
                        return Ok(false);
                    }
                    return Err(format!("the surface has no picture to draw in: {how}"));
                }
                return Ok(true);
            }
        };
        self.misses = 0;
        let moves = paint(&image.texture.create_view(&Default::default()), self.size);
        self.queue.present(image);
        self.unfinished.fetch_add(1, Relaxed);
        let unfinished = self.unfinished.clone();
        self.queue.on_submitted_work_done(move || {
            unfinished.fetch_sub(1, Relaxed);
        });
        Ok(moves)
    }
}
