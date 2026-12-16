package app.omniroute.santiago.journeys

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.size
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ViewInAr
import androidx.compose.material3.AssistChip
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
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
import app.omniroute.santiago.board.FORMATION_RETRY_DELAYS_MS
import app.omniroute.santiago.board.FormationLoadState
import app.omniroute.santiago.board.TrainFormationCard
import app.omniroute.santiago.board.boardingCoachesOf
import app.omniroute.santiago.board.loadFormationWithFallback
import app.omniroute.santiago.board.loadStationboardCrowd
import app.omniroute.santiago.board.stopFormationFor
import app.omniroute.santiago.kante.EngineClock
import app.omniroute.santiago.kante.KanteClient
import app.omniroute.santiago.ui.tr
import kante.v1.Occupancy
import kotlinx.coroutines.delay

// The coach order and crowding forecast at the planned boarding stop, inline in the ride (port of
// src/app/boarding-strip.ts). Loading, caches, retries, the engine → transport.opendata.ch fallback and the coach
// recommendation are the board package's (FormationLogic.kt, FormationFallback.kt), shared with the trip sheet: a
// train opened in both is asked for once.

@Composable
fun rememberBoardingFormationSource(
    client: KanteClient,
    publicData: Boolean = true,
    travelClass: Int = 2,
    wheelchair: Boolean = false,
): BoardingFormationSource = remember(client, publicData, travelClass, wheelchair) {
    boardingFormationSource(client, publicData, travelClass, wheelchair)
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

    var state by remember(train.key) { mutableStateOf<FormationLoadState>(FormationLoadState.Loading()) }
    var asked by remember(train.key) { mutableIntStateOf(0) }
    LaunchedEffect(train.key, asked, started) {
        if (!started) return@LaunchedEffect
        var fresh = asked > 0
        var attempt = 0
        while (true) {
            val got = loadFormationWithFallback(
                dataSource = source.data,
                operator = train.operator,
                serviceDate = train.serviceDate,
                trainNumber = train.number,
                tripId = train.tripId,
                uic = train.uic,
                depSec = train.depSec,
                publicSource = source.public,
                forceRefresh = fresh,
                onState = { state = it },
            )
            fresh = false
            val again = boardingRetry(got, attempt, EngineClock.nowMs()) ?: break
            attempt = if (again.backoff) attempt + 1 else 0
            delay(again.delayMs)
        }
    }

    // how full: the engine's with the plan, else the public station board (asked again 2, 6, 15, 40 s on failure)
    var publicCrowd by remember(train.key) { mutableStateOf<Occupancy?>(null) }
    var crowdLoading by remember(train.key) { mutableStateOf(false) }
    var crowdFailed by remember(train.key) { mutableStateOf(false) }
    var crowdAsked by remember(train.key) { mutableIntStateOf(0) }
    val engineCrowd = train.occupancy
    LaunchedEffect(train.key, engineCrowd == null, crowdAsked, started) {
        val public = source.public
        val uic = train.uic
        val dep = train.depSec
        if (!started || engineCrowd != null || public == null || uic == null || dep == null) {
            crowdLoading = false
            crowdFailed = false
            return@LaunchedEffect
        }
        var n = 0
        crowdLoading = true
        crowdFailed = false
        while (true) {
            val got = loadStationboardCrowd(public, uic, dep, train.number, train.lineLabel, train.platformLabel)
            if (!got.failed) {
                publicCrowd = got.occupancy
                break
            }
            if (n >= FORMATION_RETRY_DELAYS_MS.size) {
                crowdFailed = true
                break
            }
            delay(FORMATION_RETRY_DELAYS_MS[n++])
        }
        crowdLoading = false
    }

    val view = remember(state, train) {
        stopFormationFor(state, train.uic, train.sectors, train.toUic, arriving = false)
    }
    var travelClass by rememberSaveable(train.key) { mutableIntStateOf(source.travelClass) }
    var wheelchair by rememberSaveable(train.key) { mutableStateOf(source.wheelchair) }
    val coaches = remember(view, state is FormationLoadState.Loading, travelClass, wheelchair) {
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
            occupancy = engineCrowd ?: publicCrowd,
            selectedClass = travelClass,
            wheelchairRequired = wheelchair,
            onSelectClass = { travelClass = it },
            onToggleWheelchair = { wheelchair = !wheelchair },
            onRetry = {
                state = FormationLoadState.Loading()
                asked++
                if (crowdFailed) crowdAsked++
            },
            compact = true,
            crowdLoading = crowdLoading,
            crowdFailed = crowdFailed,
            onRetryCrowd = { crowdAsked++ },
        )
        val open = onPlatform3D
        if (open != null && train.quay.stationId.isNotBlank()) {
            AssistChip(
                onClick = { open(train.quay, coaches) },
                label = { Text(tr("Platform in 3D")) },
                leadingIcon = { Icon(Icons.Default.ViewInAr, null, Modifier.size(17.dp)) },
                modifier = Modifier.heightIn(min = 48.dp),
            )
        }
    }
}
