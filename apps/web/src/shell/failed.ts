import { LoadError } from '../lazy.ts';

/** What it says, and what its button does: ask again, or (an update took the file away, the browser keeps the failed answer, it broke) the page anew. */
export function failed(e: unknown): { text: string; button: string; reload: boolean } {
  const why = e instanceof LoadError ? e.failure : 'stuck',
    reload = why !== 'offline';
  return {
    text:
      why === 'updated'
        ? 'A newer version of the app is there. Reload the page to use it.'
        : 'The page could not be loaded. Check the connection and try again.',
    button: reload ? 'Reload' : 'Try again',
    reload,
  };
}
