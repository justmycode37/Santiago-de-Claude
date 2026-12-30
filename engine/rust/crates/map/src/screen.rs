//! What the map is seen on: a canvas, an Android window, a Metal layer. The host gives it its surface and its size.
use crate::gpu::{wanted, Gpu};

pub struct Screen {
    surface: Option<wgpu::Surface<'static>>,
    adapter: wgpu::Adapter,
    device: wgpu::Device,
    queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    size: [u32; 2],
    clear: bool,
}

impl Screen {
    /// - `clear`: what lies under the surface is seen through it, and it has nothing but signs (`Map::set_upper`)
    pub async fn new(
        instance: &wgpu::Instance,
        surface: wgpu::Surface<'static>,
        size: [u32; 2],
        clear: bool,
    ) -> Result<(Self, Gpu), String> {
        let options = wgpu::RequestAdapterOptions { compatible_surface: Some(&surface), ..Default::default() };
        let adapter = instance.request_adapter(&options).await.map_err(|e| e.to_string())?;
        log::info!("the map draws with {:?}", adapter.get_info());
        let (device, queue) = adapter.request_device(&wanted(&adapter)).await.map_err(|e| e.to_string())?;
        // Without sRGB, or colours that shine through each other would mix unlike those of the page and the app.
        let formats = surface.get_capabilities(&adapter).formats;
        let format = formats.iter().copied().find(|f| f.remove_srgb_suffix() == *f && f.components() == 4);
        let format = format.ok_or_else(|| format!("no format to draw in: {formats:?}"))?;
        let make = if clear { Gpu::for_signs } else { Gpu::new };
        let gpu = make(device.clone(), queue.clone(), format);
        let mut out = Self { surface: Some(surface), adapter, device, queue, format, size, clear };
        out.lay();
        Ok((out, gpu))
    }

    /// Another surface in place of the one before, or none while the app is not seen.
    pub fn show_on(&mut self, surface: Option<wgpu::Surface<'static>>) {
        self.surface = surface;
        self.lay();
    }

    pub fn resize(&mut self, size: [u32; 2]) {
        if size != self.size {
            self.size = size;
            self.lay();
        }
    }

    fn lay(&mut self) {
        let Some(surface) = &self.surface else { return };
        let most = self.device.limits().max_texture_dimension_2d;
        self.size = self.size.map(|s| s.clamp(1, most));
        let Some(mut c) = surface.get_default_config(&self.adapter, self.size[0], self.size[1]) else {
            return log::error!("the surface does not fit the graphics chip");
        };
        (c.format, c.present_mode) = (self.format, wgpu::PresentMode::AutoVsync);
        if self.clear {
            // (a canvas names no such mode, and is seen through all the same)
            use wgpu::CompositeAlphaMode::{Inherit, PreMultiplied};
            let modes = surface.get_capabilities(&self.adapter).alpha_modes;
            c.alpha_mode = [PreMultiplied, Inherit].into_iter().find(|m| modes.contains(m)).unwrap_or(c.alpha_mode);
        }
        surface.configure(&self.device, &c);
    }

    /// Shows what `paint` draws, which gets the picture and its size in pixels. - Returns: what `paint` does; whether
    /// another frame has to follow.
    pub fn draw(&mut self, paint: impl FnOnce(&wgpu::TextureView, [u32; 2]) -> bool) -> bool {
        use wgpu::CurrentSurfaceTexture::{Lost, Outdated, Suboptimal, Success};
        let Some(surface) = &self.surface else { return false };
        let image = match surface.get_current_texture() {
            Success(t) | Suboptimal(t) => t,
            state => {
                if matches!(state, Outdated | Lost) {
                    self.lay();
                }
                return true;
            }
        };
        let moves = paint(&image.texture.create_view(&Default::default()), self.size);
        self.queue.present(image);
        moves
    }
}
