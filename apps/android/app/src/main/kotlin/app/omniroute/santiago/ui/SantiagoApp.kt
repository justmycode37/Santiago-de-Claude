package app.omniroute.santiago.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Bookmark
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.DepartureBoard
import androidx.compose.material.icons.filled.NotificationsActive
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.api.LatLon
import app.omniroute.santiago.data.SavedPlaceRole
import app.omniroute.santiago.live.FollowSnapshot
import kante.v1.Place

/** Root Compose scaffold combining the full-bleed map, floating top chrome, and active sheet. */
@Composable
fun SantiagoApp(
    viewModel: AppViewModel,
    onShareText: (title: String, text: String) -> Unit,
    onRequestLocation: ((LatLon?) -> Unit) -> Unit,
    onRequestNotificationPermission: () -> Unit,
) {
    val state by viewModel.state.collectAsState()
    val snackbarHostState = remember { SnackbarHostState() }

    LaunchedEffect(state.snackbarMessage) {
        val msg = state.snackbarMessage ?: return@LaunchedEffect
        snackbarHostState.showSnackbar(msg)
        viewModel.dismissSnackbar()
    }

    BackHandler(enabled = state.sheetMode != SheetMode.PLANNER) {
        viewModel.navigateBack()
    }

    SantiagoTheme(preference = state.settings.theme) {
        Box(modifier = Modifier.fillMaxSize()) {
            // 1. Interactive full-bleed MapLibre Native map (with fallback canvas on host JVM)
            MapPane(
                journey = state.selectedJourney ?: state.journeys.firstOrNull(),
                trip = if (state.sheetMode == SheetMode.TRIP_STOPS) state.selectedTrip else null,
                vehicles = state.vehicles,
                tappedPlace = state.mapTappedPlace,
                lineColors = state.lineColors,
                initialCenter = state.mapCenter,
                initialZoom = state.mapZoom,
                fitRouteNonce = state.fitRouteNonce,
                onMapTap = viewModel::onMapTap,
                onBoundsChanged = viewModel::onMapBoundsChanged,
                modifier = Modifier.fillMaxSize(),
            )

            // 2. Top floating chrome (live follow banner + quick utility pills)
            Column(
                modifier =
                    Modifier.align(Alignment.TopCenter)
                        .fillMaxWidth()
                        .statusBarsPadding()
                        .padding(horizontal = 12.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                TopUtilityBar(
                    state = state,
                    onOpenBoard = { viewModel.openNearestBoard() },
                    onOpenSaved = viewModel::openSaved,
                    onOpenSettings = viewModel::openSettings,
                )

                state.followSnapshot?.let { follow ->
                    ActiveFollowBanner(
                        snapshot = follow,
                        stopLabel = state.i18n.t("Close"),
                        onStop = viewModel::stopFollowing,
                    )
                }

                state.mapTappedPlace?.let { tapped ->
                    MapTappedPlaceCard(
                        place = tapped,
                        i18n = state.i18n,
                        onSetFrom = { viewModel.setFromPlace(tapped) },
                        onSetTo = { viewModel.setToPlace(tapped) },
                        onOpenBoard = { viewModel.openBoardForPlace(tapped) },
                        onSave = { viewModel.savePlace(tapped) },
                        onDismiss = viewModel::dismissMapTappedPlace,
                    )
                }
            }

            // 3. Bottom modal/persistent sheet surface
            Surface(
                modifier = Modifier.align(Alignment.BottomCenter).fillMaxWidth().heightIn(max = 520.dp),
                shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp),
                color = MaterialTheme.colorScheme.surface,
                contentColor = MaterialTheme.colorScheme.onSurface,
                tonalElevation = 3.dp,
                shadowElevation = 10.dp,
            ) {
                Box(Modifier.navigationBarsPadding()) {
                    when (state.sheetMode) {
                        SheetMode.PLANNER ->
                            PlannerSheet(
                                state = state,
                                onOpenSearch = { target -> viewModel.openSearch(target) },
                                onSwap = viewModel::swapFromTo,
                                onRemoveVia = viewModel::removeVia,
                                onUseCurrentLocation = {
                                    onRequestLocation { coords ->
                                        if (coords != null) {
                                            viewModel.useCurrentLocation(coords, SearchTarget.FROM)
                                        }
                                    }
                                },
                                onSetTime = viewModel::setTripTime,
                                onToggleOptions = viewModel::toggleOptions,
                                onToggleStepFree = viewModel::setStepFree,
                                onToggleMode = viewModel::toggleModeFilter,
                                onPlan = { viewModel.planRoute() },
                                onLoadEarlier = viewModel::loadEarlier,
                                onLoadLater = viewModel::loadLater,
                                onOpenJourney = viewModel::openJourney,
                                onOpenBoard = { viewModel.openNearestBoard() },
                                onOpenSaved = viewModel::openSaved,
                                onOpenSettings = viewModel::openSettings,
                                onQuickToSaved = { role ->
                                    val saved = state.savedPlaces.firstOrNull { it.role == role }
                                    if (saved != null) {
                                        viewModel.setToPlace(saved.place.toProtoPlace())
                                    } else {
                                        viewModel.openSearch(
                                            if (role == SavedPlaceRole.HOME) SearchTarget.SAVE_HOME
                                            else SearchTarget.SAVE_WORK,
                                        )
                                    }
                                },
                            )
                        SheetMode.SEARCH ->
                            SearchSheet(
                                state = state,
                                onQueryChange = viewModel::updateSearchQuery,
                                onSelectPlace = viewModel::selectSearchResult,
                                onOpenBoard = viewModel::openBoardForPlace,
                                onSavePlace = { viewModel.savePlace(it) },
                                onUseCurrentLocation = {
                                    onRequestLocation { coords ->
                                        if (coords != null) {
                                            viewModel.useCurrentLocation(coords, state.searchTarget)
                                        }
                                    }
                                },
                                onClearHistory = viewModel::clearSearchHistory,
                                onBack = { viewModel.navigateBack() },
                            )
                        SheetMode.JOURNEY_DETAIL ->
                            JourneyDetailSheet(
                                state = state,
                                onBack = { viewModel.navigateBack() },
                                onToggleLegExpanded = viewModel::toggleLegExpanded,
                                onRefresh = viewModel::refreshSelectedJourney,
                                onToggleFollow = {
                                    val selectedId = state.selectedJourney?.id
                                    if (state.followSnapshot?.journeyId == selectedId) {
                                        viewModel.stopFollowing()
                                    } else {
                                        onRequestNotificationPermission()
                                        viewModel.startFollowingSelectedJourney()
                                    }
                                },
                                onSaveJourney = viewModel::saveSelectedJourney,
                                onShareJourney = {
                                    viewModel.buildShareLinkForSelectedJourney()?.let { (title, text) ->
                                        onShareText(title, text)
                                    }
                                },
                                onOpenTrip = viewModel::openTrip,
                            )
                        SheetMode.BOARD ->
                            BoardSheet(
                                state = state,
                                nowEpochSec = System.currentTimeMillis() / 1000L,
                                onBack = { viewModel.navigateBack() },
                                onSearchStation = { viewModel.openSearch(SearchTarget.BOARD) },
                                onRefresh = viewModel::refreshBoard,
                                onSelectQuay = viewModel::selectBoardQuay,
                                onSelectDeparture = { dep -> viewModel.openTrip(dep.tripId, dep.serviceDate) },
                                onPlanFromStation = viewModel::setFromPlace,
                                onPlanToStation = viewModel::setToPlace,
                            )
                        SheetMode.TRIP_STOPS ->
                            TripStopsSheet(
                                state = state,
                                onBack = { viewModel.navigateBack() },
                                onPlanToStop = viewModel::setToPlace,
                            )
                        SheetMode.SAVED ->
                            SavedSheet(
                                state = state,
                                onBack = { viewModel.navigateBack() },
                                onAddSavedPlace = { target -> viewModel.openSearch(target) },
                                onSelectSavedPlace = { saved -> viewModel.setToPlace(saved.place.toProtoPlace()) },
                                onDeleteSavedPlace = viewModel::deleteSavedPlace,
                                onOpenSavedJourney = viewModel::openSavedJourney,
                                onDeleteSavedJourney = viewModel::deleteSavedJourney,
                            )
                        SheetMode.SETTINGS ->
                            SettingsSheet(
                                state = state,
                                onBack = { viewModel.navigateBack() },
                                onSetTheme = viewModel::setTheme,
                                onSetLanguage = viewModel::setLanguage,
                                onSetWalkSpeed = viewModel::setWalkSpeed,
                                onSetStepFree = viewModel::setStepFree,
                                onSetShowVehicles = viewModel::setShowLiveVehicles,
                                onToggleMode = viewModel::toggleModeFilter,
                                onClearHistory = viewModel::clearSearchHistory,
                                onRefreshMeta = viewModel::loadMeta,
                            )
                    }
                }
            }

            SnackbarHost(
                hostState = snackbarHostState,
                modifier = Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 16.dp),
            )
        }
    }
}

@Composable
private fun TopUtilityBar(
    state: SantiagoUiState,
    onOpenBoard: () -> Unit,
    onOpenSaved: () -> Unit,
    onOpenSettings: () -> Unit,
) {
    val i18n = state.i18n
    Row(
        modifier = Modifier.fillMaxWidth(),
        horizontalArrangement = Arrangement.SpaceBetween,
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Surface(
            shape = RoundedCornerShape(999.dp),
            color = MaterialTheme.colorScheme.surface.copy(alpha = 0.94f),
            contentColor = MaterialTheme.colorScheme.onSurface,
            shadowElevation = 4.dp,
        ) {
            Text(
                text = "Santiago",
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.primary,
                modifier = Modifier.padding(horizontal = 14.dp, vertical = 8.dp),
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            Surface(
                shape = RoundedCornerShape(999.dp),
                color = MaterialTheme.colorScheme.surface.copy(alpha = 0.94f),
                contentColor = MaterialTheme.colorScheme.onSurface,
                shadowElevation = 4.dp,
            ) {
                Row {
                    IconButton(onClick = onOpenBoard, modifier = Modifier.testTag("top_board")) {
                        Icon(Icons.Default.DepartureBoard, contentDescription = i18n.t("Departures"))
                    }
                    IconButton(onClick = onOpenSaved, modifier = Modifier.testTag("top_saved")) {
                        Icon(Icons.Default.Bookmark, contentDescription = i18n.t("Saved"))
                    }
                    IconButton(onClick = onOpenSettings, modifier = Modifier.testTag("top_settings")) {
                        Icon(Icons.Default.Settings, contentDescription = i18n.t("Settings"))
                    }
                }
            }
        }
    }
}

@Composable
private fun ActiveFollowBanner(
    snapshot: FollowSnapshot,
    stopLabel: String,
    onStop: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(14.dp),
        color = MaterialTheme.colorScheme.primaryContainer,
        shadowElevation = 4.dp,
        modifier = Modifier.fillMaxWidth().testTag("follow_banner"),
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Icon(
                Icons.Default.NotificationsActive,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onPrimaryContainer,
                modifier = Modifier.size(18.dp),
            )
            Spacer(Modifier.width(8.dp))
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = snapshot.notificationTitle(),
                    style = MaterialTheme.typography.labelLarge,
                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = snapshot.notificationText(),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            TextButton(onClick = onStop, modifier = Modifier.testTag("follow_stop")) {
                Text(stopLabel)
            }
        }
    }
}

@Composable
private fun MapTappedPlaceCard(
    place: Place,
    i18n: app.omniroute.santiago.data.I18n,
    onSetFrom: () -> Unit,
    onSetTo: () -> Unit,
    onOpenBoard: () -> Unit,
    onSave: () -> Unit,
    onDismiss: () -> Unit,
) {
    Surface(
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        shadowElevation = 6.dp,
        modifier = Modifier.fillMaxWidth().testTag("map_tapped_card"),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Text(
                    text = place.name,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f),
                )
                IconButton(onClick = onDismiss, modifier = Modifier.size(28.dp)) {
                    Icon(Icons.Default.Close, contentDescription = i18n.t("Close"), modifier = Modifier.size(18.dp))
                }
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                AssistChip(onClick = onSetFrom, label = { Text(i18n.t("From")) })
                AssistChip(onClick = onSetTo, label = { Text(i18n.t("To here")) })
                AssistChip(onClick = onOpenBoard, label = { Text(i18n.t("Departures")) })
                AssistChip(onClick = onSave, label = { Text(i18n.t("Save")) })
            }
        }
    }
}
