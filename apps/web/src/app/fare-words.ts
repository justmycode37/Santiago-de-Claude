// The price beside a journey's ticket, in words.
import { h } from './sheet.ts';
import type { ShownFare } from '../fare-rules.ts';

const money = (amount: number) => `CHF ${Number.isInteger(amount) ? amount : amount.toFixed(2)}`;
/** "CHF 28", "Half Fare · 2nd class"; "CHF 56", "2nd class · CHF 28 Half Fare" for somebody who has not said which travelcard they have. */
export function fareWords(fare: ShownFare): HTMLElement[] {
  const rate = (...words: (Node | string)[]) => [h('span', 'sr-only', ', '), h('span', 'ticket-fare-rate', ...words)],
    price = (text: string) => h('span', 'ticket-fare-price', text);
  if (fare.as === 'ga') return [price('GA')];
  if (fare.as === 'both')
    return [
      price(money(fare.full)),
      ...rate(h('span', null, '2nd class'), ` · ${money(fare.half)} `, h('span', null, 'Half Fare')),
    ];
  const live = fare.as === 'live';
  return [
    price(money(fare.amount)),
    ...rate(
      fare.rate === 'half-fare' ? 'Half Fare' : 'Full fare',
      h('span', live ? 'ticket-fare-class' : null, live ? ' · 2nd class' : ' · Saved price'),
    ),
  ];
}
