import { isMark } from './layers.ts';
import { LAYERS_OF_13 } from './shell/look.ts';
/** A tab reloaded with a layer that the new look's frame makes: it opens its layers when the frame is there. Else that one, and what lies over it, would be dropped. */
export const needsFrame = (state: unknown): boolean =>
  ((m) => isMark(m) && m.layers.some((l) => (LAYERS_OF_13 as readonly string[]).includes(l.k)))(
    (state as { layers?: unknown } | null)?.layers,
  );
