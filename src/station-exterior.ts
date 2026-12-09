/** Real roofs and walls for the tilted map. Only read the pack of a requested station. */
interface Exterior { scale?: number; meshes: StationShellMesh[] }
interface ExteriorIndex { keys: string[]; packs?: Record<string, string[]> }

/** The file is not there (404): a newer build may have put the station in another pack. */
class Gone extends Error {}

async function read<T>(name: string, init?: RequestInit): Promise<T> {
  const response = await fetch(`stations3d/exterior/${name}.json`, init);
  if (response.status === 404) throw new Gone(`No exterior ${name}`);
  if (!response.ok) throw new Error(`Could not load exterior ${name}: ${response.status}`);
  return response.json() as Promise<T>;
}

let index: Promise<Map<string, string>> | undefined;
const pending = new Map<string, Promise<Record<string, Exterior>>>();

/** The index, read once (and again only after loadStationExterior() drops it). A read that fails forgets only itself,
 *  not a newer one another station asked for meanwhile. */
function loadIndex(init?: RequestInit): Promise<Map<string, string>> {
  if (!index) {
    const reading: Promise<Map<string, string>> = read<ExteriorIndex>('index', init).then(({ keys, packs }) => {
      const files = new Map(keys.map((k) => [k, k]));
      for (const [name, members] of Object.entries(packs ?? {})) for (const k of members) files.set(k, name);
      return files;
    }).catch((error: unknown) => { if (index === reading) index = undefined; throw error; });
    index = reading;
  }
  return index;
}

/** A pack, read once for all the stations in it that are asked for at the same time. `fresh` reads it past the
 *  browser's cache (a pack's name stays when a new build changes what is in it). */
function loadPack(file: string, key: string, fresh: boolean): Promise<Record<string, Exterior>> {
  const id = fresh ? file + ' (fresh)' : file;
  let pack = pending.get(id);
  if (!pack) {
    pack = read<Exterior | { stations: Record<string, Exterior> }>(file, fresh ? { cache: 'no-cache' } : undefined)
      .then((data) => 'stations' in data ? data.stations : { [key]: data })
      .finally(() => pending.delete(id));
    pending.set(id, pack);
  }
  return pack;
}

/** Decimetres to metres. An empty list means there is no exterior. Undefined: it could not be loaded now (offline, a
 *  server error), to be tried again. A pack that is gone, or that no longer holds the station, means the site was
 *  published again while the page was open: its index is asked once more (past the browser's cache), and the station
 *  looked for where that one says. */
export async function loadStationExterior(key: string, again = true): Promise<StationShellMesh[] | undefined> {
  const used = loadIndex(again ? undefined : { cache: 'no-cache' });
  try {
    const file = (await used).get(key);
    if (!file) return [];
    const station = (await loadPack(file, key, !again))[key];
    if (station) return station.meshes.map((m) => ({ ...m, positions: m.positions.map((v) => v * (station.scale ?? 1)) }));
  } catch (error) {
    if (!(error instanceof Gone)) return undefined;
  }
  if (!again) return undefined;
  if (index === used) index = undefined; // (another station that found the same may have asked for it again already)
  return loadStationExterior(key, false);
}
