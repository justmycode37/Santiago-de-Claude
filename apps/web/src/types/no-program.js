// In place of the engine's program for the browser (engine/client/build.sh) in a site built without it.
export default () => Promise.reject(new Error('not built'));
export const Session = null;
