/** A model of a vehicle (apps/ios/docs/vehicles.md, "The file") with nothing but its cars' names and pictures from above. */
export function vehicleTops(file) {
  const start = 8 + file.readUInt32LE(4);
  if (file.toString('latin1', 0, 4) !== 'SVM2') throw new Error('Not a vehicle model');
  const parts = [];
  let at = 0;
  const cars = JSON.parse(file.toString('utf8', 8, start)).cars.map(({ name, top: [from, size, ...picture] }) => {
    parts.push(file.subarray(start + from, start + from + size));
    const top = [at, size, ...picture];
    at += size;
    return { name, top };
  });
  const head = Buffer.from(JSON.stringify({ cars })),
    first = Buffer.from('SVM2\0\0\0\0', 'latin1');
  first.writeUInt32LE(head.length, 4);
  return Buffer.concat([first, head, ...parts]);
}
