import { gunzip } from './inflate.ts';

/** The browser never issues range requests for the squares around the camera. */
export function readScanPack<T = unknown>(bytes: Uint8Array) {
  const first = bytes.indexOf(10) + 1,
    decoder = new TextDecoder(),
    offsets: Record<string, [number, number]> = JSON.parse(decoder.decode(bytes.subarray(0, first)));
  return (key: string) => {
    const range = offsets[key];
    if (!range) return null;
    const [start, end] = range;
    return JSON.parse(decoder.decode(gunzip(bytes.subarray(first + start, first + end)))) as T;
  };
}
