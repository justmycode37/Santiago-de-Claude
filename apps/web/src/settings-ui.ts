// Settings page UI DOM wiring, loaded lazily on first SETTINGS.open().
import { PRICING_HISTORY } from './pricing-history.ts';
import { SEARCH_HISTORY } from './search-history.ts';
import { clearHistory } from './history-undo.ts';
import { MAP_LAYERS, type MapGroupKey } from './map-layers.ts';
import { SLOTS } from './extensions/slots.ts';
import { followSystem, onThemeChange, setTheme, themeChoice } from './theme.ts';
import { resetKeys } from './store.ts';
import { mk } from './dom.ts';
import {
  DEFAULTS,
  LAYER_KEYS,
  MODES,
  SPEED_PRESETS,
  STEPPERS,
  nearestPreset,
  type FlagKey,
  type Settings,
  type StepperKey,
  type TransportMode,
} from './settings-store.ts';
import type { SettingsChangedBy } from './settings.ts';

export interface SettingsHost {
  state: () => Settings;
  effective: () => Settings;
  pull: () => void;
  update: (patch: Partial<Settings>, by?: SettingsChangedBy) => void;
  close: () => void;
  openListeners: (() => void)[];
  closeListeners: ((journeyChanged: boolean) => void)[];
  journeyKeys: (keyof Settings)[];
}

export function mountSettingsUI(host: SettingsHost) {
  const LAST = SPEED_PRESETS.length - 1;
  const $id = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T;
  const attrs = (el: Element, map: Record<string, string | null>) =>
    Object.entries(map).forEach(([k, v]) => (v == null ? el.removeAttribute(k) : el.setAttribute(k, v)));
  const [
    page,
    mapMenu,
    closeBtn,
    layerGroup,
    eventLayerGroup,
    layerAll,
    layerMore,
    layerBox,
    layerCount,
    pricingClearPaused,
    pricingStorageStatus,
    searchHistoryClear,
    searchHistoryStatus,
    slider,
    speedLabel,
  ] = [
    'settingsPage',
    'menu',
    'settingsClose',
    'setMapGroup',
    'eventLayerGroup',
    'setMapAll',
    'setMapMore',
    'setMapBox',
    'setMapCount',
    'pricingClearPaused',
    'pricingStorageStatus',
    'searchHistoryClear',
    'searchHistoryStatus',
    'speedSlider',
    'speedName',
  ].map((id) => $id(id));
  const [darkChoice, accessChoice, hillChoice] = ['setDark', 'accessChoice', 'hillChoice'].map((id) =>
    $id<HTMLSelectElement>(id),
  );
  const pricingHalfFare = $id<HTMLInputElement>('pricingHalfFare'),
    themeMeta = document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')!;
  const overlayGroups = () => new Set(SLOTS.list('map.overlays').flatMap((o) => o.groups)),
    darkShown = () => {
      darkChoice.value = themeChoice() ?? 'system';
    };
  const S = {
    isOpen: false,
    scrollTo: '',
    journeyBefore: '',
    themeBefore: '',
    dragging: false,
    dragAt: 0,
    madeInert: [] as HTMLElement[],
    topRO: null as ResizeObserver | null,
  };
  const setThemeBar = () => (
    (S.themeBefore = themeMeta.getAttribute('content')!),
    themeMeta.setAttribute('content', getComputedStyle(page).getPropertyValue('--sp-bg').trim())
  );

  layerMore.addEventListener(
    'click',
    () => ((layerBox.hidden = !layerBox.hidden), layerMore.setAttribute('aria-expanded', String(!layerBox.hidden))),
  );
  for (const g of MAP_LAYERS.GROUPS) {
    const row = mk('label', 'set-row'),
      ic = Object.assign(mk('span', 'set-ic'), {
        innerHTML: `<svg viewBox="0 0 24 24"><path d="${MAP_LAYERS.GLYPHS[g.glyph]}" /></svg>`,
      });
    attrs(ic, { 'aria-hidden': 'true' });
    ic.style.setProperty('--c', `var(--${g.color})`);
    if (g.color === 'sun') ic.style.setProperty('--f', '#344D77');
    const b = Object.assign(mk('b', null, g.key === 'events' ? 'Events on the map' : g.label), {
        id: 'setLayer-' + g.key,
      }),
      text = mk('span', 'set-text');
    text.append(b, ...(g.note ? [mk('small', null, g.note)] : []));
    const input = Object.assign(mk('input', 'switch'), { type: 'checkbox' });
    attrs(input, { role: 'switch', 'aria-labelledby': b.id, 'data-layer': g.key });
    row.append(ic, text, input);
    (g.key === 'events' ? eventLayerGroup : layerGroup).append(row);
  }
  const layerSwitches = [...page.querySelectorAll<HTMLInputElement>('input[data-layer]')],
    modeSwitches = [...page.querySelectorAll<HTMLInputElement>('input[data-mode]')];
  const mounted = new Set<HTMLElement>();

  function drawSlider(pos: number, snap: boolean) {
    slider.classList.toggle('snap', snap);
    slider.style.setProperty('--f', String(pos / LAST));
    speedLabel.textContent = SPEED_PRESETS[Math.round(pos)].label;
  }
  const posAt = (e: PointerEvent) => {
    const r = slider.getBoundingClientRect(),
      h = parseFloat(getComputedStyle(slider).getPropertyValue('--h')) || 0;
    return Math.min(LAST, Math.max(0, ((e.clientX - r.left - h / 2) / (r.width - h)) * LAST));
  };
  const endDrag = () => {
    if (S.dragging)
      (S.dragging = false), slider.classList.remove('dragging'), host.update({ walkKmh: SPEED_PRESETS[S.dragAt].kmh });
  };
  const SPEED_KEYS = (i: number): Record<string, number | undefined> => ({
    ArrowRight: i + 1,
    ArrowUp: i + 1,
    PageUp: i + 1,
    ArrowLeft: i - 1,
    ArrowDown: i - 1,
    PageDown: i - 1,
    Home: 0,
    End: LAST,
  });
  for (const [ev, fn] of [
    [
      'pointerdown',
      (e: PointerEvent) => {
        if (e.button) return;
        slider.setPointerCapture(e.pointerId);
        const pos = posAt(e);
        Object.assign(S, { dragging: true, dragAt: Math.round(pos) });
        slider.classList.add('dragging');
        drawSlider(pos, true);
      },
    ],
    [
      'pointermove',
      (e: PointerEvent) => {
        if (!S.dragging) return;
        const pos = posAt(e),
          at = Math.round(pos);
        if (at !== S.dragAt) (S.dragAt = at), navigator.vibrate?.(6);
        drawSlider(pos, false);
      },
    ],
    ['pointerup', endDrag],
    ['pointercancel', endDrag],
    [
      'keydown',
      (e: KeyboardEvent) => {
        host.pull();
        const to = SPEED_KEYS(nearestPreset(host.state().walkKmh))[e.key];
        if (to !== undefined)
          e.preventDefault(), host.update({ walkKmh: SPEED_PRESETS[Math.min(LAST, Math.max(0, to))].kmh });
      },
    ],
  ] as const)
    slider.addEventListener(ev as string, fn as EventListener);

  const renderPricing = () => {
    pricingHalfFare.checked = PRICING_HISTORY.profile().hasHalfFare === true;
    pricingClearPaused.hidden = PRICING_HISTORY.keeping() || !PRICING_HISTORY.list().length;
  };
  pricingHalfFare.addEventListener('change', () => {
    const saved = PRICING_HISTORY.setHalfFare(pricingHalfFare.checked);
    Object.assign(pricingStorageStatus, {
      hidden: saved,
      ...(!saved ? { textContent: 'Could not save your ticket preference.' } : {}),
    });
    renderPricing();
  });
  const renderSearchHistory = () =>
    ((n) => {
      searchHistoryClear.hidden = !n;
      if (n && searchHistoryStatus.textContent === 'Search history cleared.') searchHistoryStatus.hidden = true;
    })(SEARCH_HISTORY.count());
  for (const [btn, statusEl, prompt, clear, ok, fail, after] of [
    [
      searchHistoryClear,
      searchHistoryStatus,
      'Clear your recent and frequent searches on this device? Your saved places and journeys stay.',
      () => clearHistory(renderSearchHistory),
      'Search history cleared.',
      'Could not clear the search history.',
      renderSearchHistory,
    ],
    [
      pricingClearPaused,
      $id('fareClearStatus'),
      'Clear all confirmed trips saved on this device?',
      PRICING_HISTORY.clear,
      'Trip history cleared.',
      'Could not clear trip history.',
      renderPricing,
    ],
  ] as const)
    btn.addEventListener('click', () => {
      if (window.confirm(prompt)) Object.assign(statusEl, { hidden: false, textContent: clear() ? ok : fail }), after();
    });

  function mountParts() {
    const parts = SLOTS.list('settings.parts');
    for (const el of mounted) if (!parts.some((p) => p.element === el)) el.remove(), mounted.delete(el);
    for (const p of parts) {
      const box = mounted.has(p.element) ? null : page.querySelector(`[data-ext-slot="settings.${p.where}"]`);
      if (box) box.append(p.element), mounted.add(p.element);
    }
    render();
  }

  const syncMapBar = () =>
    S.madeInert.includes(mapMenu) &&
    ((mapMenu.inert = !host.state().alternativeSettings),
    attrs(page, { 'aria-owns': host.state().alternativeSettings ? mapMenu.id : null }));

  function render() {
    const state = host.state(),
      eff = host.effective(),
      on = state.modes || MODES,
      available = overlayGroups(),
      speed = nearestPreset(state.walkKmh);
    if (S.isOpen) syncMapBar();
    document.documentElement.classList.toggle('dev-mode', state.devOptions);
    accessChoice.value = state.wheelchair
      ? 'wheelchair'
      : state.stepFree
        ? 'stepFree'
        : state.noEscalators
          ? state.fewerStairs
            ? 'both'
            : 'noEsc'
          : state.fewerStairs
            ? 'fewer'
            : 'any';
    $id('accessNotice').hidden = !eff.stepFree;
    hillChoice.value = state.avoidHills
      ? 'avoid'
      : state.ignoreHills
        ? 'ignore'
        : state.flatterChanges
          ? 'changes'
          : 'balanced';
    renderPricing();
    renderSearchHistory();
    SLOTS.render('settings.parts', (p) => p.render?.());
    page.querySelectorAll<HTMLInputElement>('input[data-setting]').forEach((i) => {
      i.checked = eff[i.dataset.setting as FlagKey];
    });
    modeSwitches.forEach((i) =>
      ((c) => Object.assign(i, { checked: c, disabled: c && on.length === 1 }))(
        on.includes(i.dataset.mode as TransportMode),
      ),
    );
    const shown = LAYER_KEYS.filter((k) => k !== 'events' && available.has(k)),
      hiddenShown = shown.filter((k) => state.mapHidden.includes(k));
    layerSwitches.forEach((i) =>
      ((key) => (
        (i.checked = !state.mapHidden.includes(key)), (i.closest<HTMLElement>('.set-row')!.hidden = !available.has(key))
      ))(i.dataset.layer as MapGroupKey),
    );
    layerMore.hidden = !shown.length;
    if (!shown.length) layerBox.hidden = true;
    [layerAll.textContent, layerCount.textContent] = [
      hiddenShown.length ? 'Show all' : 'Hide all',
      `${shown.length - hiddenShown.length} of ${shown.length}`,
    ];
    darkShown();
    if (!S.dragging) drawSlider(speed, true);
    attrs(slider, { 'aria-valuenow': String(speed), 'aria-valuetext': SPEED_PRESETS[speed].label });
    for (const k in STEPPERS) {
      const key = k as StepperKey,
        r = STEPPERS[key];
      $id(k + 'Val').textContent = `${state[key]} min`;
      for (const [d, off] of [
        [-1, state[key] <= r.min],
        [1, state[key] >= r.max],
      ] as const)
        page.querySelector<HTMLButtonElement>(`[data-stepper="${k}"][data-dir="${d}"]`)!.disabled = off;
    }
  }

  onThemeChange(() => (S.isOpen && setThemeBar(), darkShown()));
  page.addEventListener('change', (e) => {
    const t = e.target as HTMLInputElement,
      v = t.value;
    if (e.target === darkChoice) return v === 'dark' || v === 'light' ? setTheme(v, true) : followSystem();
    if (e.target === accessChoice)
      return host.update({
        wheelchair: v === 'wheelchair',
        stepFree: v === 'stepFree',
        fewerStairs: v === 'fewer' || v === 'both',
        noEscalators: v === 'noEsc' || v === 'both',
      });
    if (e.target === hillChoice)
      return host.update({ avoidHills: v === 'avoid', ignoreHills: v === 'ignore', flatterChanges: v === 'changes' });
    if (t.dataset.setting) return host.update({ [t.dataset.setting]: t.checked });
    if (t.dataset.layer) {
      host.pull();
      const hidden = host.state().mapHidden.filter((k) => k !== t.dataset.layer);
      if (!t.checked) hidden.push(t.dataset.layer as MapGroupKey);
      return host.update({ mapHidden: LAYER_KEYS.filter((k) => hidden.includes(k)) });
    }
    if (t.dataset.mode) {
      host.pull();
      const cur = new Set(host.state().modes || MODES);
      cur[t.checked ? 'add' : 'delete'](t.dataset.mode as TransportMode);
      return cur.size
        ? host.update({ modes: cur.size === MODES.length ? null : MODES.filter((m) => cur.has(m)) })
        : render();
    }
  });
  page.addEventListener('click', (e) => {
    const target = e.target as HTMLElement,
      step = target.closest<HTMLElement>('[data-stepper]');
    if (step) {
      const k = step.dataset.stepper as StepperKey,
        r = STEPPERS[k];
      return (
        host.pull(),
        host.update({ [k]: Math.min(r.max, Math.max(r.min, host.state()[k] + r.step * +step.dataset.dir!)) })
      );
    }
    if (target.closest('#setMapAll')) {
      const available = overlayGroups();
      available.delete('events');
      const anyHidden = host.state().mapHidden.some((k) => available.has(k));
      host.pull();
      const others = host.state().mapHidden.filter((k) => !available.has(k));
      return host.update({
        mapHidden: LAYER_KEYS.filter((k) => others.includes(k) || (!anyHidden && available.has(k))),
      });
    }
    if (
      target.closest('#settingsReset') &&
      window.confirm('Reset all settings? Your saved places, journeys and search history stay.')
    ) {
      if (PRICING_HISTORY.profile().hasHalfFare) PRICING_HISTORY.setHalfFare(false);
      if (PRICING_HISTORY.hasDummy()) PRICING_HISTORY.setDummy(false);
      resetKeys();
      followSystem();
      host.update({ ...DEFAULTS });
      PRICING_HISTORY.keepingChanged();
    }
  });

  const journeySnapshot = () => JSON.stringify(host.journeyKeys.map((k) => host.state()[k]));
  const syncScrollPad = () =>
    ((top) =>
      ((h) => h > 0 && (page.style.scrollPaddingTop = `${h}px`))(
        top ? Math.ceil(top.getBoundingClientRect().bottom - page.getBoundingClientRect().top + 8) : 0,
      ))(page.querySelector<HTMLElement>('.set-top'));
  const reveal = () => (
    syncScrollPad(),
    ((id) => id && document.getElementById(id)?.scrollIntoView({ block: 'start' }))(
      ((id) => ((S.scrollTo = ''), id))(S.scrollTo),
    )
  );

  function setOpen(open: boolean) {
    S.topRO?.disconnect();
    Object.assign(S, { isOpen: open, topRO: null, ...(open ? { journeyBefore: journeySnapshot() } : {}) });
    page.classList.toggle('open', open);
    attrs(page, { 'aria-hidden': String(!open), ...(open ? {} : { 'aria-owns': null }) });
    if (open) {
      render();
      S.madeInert = ([...document.body.children] as HTMLElement[]).filter(
        (el) => el !== page && !/^(paceNote|srSay|toast)$/.test(el.id) && el.tagName !== 'SCRIPT' && !el.inert,
      );
      S.madeInert.forEach((el) => {
        el.inert = true;
      });
      syncMapBar();
      Object.assign(page, { inert: false, scrollTop: 0 });
      setThemeBar();
      layerBox.hidden = true;
      layerMore.setAttribute('aria-expanded', 'false');
      reveal();
      const top = window.ResizeObserver ? page.querySelector<HTMLElement>('.set-top') : null;
      if (top) (S.topRO = new ResizeObserver(syncScrollPad)).observe(top);
      host.openListeners.forEach((fn) => fn());
      closeBtn.focus({ preventScroll: true });
    } else {
      page.style.scrollPaddingTop = '';
      S.madeInert.splice(0).forEach((el) => {
        el.inert = false;
      });
      themeMeta.setAttribute('content', S.themeBefore);
      const journeyChanged = journeySnapshot() !== S.journeyBefore;
      host.closeListeners.forEach((fn) => fn(journeyChanged));
    }
  }

  PRICING_HISTORY.onChange(renderPricing);
  SEARCH_HISTORY.KEY.onChange((elsewhere) => {
    if (elsewhere) renderSearchHistory();
  });
  closeBtn.addEventListener('click', host.close);
  page.addEventListener('keydown', (e) => {
    if (e.key === 'Escape') host.close();
  });
  SLOTS.onChange(['settings.parts', 'map.overlays'], mountParts);
  mountParts();

  return {
    isOpen: () => S.isOpen,
    setScrollTo: (anchor: string) => {
      S.scrollTo = anchor;
    },
    setOpen,
    reveal,
    render,
    onPatch(patch: Partial<Settings>, fromTab: boolean) {
      if (!fromTab) {
        if ('fareTracking' in patch) pricingStorageStatus.hidden = true;
        if ('searchHistory' in patch) searchHistoryStatus.hidden = true;
      } else if ('fareTracking' in patch) {
        PRICING_HISTORY.keepingChanged();
      }
      render();
    },
  };
}
