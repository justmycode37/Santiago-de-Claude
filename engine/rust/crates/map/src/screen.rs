//! What the map is seen on: a canvas, an Android window, a Metal layer. The host gives it its surface and its size.
use crate::gpu::{wanted, Gpu};
use crate::map::Map;

pub struct Screen {
    surface: Option<wgpu::Surface<'static>>,
    adapter: wgpu::Adapter,
    device: wgpu::Device,
    queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    size: [u32; 2],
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
        // Without sRGB, or colours that shine through each other would mix unlike those of the page and the app.
        let formats = surface.get_capabilities(&adapter).formats;
        let format = formats.iter().copied().find(|f| f.remove_srgb_suffix() == *f && f.components() == 4);
        let format = format.ok_or_else(|| format!("no format to draw in: {formats:?}"))?;
        let gpu = Gpu::new(device.clone(), queue.clone(), format);
        let mut out = Self { surface: Some(surface), adapter, device, queue, format, size };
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
        surface.configure(&self.device, &c);
    }

    /// Draws the map as it is now. - Returns: whether another frame has to follow.
    pub fn draw(&mut self, map: &mut Map) -> bool {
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
        let moves = map.draw(&image.texture.create_view(&Default::default()), self.size);
        self.queue.present(image);
        moves
    }
}
