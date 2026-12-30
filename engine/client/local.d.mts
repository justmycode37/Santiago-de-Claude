import type { Transport } from '@connectrpc/connect';

export function local(source: string, download?: typeof fetch): Transport & { close(): void };
