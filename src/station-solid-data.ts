const scripts = new Map<string, Promise<void>>();
/** Loads a script once (`low`: at low fetch priority, for one fetched ahead of need). */
export function loadScript(src: string, low?: boolean): Promise<void> {
  if (!scripts.has(src)) scripts.set(src, new Promise<void>((resolve, reject) => {
    const s = document.createElement('script');
    s.src = src;
    s.async = true;
    if (low) s.fetchPriority = 'low';
    s.onload = () => resolve();
    s.onerror = () => { scripts.delete(src); s.remove(); reject(new Error('Could not load ' + src)); };
    document.head.appendChild(s);
  }));
  return scripts.get(src)!;
}
let indexP: Promise<void> | null = null;
/** Loads the list of stations with a continuous model (stations3d/solid-index.js). */
export function ready(): Promise<void> {
  if (!indexP) indexP = (window.STATION3D_SOLID_INDEX ? Promise.resolve() : loadScript('stations3d/solid-index.js'))
    .catch((e) => { indexP = null; throw e; });
  return indexP;
}
export const has = (key: string) => !!(window.STATION3D_SOLID_INDEX && window.STATION3D_SOLID_INDEX[key]);
export async function loadSolid(key: string): Promise<StationSolid> {
  if (!window.STATION3D_SOLID?.[key]) {
    await ready();
    const entry = window.STATION3D_SOLID_INDEX?.[key];
    if (!entry) throw new Error('No solid model for ' + key);
    await loadScript(entry.file);
  }
  const model = window.STATION3D_SOLID?.[key];
  if (!model) throw new Error('Missing solid model for ' + key);
  return model;
}
