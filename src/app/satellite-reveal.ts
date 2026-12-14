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
    let fade: Animation | undefined;
    const timeout = setTimeout(() => finish(new Error('Satellite tiles timed out')), 20000);
    function resize(expanded: boolean) {
      container.classList.toggle('satellite-margin', expanded);
      map.resize(undefined, false);
    }
    function stopWaiting() {
      clearTimeout(timeout);
      map.off('error', failed);
      map.off('idle', ready);
      map.off('render', moving);
    }
    function cancel() { finish(); }
    function finish(error?: unknown) {
      if (done) return;
      done = true;
      signal.removeEventListener('abort', cancel);
      if (fade) {
        map.off('movestart', onMove);
        fade.cancel();
      } else stopWaiting();
      if (container.classList.contains('satellite-margin')) resize(false);
      cover.remove();
      if (error) reject(error);
      else resolve();
    }
    function onMove(e: { originalEvent?: unknown }) {
      // A frozen frame would drift away from the live map during a pan or pinch.
      if (e.originalEvent) fade?.finish();
    }
    function reveal() {
      // Only animate the previous frame's opacity. The map underneath stays live.
      stopWaiting();
      container.classList.remove('satellite-loading');
      cover.style.pointerEvents = 'none';
      const reduced = matchMedia('(prefers-reduced-motion: reduce)').matches;
      fade = cover.animate({ opacity: [1, 0] }, {
        duration: reduced ? 150 : 1300, easing: 'cubic-bezier(.35,0,.35,1)', fill: 'forwards',
      });
      fade.onfinish = fade.oncancel = () => finish();
      map.on('movestart', onMove);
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
      if (!container.classList.contains('satellite-margin')) { reveal(); return; }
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
