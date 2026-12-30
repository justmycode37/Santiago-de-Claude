// A single visible request slot. Rust owns the clock decisions and the ticket
// that may publish an answer. The browser owns the AbortSignal and payload.
import { rulesNow } from './rules.ts';

type Event = 'view' | 'start' | 'success' | 'failure' | 'cancel' | 'forget';
type Kind = 'board' | 'nearby' | 'now' | 'saved';
interface Input {
  offline?: boolean;
  hidden?: boolean;
  interval?: number;
  distance?: number;
  back?: boolean;
  timetable?: boolean;
  missing?: boolean;
  precisionChanged?: boolean;
  force?: boolean;
  due?: boolean;
  refused?: boolean;
  reconnect?: boolean;
  kept?: boolean;
  allowStore?: boolean;
  ticket?: number;
}
interface Reading {
  state: { ticket: number; pending: boolean; failed: number };
  accepted: boolean;
  replace: boolean;
  store: boolean;
  stale: boolean;
  interval: number;
  moved: boolean;
  said: boolean;
  retryIn: number | null;
  wait: number | null;
}

export class RefreshFlow {
  private state?: Reading['state'];
  private abort?: AbortController;
  private readonly kind: Kind;
  private readonly secs: () => number;
  constructor(kind: Kind, secs = () => performance.now() / 1000) {
    this.kind = kind;
    this.secs = secs;
  }
  private step(event: Event, input: Input) {
    const reading = rulesNow()?.<Reading>('board', {
      flow: { state: this.state, kind: this.kind, event, now: this.secs(), ...input },
    });
    if (reading) this.state = reading.state;
    return reading;
  }
  view(input: Input = {}) {
    return this.step('view', input);
  }
  start(input: Input = {}) {
    const started = this.step('start', input);
    if (!started?.accepted) return;
    this.abort?.abort();
    const { ticket } = started.state;
    const { signal } = (this.abort = new AbortController());
    return {
      signal,
      moved: started.moved,
      finish: (success: boolean, options: Input = {}) =>
        this.step(success ? 'success' : 'failure', { ...options, ticket }),
    };
  }
  cancel() {
    const pending = this.step('cancel', {})?.accepted;
    this.abort?.abort();
    return pending;
  }
}
