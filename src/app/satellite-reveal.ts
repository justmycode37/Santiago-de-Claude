import type { Map, StyleSpecification } from 'maplibre-gl';

/** Render behind the previous frame, on the existing map so routes, custom layers and tile
 * caches stay intact. The expanded render warms the edges. A second, normal-sized render
 * is needed because resizing a WebGL canvas clears its drawing buffer. */
export function renderSatellite(map: Map, load: () => Promise<StyleSpecification>, draw: () => void, signal: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    const container = map.getContainer();
    const cover = document.createElement('canvas');
    cover.className = 'satellite-cover';
    cover.setAttribute('aria-hidden', 'true');
    let sources: string[] = [];
    let done = false;
    const timeout = setTimeout(() => finish(new Error('Satellite tiles timed out')), 20000);
    function resize(expanded: boolean) {
      container.classList.toggle('satellite-margin', expanded);
      map.resize(undefined, false);
    }
    function cancel() { finish(); }
    function finish(error?: unknown) {
      if (done) return;
      done = true;
      clearTimeout(timeout);
      signal.removeEventListener('abort', cancel);
      map.off('error', failed);
      map.off('idle', ready);
      map.off('render', moving);
      if (container.classList.contains('satellite-margin')) resize(false);
      cover.remove();
      if (error) reject(error);
      else resolve();
    }
    function failed(e: { error: unknown; sourceId?: string }) {
      // MapLibre counts failed tiles as loaded. Never reveal an incomplete imagery source.
      if (e.sourceId && sources.includes(e.sourceId)) queueMicrotask(() => finish(e.error));
    }
    function moving() {
      // A camera following a vehicle can keep moving without ever emitting idle.
      if (map.isMoving()) ready();
    }
    let resizing = false;
    function ready() {
      if (done || resizing || !map.loaded() || !map.areTilesLoaded()
        || !sources.every(id => map.getSource(id) && map.isSourceLoaded(id))) return;
      if (!container.classList.contains('satellite-margin')) { finish(); return; }
      resizing = true;
      queueMicrotask(() => {
        if (done) return;
        resize(false);
        resizing = false;
      });
    }
    signal.addEventListener('abort', cancel, { once: true });
    load().then(style => {
      if (done) return;
      sources = Object.keys(style.sources).filter(id => style.sources[id].type === 'raster');
      const canvas = map.getCanvas();
      cover.width = canvas.width;
      cover.height = canvas.height;
      // Copy in the same frame as the draw, without keeping preserveDrawingBuffer on.
      map.redraw();
      cover.getContext('2d')!.drawImage(canvas, 0, 0);
      canvas.after(cover);
      resize(true);
      map.on('error', failed);
      map.on('idle', ready);
      map.on('render', moving);
      draw();
    }).catch(finish);
  });
}
