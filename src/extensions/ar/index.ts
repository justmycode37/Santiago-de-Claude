// ---- The AR camera add-on (ar.ts, docs/ar.md): its button in the journey's action bar, one for the whole trip ----
// Scan (stopvision.ts), the vehicle detector and the display reader load the first time the camera opens.
// Switched off, an AR camera that is open (or waiting for its camera) closes.
import { arTripButton, closeAr } from './ar.ts';
import type { ExtensionContext } from '../api.ts';

export function activate(ctx: ExtensionContext): void {
  ctx.contribute('journey.actions', arTripButton);
  ctx.onDispose(closeAr);
}
