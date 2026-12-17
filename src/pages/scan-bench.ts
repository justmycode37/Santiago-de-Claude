// Scan device benchmark (scan-bench.html).
import { mk } from '../dom.ts';
import { STOPVISION } from '../stopvision.ts';
const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
const add = (rows: [string, string | number, boolean?][]) => $('out').append(...rows.map(([k, v, ok]) => {
  const d = mk('div');
  d.append(mk('dt', null, k), mk('dd', ok == null ? null : ok ? 'ok' : 'bad', String(v)));
  return d;
}));
add([['Cores', navigator.hardwareConcurrency || '?'], ['Memory (approx.)', navigator.deviceMemory ? `${navigator.deviceMemory} GB` : '?'],
  ['WASM threads', self.crossOriginIsolated ? 'yes' : 'no (static hosting: single thread)'], ['WebGPU', 'gpu' in navigator ? 'available' : 'no']]);
$('go').addEventListener('click', async () => {
  const btn = $<HTMLButtonElement>('go'), img = $<HTMLImageElement>('img'), dt: number[] = [];
  let rafId = 0;
  const tick = (p = 0) => {
    rafId = requestAnimationFrame((t) => {
      if (p) dt.push(t - p);
      tick(t);
    });
  };
  btn.disabled = true;
  tick();
  try {
    if (!img.complete || !img.naturalWidth) await img.decode();
    const r = await STOPVISION.bench(img, 8, (t) => { $('log').textContent += `${t}\n`; });
    const long = dt.filter((d) => d > 50).length, smooth = long / Math.max(dt.length, 1) < 0.1;
    const fastP = r.photoMs.p50 < 1200, fastO = r.ocrMs.p50 < 2500, ok = fastP && fastO && smooth;
    add([['Sign reader load', `${r.ocrLoadMs} ms (${r.ocrEngine})`], ['Image model load', `${r.modelLoadMs} ms (${r.engine})`],
      ['Photo fingerprint', `${r.photoMs.p50} ms (p95 ${r.photoMs.p95})`, fastP], ['Sign reading', `${r.ocrMs.p50} ms (p95 ${r.ocrMs.p95})`, fastO],
      ['Frames late (> 50 ms)', `${long} of ${dt.length}, worst ${Math.round(Math.max(0, ...dt))} ms`, smooth], ['Text read', r.text || '(none)'],
      ['Verdict', ok ? 'Fast enough for live scanning' : 'Slow: Scan will update less often', ok]]);
  } catch (err) { $('log').textContent += `Failed: ${(err as Error)?.message || err}\n`; } finally {
    cancelAnimationFrame(rafId);
    btn.disabled = false;
  }
});
