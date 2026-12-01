// Small helpers shared by the page, its workers and the add-ons. Nothing here runs as it loads, nor touches the page
// outside a call (the workers import it too).

/** [lon, lat], and whatever comes after them. */
type Ll = readonly [lng: number, lat: number, ...rest: unknown[]];
/** Great-circle km between two [lon, lat] (on a sphere of 6371 km). */
export function distKm(a: Ll, b: Ll) {
  const r = Math.PI / 180, dLat = (b[1] - a[1]) * r, dLng = (b[0] - a[0]) * r;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a[1] * r) * Math.cos(b[1] * r) * Math.sin(dLng / 2) ** 2;
  return 2 * 6371 * Math.asin(Math.min(1, Math.sqrt(h)));
}

/** Metres between two [lon, lat] near each other (flat, at their mean latitude). */
export function distM(a: Ll, b: Ll) {
  const k = Math.cos((a[1] + b[1]) / 2 * (Math.PI / 180));
  return Math.hypot((a[0] - b[0]) * k, a[1] - b[1]) * 111320;
}

/** "850 m", "1.2 km" (to 10 m, at least 10 m). */
export const fmtDist = (m: number) => (m >= 1000 ? `${(m / 1000).toFixed(1)} km` : `${Math.max(10, Math.round(m / 10) * 10)} m`);

/** A new element, with its class and text. */
export const mk = <K extends keyof HTMLElementTagNameMap>(tag: K, cls?: string | null, text?: string | null): HTMLElementTagNameMap[K] => {
  const e = document.createElement(tag);
  if (cls) e.className = cls;
  if (text != null) e.textContent = text;
  return e;
};
