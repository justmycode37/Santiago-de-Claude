// Small helpers shared by the page, its workers, the add-ons and the tests in Node: nothing of the page (that is
// src/dom.ts), and nothing runs as it loads.

/** A platform's or stop edge's name as it compares: "7A-D" → "7", "Kante H" → "H", "K1" → "K1", "–" → "". */
export function platformKey(p: string | number | null | undefined) {
  const s = String(p || '').toUpperCase().replace(/^(GLEIS|GL\.|KANTE|QUAI|VOIE|BINARIO|STEG|PERRON)\s*/, '').trim();
  const digits = /^\d+/.exec(s);
  return digits ? digits[0] : s.replace(/[^0-9A-Z]/g, '');
}

/** "850 m", "1.2 km" (to 10 m, at least 10 m). */
export const fmtDist = (m: number) => (m >= 1000 ? `${(m / 1000).toFixed(1)} km` : `${Math.max(10, Math.round(m / 10) * 10)} m`);

// onnxruntime-web, from jsDelivr: one version for Scan's photo model (stopvision.ts) and the AR camera's display
// reader (ppocr.ts, loaded by src/extensions/ar/index.ts). The page loads ort.wasm.min.js from here; the .wasm files beside it.
export const ORT_DIST = 'https://cdn.jsdelivr.net/npm/onnxruntime-web@1.20.1/dist/';
