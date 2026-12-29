// Unified origin, destination, and via stop search with debounced autocomplete and keyboard navigation.
import type { KanteApi } from '../api.ts';
import { clear, el, icon } from '../dom.ts';
import { modeFallbackColor, modeLabelKey } from '../format.ts';
import { PlaceKind } from '../gen/kante/v1/engine_pb.js';
import { getLocale, t } from '../i18n.ts';
import { placeFromProto, type AppState, type AppStore, type PlaceItem } from '../state.ts';

type FieldTarget = { kind: 'origin' } | { kind: 'destination' } | { kind: 'via'; index: number };

export interface SearchPanelOptions {
  container: HTMLElement;
  store: AppStore;
  api: KanteApi;
  debounceMs?: number;
  onLocate?: () => Promise<PlaceItem | null>;
  onRouteChanged?: () => void;
}

export interface SearchPanelHandle {
  render(state: AppState): void;
  destroy(): void;
}

export function createSearchPanel(opts: SearchPanelOptions): SearchPanelHandle {
  const { container, store, api, onLocate, onRouteChanged } = opts;
  const debounceMs = opts.debounceMs ?? 180;

  let activeTarget: FieldTarget | null = null;
  let suggestions: PlaceItem[] = [];
  let highlightIdx = -1;
  let loading = false;
  let draftQuery = '';
  let debounceTimer: ReturnType<typeof setTimeout> | null = null;
  let searchAbort: AbortController | null = null;
  let locating = false;
  let lastRenderKey = '';
  const comboboxInputs: HTMLInputElement[] = [];

  const root = el('div', { className: 'search-panel' });
  const fieldsWrap = el('div', { className: 'search-fields' });
  const dropdown = el('div', {
    className: 'search-dropdown',
    role: 'listbox',
    hidden: true,
  });

  root.appendChild(fieldsWrap);
  root.appendChild(dropdown);
  container.appendChild(root);

  function cancelPending(): void {
    if (debounceTimer !== null) {
      clearTimeout(debounceTimer);
      debounceTimer = null;
    }
    if (searchAbort) {
      searchAbort.abort();
      searchAbort = null;
    }
  }

  function closeDropdown(): void {
    activeTarget = null;
    suggestions = [];
    highlightIdx = -1;
    loading = false;
    dropdown.hidden = true;
    clear(dropdown);
    for (const inp of comboboxInputs) inp.setAttribute('aria-expanded', 'false');
  }

  function currentSuggestions(state: AppState, query: string): PlaceItem[] {
    if (query.trim().length > 0) return suggestions;
    const combined: PlaceItem[] = [];
    const seen = new Set<string>();
    for (const item of [...state.savedPlaces, ...state.history]) {
      const key = item.id || `${item.lat.toFixed(4)},${item.lon.toFixed(4)}`;
      if (seen.has(key)) continue;
      seen.add(key);
      combined.push(item);
      if (combined.length >= 8) break;
    }
    return combined;
  }

  function selectPlace(target: FieldTarget, place: PlaceItem): void {
    closeDropdown();
    if (target.kind === 'origin') {
      store.setOrigin(place);
    } else if (target.kind === 'destination') {
      store.setDestination(place);
    } else {
      store.setViaAt(target.index, place);
    }
    onRouteChanged?.();
  }

  function renderDropdown(): void {
    if (!activeTarget) {
      dropdown.hidden = true;
      clear(dropdown);
      return;
    }

    const state = store.getState();
    const list = currentSuggestions(state, draftQuery);
    clear(dropdown);

    if (loading && list.length === 0) {
      dropdown.hidden = false;
      dropdown.appendChild(el('div', { className: 'dropdown-empty' }, t('Searching…')));
      return;
    }

    if (list.length === 0) {
      if (draftQuery.trim().length > 0) {
        dropdown.hidden = false;
        dropdown.appendChild(el('div', { className: 'dropdown-empty' }, t('No results')));
      } else {
        dropdown.hidden = true;
      }
      return;
    }

    dropdown.hidden = false;
    if (draftQuery.trim().length === 0) {
      const headerLabel = state.savedPlaces.length > 0 ? t('Saved places') : t('Recent');
      dropdown.appendChild(el('div', { className: 'dropdown-section' }, headerLabel));
    }

    const target = activeTarget;
    list.forEach((place, idx) => {
      const modeDots = (place.modes ?? []).slice(0, 3).map((mode) =>
        el('span', {
          className: 'mode-dot',
          title: t(modeLabelKey(mode)),
          style: { background: modeFallbackColor(mode).bg },
        }),
      );

      const option = el(
        'button',
        {
          type: 'button',
          className: `dropdown-item${idx === highlightIdx ? ' is-active' : ''}`,
          role: 'option',
          ariaSelected: idx === highlightIdx ? 'true' : 'false',
          onClick: () => selectPlace(target, place),
        },
        el(
          'span',
          { className: 'dropdown-item-main' },
          el('span', { className: 'dropdown-item-name' }, place.name),
          place.detail ? el('span', { className: 'dropdown-item-detail' }, place.detail) : null,
        ),
        modeDots.length > 0 ? el('span', { className: 'dropdown-item-modes' }, ...modeDots) : null,
      );
      dropdown.appendChild(option);
    });
  }

  function scheduleSearch(query: string): void {
    cancelPending();
    draftQuery = query;
    const trimmed = query.trim();
    if (trimmed.length < 2) {
      suggestions = [];
      loading = false;
      highlightIdx = -1;
      renderDropdown();
      return;
    }

    loading = true;
    renderDropdown();

    const run = async () => {
      const ctl = new AbortController();
      searchAbort = ctl;
      try {
        const res = await api.search({
          query: trimmed,
          near: store.getState().userLocation,
          limit: 8,
          signal: ctl.signal,
        });
        if (ctl.signal.aborted) return;
        suggestions = res.results.map(placeFromProto);
        highlightIdx = suggestions.length > 0 ? 0 : -1;
      } catch {
        if (!ctl.signal.aborted) {
          suggestions = [];
          highlightIdx = -1;
        }
      } finally {
        if (!ctl.signal.aborted) {
          loading = false;
          renderDropdown();
        }
      }
    };

    if (debounceMs <= 0) {
      void run();
    } else {
      debounceTimer = setTimeout(() => void run(), debounceMs);
    }
  }

  function handleKeyDown(event: KeyboardEvent): void {
    if (!activeTarget) return;
    const list = currentSuggestions(store.getState(), draftQuery);
    if (event.key === 'Escape') {
      closeDropdown();
      return;
    }
    if (list.length === 0) return;

    if (event.key === 'ArrowDown') {
      event.preventDefault();
      highlightIdx = (highlightIdx + 1) % list.length;
      renderDropdown();
    } else if (event.key === 'ArrowUp') {
      event.preventDefault();
      highlightIdx = (highlightIdx - 1 + list.length) % list.length;
      renderDropdown();
    } else if (event.key === 'Enter') {
      event.preventDefault();
      const chosen = list[highlightIdx >= 0 ? highlightIdx : 0];
      if (chosen) selectPlace(activeTarget, chosen);
    }
  }

  async function handleLocateClick(): Promise<void> {
    if (!onLocate || locating) return;
    locating = true;
    render(store.getState());
    try {
      const place = await onLocate();
      if (place) {
        store.setOrigin(place);
        onRouteChanged?.();
      }
    } finally {
      locating = false;
      render(store.getState());
    }
  }

  function buildInputRow(
    target: FieldTarget,
    placeholder: string,
    value: string,
    dotClass: string,
    trailing?: HTMLElement | null,
  ): HTMLElement {
    const input = el('input', {
      type: 'text',
      className: 'search-input',
      value,
      placeholder,
      ariaLabel: placeholder,
      role: 'combobox',
      ariaAutocomplete: 'list',
      ariaExpanded: activeTarget && sameTarget(activeTarget, target) ? 'true' : 'false',
      onFocus: (ev) => {
        activeTarget = target;
        draftQuery = '';
        suggestions = [];
        highlightIdx = -1;
        for (const inp of comboboxInputs) {
          inp.setAttribute('aria-expanded', inp === ev.target ? 'true' : 'false');
        }
        renderDropdown();
      },
      onInput: (ev) => {
        activeTarget = target;
        const text = (ev.target as HTMLInputElement).value;
        if (text.trim() === '') {
          if (target.kind === 'origin' && store.getState().origin) store.setOrigin(null);
          else if (target.kind === 'destination' && store.getState().destination) store.setDestination(null);
        }
        scheduleSearch(text);
      },
      onKeyDown: handleKeyDown,
    });
    comboboxInputs.push(input);

    return el(
      'div',
      { className: 'search-row' },
      el('span', { className: `search-dot ${dotClass}` }),
      input,
      trailing ?? null,
    );
  }

  function sameTarget(a: FieldTarget, b: FieldTarget): boolean {
    if (a.kind !== b.kind) return false;
    if (a.kind === 'via' && b.kind === 'via') return a.index === b.index;
    return true;
  }

  function render(state: AppState): void {
    const activeEl = typeof document !== 'undefined' ? document.activeElement : null;
    const isEditing = activeEl && fieldsWrap.contains(activeEl);
    if (isEditing && activeTarget) {
      renderDropdown();
      return;
    }

    const renderKey = `${state.origin?.name ?? ''}|${state.destination?.name ?? ''}|${state.via.map((v) => v.name).join(',')}|${locating}|${getLocale()}`;
    if (renderKey === lastRenderKey) return;
    lastRenderKey = renderKey;

    clear(fieldsWrap);
    comboboxInputs.length = 0;

    const locateBtn = onLocate
      ? el(
          'button',
          {
            type: 'button',
            className: 'icon-btn',
            ariaLabel: t('Use my location'),
            title: t('Use my location'),
            disabled: locating,
            onClick: () => void handleLocateClick(),
          },
          icon('locate', 16),
        )
      : null;

    const originRow = buildInputRow(
      { kind: 'origin' },
      t('Where from?'),
      state.origin?.name ?? '',
      'dot-origin',
      locateBtn,
    );

    const viaRows = state.via.map((viaPlace, index) => {
      const removeBtn = el(
        'button',
        {
          type: 'button',
          className: 'icon-btn',
          ariaLabel: t('Remove the via stop'),
          title: t('Remove the via stop'),
          onClick: () => {
            store.removeVia(index);
            onRouteChanged?.();
          },
        },
        icon('close', 15),
      );
      return buildInputRow({ kind: 'via', index }, t('Via'), viaPlace.name, 'dot-via', removeBtn);
    });

    const destRow = buildInputRow(
      { kind: 'destination' },
      t('Where to?'),
      state.destination?.name ?? '',
      'dot-destination',
    );

    const swapBtn = el(
      'button',
      {
        type: 'button',
        className: 'icon-btn swap-btn',
        ariaLabel: t('Swap start and destination'),
        title: t('Swap start and destination'),
        onClick: () => {
          store.swapEndpoints();
          onRouteChanged?.();
        },
      },
      icon('swap', 18),
    );

    const addViaBtn =
      state.via.length < 3
        ? el(
            'button',
            {
              type: 'button',
              className: 'text-btn add-via-btn',
              onClick: () => {
                store.addVia({ id: '', name: '', lat: 0, lon: 0, kind: PlaceKind.UNSPECIFIED });
                render(store.getState());
              },
            },
            icon('plus', 14),
            t('Add a via stop'),
          )
        : null;

    const hasAnyPlace = Boolean(state.origin || state.destination || state.via.length > 0);
    const clearRouteBtn = hasAnyPlace
      ? el(
          'button',
          {
            type: 'button',
            className: 'text-btn',
            onClick: () => {
              closeDropdown();
              store.clearRoute();
            },
          },
          icon('close', 14),
          t('Clear'),
        )
      : null;

    const inputsCol = el('div', { className: 'search-inputs-col' }, originRow, ...viaRows, destRow);
    const mainRow = el('div', { className: 'search-main-row' }, inputsCol, swapBtn);
    fieldsWrap.appendChild(mainRow);
    if (addViaBtn || clearRouteBtn) {
      fieldsWrap.appendChild(el('div', { className: 'options-row' }, addViaBtn, clearRouteBtn));
    }
  }

  const onDocClick = (ev: MouseEvent) => {
    if (!root.contains(ev.target as Node)) closeDropdown();
  };
  if (typeof document !== 'undefined') {
    document.addEventListener('click', onDocClick);
  }

  render(store.getState());

  return {
    render,
    destroy() {
      cancelPending();
      if (typeof document !== 'undefined') {
        document.removeEventListener('click', onDocClick);
      }
      root.remove();
    },
  };
}
