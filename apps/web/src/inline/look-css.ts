// The new look's stylesheets, where index.html has its marker: the frame's before the page's own rules, those of its pages after them. Written into the page as it is
// read, so that every browser waits for them: nothing of the new look is ever seen without its styles. Named by content, and kept with the scripts (src/sw/sw.ts).
declare const __LOOK_SHELL__: string, __LOOK_PAGES__: string;
if (document.documentElement.dataset.look) {
  const css = Object.assign(document.createElement('link'), {
    rel: 'stylesheet',
    href: document.currentScript?.id === 'lookShell' ? __LOOK_SHELL__ : __LOOK_PAGES__,
  });
  // Gone from the server: the page is an older build's, and is loaded again. Not reached: the visit has the old look (src/shell/look.ts).
  css.setAttribute(
    'onerror',
    "fetch(this.href,{method:'HEAD',cache:'no-store'}).then(r=>r.status==404&&scriptFailed(r.url),()=>{})",
  );
  document.write(css.outerHTML);
} else if (document.currentScript?.id === 'lookPages') {
  const rest = document.getElementById?.('appRestCss') as HTMLLinkElement | null;
  if (rest) rest.media = 'all';
}
