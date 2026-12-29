// Station departure board panel with live countdowns and trip stop inspection via GetTrip.
import type { KanteApi } from '../api.ts';
import { clear, el, icon, lineBadge } from '../dom.ts';
import { formatCountdown, formatDelay, formatPlatform, formatTime } from '../format.ts';
import { PlaceKind, type Departure, type Quay, type Trip } from '../gen/kante/v1/engine_pb.js';
import { t } from '../i18n.ts';
import { placeFromProto, type AppState, type AppStore, type PlaceItem } from '../state.ts';

export interface BoardPanelOptions {
  container: HTMLElement;
  store: AppStore;
  api: KanteApi;
  debounceMs?: number;
  onLoadBoard: (station: PlaceItem) => void;
  onInspectTrip: (tripId: string, serviceDate: string) => void;
}

export interface BoardPanelHandle {
  render(state: AppState): void;
  destroy(): void;
}

export function createBoardPanel(opts: BoardPanelOptions): BoardPanelHandle {
  const { container, store, api, onLoadBoard, onInspectTrip } = opts;
  const debounceMs = opts.debounceMs ?? 180;

  let suggestions: PlaceItem[] = [];
  let searching = false;
  let timer: ReturnType<typeof setTimeout> | null = null;
  let abort: AbortController | null = null;

  const root = el('div', { className: 'board-panel' });
  const searchWrap = el('div', { className: 'board-search' });
  const dropdown = el('div', { className: 'search-dropdown', role: 'listbox', hidden: true });
  const body = el('div', { className: 'board-body' });

  const searchInput = el('input', {
    type: 'text',
    className: 'search-input',
    placeholder: t('Search places'),
    ariaLabel: t('Departures'),
    onInput: (ev) => scheduleStationSearch((ev.target as HTMLInputElement).value),
    onKeyDown: (ev) => {
      if (ev.key === 'Escape') {
        suggestions = [];
        renderDropdown();
      } else if (ev.key === 'Enter' && suggestions.length > 0) {
        ev.preventDefault();
        pickStation(suggestions[0]);
      }
    },
  });

  searchWrap.appendChild(el('div', { className: 'search-row' }, icon('train', 16), searchInput));
  searchWrap.appendChild(dropdown);
  root.appendChild(searchWrap);
  root.appendChild(body);
  container.appendChild(root);

  function cancelSearch(): void {
    if (timer !== null) {
      clearTimeout(timer);
      timer = null;
    }
    if (abort) {
      abort.abort();
      abort = null;
    }
  }

  function pickStation(station: PlaceItem): void {
    suggestions = [];
    searchInput.value = station.name;
    renderDropdown();
    onLoadBoard(station);
  }

  function scheduleStationSearch(text: string): void {
    cancelSearch();
    const trimmed = text.trim();
    if (trimmed.length < 2) {
      suggestions = [];
      searching = false;
      renderDropdown();
      return;
    }

    searching = true;
    renderDropdown();

    const run = async () => {
      const ctl = new AbortController();
      abort = ctl;
      try {
        const res = await api.search({
          query: trimmed,
          near: store.getState().userLocation,
          limit: 8,
          signal: ctl.signal,
        });
        if (ctl.signal.aborted) return;
        suggestions = res.results
          .map(placeFromProto)
          .filter((p) => p.kind === PlaceKind.STATION || p.id.startsWith('st:'));
      } catch {
        if (!ctl.signal.aborted) suggestions = [];
      } finally {
        if (!ctl.signal.aborted) {
          searching = false;
          renderDropdown();
        }
      }
    };

    if (debounceMs <= 0) {
      void run();
    } else {
      timer = setTimeout(() => void run(), debounceMs);
    }
  }

  function renderDropdown(): void {
    clear(dropdown);
    if (searching && suggestions.length === 0) {
      dropdown.hidden = false;
      dropdown.appendChild(el('div', { className: 'dropdown-empty' }, t('Searching…')));
      return;
    }
    if (suggestions.length === 0) {
      dropdown.hidden = true;
      return;
    }
    dropdown.hidden = false;
    for (const st of suggestions) {
      dropdown.appendChild(
        el(
          'button',
          {
            type: 'button',
            className: 'dropdown-item',
            role: 'option',
            onClick: () => pickStation(st),
          },
          el(
            'span',
            { className: 'dropdown-item-main' },
            el('span', { className: 'dropdown-item-name' }, st.name),
            st.detail ? el('span', { className: 'dropdown-item-detail' }, st.detail) : null,
          ),
        ),
      );
    }
  }

  function renderTripView(trip: Trip): HTMLElement {
    const header = el(
      'div',
      { className: 'trip-header' },
      el(
        'button',
        { type: 'button', className: 'text-btn', onClick: () => store.setSelectedTrip(null) },
        `← ${t('Back')}`,
      ),
      el(
        'div',
        { className: 'trip-title' },
        lineBadge(trip.line, trip.headsign, trip.cancelled),
        el('strong', null, trip.headsign),
      ),
    );

    const stopsList = el(
      'ol',
      { className: 'trip-stops' },
      ...trip.calls.map((call) => {
        const depTime = call.dep ?? call.arr ?? call.aimedDep ?? call.aimedArr;
        const delay = formatDelay(call.dep ?? call.arr, call.aimedDep ?? call.aimedArr);
        const plat = formatPlatform(call.quay, call.plannedLabel);
        return el(
          'li',
          { className: `trip-stop${call.skipped ? ' is-cancelled' : ''}` },
          el(
            'span',
            { className: 'stop-time' },
            formatTime(depTime),
            delay ? el('span', { className: 'delay-tag' }, ` ${delay}`) : null,
          ),
          el('span', { className: 'stop-title' }, call.quay?.stationName ?? ''),
          plat.text ? el('span', { className: `platform-pill${plat.changed ? ' is-changed' : ''}` }, plat.text) : null,
        );
      }),
    );

    return el('div', { className: 'trip-detail' }, header, stopsList);
  }

  function renderDepartureRow(dep: Departure, quays: Map<string, Quay>, nowSec: number): HTMLElement {
    const delay = formatDelay(dep.dep, dep.aimedDep);
    const quay = quays.get(dep.quayId);
    const plat = formatPlatform(quay, dep.plannedLabel);

    return el(
      'button',
      {
        type: 'button',
        className: `departure-row${dep.cancelled ? ' is-cancelled' : ''}`,
        onClick: () => onInspectTrip(dep.tripId, dep.serviceDate),
      },
      lineBadge(dep.line, dep.headsign, dep.cancelled),
      el(
        'span',
        { className: 'departure-dest' },
        el('span', { className: 'departure-headsign' }, dep.headsign),
        el(
          'span',
          { className: 'departure-sub' },
          formatTime(dep.dep),
          delay ? el('span', { className: 'delay-tag' }, ` ${delay}`) : null,
          plat.text
            ? el(
                'span',
                { className: `platform-pill${plat.changed ? ' is-changed' : ''}` },
                t('Platform {1}', plat.text),
              )
            : null,
          dep.cancelled ? el('span', { className: 'alert-pill is-severe' }, t('Cancelled')) : null,
        ),
      ),
      el(
        'span',
        { className: `departure-countdown${dep.live ? ' is-live' : ''}` },
        dep.cancelled ? '×' : formatCountdown(dep.dep, nowSec),
      ),
    );
  }

  function render(state: AppState): void {
    searchInput.placeholder = t('Search places');
    searchInput.setAttribute('aria-label', t('Departures'));
    if (state.boardStation && searchInput.value !== state.boardStation.name && document.activeElement !== searchInput) {
      searchInput.value = state.boardStation.name;
    }

    clear(body);

    if (state.selectedTrip) {
      body.appendChild(renderTripView(state.selectedTrip));
      return;
    }

    if (state.tripLoading) {
      body.appendChild(el('div', { className: 'empty-state' }, t('Searching…')));
      return;
    }

    if (!state.boardStation) {
      const quickStations = [...state.savedPlaces, ...state.history]
        .filter((p) => p.kind === PlaceKind.STATION || p.id.startsWith('st:'))
        .slice(0, 5);

      if (quickStations.length > 0) {
        body.appendChild(el('h3', { className: 'section-heading' }, t('Recent')));
        for (const st of quickStations) {
          body.appendChild(
            el(
              'button',
              { type: 'button', className: 'list-card', onClick: () => pickStation(st) },
              icon('train', 15),
              el('span', null, st.name),
            ),
          );
        }
      } else {
        body.appendChild(el('div', { className: 'empty-state muted' }, t('Search places')));
      }
      return;
    }

    const station = state.boardStation;
    const isSaved = store.isPlaceSaved(station);
    const header = el(
      'div',
      { className: 'board-header' },
      el(
        'div',
        { className: 'board-title' },
        el('h2', null, station.name),
        state.boardData
          ? el(
              'span',
              { className: `status-pill${state.boardData.realtime ? ' is-live' : ''}` },
              state.boardData.realtime ? t('Live') : t('Timetable'),
            )
          : null,
      ),
      el(
        'div',
        { className: 'board-actions' },
        el(
          'button',
          {
            type: 'button',
            className: 'icon-btn',
            ariaLabel: t('Save'),
            title: t('Save'),
            onClick: () => {
              if (isSaved) store.removeSavedPlace(station);
              else store.savePlace(station);
            },
          },
          icon(isSaved ? 'bookmark-filled' : 'bookmark', 16),
        ),
        el(
          'button',
          {
            type: 'button',
            className: 'icon-btn',
            ariaLabel: t('Update times'),
            title: t('Update times'),
            onClick: () => onLoadBoard(station),
          },
          icon('refresh', 16),
        ),
      ),
    );
    body.appendChild(header);

    if (state.boardLoading && !state.boardData) {
      body.appendChild(el('div', { className: 'empty-state' }, t('Loading departures…')));
      return;
    }

    if (state.boardError) {
      body.appendChild(
        el(
          'div',
          { className: 'empty-state is-error' },
          el('p', null, state.boardError),
          el(
            'button',
            { type: 'button', className: 'primary-btn', onClick: () => onLoadBoard(station) },
            t('Try again'),
          ),
        ),
      );
      return;
    }

    const departures = state.boardData?.departures ?? [];
    if (departures.length === 0) {
      body.appendChild(el('div', { className: 'empty-state' }, t('No departures in the next hours.')));
      return;
    }

    const quays = new Map<string, Quay>((state.boardData?.quays ?? []).map((q) => [q.id, q]));
    const nowSec = Math.floor(Date.now() / 1000);
    const list = el('div', { className: 'departure-list' });
    for (const dep of departures) {
      list.appendChild(renderDepartureRow(dep, quays, nowSec));
    }
    body.appendChild(list);
  }

  render(store.getState());

  return {
    render,
    destroy() {
      cancelSearch();
      root.remove();
    },
  };
}
