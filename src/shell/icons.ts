// The symbols of the new look (drawings.ts) for the page.
import { drawn, type IconName } from './drawings.ts';
export { ICONS, type IconName } from './drawings.ts';
const tpl = document.createElement('template');
export function icon(name: IconName, size = 24, cls = ''): SVGSVGElement {
  tpl.innerHTML = drawn(name, size, cls);
  return tpl.content.firstChild as SVGSVGElement;
}
