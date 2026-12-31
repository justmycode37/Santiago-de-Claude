import { loadRules } from './rules.ts';
import { stationFile, stationText } from './station-layout-decode.ts';

const scripts = new Map<string, Promise<void>>();
export function loadScript(src: string, low?: boolean): Promise<void> {
  if (!scripts.has(src))
    scripts.set(
      src,
      new Promise<void>((resolve, reject) => {
        const s = Object.assign(document.createElement('script'), {
          src,
          async: true,
          onload: () => resolve(),
          ...(low ? { fetchPriority: 'low' } : {}),
        });
        s.onerror = () => (scripts.delete(src), s.remove(), reject(new Error('Could not load ' + src)));
        document.head.appendChild(s);
      }),
    );
  return scripts.get(src)!;
}
const loading = new Map<string, Promise<void>>();
export function readStation(key: string, kind: 'model' | 'solid', src: string, low = false): Promise<void> {
  const known = loading.get(src);
  if (known) return known;
  const load = async () => {
    // A file:// preview cannot fetch a neighbouring script as text.
    const records = kind === 'model' ? (window.STATION3D ||= {}) : (window.STATION3D_SOLID ||= {});
    const [rules, text] = await Promise.all([
      loadRules(),
      location.protocol === 'file:'
        ? loadScript(src, low).then(() => JSON.stringify(records[key]))
        : stationText(src, low),
    ]);
    if (location.protocol === 'file:') scripts.delete(src);
    delete records[key];
    records[key] = stationFile(rules, text, key, kind);
  };
  const pending = load().finally(() => loading.delete(src));
  loading.set(src, pending);
  return pending;
}
