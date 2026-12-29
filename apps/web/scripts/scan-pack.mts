import { gzipSync } from 'node:zlib';

/** Scan downloads the same file everywhere. Compress each tile separately so the browser
 * only has to expand the few it needs. Offsets start just after the index's newline. */
export function scanPack(files: Iterable<string>) {
  const offsets: Record<string, [number, number]> = {},
    parts: Buffer[] = [];
  let at = 0;
  for (const file of files)
    for (const line of file.trim().split(/\r?\n/)) {
      const tile = /^STOP_IMAGES_TILE\("(\d+_\d+)",(.*)\);$/.exec(line);
      if (!tile || offsets[tile[1]]) throw new Error('Invalid or duplicate stop image tile');
      const bytes = gzipSync(tile[2]);
      offsets[tile[1]] = [at, at + bytes.length];
      at += bytes.length;
      parts.push(bytes);
    }
  if (!parts.length) throw new Error('Missing stop image tiles');
  return Buffer.concat([Buffer.from(JSON.stringify(offsets) + '\n'), ...parts]);
}
