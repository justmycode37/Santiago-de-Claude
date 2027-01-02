import { initSync, run_worker } from './kante_client.js';

const port = globalThis.self ?? (await import('node:worker_threads')).parentPort;
port.onmessage = ({ data }) => {
  initSync(data);
  port.postMessage('ready');
  run_worker();
};
