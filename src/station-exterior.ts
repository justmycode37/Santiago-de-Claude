/** Real roofs and walls for the tilted map. Only read the pack of a requested station. */
interface Exterior { scale?: number; meshes: StationShellMesh[] }
interface ExteriorIndex { keys: string[]; packs?: Record<string, string[]> }

async function read<T>(name: string): Promise<T> {
  const response = await fetch(`stations3d/exterior/${name}.json`);
  if (!response.ok) throw new Error(`Could not load exterior ${name}: ${response.status}`);
  return response.json() as Promise<T>;
}

let index: Promise<Map<string, string>> | undefined;
const pending = new Map<string, Promise<Record<string, Exterior>>>();

/** Decimetres to metres. An empty list means there is no exterior. An unavailable file can be retried. */
export async function loadStationExterior(key: string): Promise<StationShellMesh[] | undefined> {
  index ??= read<ExteriorIndex>('index').then(({ keys, packs }) => {
    const files = new Map(keys.map((k) => [k, k]));
    for (const [name, members] of Object.entries(packs ?? {})) for (const k of members) files.set(k, name);
    return files;
  }).catch((error: unknown) => { index = undefined; throw error; });
  try {
    const file = (await index).get(key);
    if (!file) return [];
    let pack = pending.get(file);
    if (!pack) {
      pack = read<Exterior | { stations: Record<string, Exterior> }>(file)
        .then((data) => 'stations' in data ? data.stations : { [key]: data })
        .finally(() => pending.delete(file));
      pending.set(file, pack);
    }
    const station = (await pack)[key];
    return station?.meshes.map((m) => ({ ...m, positions: m.positions.map((v) => v * (station.scale ?? 1)) }));
  } catch {
    return undefined;
  }
}
