import type { Map, StyleSpecification } from 'maplibre-gl';

/** Render satellite behind a frozen snapshot of the previous frame, then cross-fade it out. */
export function renderSatellite(map: Map, load: () => Promise<StyleSpecification>, draw: () => void, signal: AbortSignal) {
  return new Promise<void>((resolve, reject) => {
    const container = map.getContainer(), cover = document.createElement('canvas');
    cover.className = 'satellite-cover';
    cover.setAttribute('aria-hidden', 'true');
    let sources: string[] = [], done = false, resizing = false, fade: Animation | undefined;
    const timeout = setTimeout(() => finish(new Error('Satellite tiles timed out')), 20000);
    const resize = (expanded: boolean) => { container.classList.toggle('satellite-margin', expanded); map.resize(undefined, false); };
    const stopWaiting = () => { clearTimeout(timeout); map.off('error', failed); map.off('idle', ready); map.off('render', moving); };
    const cancel = () => finish();
    const onMove = (e: { originalEvent?: unknown }) => { if (e.originalEvent) fade?.finish(); };
    const finish = (error?: unknown) => {
      if (done) return;
      done = true;
      signal.removeEventListener('abort', cancel);
      if (fade) { map.off('movestart', onMove); fade.cancel(); } else stopWaiting();
      if (container.classList.contains('satellite-margin')) resize(false);
      cover.remove();
      if (error) reject(error); else resolve();
    };
    const reveal = () => {
      stopWaiting();
      container.classList.remove('satellite-loading');
      cover.style.pointerEvents = 'none';
      const duration = matchMedia('(prefers-reduced-motion: reduce)').matches ? 150 : 1300;
      fade = cover.animate({ opacity: [1, 0] }, { duration, easing: 'cubic-bezier(.35,0,.35,1)', fill: 'forwards' });
      fade.onfinish = fade.oncancel = () => finish();
      map.on('movestart', onMove);
    };
    const failed = (e: { error: unknown; sourceId?: string }) => { if (e.sourceId && sources.includes(e.sourceId)) queueMicrotask(() => finish(e.error)); };
    const moving = () => { if (map.isMoving()) ready(); };
    const ready = () => {
      if (done || resizing || !map.loaded() || !map.areTilesLoaded() || !sources.every((id) => map.getSource(id) && map.isSourceLoaded(id))) return;
      if (!container.classList.contains('satellite-margin')) { reveal(); return; }
      resizing = true;
      queueMicrotask(() => { if (!done) { resize(false); resizing = false; } });
    };
    signal.addEventListener('abort', cancel, { once: true });
    load().then((style) => {
      if (done) return;
      sources = Object.keys(style.sources).filter((id) => style.sources[id].type === 'raster');
      const canvas = map.getCanvas();
      cover.width = canvas.width; cover.height = canvas.height;
      map.redraw();
      cover.getContext('2d')!.drawImage(canvas, 0, 0);
      canvas.after(cover);
      resize(true);
      map.on('error', failed); map.on('idle', ready); map.on('render', moving);
      draw();
    }).catch(finish);
  });
}
