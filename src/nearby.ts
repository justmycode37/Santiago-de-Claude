interface Service { time: number; headsign: string; towards?: string; cancelled: boolean; shown: { category: string; number: string } }

/** The next service in each direction, in board order. A cancellation
 * shouldn't obscure the next usable departure on that line. */
export function nearbyServices<T extends Service>(board: T[], now: number) {
  const services = new Map<string, T>();
  for (const d of board) {
    if (d.time < now) continue;
    const key = JSON.stringify([d.shown.category, d.shown.number, d.headsign || d.towards, !!d.cancelled]);
    if (!services.has(key)) services.set(key, d);
    if (services.size === 4) break;
  }
  return services;
}
