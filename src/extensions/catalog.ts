// The add-ons this version of the app has, in the order the Add-ons page lists them. A new add-on is a folder of
// src/extensions/ with its manifest.ts and index.ts (docs/extensions.md), and one line here.
import { manifest as station3d } from './station-3d/manifest.ts';
import { manifest as ar } from './ar/manifest.ts';
import { manifest as events } from './events/manifest.ts';
import { manifest as places } from './places/manifest.ts';
import { manifest as fares } from './fares/manifest.ts';
import type { ExtensionManifest } from './api.ts';

export const CATALOG: readonly ExtensionManifest[] = [station3d, ar, events, places, fares];
