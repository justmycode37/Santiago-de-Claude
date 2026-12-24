// Apart from the router (station-route.ts), which is not to load with the page: station3d.ts asks this as the app starts.
export const isRailLayout = (key: string) => /^rail-85\d{5}$/.test(key);
