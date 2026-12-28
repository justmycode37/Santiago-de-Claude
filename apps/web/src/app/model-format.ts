// Reads the vehicles and landmarks tools/convert-ios-models.py makes (docs/models-3d.md). Nothing of the page in here: it runs in a worker.
// Opening a file only reads its head; a level of detail is unpacked by vehicleShape and landmarkShape, whose buffers can be handed over (shapeBuffers).
import { inflate } from '../inflate.ts';

/** One level of detail, ready for the graphics chip: interleaved corners (VEHICLE_CORNER, LANDMARK_CORNER) and three numbers a triangle. */
export interface Shape {
  corners: Uint8Array<ArrayBuffer>;
  numbers: Uint16Array<ArrayBuffer>;
}
export interface Level {
  corners: number;
  numbers: number;
  at: number;
  packed: number;
}
type Three = [number, number, number];
/** u0, v0, u1, v1 in the page, 0…1, v downwards. */
type Rect = [number, number, number, number];

export interface VehicleCar {
  /** With the file's id before it ("sbb-rabe501/end") it is an id in vehicles.json. */
  name: string;
  /** Metres. `floor`: its lower edge above the rail; `lean`: how far the front leans back up to the roof. */
  length: number;
  width: number;
  height: number;
  floor: number;
  lean: number;
  /** Which of the vehicle's pages it is painted on. */
  page: number;
  /** Half of the rubber between it and the next car: how wide, from which height to which; width 0: none. */
  join: Three;
  faces: { side: Rect; roof: Rect; left?: Rect; front?: Rect; rear?: Rect };
  /** Axles about which some corners stay level on a slope: metres before the car's middle, and their height. */
  turns?: { x: number[]; z: number };
  /** The box round all its levels, millimetres. */
  low: Three;
  high: Three;
  /** Near and middle. */
  levels: Level[];
}
export interface VehicleFile {
  id: string;
  cars: VehicleCar[];
  body: Uint8Array<ArrayBuffer>;
}

export interface LandmarkLevel extends Level {
  /** How far it strays from the building, metres: good while that is under a pixel or so. */
  error: number;
  places: number;
  changes: number;
  looks: number;
}
export interface LandmarkFile {
  id: string;
  lat: number;
  lon: number;
  /** Metres above the sea; `reach`: metres from the origin over the ground. */
  foot: number;
  top: number;
  reach: number;
  /** A corner stands at `middle + step · (x, y, z)`: metres to the east, to the north, above the sea. */
  middle: Three;
  step: number;
  low: Three;
  high: Three;
  /** From near to far. */
  levels: LandmarkLevel[];
  body: Uint8Array<ArrayBuffer>;
}

/** vehicles3d/index.json; a page is `<id>-<number>.webp`, the shapes are `<id>.bin`. `hash`: the first 16 digits of the sha256. */
export interface FileNote {
  bytes: number;
  hash: string;
}
export interface VehicleIndex {
  version: 1;
  models: Record<string, FileNote & { pages: FileNote[] }>;
  lists: Record<'vehicles.json' | 'fleet.json', string>;
}
/** landmarks3d/index.json: the app's list, with the size and the hash of `<id>.bin`. */
export interface LandmarkMaterial {
  name: string;
  light: string;
  dark: string;
  satellite: string;
  gloss: number;
  course: number;
}
export interface LandmarkEntry extends FileNote {
  id: string;
  name: string;
  place: string;
  lat: number;
  lon: number;
  foot: number;
  top: number;
  reach: number;
  replaces: string[];
  rails?: number;
  bridge?: boolean;
  ground?: { max?: number; min?: number; polygon: [number, number][] }[];
  ends?: {
    piece: string;
    end: number;
    deck: [number, number];
    way: [number, number];
    rise?: number[];
    back?: number;
    on?: number;
    bend?: number;
  }[];
}
export interface LandmarkIndex {
  version: 1;
  materials: LandmarkMaterial[];
  landmarks: LandmarkEntry[];
}

/** For vertexAttribPointer; `type` is the name of WebGL's constant. */
export interface Attribute {
  name: string;
  size: number;
  type: 'SHORT' | 'UNSIGNED_SHORT' | 'BYTE' | 'UNSIGNED_BYTE';
  normalized: boolean;
  offset: number;
}
/** x (to the front, from the car's middle), y (to the left), z (above the rail) in millimetres. `material`: 0 painted, 1 one colour, 2 lamp ahead, 3 lamp behind.
 *  `open`: how open to the sky. `turns`: 0, or which axle it stays level about. `uv` for what is painted; `colour` (red, green, blue, gloss) are the same bytes for material 1. */
export const VEHICLE_CORNER: { stride: number; attributes: Attribute[] } = {
  stride: 16,
  attributes: [
    { name: 'at', size: 3, type: 'SHORT', normalized: false, offset: 0 },
    { name: 'material', size: 1, type: 'UNSIGNED_BYTE', normalized: false, offset: 6 },
    { name: 'open', size: 1, type: 'UNSIGNED_BYTE', normalized: true, offset: 7 },
    { name: 'normal', size: 3, type: 'BYTE', normalized: true, offset: 8 },
    { name: 'turns', size: 1, type: 'UNSIGNED_BYTE', normalized: false, offset: 11 },
    { name: 'uv', size: 2, type: 'UNSIGNED_SHORT', normalized: true, offset: 12 },
    { name: 'colour', size: 4, type: 'UNSIGNED_BYTE', normalized: true, offset: 12 },
  ],
};
/** `material`: a place in the index's materials. `open`: how open to the sky. `tone`: 128 as the material is, a step is 1/250 of its brightness. */
export const LANDMARK_CORNER: { stride: number; attributes: Attribute[] } = {
  stride: 12,
  attributes: [
    { name: 'at', size: 3, type: 'SHORT', normalized: false, offset: 0 },
    { name: 'material', size: 1, type: 'UNSIGNED_BYTE', normalized: false, offset: 6 },
    { name: 'open', size: 1, type: 'UNSIGNED_BYTE', normalized: true, offset: 7 },
    { name: 'normal', size: 3, type: 'BYTE', normalized: true, offset: 8 },
    { name: 'tone', size: 1, type: 'UNSIGNED_BYTE', normalized: false, offset: 11 },
  ],
};

function open<T extends { body: Uint8Array<ArrayBuffer> }>(file: ArrayBuffer, magic: string): T {
  const bytes = new Uint8Array(file),
    text = new TextDecoder();
  if (file.byteLength < 8 || text.decode(bytes.subarray(0, 4)) !== magic) throw new Error(`not a ${magic} file`);
  const from = 8 + new DataView(file).getUint32(4, true);
  if (from > file.byteLength) throw new Error('damaged model');
  return { ...JSON.parse(text.decode(bytes.subarray(8, from))), body: bytes.subarray(from) };
}
export const openVehicle = (file: ArrayBuffer): VehicleFile => open(file, 'SWV1');
export const openLandmark = (file: ArrayBuffer): LandmarkFile => open(file, 'SWL1');

async function unpack(body: Uint8Array<ArrayBuffer>, l: Level, size: number): Promise<Uint8Array> {
  const packed = body.subarray(l.at, l.at + l.packed);
  if (packed.length !== l.packed) throw new Error('damaged model');
  let way: DecompressionStream | null = null;
  try {
    way = new DecompressionStream('deflate-raw');
  } catch {
    /* an older browser */
  }
  const raw = way
    ? new Uint8Array(await new Response(new Response(packed).body!.pipeThrough(way)).arrayBuffer())
    : inflate(packed, size);
  if (raw.length !== size) throw new Error('damaged model');
  return raw;
}

/** The file has a level in columns, which packs best: of each corner's eight 16-bit words what it adds to the corner before, first all low bytes, then all high ones;
 *  then how far each number is below the highest so far, in the same way. */
export async function vehicleShape(file: VehicleFile, car: number, level: number): Promise<Shape> {
  const l = file.cars[car].levels[level],
    n = l.corners,
    m = l.numbers,
    raw = await unpack(file.body, l, n * 16 + m * 2);
  const words = new Uint16Array(n * 8),
    numbers = new Uint16Array(m);
  for (let w = 0; w < 8; w++) {
    const low = 2 * w * n,
      high = low + n;
    for (let i = 0, value = 0, to = w; i < n; i++, to += 8) words[to] = value += raw[low + i] | (raw[high + i] << 8);
  }
  const low = n * 16,
    high = low + m;
  for (let i = 0, top = 0; i < m; i++) {
    const k = (top - (raw[low + i] | (raw[high + i] << 8))) & 0xffff;
    if (k >= n) throw new Error('damaged model');
    numbers[i] = k;
    if (k > top) top = k;
  }
  return { corners: new Uint8Array(words.buffer), numbers };
}

/** In the file each place and each look (material, tone, normal) is there once, in the order in which the corners use them (apps/ios/docs/landmarks.md, "The file"). */
export async function landmarkShape(file: LandmarkFile, level: number): Promise<Shape> {
  const l = file.levels[level],
    n = l.corners,
    raw = await unpack(file.body, l, 5 * n + 6 * l.places + 3 * l.changes + 5 * l.looks + 3 * l.numbers);
  let at = 0;
  const next = (count: number) => raw.subarray(at, (at += count));
  /** Three bytes each: 0 for a new number, one more than the highest so far, else how far below that it is. */
  function numbersOf<T extends Uint16Array | Uint32Array>(out: T, under: number): T {
    const a = next(out.length),
      b = next(out.length),
      c = next(out.length);
    for (let i = 0, fresh = 0; i < out.length; i++) {
      const below = a[i] | (b[i] << 8) | (c[i] << 16),
        k = fresh - below;
      if (!below) fresh++;
      if (k < 0 || k >= under) throw new Error('damaged model');
      out[i] = k;
    }
    return out;
  }
  /** The running sum of one column, of bytes or of 16-bit words. */
  function sums<T extends Uint8Array | Uint16Array>(out: T): T {
    const a = next(out.length),
      b = out.BYTES_PER_ELEMENT > 1 ? next(out.length) : null;
    for (let i = 0, value = 0; i < out.length; i++) out[i] = value += a[i] | (b ? b[i] << 8 : 0);
    return out;
  }
  const place = numbersOf(new Uint32Array(n), l.places),
    xyz = [0, 1, 2].map(() => sums(new Uint16Array(l.places)));
  const change = next(n),
    look = numbersOf(new Uint32Array(l.changes), l.looks);
  const [material, tone, nx, ny, nz] = [0, 1, 2, 3, 4].map(() => sums(new Uint8Array(l.looks))),
    light = sums(new Uint8Array(n));
  const corners = new Uint8Array(n * 12),
    words = new Uint16Array(corners.buffer);
  for (let i = 0, turn = -1; i < n; i++) {
    if (change[i]) turn++;
    if (turn < 0 || turn >= l.changes) throw new Error('damaged model');
    const p = place[i],
      k = look[turn],
      w = i * 6,
      b = i * 12;
    words[w] = xyz[0][p];
    words[w + 1] = xyz[1][p];
    words[w + 2] = xyz[2][p];
    corners[b + 6] = material[k];
    corners[b + 7] = ((light[i] & 63) * 255) / 63;
    corners[b + 8] = nx[k];
    corners[b + 9] = ny[k];
    corners[b + 10] = nz[k];
    corners[b + 11] = tone[k];
  }
  return { corners, numbers: numbersOf(new Uint16Array(l.numbers), n) };
}

/** What postMessage hands over instead of copying. */
export const shapeBuffers = (s: Shape): ArrayBuffer[] => [s.corners.buffer, s.numbers.buffer];

/** A painted page, unpacked off the main thread, for texImage2D; `side` 512 takes a quarter of the memory (1024: 5.6 MB with its smaller levels).
 *  Alpha is 1 for paint and 0.5 for glass, so that no browser makes the paint black: how much is glass is `2 · (1 − alpha)`. */
export const pagePicture = (file: Blob, side: 1024 | 512 | 256 = 1024): Promise<ImageBitmap> =>
  createImageBitmap(file, {
    premultiplyAlpha: 'none',
    colorSpaceConversion: 'none',
    ...(side < 1024 && { resizeWidth: side, resizeHeight: side, resizeQuality: 'high' as const }),
  });
