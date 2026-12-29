// Saved places, saved journeys, search history, and accessible Settings modal.
import { clear, el, icon } from '../dom.ts';
import { formatDuration, formatTime } from '../format.ts';
import { getLocale, LOCALE_LABELS, SUPPORTED_LOCALES, t, type Locale } from '../i18n.ts';
import type { AppState, AppStore, PlaceItem, SavedJourney, ThemeSetting, WalkSpeedSetting } from '../state.ts';

export interface SavedPanelOptions {
  container: HTMLElement;
  store: AppStore;
  onUsePlace: (place: PlaceItem, role: 'origin' | 'destination' | 'board') => void;
  onOpenSavedJourney: (journey: SavedJourney) => void;
  onShareSavedJourney: (journey: SavedJourney) => void;
}

export interface SavedPanelHandle {
  render(state: AppState): void;
  destroy(): void;
}

export function createSavedPanel(opts: SavedPanelOptions): SavedPanelHandle {
  const { container, store, onUsePlace, onOpenSavedJourney, onShareSavedJourney } = opts;
  const root = el('div', { className: 'saved-panel' });
  container.appendChild(root);

  function render(state: AppState): void {
    clear(root);

    // 1. Saved places
    const placesSec = el(
      'section',
      { className: 'saved-section' },
      el('h3', { className: 'section-heading' }, t('Saved places')),
    );
    if (state.savedPlaces.length === 0) {
      placesSec.appendChild(el('p', { className: 'empty-inline' }, t('No results')));
    } else {
      for (const place of state.savedPlaces) {
        const label = place.label === 'home' ? t('Home') : place.label === 'work' ? t('Work') : place.label;
        placesSec.appendChild(
          el(
            'div',
            { className: 'saved-card' },
            el(
              'div',
              { className: 'saved-card-info' },
              el('strong', null, place.name),
              label ? el('span', { className: 'meta-pill' }, label) : null,
            ),
            el(
              'div',
              { className: 'saved-card-actions' },
              el(
                'button',
                { type: 'button', className: 'chip-btn', onClick: () => onUsePlace(place, 'origin') },
                t('From here'),
              ),
              el(
                'button',
                { type: 'button', className: 'chip-btn', onClick: () => onUsePlace(place, 'destination') },
                t('To here'),
              ),
              place.id.startsWith('st:')
                ? el(
                    'button',
                    { type: 'button', className: 'chip-btn', onClick: () => onUsePlace(place, 'board') },
                    t('Departures'),
                  )
                : null,
              el(
                'button',
                {
                  type: 'button',
                  className: 'icon-btn',
                  ariaLabel: t('Remove'),
                  title: t('Remove'),
                  onClick: () => store.removeSavedPlace(place),
                },
                icon('close', 14),
              ),
            ),
          ),
        );
      }
    }
    root.appendChild(placesSec);

    // 2. Saved journeys
    const journeysSec = el(
      'section',
      { className: 'saved-section' },
      el('h3', { className: 'section-heading' }, t('Saved journeys')),
    );
    if (state.savedJourneys.length === 0) {
      journeysSec.appendChild(el('p', { className: 'empty-inline' }, t('No results')));
    } else {
      for (const j of state.savedJourneys) {
        journeysSec.appendChild(
          el(
            'div',
            { className: 'saved-card' },
            el(
              'button',
              {
                type: 'button',
                className: 'saved-journey-btn',
                onClick: () => onOpenSavedJourney(j),
              },
              el('strong', null, `${j.from.name} → ${j.to.name}`),
              el(
                'span',
                { className: 'saved-journey-meta' },
                `${formatTime(j.dep)} – ${formatTime(j.arr)} · ${formatDuration(j.durationS)}${j.lines.length ? ` · ${j.lines.join(' → ')}` : ''}`,
              ),
            ),
            el(
              'div',
              { className: 'saved-card-actions' },
              el(
                'button',
                {
                  type: 'button',
                  className: 'icon-btn',
                  ariaLabel: t('Share'),
                  title: t('Share'),
                  onClick: () => onShareSavedJourney(j),
                },
                icon('share', 15),
              ),
              el(
                'button',
                {
                  type: 'button',
                  className: 'icon-btn',
                  ariaLabel: t('Remove'),
                  title: t('Remove'),
                  onClick: () => store.removeSavedJourney(j.id),
                },
                icon('close', 14),
              ),
            ),
          ),
        );
      }
    }
    root.appendChild(journeysSec);

    // 3. Recent search history
    if (state.history.length > 0) {
      const historyHead = el(
        'div',
        { className: 'section-row' },
        el('h3', { className: 'section-heading' }, t('Recent')),
        el('button', { type: 'button', className: 'text-btn', onClick: () => store.clearHistory() }, t('Clear')),
      );
      const historySec = el('section', { className: 'saved-section' }, historyHead);
      for (const item of state.history.slice(0, 8)) {
        historySec.appendChild(
          el(
            'button',
            {
              type: 'button',
              className: 'list-card',
              onClick: () => onUsePlace(item, 'destination'),
            },
            icon('clock', 14),
            el('span', null, item.name),
          ),
        );
      }
      root.appendChild(historySec);
    }
  }

  render(store.getState());

  return {
    render,
    destroy() {
      root.remove();
    },
  };
}

export interface SettingsModalOptions {
  container: HTMLElement;
  store: AppStore;
  onChangeLocale: (locale: Locale) => void;
  onChangeTheme: (theme: ThemeSetting) => void;
  onChangeShowVehicles?: (show: boolean) => void;
  onResetSettings: () => void;
}

export interface SettingsModalHandle {
  render(state: AppState): void;
  destroy(): void;
}

export function createSettingsModal(opts: SettingsModalOptions): SettingsModalHandle {
  const { container, store, onChangeLocale, onChangeTheme, onChangeShowVehicles, onResetSettings } = opts;

  let previouslyFocused: HTMLElement | null = null;
  let wasOpen = false;
  let lastRenderKey = '';

  const backdrop = el('div', {
    className: 'modal-backdrop',
    hidden: true,
    onClick: (ev) => {
      if (ev.target === backdrop) closeModal();
    },
  });

  const dialog = el('div', {
    className: 'modal-dialog',
    role: 'dialog',
    ariaModal: 'true',
    ariaLabel: t('Settings'),
    tabIndex: -1,
  });

  backdrop.appendChild(dialog);
  container.appendChild(backdrop);

  function closeModal(): void {
    store.setSettingsOpen(false);
    previouslyFocused?.focus();
    previouslyFocused = null;
  }

  const onKeyDown = (ev: KeyboardEvent) => {
    if (ev.key === 'Escape' && store.getState().settingsOpen) {
      ev.preventDefault();
      closeModal();
    }
  };

  if (typeof document !== 'undefined') {
    document.addEventListener('keydown', onKeyDown);
  }

  function render(state: AppState): void {
    const isOpen = state.settingsOpen;
    backdrop.hidden = !isOpen;
    if (!isOpen) {
      wasOpen = false;
      lastRenderKey = '';
      return;
    }

    const justOpened = !wasOpen;
    if (justOpened) {
      previouslyFocused =
        typeof document !== 'undefined' && document.activeElement instanceof HTMLElement
          ? document.activeElement
          : null;
      wasOpen = true;
    }

    const { settings, meta } = state;
    const renderKey = `${settings.theme}|${settings.lang}|${settings.walkSpeed}|${settings.stepFree}|${settings.showVehicles}|${meta?.validFrom ?? ''}|${meta?.counts?.stations ?? ''}|${meta?.realtime?.enabled ?? ''}|${getLocale()}`;
    if (!justOpened && renderKey === lastRenderKey) return;
    lastRenderKey = renderKey;

    dialog.setAttribute('aria-label', t('Settings'));
    clear(dialog);

    const header = el(
      'div',
      { className: 'modal-header' },
      el('h2', null, t('Settings')),
      el(
        'button',
        {
          type: 'button',
          className: 'icon-btn',
          ariaLabel: t('Close'),
          title: t('Close'),
          onClick: closeModal,
        },
        icon('close', 18),
      ),
    );

    const themeSelect = el(
      'select',
      {
        className: 'setting-select',
        ariaLabel: t('Dark mode'),
        onChange: (ev) => {
          const val = (ev.target as HTMLSelectElement).value as ThemeSetting;
          onChangeTheme(val);
        },
      },
      el('option', { value: 'system', selected: settings.theme === 'system' }, 'Auto'),
      el('option', { value: 'light', selected: settings.theme === 'light' }, t('Switch to light')),
      el('option', { value: 'dark', selected: settings.theme === 'dark' }, t('Switch to dark')),
    );

    const langSelect = el(
      'select',
      {
        className: 'setting-select',
        ariaLabel: t('Language'),
        onChange: (ev) => {
          const val = (ev.target as HTMLSelectElement).value as Locale;
          onChangeLocale(val);
        },
      },
      ...SUPPORTED_LOCALES.map((loc) =>
        el('option', { value: loc, selected: settings.lang === loc }, LOCALE_LABELS[loc]),
      ),
    );

    const walkSpeedRow = el(
      'div',
      { className: 'segmented' },
      ...(['slow', 'normal', 'fast'] as WalkSpeedSetting[]).map((speed) => {
        const labelKey = speed === 'slow' ? 'Slow' : speed === 'fast' ? 'Fast' : 'Normal';
        return el(
          'button',
          {
            type: 'button',
            className: `seg-btn${settings.walkSpeed === speed ? ' is-active' : ''}`,
            ariaPressed: settings.walkSpeed === speed ? 'true' : 'false',
            onClick: () => store.updateSettings({ walkSpeed: speed }),
          },
          t(labelKey),
        );
      }),
    );

    const stepFreeCheck = el('input', {
      type: 'checkbox',
      checked: settings.stepFree,
      onChange: (ev) => store.updateSettings({ stepFree: (ev.target as HTMLInputElement).checked }),
    });

    const vehiclesCheck = el('input', {
      type: 'checkbox',
      checked: settings.showVehicles,
      onChange: (ev) => {
        const show = (ev.target as HTMLInputElement).checked;
        store.updateSettings({ showVehicles: show });
        onChangeShowVehicles?.(show);
      },
    });

    const metaBlock = meta
      ? el(
          'div',
          { className: 'meta-card' },
          el('div', { className: 'meta-line' }, `${t('Timetable')}: ${meta.validFrom} – ${meta.validTo}`),
          meta.counts
            ? el(
                'div',
                { className: 'meta-line' },
                `${t('{1} stops', meta.counts.stations.toLocaleString())} · ${meta.counts.trips.toLocaleString()} ${t('Journeys')}`,
              )
            : null,
          el('div', { className: 'meta-line' }, `${t('Live')}: ${meta.realtime?.enabled ? t('Live') : t('Timetable')}`),
        )
      : el('div', { className: 'meta-card muted' }, settings.engineUrl);

    const body = el(
      'div',
      { className: 'modal-body' },
      el('label', { className: 'setting-row' }, el('span', null, t('Dark mode')), themeSelect),
      el('label', { className: 'setting-row' }, el('span', null, t('Language')), langSelect),
      el('div', { className: 'setting-row is-col' }, el('span', null, t('Walking speed')), walkSpeedRow),
      el('label', { className: 'setting-row' }, el('span', null, t('Step-free')), stepFreeCheck),
      el('label', { className: 'setting-row' }, el('span', null, t('Live vehicles')), vehiclesCheck),
      el('div', { className: 'setting-row is-col' }, el('span', null, 'Kante'), metaBlock),
      el('button', { type: 'button', className: 'danger-btn', onClick: onResetSettings }, t('Reset all settings')),
    );

    dialog.appendChild(header);
    dialog.appendChild(body);
    if (justOpened) dialog.focus();
  }

  return {
    render,
    destroy() {
      if (typeof document !== 'undefined') {
        document.removeEventListener('keydown', onKeyDown);
      }
      backdrop.remove();
    },
  };
}
