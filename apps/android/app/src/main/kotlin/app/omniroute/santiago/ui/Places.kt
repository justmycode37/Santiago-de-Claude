package app.omniroute.santiago.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListState
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.Accessible
import androidx.compose.material.icons.automirrored.rounded.DirectionsBike
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.omniroute.santiago.*
import app.omniroute.santiago.board.livePollDelayMs
import app.omniroute.santiago.board.whileStarted
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.incoming.placeShareUrl
import app.omniroute.santiago.journeys.LineBadge
import app.omniroute.santiago.journeys.VIA_ROLE
import app.omniroute.santiago.journeys.lineLabel
import app.omniroute.santiago.journeys.swissZone
import app.omniroute.santiago.kante.*
import app.omniroute.santiago.map.lookupStop
import app.omniroute.santiago.map.nearestStops
import app.omniroute.santiago.places.*
import app.omniroute.santiago.search.*
import app.omniroute.santiago.sports.LngLat
import app.omniroute.santiago.sports.PlaceAction
import app.omniroute.santiago.sports.SportsPlaceActions
import app.omniroute.santiago.sports.SportsRepository
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.storage.*
import java.io.IOException
import java.time.Instant
import java.time.LocalDateTime
import java.util.Locale
import kante.v1.*
import kotlin.math.round
import kotlin.math.roundToInt
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext

internal const val ONBOARD_POLL_INTERVAL_MS = 12_000L
internal const val ONBOARD_CENTER_DEBOUNCE_MS = 220L
internal const val NEARBY_CENTER_DEBOUNCE_MS = 200L

internal enum class NearbyUiPhase {
    LOADING,
    EMPTY,
    LIST,
}

internal enum class OnboardUiPhase {
    LOADING,
    ERROR,
    EMPTY_FILTERED,
    EMPTY_NEARBY,
    LIST,
}

internal enum class ModelListUiPhase {
    LOADING,
    EMPTY_SEARCH,
    EMPTY_CATALOG,
    LIST,
}

/**
 * Generates stable, collision-free keys for [places]. Stations sharing a name stay distinct via their station id or
 * exact E7 coordinates, and duplicate live entities get occurrence suffixes without depending on list position for
 * unique entries.
 */
internal fun stablePlaceKeys(places: List<Place>, prefix: String = "place"): List<String> {
    if (places.isEmpty()) return emptyList()
    val seen = HashMap<String, Int>(places.size * 2)
    return places.map { place ->
        val id = place.id.trim()
        val base =
            if (id.isNotEmpty()) {
                "$prefix:id:${id.length}:$id"
            } else {
                val name = place.name.trim()
                "$prefix:pos:${place.kind.number}:${name.length}:$name:${place.pos.latE7},${place.pos.lonE7}"
            }
        val count = (seen[base] ?: 0) + 1
        seen[base] = count
        if (count == 1) base else "$base#$count"
    }
}

/**
 * Generates stable, collision-free keys for [vehicles] across live refreshes. Uses length-prefixed `tripId` +
 * `serviceDate` (ignoring moving `nextSeq`) and disambiguates duplicate live entities.
 */
internal fun stableVehicleKeys(vehicles: List<Pair<Vehicle, Int>>): List<String> {
    if (vehicles.isEmpty()) return emptyList()
    val seen = HashMap<String, Int>(vehicles.size * 2)
    return vehicles.map { (vehicle, _) ->
        val tripId = vehicle.tripId.trim()
        val serviceDate = vehicle.serviceDate.trim()
        val base =
            if (tripId.isNotEmpty()) {
                "veh:${tripId.length}:$tripId|$serviceDate"
            } else {
                val line = vehicle.line.name.trim()
                val headsign = vehicle.headsign.trim()
                "veh:anon:${line.length}:$line:${headsign.length}:$headsign|${vehicle.nextSeq}"
            }
        val count = (seen[base] ?: 0) + 1
        seen[base] = count
        if (count == 1) base else "$base#$count"
    }
}

/** Stable, collision-free keys for 3D station catalog entries even if display names collide. */
internal fun stableStationModelKeys(stations: List<Pair<String, Place>>): List<String> {
    if (stations.isEmpty()) return emptyList()
    val seen = HashMap<String, Int>(stations.size * 2)
    return stations.map { (id, stop) ->
        val stopKey = stop.id.trim().ifEmpty { "${stop.pos.latE7},${stop.pos.lonE7}" }
        val base = "s3d:${id.length}:$id|$stopKey"
        val count = (seen[base] ?: 0) + 1
        seen[base] = count
        if (count == 1) base else "$base#$count"
    }
}

internal fun placeSaveAnnouncement(saved: Boolean, savePlaceLabel: String, savedLabel: String): String =
    if (saved) savedLabel else savePlaceLabel

internal fun vehicleDetailsActionLabel(
    tripDetailsLabel: String,
    lineText: String,
    headsign: String,
): String {
    val summary = rideLabel(lineText, headsign)
    return if (summary.isNotEmpty()) "$tripDetailsLabel: $summary" else tripDetailsLabel
}

internal fun stationDeparturesActionLabel(departuresLabel: String, stationName: String): String {
    val name = stationName.trim()
    return if (name.isNotEmpty()) "$departuresLabel: $name" else departuresLabel
}

internal fun stationRowSubtitle(station: Place, language: String): String {
    val detail =
        when {
            station.detail.isNotBlank() && !station.detail.equals(station.name, ignoreCase = true) ->
                localizedPlaceDetail(station.detail, language).trim()
            station.isStation -> stationModesSummary(station, language).trim()
            else -> ""
        }
    val distance = if (station.hasDistM()) distanceLabel(station.distM) else ""
    return listOf(detail, distance).filter { it.isNotBlank() }.joinToString(" · ")
}

internal fun onboardNextStopSummary(nextStop: String, distanceM: Int): String =
    listOf(nextStop.trim(), distanceLabel(distanceM)).filter(String::isNotBlank).joinToString(" · ")

internal fun nearbyUiPhase(stations: List<Place>?, locating: Boolean): NearbyUiPhase =
    when {
        stations == null || (stations.isEmpty() && locating) -> NearbyUiPhase.LOADING
        stations.isEmpty() -> NearbyUiPhase.EMPTY
        else -> NearbyUiPhase.LIST
    }

internal fun onboardUiPhase(
    data: List<Pair<Vehicle, Int>>?,
    filteredCount: Int,
    hasFilter: Boolean,
    failed: Boolean,
    loading: Boolean,
): OnboardUiPhase =
    when {
        data == null -> if (failed && !loading) OnboardUiPhase.ERROR else OnboardUiPhase.LOADING
        filteredCount > 0 -> OnboardUiPhase.LIST
        hasFilter && data.isNotEmpty() -> OnboardUiPhase.EMPTY_FILTERED
        failed && !loading -> OnboardUiPhase.ERROR
        else -> OnboardUiPhase.EMPTY_NEARBY
    }

internal fun modelListUiPhase(filtered: List<*>?, query: String): ModelListUiPhase =
    when {
        filtered == null -> ModelListUiPhase.LOADING
        filtered.isEmpty() && query.isNotBlank() -> ModelListUiPhase.EMPTY_SEARCH
        filtered.isEmpty() -> ModelListUiPhase.EMPTY_CATALOG
        else -> ModelListUiPhase.LIST
    }

internal fun onboardPollDelayMs(
    lastLoadedMs: Long?,
    nowMs: Long,
    intervalMs: Long = ONBOARD_POLL_INTERVAL_MS,
): Long = if (lastLoadedMs == null) 0L else livePollDelayMs(lastLoadedMs, nowMs, intervalMs)

/**
 * Lifecycle-gated live vehicle polling: cancels immediately when [lifecycleOwner] leaves `STARTED` (app backgrounded or
 * covered by 3D/AR), debounces map panning, and catches up on return only when stale.
 */
internal suspend fun runOnboardVehiclePolling(
    lifecycleOwner: LifecycleOwner,
    centerFlow: Flow<Coord>,
    clockMs: () -> Long,
    lastCenter: () -> Coord?,
    lastLoadedMs: () -> Long?,
    debounceMs: Long = ONBOARD_CENTER_DEBOUNCE_MS,
    intervalMs: Long = ONBOARD_POLL_INTERVAL_MS,
    fetch: suspend (Coord) -> Unit,
) {
    lifecycleOwner.whileStarted {
        centerFlow.distinctUntilChanged().collectLatest { center ->
            val moved = lastCenter() != null && lastCenter() != center
            if (moved) {
                delay(debounceMs)
            } else {
                val wait = onboardPollDelayMs(lastLoadedMs(), clockMs(), intervalMs)
                if (wait > 0L) delay(wait)
            }
            while (currentCoroutineContext().isActive) {
                fetch(center)
                delay(intervalMs)
            }
        }
    }
}

/**
 * Isolated minute-quantized opening hours state that sleeps until the next minute boundary, pauses while the screen is
 * stopped, and skips the clock entirely for blank or `24/7` hours.
 */
@Composable
private fun rememberLiveOpenState(openingHours: String): Pair<OpenState?, LocalDateTime> {
    if (openingHours.isBlank()) return null to remember { swissNow() }
    if (isAlwaysOpen247(openingHours)) {
        val always = remember { OpenState(open = true, always = true) }
        val now = remember { swissNow() }
        return always to now
    }
    val lifecycleOwner = LocalLifecycleOwner.current
    val minute by
        produceState(EngineClock.nowS().toLong() / 60L, lifecycleOwner) {
            lifecycleOwner.whileStarted {
                EngineClock.offsetMs.collectLatest {
                    while (true) {
                        val nowSec = EngineClock.nowS().toLong()
                        value = nowSec / 60L
                        val secIntoMinute = ((nowSec % 60L) + 60L) % 60L
                        delay(((60L - secIntoMinute).coerceIn(1L, 60L)) * 1_000L)
                    }
                }
            }
        }
    val now = remember(minute) { Instant.ofEpochSecond(minute * 60L).atZone(swissZone).toLocalDateTime() }
    val state = remember(openingHours, minute) { openState(openingHours, now) }
    return state to now
}

@Composable
private fun PlacesSheetHeader(
    title: String,
    onClose: () -> Unit,
    modifier: Modifier = Modifier,
    actions: @Composable RowScope.() -> Unit = {},
) {
    val colors = santiagoColors
    Column(modifier.fillMaxWidth()) {
        Row(
            modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 2.dp).heightIn(min = 52.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            ActionIcon(Icons.Rounded.Close, "Close", action = onClose)
            Text(
                text = title,
                modifier = Modifier.weight(1f).padding(end = 8.dp).semantics { heading() },
                style = MaterialTheme.typography.titleLarge,
                color = colors.barText,
                fontWeight = FontWeight.Bold,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
            )
            actions()
        }
        HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
    }
}

@Composable
private fun PlacesSectionHeading(
    name: String,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val hPad = settingsHorizontalPadding()
    Text(
        text = tr(name),
        modifier =
            modifier.fillMaxWidth().padding(start = hPad, end = hPad, top = 16.dp, bottom = 6.dp).semantics {
                heading()
            },
        style = MaterialTheme.typography.bodySmall,
        color = colors.barSecondary,
        fontWeight = FontWeight.SemiBold,
        letterSpacing = 0.25.sp,
    )
}

@Composable
private fun PlacesCloseButton(
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val closeDesc = tr("Close")
    Box(
        modifier =
            modifier.size(48.dp).clickable(role = Role.Button, onClick = onClick).semantics {
                contentDescription = closeDesc
            },
        contentAlignment = Alignment.Center,
    ) {
        Box(
            modifier = Modifier.size(36.dp).clip(CircleShape).background(colors.settingsFill),
            contentAlignment = Alignment.Center,
        ) {
            Icon(
                imageVector = Icons.Rounded.Close,
                contentDescription = null,
                modifier = Modifier.size(18.dp),
                tint = colors.barText,
            )
        }
    }
}

@Composable
private fun PlacesFilterField(
    value: String,
    onValueChange: (String) -> Unit,
    label: String?,
    placeholder: String?,
    modifier: Modifier = Modifier,
) {
    val hPad = settingsHorizontalPadding()
    val clearDesc = tr("Clear")
    OutlinedTextField(
        value = value,
        onValueChange = onValueChange,
        singleLine = true,
        shape = RoundedCornerShape(14.dp),
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
        leadingIcon = { Icon(Icons.Rounded.Search, contentDescription = null) },
        trailingIcon =
            if (value.isNotEmpty()) {
                {
                    IconButton(
                        onClick = { onValueChange("") },
                        modifier = Modifier.size(48.dp),
                    ) {
                        Icon(Icons.Rounded.Close, contentDescription = clearDesc)
                    }
                }
            } else null,
        label = label?.let { { Text(it, maxLines = 1, overflow = TextOverflow.Ellipsis) } },
        placeholder = placeholder?.let { { Text(it, maxLines = 1, overflow = TextOverflow.Ellipsis) } },
        modifier = modifier.fillMaxWidth().padding(horizontal = hPad, vertical = 10.dp),
    )
}

@Composable
private fun PlacesStatusBanner(
    message: String,
    modifier: Modifier = Modifier,
) {
    val hPad = settingsHorizontalPadding()
    Row(
        modifier =
            modifier.fillMaxWidth().padding(horizontal = hPad, vertical = 8.dp).semantics(mergeDescendants = true) {
                liveRegion = LiveRegionMode.Polite
            },
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        CircularProgressIndicator(
            modifier = Modifier.size(16.dp),
            strokeWidth = 2.dp,
            color = santiagoColors.userBlue,
        )
        Muted(tr(message), lines = 2)
    }
}

/**
 * Flat, non-nested station row: the primary clickable area merges icon, title and subtitle cleanly (>= 56dp height),
 * while any optional secondary action sits outside as a 48dp sibling.
 */
@Composable
private fun FlatStationRow(
    title: String,
    subtitle: String,
    icon: ImageVector,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    trailingIcon: ImageVector? = null,
    trailingDescription: String? = null,
    onTrailingClick: (() -> Unit)? = null,
    showTopDivider: Boolean = false,
) {
    val colors = santiagoColors
    val hPad = settingsHorizontalPadding()
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "stationRowBg",
        )
    Column(modifier.fillMaxWidth()) {
        if (showTopDivider) {
            HorizontalDivider(
                modifier = Modifier.padding(start = hPad + 44.dp),
                thickness = 0.5.dp,
                color = colors.hair,
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth().padding(end = if (onTrailingClick != null) 4.dp else 0.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier =
                    Modifier.weight(1f)
                        .heightIn(min = 56.dp)
                        .background(bg)
                        .clickable(
                            role = Role.Button,
                            interactionSource = interaction,
                            indication = null,
                            onClick = onClick,
                        )
                        .padding(
                            start = hPad,
                            end = if (onTrailingClick != null) 8.dp else hPad,
                            top = 10.dp,
                            bottom = 10.dp,
                        ),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Glyph(icon, colors.userBlue)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.bodyLarge,
                        fontWeight = FontWeight.Medium,
                        color = colors.barText,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (subtitle.isNotBlank()) {
                        Muted(subtitle, lines = 2)
                    }
                }
                if (onTrailingClick == null) {
                    Icon(
                        imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                        contentDescription = null,
                        tint = colors.barSecondary.copy(alpha = 0.7f),
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
            if (onTrailingClick != null && trailingIcon != null && !trailingDescription.isNullOrBlank()) {
                IconButton(
                    onClick = onTrailingClick,
                    modifier = Modifier.size(48.dp),
                ) {
                    Icon(
                        imageVector = trailingIcon,
                        contentDescription = trailingDescription,
                        tint = colors.accentInk,
                    )
                }
            }
        }
    }
}

/**
 * Flat, non-nested live vehicle row: primary area selects the ride (`fromRide`), while the sibling 48dp button opens
 * contextual `Trip details` without nested clickables.
 */
@Composable
private fun FlatVehicleRow(
    vehicle: Vehicle,
    distanceM: Int,
    tripDetailsLabel: String,
    onSelect: () -> Unit,
    onDetails: () -> Unit,
    modifier: Modifier = Modifier,
    showTopDivider: Boolean = false,
) {
    val colors = santiagoColors
    val hPad = settingsHorizontalPadding()
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "vehicleRowBg",
        )
    val lineText =
        remember(vehicle.line) {
            if (vehicle.hasLine() && (vehicle.line.name.isNotBlank() || vehicle.line.category.isNotBlank())) {
                lineLabel(vehicle.line).ifBlank { vehicle.line.name }
            } else {
                vehicle.line.name
            }
        }
    val headsign = vehicle.headsign.ifBlank { lineText }
    val subtitle = remember(vehicle.nextStop, distanceM) { onboardNextStopSummary(vehicle.nextStop, distanceM) }
    val detailsDesc =
        remember(tripDetailsLabel, lineText, vehicle.headsign) {
            vehicleDetailsActionLabel(tripDetailsLabel, lineText, vehicle.headsign)
        }

    Column(modifier.fillMaxWidth()) {
        if (showTopDivider) {
            HorizontalDivider(
                modifier = Modifier.padding(start = hPad),
                thickness = 0.5.dp,
                color = colors.hair,
            )
        }
        Row(
            modifier = Modifier.fillMaxWidth().padding(end = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Row(
                modifier =
                    Modifier.weight(1f)
                        .heightIn(min = 56.dp)
                        .background(bg)
                        .clickable(
                            role = Role.Button,
                            interactionSource = interaction,
                            indication = null,
                            onClick = onSelect,
                        )
                        .padding(start = hPad, end = 8.dp, top = 10.dp, bottom = 10.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                LineBadge(vehicle.line, vehicle.headsign)
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(
                        text = headsign,
                        style = MaterialTheme.typography.bodyLarge,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.barText,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    if (subtitle.isNotBlank()) {
                        Muted(subtitle, lines = 2)
                    }
                }
            }
            IconButton(
                onClick = onDetails,
                modifier = Modifier.size(48.dp),
            ) {
                Icon(
                    imageVector = Icons.Rounded.Info,
                    contentDescription = detailsDesc,
                    tint = colors.accentInk,
                )
            }
        }
    }
}

@Composable
internal fun PlaceSheet(model: Planner, place: Place, modifier: Modifier = Modifier) {
    if (isBundledMapPlace(place)) {
        BundledMapPlaceSheet(model, place, modifier)
    } else {
        GeneralPlaceSheet(model, place, modifier)
    }
}

/**
 * Fast-path sheet for bundled map places (`pl:<group>:<lon>:<lat>` — public toilets, drinking water, pharmacies, etc.),
 * restoring the web's `.pl-body` popup design (`apps/web/src/app/map-places.ts` `openPlace()`).
 *
 * Renders on Frame 0 from the lock-free `PlaceStore` cache when warm, or immediately from the tapped `Place` pin when
 * cold (enriching off-thread on `Dispatchers.IO`), with zero GPS recomposition churn and without loading
 * `platforms-*.bin` or `events.json`.
 */
@Composable
private fun BundledMapPlaceSheet(model: Planner, place: Place, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val store = remember(appContext) { CommunityEngine.of(appContext).places }

    // Frame-0 synchronous lookup: zero I/O if tile is cached; instant pin preview if cold.
    var popup by
        remember(place.id, place.name, place.detail) {
            mutableStateOf(cachedMapPlacePopup(store, place) ?: mapPlacePopupFromPin(place))
        }
    LaunchedEffect(place.id, store) {
        if (!popup.enriched) {
            popup = withContext(Dispatchers.IO) { loadMapPlacePopup(store, place) }
        }
    }

    val saved by
        remember(place) {
            derivedStateOf { model.library.places.any { samePlace(it.place, place) } }
        }
    val step by
        remember(model) {
            derivedStateOf { model.stack.lastOrNull { it is Panel.Search } as? Panel.Search }
        }
    val ski = model.settings.addons["ski"] == true
    val bike = model.settings.addons["mtb"] == true
    val tripStart = model.origin?.takeIf { it.hasPos() }?.pos?.let { LngLat(it.lon, it.lat) }
    val picking = step != null
    // Bundled places are never dropped pins, so `you` is unused in SportsPlaceActions and must NOT trigger GPS re-runs.
    val sports by
        produceState<List<PlaceAction>>(emptyList(), place.pos, ski, bike, picking, tripStart) {
            value =
                if (picking || !place.hasPos() || !(ski || bike)) emptyList()
                else
                    SportsPlaceActions.forPlace(
                        SportsRepository.of(appContext),
                        ski,
                        bike,
                        LngLat(place.pos.lon, place.pos.lat),
                        pin = false,
                        tripStart = tripStart,
                        you = null,
                    )
        }
    val shareUrl = remember(place.id, place.name, place.pos) { placeShareUrl(place) }
    val primaryLabel =
        when {
            step?.role == VIA_ROLE -> "Via here"
            step?.role != null -> "Save"
            step?.start == true -> "Start here"
            else -> "Directions"
        }
    val secondaryStartLabel = if (step?.start == true) "Directions" else "Start here"

    MapPlacePopupContent(
        popup = popup,
        saved = saved,
        primaryLabel = primaryLabel,
        showSecondaryStart = step?.role == null,
        secondaryStartLabel = secondaryStartLabel,
        sports = sports,
        onClose = { model.back() },
        onToggleSave = { model.toggleFavorite(place) },
        onShare = shareUrl?.let { url -> { model.send(Effect.Share(place.name, url)) } },
        onPrimaryAction = { model.choose(place, step?.start == true, step?.role) },
        onSecondaryStart = { model.choose(place, step?.start != true) },
        onSportAction = { action ->
            model.push(
                Panel.Addon(
                    action.addon,
                    sportsTrip =
                        action.request(
                            LngLat(place.pos.lon, place.pos.lat),
                            place.name.ifBlank { popup.title },
                        ),
                ),
            )
        },
        onOpenUri = { uri -> model.send(Effect.Browse(uri)) },
        openStateForHours = { raw -> rememberLiveOpenState(raw) },
        modifier = modifier,
    )
}

/**
 * General place card (`apps/web/src/app/place-sheet.ts` `.ps-*`): search POIs, addresses, dropped pins. Isolates GPS
 * distance and opening-hours clock ticks so neither triggers whole-sheet recompositions.
 */
@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun GeneralPlaceSheet(model: Planner, place: Place, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val colors = santiagoColors
    val hPad = settingsHorizontalPadding()
    val info = place.info
    val saved by
        remember(place) {
            derivedStateOf { model.library.places.any { samePlace(it.place, place) } }
        }
    val step by
        remember(model) {
            derivedStateOf { model.stack.lastOrNull { it is Panel.Search } as? Panel.Search }
        }
    val position =
        remember(place.pos) {
            String.format(Locale.ROOT, "%.6f,%.6f", place.pos.lat, place.pos.lon)
        }
    val split =
        remember(place.name, place.category, place.detail) {
            kindAndAddress(place.name, place.category, place.detail)
        }
    val stops by
        produceState<List<Place>>(emptyList(), place.id, place.pos) {
            value = stopsNear(place, nearestStops(appContext, place.pos, 6))
        }
    val stopKeys = remember(stops) { stablePlaceKeys(stops, "place-stop") }
    // Quantize distance to its formatted string so GPS jitter (<10 m) never recomposes the card.
    val formattedDistance by
        remember(place.kind, place.pos, place.hasDistM(), place.distM) {
            derivedStateOf {
                val here = model.fix?.takeIf { it.current }?.point
                val metresValue =
                    when {
                        place.kind == PlaceKind.PLACE_KIND_COORD -> null
                        here != null -> metres(here, place.pos).roundToInt()
                        place.hasDistM() -> place.distM
                        else -> null
                    }
                metresValue?.let(::placeDistance).orEmpty()
            }
        }

    val ski = model.settings.addons["ski"] == true
    val bike = model.settings.addons["mtb"] == true
    val pin = place.kind == PlaceKind.PLACE_KIND_COORD
    val tripStart = model.origin?.takeIf { it.hasPos() }?.pos?.let { LngLat(it.lon, it.lat) }
    val picking = step != null
    // Only dropped pins with sports enabled consult live user position; quantize to ~11 m to avoid GPS churn.
    val pinYou by
        remember(pin, ski, bike, picking) {
            derivedStateOf {
                if (!pin || picking || !(ski || bike)) null
                else
                    model.fix
                        ?.takeIf { it.current }
                        ?.point
                        ?.let {
                            LngLat(round(it.lon * 1e4) / 1e4, round(it.lat * 1e4) / 1e4)
                        }
            }
        }
    val sports by
        produceState<List<PlaceAction>>(emptyList(), place.pos, pin, ski, bike, picking, tripStart, pinYou) {
            value =
                if (picking || !place.hasPos() || !(ski || bike)) emptyList()
                else
                    SportsPlaceActions.forPlace(
                        SportsRepository.of(appContext),
                        ski,
                        bike,
                        LngLat(place.pos.lon, place.pos.lat),
                        pin,
                        tripStart,
                        pinYou,
                    )
        }
    val photo = remember(info.image, info.logo) { placePhoto(info.image, info.logo) }
    var photoShown by rememberSaveable(place.id, place.name) { mutableStateOf(false) }
    val website = remember(info.website) { websiteUrl(info.website) }
    val phone = remember(info.phone) { phoneUri(info.phone) }
    val shareUrl = remember(place.id, place.name, place.pos) { placeShareUrl(place) }
    val hasOpeningHours = info.openingHours.isNotBlank()
    val (open, now) = rememberLiveOpenState(info.openingHours)
    val language = currentTranslationSnapshot().language
    val savePlaceLabel = tr("Save place")
    val savedLabel = tr("Saved")
    val saveDesc = placeSaveAnnouncement(saved, savePlaceLabel, savedLabel)

    Column(modifier.verticalScroll(rememberScrollState()).padding(bottom = 16.dp)) {
        // .ps-card-head: 22sp bold title + 48dp tonal close button
        Row(
            modifier = Modifier.fillMaxWidth().padding(start = hPad, end = 4.dp, top = 4.dp, bottom = 2.dp),
            verticalAlignment = Alignment.Top,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Column(Modifier.weight(1f).padding(top = 4.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                val title = place.displayName()
                Text(
                    text = title,
                    style =
                        MaterialTheme.typography.titleLarge.copy(
                            fontSize = 22.sp,
                            lineHeight = 28.sp,
                            fontWeight = FontWeight.Bold,
                        ),
                    color = colors.barText,
                    maxLines = 3,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.semantics { heading() },
                )
                val summary =
                    summaryLine(
                        title,
                        localizedPlaceKind(split.kind, language),
                        info.cuisine,
                        info.diet,
                        info.stars,
                        formattedDistance,
                    )
                val line = summary.ifBlank { if (split.address.isBlank() && open == null) position else "" }
                if (line.isNotBlank()) Muted(line)
                if (open != null) OpenLine(open)
            }
            PlacesCloseButton(onClick = { model.back() })
        }

        // .ps-photos (privacy-preserving: opt-in button before any third-party fetch)
        if (photo != null) {
            PlacePhotoView(
                photo = photo,
                shown = photoShown,
                onShow = { photoShown = true },
                modifier = Modifier.padding(horizontal = hPad, vertical = 6.dp),
            )
        }

        // .ps-actions responsive wrapped pill rows with 48dp one-hand touch targets
        val pillShape = RoundedCornerShape(18.dp)
        val pillPadding = PaddingValues(horizontal = 14.dp, vertical = 10.dp)
        val tonalColors =
            ButtonDefaults.filledTonalButtonColors(
                containerColor = MaterialTheme.colorScheme.surfaceVariant,
                contentColor = colors.accentInk,
            )
        val primaryIcon =
            when {
                step?.role != null -> Icons.Rounded.Check
                step?.start == true -> Icons.Rounded.TripOrigin
                else -> Icons.Rounded.Directions
            }
        val secondaryIcon = if (step?.start == true) Icons.Rounded.Directions else Icons.Rounded.TripOrigin
        FlowRow(
            modifier = Modifier.fillMaxWidth().padding(horizontal = hPad, vertical = 10.dp),
            horizontalArrangement = Arrangement.spacedBy(8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Button(
                onClick = { model.choose(place, step?.start == true, step?.role) },
                shape = pillShape,
                contentPadding = pillPadding,
                modifier = Modifier.heightIn(min = 48.dp),
            ) {
                Icon(primaryIcon, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(
                    tr(
                        when {
                            step?.role == VIA_ROLE -> "Via here"
                            step?.role != null -> "Save"
                            step?.start == true -> "Start here"
                            else -> "Directions"
                        },
                    ),
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
            if (step?.role == null) {
                FilledTonalButton(
                    onClick = { model.choose(place, step?.start != true) },
                    shape = pillShape,
                    contentPadding = pillPadding,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Icon(secondaryIcon, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(
                        tr(if (step?.start == true) "Directions" else "Start here"),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            if (step == null && model.takesVia)
                FilledTonalButton(
                    onClick = { model.addVia(place) },
                    shape = pillShape,
                    contentPadding = pillPadding,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Text(tr("Via here"), maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
            // Single accessibility announcement ("Save place" / "Saved") with visual text kept intact.
            FilledTonalButton(
                onClick = { model.toggleFavorite(place) },
                shape = pillShape,
                contentPadding = pillPadding,
                colors = tonalColors,
                modifier = Modifier.heightIn(min = 48.dp).semantics { contentDescription = saveDesc },
            ) {
                Icon(
                    imageVector = if (saved) Icons.Rounded.Star else Icons.Rounded.StarOutline,
                    contentDescription = null,
                    modifier = Modifier.size(18.dp),
                    tint = if (saved) Sun else colors.accentInk,
                )
                Spacer(Modifier.width(6.dp))
                Text(
                    text = tr(if (saved) "Saved" else "Save"),
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.clearAndSetSemantics {},
                )
            }
            if (shareUrl != null) {
                FilledTonalButton(
                    onClick = { model.send(Effect.Share(place.name, shareUrl)) },
                    shape = pillShape,
                    contentPadding = pillPadding,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Icon(Icons.Rounded.Share, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(
                        tr("Share"),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            for (action in sports) {
                FilledTonalButton(
                    onClick = {
                        model.push(
                            Panel.Addon(
                                action.addon,
                                sportsTrip =
                                    action.request(
                                        LngLat(place.pos.lon, place.pos.lat),
                                        place.name.ifBlank { "Dropped pin" },
                                    ),
                            ),
                        )
                    },
                    shape = pillShape,
                    contentPadding = pillPadding,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Icon(
                        imageVector =
                            if (action.bike) Icons.AutoMirrored.Rounded.DirectionsBike
                            else Icons.Rounded.DownhillSkiing,
                        contentDescription = null,
                        modifier = Modifier.size(17.dp),
                    )
                    Spacer(Modifier.width(6.dp))
                    Text(
                        tr(action.label),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            if (phone != null) {
                FilledTonalButton(
                    onClick = { model.send(Effect.Browse(phone)) },
                    shape = pillShape,
                    contentPadding = pillPadding,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Icon(Icons.Rounded.Call, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(
                        tr("Call"),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            if (website != null) {
                FilledTonalButton(
                    onClick = { model.send(Effect.Browse(website)) },
                    shape = pillShape,
                    contentPadding = pillPadding,
                    colors = tonalColors,
                    modifier = Modifier.heightIn(min = 48.dp),
                ) {
                    Icon(Icons.Rounded.Language, contentDescription = null, modifier = Modifier.size(17.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(
                        tr("Website"),
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
        }

        // .ps-info hairline-separated rows
        if (split.address.isNotBlank()) PlaceInfoRow(Icons.Rounded.Place, split.address)
        if (hasOpeningHours) HoursEntry(info.openingHours, open, now)
        if (phone != null) {
            PlaceInfoRow(
                icon = Icons.Rounded.Call,
                text = phoneText(info.phone),
                isLink = true,
                onClick = { model.send(Effect.Browse(phone)) },
            )
        }
        if (website != null) {
            PlaceInfoRow(
                icon = Icons.Rounded.Language,
                text = websiteHost(website),
                isLink = true,
                onClick = { model.send(Effect.Browse(website)) },
            )
        }
        wheelchairLabel(info.wheelchair)?.let { label ->
            PlaceInfoRow(Icons.AutoMirrored.Rounded.Accessible, tr("Wheelchair"), secondary = tr(label))
        }
        if (stops.isNotEmpty()) {
            HorizontalDivider(color = colors.hair, thickness = 0.5.dp)
            PlacesSectionHeading("Nearby stops")
            stops.forEachIndexed { index, stop ->
                key(stopKeys[index]) {
                    FlatStationRow(
                        title = stop.displayName(),
                        subtitle = stationRowSubtitle(stop, language),
                        icon = placeIcon(stop),
                        onClick = { model.show(stop, localOnly = true) },
                        showTopDivider = index > 0,
                    )
                }
            }
        }
        if (place.hasInfo() || place.kind == PlaceKind.PLACE_KIND_POI) {
            Text(
                text = attributionLine(photo, photoShown),
                style = MaterialTheme.typography.bodySmall.copy(fontSize = 11.sp),
                color = colors.barSecondary,
                textAlign = TextAlign.Center,
                modifier = Modifier.fillMaxWidth().padding(horizontal = hPad, vertical = 10.dp),
            )
        }
    }
}

@Composable
internal fun NearbySheet(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val lifecycleOwner = LocalLifecycleOwner.current
    var stations by remember { mutableStateOf<List<Place>?>(null) }
    var lastCenter by remember { mutableStateOf<Coord?>(null) }

    LaunchedEffect(appContext, lifecycleOwner) {
        lifecycleOwner.whileStarted {
            snapshotFlow { model.center }
                .distinctUntilChanged()
                .collectLatest { center ->
                    if (stations != null && lastCenter == center) return@collectLatest
                    if (stations != null) delay(NEARBY_CENTER_DEBOUNCE_MS)
                    stations = nearestStops(appContext, center, 30).filter { it.withinBoardRange() }
                    lastCenter = center
                }
        }
    }

    val locating = model.findingBoard || model.waitingFor == Locate.Nearby
    val phase = nearbyUiPhase(stations, locating)
    val stops = stations.orEmpty()
    val stopKeys = remember(stops) { stablePlaceKeys(stops, "nearby") }
    val language = currentTranslationSnapshot().language

    Column(modifier) {
        PlacesSheetHeader(title = tr("Nearby departures"), onClose = { model.back() }) {
            ActionIcon(
                icon = Icons.Rounded.MyLocation,
                label = "Your location",
                active = model.waitingFor == Locate.Nearby,
            ) {
                model.locate(Locate.Nearby)
            }
            ActionIcon(Icons.Rounded.Search, "Search stops") { model.search(false) }
        }
        when (phase) {
            NearbyUiPhase.LOADING -> Pending(if (locating) "Waiting for your location" else "Finding stops…")
            NearbyUiPhase.EMPTY -> Notice("No stops found", "Search stops") { model.search(false) }
            NearbyUiPhase.LIST ->
                LazyColumn(
                    modifier = Modifier.fillMaxWidth().weight(1f),
                    contentPadding = PaddingValues(bottom = 16.dp),
                ) {
                    if (locating) {
                        item(key = "nearby-locating", contentType = "status") {
                            PlacesStatusBanner("Waiting for your location")
                        }
                    }
                    itemsIndexed(
                        items = stops,
                        key = { index, _ -> stopKeys[index] },
                        contentType = { _, _ -> "station" },
                    ) { index, station ->
                        FlatStationRow(
                            title = station.displayName(),
                            subtitle = stationRowSubtitle(station, language),
                            icon = placeIcon(station),
                            onClick = { model.show(station, localOnly = true) },
                            showTopDivider = index > 0,
                        )
                    }
                }
        }
    }
}

internal fun vehicleAround(at: Coord): BBox =
    BBox.newBuilder()
        .setSouthWest(coord(at.lat - .0095, at.lon - .014))
        .setNorthEast(coord(at.lat + .0095, at.lon + .014))
        .build()

internal fun nearbyVehicles(data: List<Vehicle>, center: Coord): List<Pair<Vehicle, Int>> =
    ridableVehicles(data, { (lat, lon) -> metres(center, coord(lat, lon)) })

@Composable
internal fun OnboardSheet(model: Planner, modifier: Modifier = Modifier) {
    val lifecycleOwner = LocalLifecycleOwner.current
    var data by remember { mutableStateOf<List<Pair<Vehicle, Int>>?>(null) }
    var failed by remember { mutableStateOf(false) }
    var loading by remember { mutableStateOf(true) }
    var lastLoadedMs by remember { mutableStateOf<Long?>(null) }
    var lastCenter by remember { mutableStateOf<Coord?>(null) }
    var attempt by remember { mutableIntStateOf(0) }
    var filter by rememberSaveable { mutableStateOf("") }

    LaunchedEffect(attempt, lifecycleOwner) {
        runOnboardVehiclePolling(
            lifecycleOwner = lifecycleOwner,
            centerFlow = snapshotFlow { model.center },
            clockMs = { System.currentTimeMillis() },
            lastCenter = { lastCenter },
            lastLoadedMs = { lastLoadedMs },
        ) { center ->
            try {
                val response =
                    model.client.cachedVehicles(
                        VehiclesRequest.newBuilder().setBbox(vehicleAround(center)).build(),
                    )
                data = nearbyVehicles(response.vehiclesList, center)
                lastCenter = center
                lastLoadedMs = System.currentTimeMillis()
                failed = false
                loading = false
            } catch (ce: CancellationException) {
                loading = false
                throw ce
            } catch (_: IOException) {
                failed = true
                loading = false
            }
        }
    }

    val term = remember(filter) { folded(filter.trim()) }
    val vehicles =
        remember(data, term) {
            val all = data.orEmpty()
            if (term.isEmpty()) all
            else
                all.filter { (v, _) ->
                    val formattedLine =
                        if (v.hasLine() && (v.line.name.isNotBlank() || v.line.category.isNotBlank())) {
                            lineLabel(v.line)
                        } else ""
                    vehicleMatches(folded("${v.line.name} $formattedLine ${v.headsign} ${v.nextStop}"), term)
                }
        }
    val vehicleKeys = remember(vehicles) { stableVehicleKeys(vehicles) }
    val phase =
        onboardUiPhase(
            data = data,
            filteredCount = vehicles.size,
            hasFilter = term.isNotEmpty(),
            failed = failed,
            loading = loading,
        )
    val locating = model.waitingFor == Locate.Onboard
    val tripDetailsLabel = tr("Trip details")
    val retryLoad: () -> Unit = {
        failed = false
        loading = true
        lastLoadedMs = null
        lastCenter = null
        attempt++
    }

    Column(modifier) {
        PlacesSheetHeader(title = tr("Already on board?"), onClose = { model.back() }) {
            ActionIcon(
                icon = Icons.Rounded.MyLocation,
                label = "Your location",
                active = locating,
            ) {
                model.locate(Locate.Onboard)
            }
        }
        PlacesFilterField(
            value = filter,
            onValueChange = { filter = it.take(100) },
            label = tr("Line, direction or next stop"),
            placeholder = null,
        )
        if (locating) {
            PlacesStatusBanner("Waiting for your location")
        }
        when (phase) {
            OnboardUiPhase.LOADING -> Pending("Finding vehicles…")
            OnboardUiPhase.ERROR -> Notice("Could not load live vehicles.", "Retry", retryLoad)
            OnboardUiPhase.EMPTY_FILTERED -> Notice("No results found", "Clear") { filter = "" }
            OnboardUiPhase.EMPTY_NEARBY ->
                Notice(
                    "No vehicles found nearby. Move the map or use your location.",
                    "Your location",
                ) {
                    model.locate(Locate.Onboard)
                }
            OnboardUiPhase.LIST ->
                LazyColumn(
                    modifier = Modifier.fillMaxWidth().weight(1f),
                    contentPadding = PaddingValues(bottom = 16.dp),
                ) {
                    if (failed) {
                        item(key = "onboard-stale-error", contentType = "notice") {
                            Notice("Could not load live vehicles.", "Retry", retryLoad)
                        }
                    }
                    item(key = "onboard-heading", contentType = "heading") {
                        PlacesSectionHeading("Vehicles near the map centre")
                    }
                    itemsIndexed(
                        items = vehicles,
                        key = { index, _ -> vehicleKeys[index] },
                        contentType = { _, _ -> "vehicle" },
                    ) { index, (vehicle, distance) ->
                        FlatVehicleRow(
                            vehicle = vehicle,
                            distanceM = distance,
                            tripDetailsLabel = tripDetailsLabel,
                            onSelect = {
                                val ref =
                                    OnboardRef.newBuilder()
                                        .setTripId(vehicle.tripId)
                                        .setServiceDate(vehicle.serviceDate)
                                        .setNextSeq(vehicle.nextSeq)
                                        .build()
                                model.fromRide(ref, rideLabel(vehicle.line.name, vehicle.headsign))
                            },
                            onDetails = { model.ride(vehicle.tripId, vehicle.serviceDate, localOnly = true) },
                            showTopDivider = index > 0,
                        )
                    }
                }
        }
    }
}

@Composable
internal fun ModelList(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val anchor = remember { model.center }
    var query by rememberSaveable { mutableStateOf("") }
    val stations by
        produceState<List<Pair<String, Place>>?>(null, appContext) {
            value =
                withContext(Dispatchers.Default) {
                    val catalog = StationCatalog.index(appContext)
                    catalog.byUic.entries
                        .filter { it.value in catalog.keys }
                        .mapNotNull { (uic, key) ->
                            lookupStop(appContext, uic)?.let { key to it }
                        }
                        .distinctBy { it.first }
                }
        }
    val filtered =
        remember(stations, query, anchor) {
            val all = stations ?: return@remember null
            val term = folded(query)
            all.asSequence()
                .filter { (key, stop) -> term.isEmpty() || folded(stop.name + " " + key).contains(term) }
                .map { (key, stop) -> Triple(key, stop, metres(stop.pos, anchor).roundToInt()) }
                .sortedWith(compareBy({ term.isNotEmpty() && !folded(it.second.name).startsWith(term) }, { it.third }))
                .toList()
        }
    val items = filtered.orEmpty()
    val stationKeys = remember(items) { stableStationModelKeys(items.map { it.first to it.second }) }
    val phase = modelListUiPhase(filtered, query)
    val departuresLabel = tr("Departures")

    Column(modifier) {
        PlacesSheetHeader(title = tr("3D stations"), onClose = { model.back() })
        PlacesFilterField(
            value = query,
            onValueChange = { query = it.take(150) },
            label = null,
            placeholder = tr("Search stops"),
        )
        when (phase) {
            ModelListUiPhase.LOADING -> Pending("Finding stops…")
            ModelListUiPhase.EMPTY_SEARCH -> Notice("No results found", "Clear") { query = "" }
            ModelListUiPhase.EMPTY_CATALOG -> Notice("No stops found")
            ModelListUiPhase.LIST ->
                LazyColumn(
                    modifier = Modifier.fillMaxWidth().weight(1f),
                    contentPadding = PaddingValues(bottom = 16.dp),
                ) {
                    itemsIndexed(
                        items = items,
                        key = { index, _ -> stationKeys[index] },
                        contentType = { _, _ -> "station-3d" },
                    ) { index, (id, stop, distanceM) ->
                        FlatStationRow(
                            title = stop.name,
                            subtitle = distanceLabel(distanceM),
                            icon = Icons.Rounded.Apartment,
                            onClick = { model.push(Panel.Station(id)) },
                            trailingIcon = Icons.Rounded.DepartureBoard,
                            trailingDescription = stationDeparturesActionLabel(departuresLabel, stop.name),
                            onTrailingClick = { model.show(stop) },
                            showTopDivider = index > 0,
                        )
                    }
                }
        }
    }
}

/**
 * Searchable offline list of stations in 3D, leading straight to the chosen station on the tilted map (with a trailing
 * shortcut to open the separate 3D walk viewer). Matches iOS `StationsScreen.swift`.
 */
@Composable
internal fun Stations3dSheet(model: Planner, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val appContext = remember(context) { context.applicationContext }
    val anchor = remember { model.center }
    var query by rememberSaveable { mutableStateOf("") }
    val stations by
        produceState<List<Pair<String, Place>>?>(null, appContext) {
            value =
                withContext(Dispatchers.Default) {
                    val catalog = StationCatalog.index(appContext)
                    catalog.byUic.entries
                        .filter { it.value in catalog.keys }
                        .mapNotNull { (uic, key) ->
                            lookupStop(appContext, uic)?.let { key to it }
                        }
                        .distinctBy { it.first }
                }
        }
    val filtered =
        remember(stations, query, anchor) {
            val all = stations ?: return@remember null
            val term = folded(query)
            all.asSequence()
                .filter { (key, stop) -> term.isEmpty() || folded(stop.name + " " + key).contains(term) }
                .map { (key, stop) -> Triple(key, stop, metres(stop.pos, anchor).roundToInt()) }
                // (the shortest name first: with "Zurich" that is Zürich HB, not the suburb that is nearest)
                .sortedWith(
                    compareBy(
                        { term.isNotEmpty() && !folded(it.second.name).startsWith(term) },
                        { if (term.isEmpty()) 0 else it.second.name.length },
                        { it.third },
                    ),
                )
                .toList()
        }
    val items = filtered.orEmpty()
    val stationKeys = remember(items) { stableStationModelKeys(items.map { it.first to it.second }) }
    val phase = modelListUiPhase(filtered, query)
    // (another search begins at the top: the list would stay with the row that was there)
    val listState = rememberSaveable(query, saver = LazyListState.Saver) { LazyListState() }
    val open3dTpl = tr("Open 3D view: {1}")

    Column(modifier) {
        PlacesSheetHeader(title = tr("Stations in 3D"), onClose = { model.back() })
        PlacesFilterField(
            value = query,
            onValueChange = { query = it.take(150) },
            label = null,
            placeholder = tr("Search for a station"),
        )
        when (phase) {
            ModelListUiPhase.LOADING -> Pending("Finding stops…")
            ModelListUiPhase.EMPTY_SEARCH -> Notice("No station of that name", "Clear") { query = "" }
            ModelListUiPhase.EMPTY_CATALOG -> Notice("No stops found")
            ModelListUiPhase.LIST ->
                LazyColumn(
                    state = listState,
                    modifier = Modifier.fillMaxWidth().weight(1f),
                    contentPadding = PaddingValues(bottom = 16.dp),
                ) {
                    itemsIndexed(
                        items = items,
                        key = { index, _ -> stationKeys[index] },
                        contentType = { _, _ -> "station-3d-map" },
                    ) { index, (id, stop, distanceM) ->
                        FlatStationRow(
                            title = stop.name,
                            subtitle = distanceLabel(distanceM),
                            icon = Icons.Rounded.Apartment,
                            onClick = { model.showStationOnMap(stop.pos) },
                            trailingIcon = Icons.Rounded.ViewInAr,
                            trailingDescription = open3dTpl.replace("{1}", stop.name),
                            onTrailingClick = { model.push(Panel.Station(id)) },
                            showTopDivider = index > 0,
                        )
                    }
                }
        }
    }
}
