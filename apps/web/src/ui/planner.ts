// Journey planner controls, results list with earlier/later pagination, and expandable leg detail.
import { clear, el, icon, lineBadge } from '../dom.ts';
import {
  delayMinutes,
  formatDelay,
  formatDistance,
  formatDuration,
  formatInputDateTime,
  formatPlatform,
  formatTime,
  modeLabelKey,
  parseSwissDateTime,
  resolveLineColor,
} from '../format.ts';
import { AlertKind, Mode, type Journey, type Quay, type RideLeg, type Walk } from '../gen/kante/v1/engine_pb.js';
import { getLocale, t } from '../i18n.ts';
import { savedJourneyFromJourney, type AppState, type AppStore } from '../state.ts';

const FILTER_MODES: readonly Mode[] = [Mode.RAIL, Mode.TRAM, Mode.BUS, Mode.METRO, Mode.BOAT, Mode.CABLEWAY];

export interface PlannerPanelOptions {
  container: HTMLElement;
  store: AppStore;
  onPlan: (cursor?: { kind: 'earlier' | 'later'; page: string }) => void;
  onRefresh: (journey: Journey) => void;
  onShare: (journey: Journey) => void;
  onOpenBoard: (stationId: string, stationName: string, lat: number, lon: number) => void;
}

export interface PlannerPanelHandle {
  render(state: AppState): void;
  destroy(): void;
}

export function createPlannerPanel(opts: PlannerPanelOptions): PlannerPanelHandle {
  const { container, store, onPlan, onRefresh, onShare, onOpenBoard } = opts;

  const expandedStops = new Set<string>();
  const expandedWalks = new Set<string>();

  const root = el('div', { className: 'planner-panel' });
  const optionsBar = el('div', { className: 'planner-options' });
  const resultsWrap = el('div', { className: 'planner-results' });

  root.appendChild(optionsBar);
  root.appendChild(resultsWrap);
  container.appendChild(root);

  let lastOptionsKey = '';

  function renderOptions(state: AppState): void {
    const { options } = state;
    const key = `${options.timeSec}|${options.arriveBy}|${options.stepFree}|${options.modes.join(',')}|${getLocale()}`;
    if (key === lastOptionsKey) return;
    lastOptionsKey = key;
    clear(optionsBar);

    const timingLabel = options.arriveBy ? t('Arrive by') : options.timeSec !== null ? t('Depart at') : t('Now');
    const timingSelect = el(
      'select',
      {
        className: 'select-pill',
        ariaLabel: timingLabel,
        onChange: (ev) => {
          const val = (ev.target as HTMLSelectElement).value;
          if (val === 'now') {
            store.setRouteOptions({ arriveBy: false, timeSec: null });
          } else if (val === 'dep') {
            store.setRouteOptions({
              arriveBy: false,
              timeSec: options.timeSec ?? Math.floor(Date.now() / 1000),
            });
          } else {
            store.setRouteOptions({
              arriveBy: true,
              timeSec: options.timeSec ?? Math.floor(Date.now() / 1000),
            });
          }
          onPlan();
        },
      },
      el('option', { value: 'now', selected: options.timeSec === null && !options.arriveBy }, t('Now')),
      el('option', { value: 'dep', selected: options.timeSec !== null && !options.arriveBy }, t('Depart at')),
      el('option', { value: 'arr', selected: options.arriveBy }, t('Arrive by')),
    );

    const timeInput =
      options.timeSec !== null
        ? el('input', {
            type: 'datetime-local',
            className: 'datetime-pill',
            value: formatInputDateTime(options.timeSec),
            ariaLabel: options.arriveBy ? t('Arrive by') : t('Depart at'),
            onChange: (ev) => {
              const parsed = parseSwissDateTime((ev.target as HTMLInputElement).value);
              if (parsed !== null) {
                store.setRouteOptions({ timeSec: parsed });
                onPlan();
              }
            },
          })
        : null;

    const stepFreeBtn = el(
      'button',
      {
        type: 'button',
        className: `filter-pill${options.stepFree ? ' is-active' : ''}`,
        ariaPressed: options.stepFree ? 'true' : 'false',
        onClick: () => {
          store.setRouteOptions({ stepFree: !options.stepFree });
          onPlan();
        },
      },
      icon('wheelchair', 14),
      t('Step-free'),
    );

    const timingRow = el('div', { className: 'options-row' }, timingSelect, timeInput, stepFreeBtn);

    const modeRow = el(
      'div',
      { className: 'mode-pills', role: 'group', ariaLabel: t('Transport types') },
      ...FILTER_MODES.map((mode) => {
        const active = options.modes.includes(mode);
        return el(
          'button',
          {
            type: 'button',
            className: `filter-pill${active ? ' is-active' : ''}`,
            ariaPressed: active ? 'true' : 'false',
            onClick: () => {
              store.toggleMode(mode);
              onPlan();
            },
          },
          t(modeLabelKey(mode)),
        );
      }),
    );

    optionsBar.appendChild(timingRow);
    optionsBar.appendChild(modeRow);
  }

  const delayTag = (live: number | undefined, aimed: number | undefined) => {
    const text = formatDelay(live, aimed);
    return text ? el('span', { className: 'delay-tag' }, ` ${text}`) : null;
  };

  const platformPill = (quay: Quay | undefined, plannedLabel?: string) => {
    const plat = formatPlatform(quay, plannedLabel);
    if (!plat.text) return null;
    return el('span', { className: `platform-pill${plat.changed ? ' is-changed' : ''}` }, t('Platform {1}', plat.text));
  };

  function renderRideLeg(journeyId: string, legIdx: number, ride: RideLeg): HTMLElement {
    const stopKey = `${journeyId}:${legIdx}`;
    const stopsOpen = expandedStops.has(stopKey);
    const depSec = ride.from?.dep ?? ride.from?.aimedDep;
    const arrSec = ride.to?.arr ?? ride.to?.aimedArr;
    const color = resolveLineColor(ride.line, ride.headsign).bg;

    const fromStation = ride.from?.quay?.stationName ?? '';
    const toStation = ride.to?.quay?.stationName ?? '';

    const boardStopBtn = ride.from?.quay?.stationId
      ? el(
          'button',
          {
            type: 'button',
            className: 'stop-link',
            onClick: () => {
              const pos = ride.from?.quay?.pos;
              onOpenBoard(
                ride.from!.quay!.stationId,
                fromStation,
                pos ? pos.latE7 / 1e7 : 0,
                pos ? pos.lonE7 / 1e7 : 0,
              );
            },
          },
          fromStation,
        )
      : el('span', { className: 'stop-name' }, fromStation);

    const intermediateToggle =
      ride.intermediate.length > 0
        ? el(
            'button',
            {
              type: 'button',
              className: 'text-btn leg-toggle',
              ariaExpanded: stopsOpen ? 'true' : 'false',
              onClick: () => {
                if (stopsOpen) expandedStops.delete(stopKey);
                else expandedStops.add(stopKey);
                renderResults(store.getState());
              },
            },
            stopsOpen ? t('Fewer stops') : t('{1} stops', ride.intermediate.length),
          )
        : null;

    const intermediateList =
      stopsOpen && ride.intermediate.length > 0
        ? el(
            'ul',
            { className: 'intermediate-list' },
            ...ride.intermediate.map((call) =>
              el(
                'li',
                { className: `intermediate-stop${call.skipped ? ' is-cancelled' : ''}` },
                el(
                  'span',
                  { className: 'stop-time' },
                  formatTime(call.dep ?? call.arr ?? call.aimedDep ?? call.aimedArr),
                ),
                el('span', { className: 'stop-title' }, call.quay?.stationName ?? ''),
              ),
            ),
          )
        : null;

    return el(
      'div',
      { className: `leg-card leg-ride${ride.cancelled ? ' is-cancelled' : ''}`, style: { '--leg-color': color } },
      el(
        'div',
        { className: 'leg-row' },
        el('span', { className: 'leg-time' }, formatTime(depSec), delayTag(ride.from?.dep, ride.from?.aimedDep)),
        boardStopBtn,
        platformPill(ride.from?.quay, ride.from?.plannedLabel),
      ),
      el(
        'div',
        { className: 'leg-meta' },
        lineBadge(ride.line, ride.headsign, ride.cancelled),
        el('span', { className: 'leg-headsign' }, ride.headsign),
        ride.cancelled ? el('span', { className: 'alert-pill is-severe' }, t('Cancelled')) : null,
        ride.stayOnBoard ? el('span', { className: 'meta-note' }, t('Stay on to {1}', toStation)) : null,
      ),
      intermediateToggle,
      intermediateList,
      el(
        'div',
        { className: 'leg-row' },
        el('span', { className: 'leg-time' }, formatTime(arrSec), delayTag(ride.to?.arr, ride.to?.aimedArr)),
        el('span', { className: 'stop-name' }, toStation),
        platformPill(ride.to?.quay, ride.to?.plannedLabel),
      ),
    );
  }

  function renderWalkLeg(journeyId: string, legIdx: number, walk: Walk): HTMLElement {
    const walkKey = `${journeyId}:w:${legIdx}`;
    const stepsOpen = expandedWalks.has(walkKey);
    const summary = `${formatDuration(walk.durationS)} · ${formatDistance(walk.distanceM)}`;

    const toggleBtn =
      walk.steps.length > 0
        ? el(
            'button',
            {
              type: 'button',
              className: 'text-btn leg-toggle',
              ariaExpanded: stepsOpen ? 'true' : 'false',
              onClick: () => {
                if (stepsOpen) expandedWalks.delete(walkKey);
                else expandedWalks.add(walkKey);
                renderResults(store.getState());
              },
            },
            stepsOpen ? t('Hide directions') : t('Walking directions'),
          )
        : null;

    const stepsList =
      stepsOpen && walk.steps.length > 0
        ? el(
            'ol',
            { className: 'walk-steps' },
            ...walk.steps.map((step) =>
              el(
                'li',
                { className: 'walk-step' },
                el('span', null, step.text || step.name || t('On foot')),
                step.distM > 0 ? el('span', { className: 'step-dist' }, formatDistance(step.distM)) : null,
              ),
            ),
          )
        : null;

    return el(
      'div',
      { className: 'leg-card leg-walk' },
      el(
        'div',
        { className: 'leg-walk-head' },
        icon('walk', 15),
        el('span', null, t('Walk {1}', summary)),
        walk.stepFree ? el('span', { className: 'meta-pill' }, t('Step-free')) : null,
      ),
      toggleBtn,
      stepsList,
    );
  }

  function renderJourneyDetail(state: AppState, journey: Journey): HTMLElement {
    const saved = store.isJourneySaved(journey);

    const alertText = (kind: AlertKind, text: string) =>
      text ||
      (kind === AlertKind.MISSED_CONNECTION
        ? t('Missed connection')
        : kind === AlertKind.TIGHT_CHANGE
          ? t('Tight connection')
          : t('Cancelled'));

    const actions = el(
      'div',
      { className: 'journey-actions' },
      el(
        'button',
        { type: 'button', className: 'action-btn', onClick: () => onRefresh(journey) },
        icon('refresh', 15),
        t('Update times'),
      ),
      el(
        'button',
        {
          type: 'button',
          className: `action-btn${saved ? ' is-active' : ''}`,
          onClick: () => {
            if (!state.origin || !state.destination) return;
            const entry = savedJourneyFromJourney(journey, state.origin, state.destination, state.via);
            if (saved) store.removeSavedJourney(entry.id);
            else store.saveJourney(entry);
          },
        },
        icon(saved ? 'bookmark-filled' : 'bookmark', 15),
        saved ? t('Saved ✓') : t('Save journey'),
      ),
      el(
        'button',
        { type: 'button', className: 'action-btn', onClick: () => onShare(journey) },
        icon('share', 15),
        t('Share'),
      ),
    );

    const alertItems = journey.alerts.map((alert) =>
      el(
        'div',
        { className: `journey-alert alert-sev-${alert.severity}` },
        icon('alert', 15),
        el('span', null, alertText(alert.kind, alert.text)),
      ),
    );

    const legs = journey.legs.map((leg, idx) => {
      if (leg.kind.case === 'ride') return renderRideLeg(journey.id, idx, leg.kind.value);
      if (leg.kind.case === 'walk') return renderWalkLeg(journey.id, idx, leg.kind.value);
      return null;
    });

    return el('div', { className: 'journey-detail' }, actions, ...alertItems, ...legs);
  }

  function renderJourneyCard(state: AppState, journey: Journey): HTMLElement {
    const selected = state.selectedJourneyId === journey.id;
    const rides = journey.legs.filter((l) => l.kind.case === 'ride').map((l) => l.kind.value as RideLeg);
    const firstRide = rides[0];
    const depDelay = firstRide ? delayMinutes(firstRide.from?.dep, firstRide.from?.aimedDep) : 0;
    const anyCancelled = rides.some((r) => r.cancelled);
    const transfersLabel =
      journey.transfers === 0
        ? t('Direct')
        : journey.transfers === 1 && getLocale() === 'en'
          ? '1 change'
          : t('{1} changes', journey.transfers);

    const badges =
      rides.length > 0
        ? rides.map((ride) => lineBadge(ride.line, ride.headsign, ride.cancelled))
        : [el('span', { className: 'meta-pill' }, icon('walk', 13), t('On foot'))];

    const summaryBtn = el(
      'button',
      {
        type: 'button',
        className: 'journey-summary',
        ariaExpanded: selected ? 'true' : 'false',
        onClick: () => store.selectJourney(selected ? null : journey.id),
      },
      el(
        'div',
        { className: 'journey-times' },
        el(
          'span',
          { className: 'journey-clock' },
          formatTime(journey.dep),
          depDelay !== 0
            ? el(
                'span',
                { className: `delay-tag${depDelay > 0 ? ' is-late' : ''}` },
                ` ${depDelay > 0 ? `+${depDelay}'` : `${depDelay}'`}`,
              )
            : null,
          ` – ${formatTime(journey.arr)}`,
        ),
        el('span', { className: 'journey-duration' }, formatDuration(journey.durationS)),
      ),
      el(
        'div',
        { className: 'journey-sub' },
        el('div', { className: 'journey-badges' }, ...badges),
        el(
          'span',
          { className: 'journey-meta' },
          anyCancelled ? el('span', { className: 'alert-pill is-severe' }, t('Cancelled')) : transfersLabel,
        ),
      ),
    );

    return el(
      'article',
      { className: `journey-card${selected ? ' is-selected' : ''}` },
      summaryBtn,
      selected ? renderJourneyDetail(state, journey) : null,
    );
  }

  function renderResults(state: AppState): void {
    clear(resultsWrap);

    for (const notice of state.planNotices) {
      resultsWrap.appendChild(el('div', { className: 'banner-notice' }, icon('alert', 15), notice));
    }

    if (state.planError) {
      resultsWrap.appendChild(
        el(
          'div',
          { className: 'empty-state is-error' },
          el('p', null, state.planError),
          el('button', { type: 'button', className: 'primary-btn', onClick: () => onPlan() }, t('Try again')),
        ),
      );
      return;
    }

    if (state.planLoading && state.journeys.length === 0) {
      resultsWrap.appendChild(el('div', { className: 'empty-state' }, t('Searching…')));
      return;
    }

    if (!state.origin || !state.destination) {
      resultsWrap.appendChild(el('div', { className: 'empty-state muted' }, `${t('Where from?')} → ${t('Where to?')}`));
      return;
    }

    if (state.journeys.length === 0 && !state.walkOnly) {
      resultsWrap.appendChild(el('div', { className: 'empty-state' }, t('No way there by public transport today.')));
      return;
    }

    if (state.earlierCursor) {
      const page = state.earlierCursor;
      resultsWrap.appendChild(
        el(
          'button',
          {
            type: 'button',
            className: 'pager-btn',
            disabled: state.planLoading,
            onClick: () => onPlan({ kind: 'earlier', page }),
          },
          t('Earlier'),
        ),
      );
    }

    for (const journey of state.journeys) {
      resultsWrap.appendChild(renderJourneyCard(state, journey));
    }

    if (state.walkOnly) {
      resultsWrap.appendChild(renderJourneyCard(state, state.walkOnly));
    }

    if (state.laterCursor) {
      const page = state.laterCursor;
      resultsWrap.appendChild(
        el(
          'button',
          {
            type: 'button',
            className: 'pager-btn',
            disabled: state.planLoading,
            onClick: () => onPlan({ kind: 'later', page }),
          },
          t('Later'),
        ),
      );
    }
  }

  function render(state: AppState): void {
    renderOptions(state);
    renderResults(state);
  }

  render(store.getState());

  return {
    render,
    destroy() {
      root.remove();
    },
  };
}
