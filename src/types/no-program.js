// In place of the engine's program for the browser (kante/client/build.sh) in a site built without it.
export default () => Promise.reject(new Error('not built'));
export const Kante = null;
