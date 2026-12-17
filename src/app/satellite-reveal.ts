import type { Map, StyleSpecification } from 'maplibre-gl';
/** Render satellite behind a frozen snapshot of the previous frame, then cross-fade it out. */
export const renderSatellite = (map: Map, load: () => Promise<StyleSpecification>, draw: () => void, signal: AbortSignal) => new Promise<void>((resolve, reject) => {
  const cls = map.getContainer().classList, cover = Object.assign(document.createElement('canvas'), { className: 'satellite-cover' });
  cover.setAttribute('aria-hidden', 'true');
  let sources: string[] = [], done = false, resizing = false, fade: Animation | undefined;
  const timeout = setTimeout(() => finish(new Error('Satellite tiles timed out')), 20000), cancel = () => finish();
  const onErr = (e: { error: unknown; sourceId?: string }) => e.sourceId && sources.includes(e.sourceId) && queueMicrotask(() => finish(e.error));
  const onMove = (e: { originalEvent?: unknown }) => e.originalEvent && fade?.finish();
  const evs = [['error', onErr], ['idle', ready], ['render', () => map.isMoving() && ready()], ['movestart', onMove]] as const;
  const bind = (on: boolean, list = evs.slice(0, 3)) => list.forEach(([ev, fn]) => map[on ? 'on' : 'off'](ev, fn as never));
  const resize = (on: boolean) => {
    cls.toggle('satellite-margin', on);
    map.resize(undefined, false);
    resizing = false;
  };
  function finish(error?: unknown) {
    if (done) return;
    done = true;
    clearTimeout(timeout);
    signal.removeEventListener('abort', cancel);
    bind(false, [...evs]);
    fade?.cancel();
    if (cls.contains('satellite-margin')) resize(false);
    cover.remove();
    (error ? reject : resolve)(error as never);
  }
  function ready() {
    if (done || resizing || !map.loaded() || !map.areTilesLoaded() || !sources.every((id) => map.getSource(id) && map.isSourceLoaded(id))) return;
    if (cls.contains('satellite-margin')) {
      resizing = true;
      return queueMicrotask(() => !done && resize(false));
    }
    clearTimeout(timeout);
    bind(false);
    cls.remove('satellite-loading');
    cover.style.pointerEvents = 'none';
    const opts = { duration: matchMedia('(prefers-reduced-motion: reduce)').matches ? 150 : 1300, easing: 'cubic-bezier(.35,0,.35,1)', fill: 'forwards' as const };
    fade = Object.assign(cover.animate({ opacity: [1, 0] }, opts), { onfinish: cancel, oncancel: cancel });
  }
  signal.addEventListener('abort', cancel, { once: true });
  load().then((style) => {
    if (done) return;
    sources = Object.keys(style.sources).filter((id) => style.sources[id].type === 'raster');
    const canvas = map.getCanvas();
    Object.assign(cover, { width: canvas.width, height: canvas.height });
    map.redraw();
    cover.getContext('2d')!.drawImage(canvas, 0, 0);
    canvas.after(cover);
    resize(true);
    bind(true, [...evs]);
    draw();
  }).catch(finish);
});
