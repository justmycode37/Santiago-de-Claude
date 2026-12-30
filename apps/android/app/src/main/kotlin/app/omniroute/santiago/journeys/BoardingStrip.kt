package app.omniroute.santiago.journeys

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateMap
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.board.BoardingCoaches
import app.omniroute.santiago.board.FormationLoadState
import app.omniroute.santiago.board.TrainFormationCard
import app.omniroute.santiago.board.boardingCoachesOf
import app.omniroute.santiago.board.loadFormationWithRetries
import app.omniroute.santiago.board.stopFormationFor
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.ui.tr

// The trip sheet and journey share the same formation cache and retry schedule.

@Composable
fun rememberBoardingFormationSource(
    client: KanteClient,
    localOnly: Boolean,
    travelClass: Int = 2,
    wheelchair: Boolean = false,
): BoardingFormationSource =
    remember(client, localOnly, travelClass, wheelchair) {
        boardingFormationSource(client, localOnly, travelClass, wheelchair)
    }

/** What the strips of one journey sheet share: whether the list is on screen, and the coaches each ride shows. */
internal class BoardingStrips(
    val active: Boolean,
    /** By the ride's leg index ([Part.index]): the coaches for the station 3D view at that boarding. */
    val coaches: SnapshotStateMap<Int, BoardingCoaches>,
)

internal val LocalBoardingStrips = staticCompositionLocalOf<BoardingStrips?> { null }

@Composable
internal fun rememberBoardingCoachMap(journeyId: String): SnapshotStateMap<Int, BoardingCoaches> =
    remember(journeyId) { mutableStateMapOf() }

/** The coach order and crowding at the boarding stop of [part]; nothing when it is not a train you board. */
@Composable
internal fun BoardingStrip(part: Part.Ride, actions: JourneyActions, modifier: Modifier = Modifier) {
    val source = actions.boarding ?: return
    val train = remember(part) { part.boardingTrain() } ?: return
    val strips = LocalBoardingStrips.current
    // (asked only once the list is shown: a collapsed sheet lays its rides out without placing them)
    var started by remember(train.key) { mutableStateOf(false) }
    LaunchedEffect(strips?.active ?: true) { if (strips?.active ?: true) started = true }

    var state by remember(train.key, source.data) { mutableStateOf<FormationLoadState>(FormationLoadState.Loading()) }
    var asked by remember(train.key, source.data) { mutableIntStateOf(0) }
    LaunchedEffect(train.key, source.data, asked, started) {
        if (!started) return@LaunchedEffect
        loadFormationWithRetries(
            dataSource = source.data,
            operator = train.operator,
            serviceDate = train.serviceDate,
            trainNumber = train.number,
            forceRefresh = asked > 0,
            onState = { state = it },
        )
    }

    val view =
        remember(state, train, part) {
            stopFormationFor(state, train.uic, train.sectors, train.toUic, section = part.split?.destination)
        }
    var travelClass by rememberSaveable(train.key) { mutableIntStateOf(source.travelClass) }
    var wheelchair by rememberSaveable(train.key) { mutableStateOf(source.wheelchair) }
    val coaches =
        remember(view, state is FormationLoadState.Loading, travelClass, wheelchair) {
            if (state is FormationLoadState.Loading) null
            else boardingCoachesOf(view, train.uic, train.platformLabel, travelClass, wheelchair)
        }
    val coachMap = strips?.coaches
    LaunchedEffect(coaches, coachMap) {
        if (coachMap == null) return@LaunchedEffect
        if (coaches != null) coachMap[part.index] = coaches else coachMap.remove(part.index)
    }
    val onPlatform3D by rememberUpdatedState(actions.onPlatform3D)

    Column(modifier.fillMaxWidth(), verticalArrangement = Arrangement.spacedBy(4.dp)) {
        TrainFormationCard(
            formationState = state,
            stopView = view,
            selectedStopName = null,
            selectableStops = emptyList(),
            selectedStopSeq = null,
            onSelectStop = {},
            occupancy = train.occupancy,
            selectedClass = travelClass,
            wheelchairRequired = wheelchair,
            onSelectClass = { travelClass = it },
            onToggleWheelchair = { wheelchair = !wheelchair },
            onRetry = {
                state = FormationLoadState.Loading()
                asked++
            },
            compact = true,
        )
        val open = onPlatform3D
        if (open != null && train.quay.stationId.isNotBlank()) {
            KjView3DButton(
                label = tr("Platform in 3D"),
                onClick = { open(train.quay, coaches) },
            )
        }
    }
}
