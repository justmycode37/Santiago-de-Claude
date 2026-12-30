// The browser owns the requests, opaque cursors, and the journey objects indexed by these IDs.
import { rulesNow } from './rules.ts';

import {
  decide,
  step,
  type Action,
  type Event,
  type State,
  type Reply,
  type Results,
  type Reconciled,
  type Cursors,
} from './plan-wire.ts';

type Ticket = { id: number; remote: boolean; epoch: object; signal: AbortSignal };
export function journeyRules() {
  const rules = rulesNow();
  if (!rules) throw new Error('Journey rules unavailable');
  return rules;
}
export function planDecision<A extends Action>(action: A) {
  return decide(journeyRules(), action);
}
export class PlanFlow {
  private state?: State;
  private readonly rules: typeof rulesNow;
  private epoch = {};
  private opening?: object;
  private work?: AbortController;

  constructor(rules = rulesNow) {
    this.rules = rules;
  }

  get publicTrip() {
    return this.state?.publicTrip === true;
  }

  /** A request waiting for the rules to load can be superseded before it has a Rust ticket. */
  reserve() {
    const claim = (this.opening = {});
    return () => this.opening === claim;
  }

  private step(
    event: Event,
    allowed = false,
    id?: number,
    result?: Partial<Cursors>,
    retry = false,
    results?: Results,
  ) {
    try {
      const ask = this.rules();
      if (!ask) throw new Error('Journey rules unavailable');
      const reply = step(ask, {
        state: this.state,
        event,
        retry,
        results,
        id,
        allowed,
        earlier: !!result?.earlier,
        later: !!result?.later,
      });
      if (reply.cancel != null) this.work?.abort();
      if (reply.release) this.work = undefined;
      this.state = reply.state;
      return reply.accepted ? reply : undefined;
    } catch {
      // A broken bridge invalidates the whole sequence, including outstanding callbacks.
    }
    this.work?.abort();
    this.state = undefined;
    this.epoch = {};
    return undefined;
  }

  complete(ticket: Ticket, results: Results): Reconciled | 'coverage' | undefined {
    if (ticket.epoch !== this.epoch) return;
    const reply = this.step('complete', false, ticket.id, undefined, false, results);
    if (reply?.effect === 'coverage') return 'coverage';
    if (reply?.effect === 'publish') return reply.rows!;
  }

  private issue(reply?: Reply): Ticket | undefined {
    if (!reply) return;
    this.work = new AbortController();
    return { id: reply.state.id, remote: reply.remote, epoch: this.epoch, signal: this.work.signal };
  }

  begin(allowed: boolean, retry: boolean) {
    const ticket = this.issue(this.step('begin', allowed, undefined, undefined, retry));
    if (!ticket) throw new Error('Journey rules unavailable');
    return ticket;
  }

  page(dir: 'earlier' | 'later', allowed: boolean) {
    return this.issue(this.step(dir, allowed));
  }

  current(ticket: Ticket) {
    return ticket.epoch === this.epoch && !!this.step('current', false, ticket.id);
  }

  finish(ticket: Ticket, result?: Partial<Cursors>) {
    return ticket.epoch === this.epoch && !!this.step(result ? 'success' : 'failure', false, ticket.id, result);
  }

  revoke(ticket?: Ticket) {
    if (this.state && (!ticket || ticket.epoch === this.epoch)) this.step('revoke', false, ticket?.id ?? this.state.id);
  }

  refresh(allowed: boolean) {
    return this.step('refresh', allowed)?.remote === true;
  }

  restore(result: Partial<Cursors>, allowed: boolean) {
    this.opening = undefined;
    this.step('restore', allowed, undefined, result);
  }

  cancel() {
    this.opening = undefined;
    this.step('cancel');
  }
}

// Background planners (saved times, last connection, sports) each get a separate flow.
export const foregroundPlan = new PlanFlow();
