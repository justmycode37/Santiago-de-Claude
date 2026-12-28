package app.omniroute.santiago.sports

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.LocalTextStyle
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.scale
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.SantiagoSectionVisibility
import app.omniroute.santiago.ui.SantiagoSwitch
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.rememberPressScale
import app.omniroute.santiago.ui.tr
import kotlin.math.roundToInt

// ---- shared compact header ----

@Composable
internal fun SportsHeaderBar(
    title: String,
    subtitle: String = "",
    onBack: (() -> Unit)? = null,
    leadingGlyph: String? = null,
    onWeb: (() -> Unit)? = null,
    onClose: () -> Unit,
    onTransport: (() -> Unit)? = null,
    transportTime: String = "",
) {
    val palette = rememberSportsPalette()
    val config = LocalConfiguration.current
    val fontScale = maxOf(config.fontScale, LocalDensity.current.fontScale)
    val stackTransport = onTransport != null && (fontScale >= 1.35f || config.screenWidthDp < 340)
    val journeyLabel = tr("Journey")
    val transportLabel = transportTime.ifBlank { journeyLabel }
    val transportSpoken = if (transportTime.isNotBlank()) "$journeyLabel, $transportTime" else journeyLabel

    Column(Modifier.fillMaxWidth()) {
        Row(
            modifier =
                Modifier.fillMaxWidth().padding(start = if (onBack != null) 6.dp else 16.dp, end = 6.dp, bottom = 4.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            if (onBack != null) {
                SportsCircleButton(
                    glyphPath = SportsGlyphs.Back,
                    contentDescriptionText = tr("Back"),
                    onClick = onBack,
                    mirrorInRtl = true,
                )
            } else if (leadingGlyph != null) {
                SportsTileGlyph(leadingGlyph, palette.userBlue)
            }
            Column(
                modifier =
                    Modifier.weight(1f).padding(vertical = 2.dp).semantics(mergeDescendants = true) { heading() },
            ) {
                Text(
                    text = title,
                    fontSize = 17.sp,
                    lineHeight = 22.sp,
                    fontWeight = FontWeight.Bold,
                    color = palette.barText,
                    maxLines = if (fontScale >= 1.35f) 2 else 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (subtitle.isNotEmpty()) {
                    Text(
                        text = subtitle,
                        fontSize = 13.sp,
                        lineHeight = 17.sp,
                        color = palette.barSecondary,
                        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                        maxLines = if (fontScale >= 1.35f) 2 else 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            if (onTransport != null && !stackTransport) {
                SportsActionPill(
                    label = transportLabel,
                    glyphPath = SportsGlyphs.Train,
                    onClick = onTransport,
                    primary = false,
                    contentDescriptionOverride = transportSpoken,
                )
            }
            if (onWeb != null) {
                SportsCircleButton(
                    glyphPath = SportsGlyphs.ExternalLink,
                    contentDescriptionText = tr("Open the web version"),
                    onClick = onWeb,
                    iconSize = 17.dp,
                    stroke = 2.1f,
                )
            }
            SportsCircleButton(
                glyphPath = SportsGlyphs.Close,
                contentDescriptionText = tr("Close"),
                onClick = onClose,
                iconSize = 16.dp,
                stroke = 2.6f,
            )
        }
        if (onTransport != null && stackTransport) {
            Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, bottom = 4.dp)) {
                SportsActionPill(
                    label = transportLabel,
                    glyphPath = SportsGlyphs.Train,
                    onClick = onTransport,
                    primary = false,
                    contentDescriptionOverride = transportSpoken,
                )
            }
        }
    }
}

// ---- the list of areas ----

@Composable
internal fun AreasScreen(
    c: SportsController,
    centerLon: Double,
    centerLat: Double,
    view: GeoBox?,
    onWeb: () -> Unit,
    onClose: () -> Unit,
    onTransport: (() -> Unit)? = null,
    transportTime: String = "",
    modifier: Modifier = Modifier,
) {
    val palette = rememberSportsPalette()
    val reduced = isReducedMotion
    val bike = c.sport == Sport.BIKE
    val context = androidx.compose.ui.platform.LocalContext.current.applicationContext
    val query = c.query.trim()
    var extra by remember(c.areas, query) { mutableStateOf<List<AreaInfo>>(emptyList()) }
    LaunchedEffect(c.areas, query) {
        if (!bike && query.isNotEmpty() && c.areas.isNotEmpty()) {
            kotlinx.coroutines.delay(180)
            extra = skiAreaMatches(context, c.areas, query)
        }
    }
    val ranked =
        remember(c.areas, query, centerLon, centerLat, view, extra) {
            val matches = rankAreas(c.areas, query, centerLon, centerLat, view)
            val others = extra.map { RankedArea(it, it.distanceM(centerLon, centerLat), view?.intersects(it) == true) }
            (matches + others).distinctBy { it.info.id }
        }
    Column(modifier) {
        SportsHeaderBar(
            title = tr(if (bike) "Mountain biking" else "Ski areas"),
            leadingGlyph = if (bike) SportsGlyphs.Bike else SportsGlyphs.Ski,
            onWeb = onWeb,
            onClose = onClose,
            onTransport = onTransport,
            transportTime = transportTime,
        )
        SearchField(
            value = c.query,
            onChange = { c.query = it },
            placeholder = tr(if (bike) "Search a bike area" else "Search a ski area"),
            modifier = Modifier.padding(horizontal = 16.dp, vertical = 4.dp),
        )
        when (c.indexState) {
            Load.LOADING -> Loading(tr("Loading areas…"))
            Load.FAILED -> Failure(tr("The areas are not in this app’s files."), c::retryIndex)
            Load.READY ->
                LazyColumn(
                    modifier = Modifier.weight(1f).fillMaxWidth(),
                    contentPadding = PaddingValues(bottom = 12.dp),
                ) {
                    item(key = "areas-header") {
                        SportsSectionHeader(
                            tr(if (c.query.isBlank()) "In view first, then nearest" else "Best match first") +
                                " · ${ranked.size}",
                        )
                    }
                    if (ranked.isEmpty()) {
                        item(key = "areas-empty") { Empty(tr("No area matches.")) }
                    }
                    items(ranked, key = { it.info.id }) { r ->
                        val others = r.info.name.substringAfter('/', "").replace("/", ", ")
                        val where =
                            when {
                                r.inView -> tr("In view")
                                r.distanceM == 0.0 -> tr("Around the map’s centre")
                                else -> SportsText.distance(r.distanceM) + " " + tr("away")
                            }
                        val interaction = remember { MutableInteractionSource() }
                        val pressed by interaction.collectIsPressedAsState()
                        val rowBg by
                            animateColorAsState(
                                targetValue = if (pressed) palette.tonal else Color.Transparent,
                                animationSpec = SantiagoMotion.easeTween(110, reduced),
                                label = "areaRowBg",
                            )
                        Column(Modifier.fillMaxWidth()) {
                            Row(
                                modifier =
                                    Modifier.fillMaxWidth()
                                        .defaultMinSize(minHeight = 56.dp)
                                        .background(rowBg)
                                        .clickable(
                                            role = Role.Button,
                                            interactionSource = interaction,
                                            indication = null,
                                        ) {
                                            c.openArea(r.info)
                                        }
                                        .padding(horizontal = 16.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                TwoLines(
                                    title = r.info.shortName,
                                    subtitle = listOf(others, where).filter { it.isNotEmpty() }.joinToString(" · "),
                                    modifier = Modifier.weight(1f),
                                )
                                SportsGlyphIcon(
                                    path = SportsGlyphs.Right,
                                    tint = palette.barSecondary,
                                    modifier = Modifier.size(16.dp),
                                    stroke = 2.1f,
                                    mirrorInRtl = true,
                                )
                            }
                            SportsHairline(startIndent = 16.dp)
                        }
                    }
                    item(key = "areas-attr") { Attribution(c, false) }
                }
        }
    }
}

// ---- one area ----

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun AreaScreen(
    c: SportsController,
    onDirections: (Endpoint) -> Unit,
    onLink: (String) -> Unit,
    onWeb: () -> Unit,
    onClose: () -> Unit,
    onTransport: (() -> Unit)? = null,
    transportTime: String = "",
    modifier: Modifier = Modifier,
    dayHost: SkiDayHost? = null,
    nearby: kante.v1.Coord? = null,
) {
    val info = c.open ?: return
    val area = c.area
    val draft = c.skiDay
    if (area != null && draft != null && dayHost != null) {
        SkiDayScreen(c, info, area, dayHost, draft, nearby, onWeb, onClose, modifier)
        return
    }
    var viewing by remember { mutableStateOf<Pair<PisteMap, DoubleArray?>?>(null) }
    viewing?.let { (m, xy) -> PisteMapViewer(m, xy, onLink) { viewing = null } }
    val bike = c.sport == Sport.BIKE
    Column(modifier) {
        val stats =
            if (area == null) ""
            else
                listOf(
                        "${area.lifts.size} " + tr(if (area.lifts.size == 1) "mountain lift" else "mountain lifts"),
                        SportsText.distance(area.gradedKm * 1000) + " " + tr(if (bike) "of trails" else "of runs"),
                    )
                    .joinToString(" · ")
        SportsHeaderBar(
            title = info.shortName,
            subtitle = stats,
            onBack = { c.closeArea() },
            onWeb = onWeb,
            onClose = onClose,
            onTransport = onTransport,
            transportTime = transportTime,
        )
        if (area != null || c.pisteMap.isNotEmpty()) {
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                if (area != null) {
                    if (!bike && dayHost != null && app.omniroute.santiago.kante.Rules.isThere) {
                        SportsActionPill(
                            label = tr("Ski day"),
                            glyphPath = SportsGlyphs.Train,
                            onClick = { c.skiDay = usualDay(dayHost.origin) },
                        )
                    }
                    SportsActionPill(
                        label = tr(if (bike) "Way by bike" else "Way on skis"),
                        glyphPath = if (bike) SportsGlyphs.BikeMark else SportsGlyphs.SkiMark,
                        onClick = { c.beginRoute() },
                        primary = true,
                    )
                }
                if (c.pisteMap.isNotEmpty()) {
                    SportsActionPill(
                        label = tr("Piste map"),
                        glyphPath = SportsGlyphs.Map,
                        onClick = {
                            val m = c.pisteMapToShow()
                            if (m != null && m.first.placed) viewing = m
                            else onLink(m?.first?.url ?: c.pisteMap.first())
                        },
                        primary = false,
                    )
                }
            }
        }
        when (c.areaState) {
            Load.LOADING -> Loading(tr("Loading the area…"))
            Load.FAILED -> Failure(tr("This area could not be read.")) { c.openArea(info) }
            Load.READY -> if (area != null) AreaContent(c, area, onDirections)
        }
    }
}

@Composable
private fun AreaContent(c: SportsController, area: Area, onDirections: (Endpoint) -> Unit) {
    val palette = rememberSportsPalette()
    val dark = palette.isDark
    val reduced = isReducedMotion
    val sport = c.sport
    val state = rememberLazyListState()
    LaunchedEffect(c.picked) {
        if (c.picked != null) {
            if (reduced) state.scrollToItem(0) else state.animateScrollToItem(0)
        }
    }

    val tabSegments =
        listOf(
            SportsSegment(AreaTab.RUNS, tr(if (sport == Sport.SKI) "Runs" else "Trails") + " ${area.tracks.size}"),
            SportsSegment(AreaTab.LIFTS, tr("Lifts") + " ${area.lifts.size}"),
            SportsSegment(AreaTab.PLACES, tr("Places") + " ${area.spots.size}"),
        )
    SportsSegmentedBar(
        segments = tabSegments,
        selectedValue = c.tab,
        onSelect = { c.tab = it },
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 6.dp),
    )
    SearchField(
        value = c.inQuery,
        onChange = { c.inQuery = it },
        placeholder = tr("Search by name"),
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 2.dp),
    )
    if (c.tab == AreaTab.RUNS) {
        val groups = remember(sport) { gradeGroups(sport) }
        ChipRow(groups, Modifier.padding(top = 4.dp)) { (label, set) ->
            val on = c.grades.containsAll(set)
            val grade = set.first()
            SportsFilterPill(
                label = tr(label),
                isSelected = on,
                onClick = { c.grades = if (on) c.grades - set else c.grades + set },
                dotHex = SportsColors.grade(sport, grade, dark),
                dotStyle = dotStyleForTrack(sport, grade),
            )
        }
    }

    val shown =
        remember(area, c.tab, c.grades, c.inQuery, c.roads) {
            val q = SportsText.fold(c.inQuery).split(' ').filter { it.isNotEmpty() }
            when (c.tab) {
                AreaTab.RUNS -> filterTracks(area, c.grades, c.inQuery, c.roads)
                AreaTab.LIFTS ->
                    area.lifts.indices
                        .filter { i ->
                            val n = SportsText.fold(area.lifts[i].name)
                            q.all { it in n }
                        }
                        .sortedBy { SportsText.fold(area.lifts[it].name.ifEmpty { "~" }) }
                AreaTab.PLACES ->
                    area.spots.indices
                        .filter { i ->
                            val n = SportsText.fold(area.spots[i].name)
                            q.all { it in n }
                        }
                        .sortedBy { SportsText.fold(area.spots[it].name.ifEmpty { "~" }) }
            }
        }

    var lastPicked by remember { mutableStateOf(c.picked) }
    if (c.picked != null) lastPicked = c.picked

    LazyColumn(
        modifier = Modifier.fillMaxSize(),
        state = state,
        contentPadding = PaddingValues(top = 4.dp, bottom = 14.dp),
    ) {
        item(key = "picked") {
            SantiagoSectionVisibility(visible = c.picked != null) {
                AnimatedContent(
                    targetState = lastPicked,
                    transitionSpec = {
                        if (reduced) EnterTransition.None togetherWith ExitTransition.None
                        else fadeIn(tween(160)) togetherWith fadeOut(tween(120))
                    },
                    label = "selectionCard",
                ) { p ->
                    if (p != null) SelectionCard(c, area, p, onDirections)
                }
            }
        }
        when (c.tab) {
            AreaTab.RUNS -> {
                if (sport == Sport.BIKE) {
                    item(key = "roads-toggle") {
                        Row(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .defaultMinSize(minHeight = 48.dp)
                                    .toggleable(value = c.roads, role = Role.Switch, onValueChange = { c.roads = it })
                                    .padding(horizontal = 16.dp, vertical = 6.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            Text(
                                text = tr("Roads and tracks for getting about"),
                                modifier = Modifier.weight(1f),
                                fontSize = 14.sp,
                                lineHeight = 19.sp,
                                color = palette.barText,
                            )
                            SantiagoSwitch(checked = c.roads, onCheckedChange = null)
                        }
                        SportsHairline(startIndent = 16.dp)
                    }
                }
                if (shown.isEmpty()) item(key = "runs-empty") { Empty(tr("Nothing matches.")) }
                items(shown, key = { "t$it" }) { i ->
                    val t = area.tracks[i]
                    val drop = descentM(t)
                    val sub =
                        listOfNotNull(
                                tr(SportsText.gradeName(sport, t.grade)),
                                SportsText.distance(t.line.lengthM()),
                                drop?.takeIf { it >= 10 }?.let { "↓ ${it.roundToInt()} m" },
                            )
                            .joinToString(" · ")
                    val selectedRow = c.picked == Pick(PickType.TRACK, i)
                    val bg by
                        animateColorAsState(
                            targetValue = if (selectedRow) palette.optionSelectedBg else Color.Transparent,
                            animationSpec = SantiagoMotion.easeTween(160, reduced),
                            label = "trackRowBg",
                        )
                    Column(Modifier.fillMaxWidth()) {
                        Row(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .defaultMinSize(minHeight = 52.dp)
                                    .background(bg)
                                    .clickable(role = Role.Button) { c.pick(Pick(PickType.TRACK, i)) }
                                    .semantics { selected = selectedRow }
                                    .padding(horizontal = 16.dp, vertical = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            SportsDot(
                                hex = SportsColors.grade(sport, t.grade, dark),
                                style = dotStyleForTrack(sport, t.grade),
                                size = 10,
                            )
                            TwoLines(
                                title = t.label.ifEmpty { tr(SportsText.gradeName(sport, t.grade)) },
                                subtitle = sub,
                                modifier = Modifier.weight(1f),
                            )
                        }
                        SportsHairline(startIndent = 38.dp)
                    }
                }
            }
            AreaTab.LIFTS -> {
                if (sport == Sport.SKI && !c.privateArea) item(key = "lift-status") { LiftStatusRow(c) }
                if (shown.isEmpty()) item(key = "lifts-empty") { Empty(tr("Nothing matches.")) }
                items(shown, key = { "l$it" }) { i ->
                    val l = area.lifts[i]
                    val ride = if (l.seconds > 0) l.seconds.toDouble() else l.line.lengthM() / 4.5
                    val closed = c.liftStatusOn && c.status?.open?.getOrNull(i) == false
                    val busy =
                        if (c.liftStatusOn && c.status != null && sport == Sport.SKI) liftBusyLine(area, i, c.status)
                        else null
                    val sub =
                        listOfNotNull(
                                tr(SportsText.liftKind(l.kind)),
                                SportsText.distance(l.line.lengthM()),
                                trDuration(ride),
                                if (l.unconfirmed) tr("Bikes: check with the operator") else null,
                            )
                            .joinToString(" · ")
                    val selectedRow = c.picked == Pick(PickType.LIFT, i)
                    val bg by
                        animateColorAsState(
                            targetValue = if (selectedRow) palette.optionSelectedBg else Color.Transparent,
                            animationSpec = SantiagoMotion.easeTween(160, reduced),
                            label = "liftRowBg",
                        )
                    Column(Modifier.fillMaxWidth()) {
                        Row(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .defaultMinSize(minHeight = 52.dp)
                                    .background(bg)
                                    .clickable(role = Role.Button) { c.pick(Pick(PickType.LIFT, i)) }
                                    .semantics { selected = selectedRow }
                                    .padding(horizontal = 16.dp, vertical = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            SportsDot(
                                hex = if (closed) SportsColors.ROUTE_OTHER else SportsColors.lift(dark),
                                style = SportsDotStyle.LIFT,
                                size = 10,
                            )
                            TwoLines(
                                title = l.name.ifEmpty { tr(SportsText.liftKind(l.kind)) },
                                subtitle = listOfNotNull(sub, busy).joinToString("\n"),
                                modifier = Modifier.weight(1f),
                                subtitleMaxLines = 3,
                            )
                        }
                        SportsHairline(startIndent = 38.dp)
                    }
                }
            }
            AreaTab.PLACES -> {
                if (shown.isEmpty()) item(key = "places-empty") { Empty(tr("Nothing matches.")) }
                items(shown, key = { "s$it" }) { i ->
                    val s = area.spots[i]
                    val selectedRow = c.picked == Pick(PickType.SPOT, i)
                    val bg by
                        animateColorAsState(
                            targetValue = if (selectedRow) palette.optionSelectedBg else Color.Transparent,
                            animationSpec = SantiagoMotion.easeTween(160, reduced),
                            label = "spotRowBg",
                        )
                    Column(Modifier.fillMaxWidth()) {
                        Row(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .defaultMinSize(minHeight = 52.dp)
                                    .background(bg)
                                    .clickable(role = Role.Button) { c.pick(Pick(PickType.SPOT, i)) }
                                    .semantics { selected = selectedRow }
                                    .padding(horizontal = 16.dp, vertical = 9.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            SportsDot(
                                hex = if (SportsText.isBikeService(s.kind)) "#0f8b8d" else "#FF7241",
                                style = SportsDotStyle.CIRCLE,
                                size = 10,
                            )
                            TwoLines(
                                title = s.name.ifEmpty { tr(SportsText.spotKind(s.kind)) },
                                subtitle = tr(SportsText.spotKind(s.kind)),
                                modifier = Modifier.weight(1f),
                            )
                        }
                        SportsHairline(startIndent = 38.dp)
                    }
                }
            }
        }
        item(key = "area-attr") { Attribution(c, true) }
    }
}

@Composable
private fun Empty(text: String) {
    Text(
        text = text,
        modifier = Modifier.padding(horizontal = 16.dp, vertical = 14.dp),
        fontSize = 14.sp,
        lineHeight = 19.sp,
        color = rememberSportsPalette().barSecondary,
    )
}

@Composable
private fun LiftStatusRow(c: SportsController) {
    if (c.sport != Sport.SKI) return
    val palette = rememberSportsPalette()
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp),
        shape = RoundedCornerShape(14.dp),
        color = palette.cardBg,
    ) {
        Column(Modifier.padding(horizontal = 14.dp, vertical = 10.dp)) {
            Row(
                modifier =
                    Modifier.fillMaxWidth()
                        .toggleable(
                            value = c.liftStatusOn,
                            role = Role.Switch,
                            onValueChange = { c.setLiftStatus(it) },
                        ),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                SportsTileGlyph(SportsGlyphs.Clock, palette.userBlue)
                Column(Modifier.weight(1f)) {
                    Text(
                        text = tr("Lift status"),
                        fontSize = 15.sp,
                        lineHeight = 20.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = palette.barText,
                    )
                    Text(
                        text =
                            tr(
                                "Which lifts are open, from infosnow via LiftRadar. Waits are our estimate: no resort publishes its queues.",
                            ),
                        fontSize = 12.5.sp,
                        lineHeight = 17.sp,
                        color = palette.barSecondary,
                    )
                }
                SantiagoSwitch(checked = c.liftStatusOn, onCheckedChange = null)
            }
            if (c.liftStatusOn && c.statusLoading) {
                Text(
                    text = tr("Checking which lifts are open…"),
                    modifier = Modifier.padding(top = 6.dp),
                    fontSize = 12.5.sp,
                    color = palette.accentInk,
                )
            } else if (c.liftStatusOn && c.status == null) {
                Text(
                    text = tr("LiftRadar has no current status for this area."),
                    modifier = Modifier.padding(top = 6.dp),
                    fontSize = 12.5.sp,
                    color = palette.barSecondary,
                )
            }
        }
    }
}

@Composable
private fun Attribution(c: SportsController, inArea: Boolean) {
    val lines = ArrayList<String>()
    lines.add("© OpenStreetMap contributors (ODbL)")
    if (c.sport == Sport.BIKE && inArea) lines.add(tr("Heights: swisstopo"))
    if (c.sport == Sport.SKI && c.liftStatusOn && inArea) lines.add("Lift status: infosnow via LiftRadar (CC BY 4.0)")
    Text(
        text = lines.joinToString(" · "),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 12.dp),
        fontSize = 12.sp,
        lineHeight = 16.sp,
        color = rememberSportsPalette().barSecondary,
    )
}

// ---- what is picked ----

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SelectionCard(c: SportsController, area: Area, p: Pick, onDirections: (Endpoint) -> Unit) {
    val palette = rememberSportsPalette()
    val dark = palette.isDark
    val sport = c.sport
    val details =
        when (p.type) {
            PickType.TRACK ->
                area.tracks.getOrNull(p.index)?.let { t ->
                    val drop = descentM(t)
                    Triple(
                        t.label.ifEmpty { tr(SportsText.gradeName(sport, t.grade)) },
                        listOfNotNull(
                                tr(SportsText.gradeName(sport, t.grade)) +
                                    " · " +
                                    tr(SportsText.gradeHint(sport, t.grade)),
                                SportsText.distance(t.line.lengthM()),
                                drop?.takeIf { it >= 10 }?.let { "↓ ${it.roundToInt()} m" },
                            )
                            .joinToString(" · "),
                        SportsColors.grade(sport, t.grade, dark) to dotStyleForTrack(sport, t.grade),
                    )
                }
            PickType.LIFT ->
                area.lifts.getOrNull(p.index)?.let { l ->
                    val closed = c.liftStatusOn && c.status?.open?.getOrNull(p.index) == false
                    val busy =
                        if (c.liftStatusOn && sport == Sport.SKI && c.status != null)
                            "\n" + liftBusyLine(area, p.index, c.status)
                        else ""
                    Triple(
                        l.name.ifEmpty { tr(SportsText.liftKind(l.kind)) },
                        listOfNotNull(
                                tr(SportsText.liftKind(l.kind)),
                                SportsText.distance(l.line.lengthM()),
                                if (l.unconfirmed) tr("Bikes: check with the operator") else null,
                            )
                            .joinToString(" · ") + busy,
                        (if (closed) SportsColors.ROUTE_OTHER else SportsColors.lift(dark)) to SportsDotStyle.LIFT,
                    )
                }
            PickType.SPOT ->
                area.spots.getOrNull(p.index)?.let { s ->
                    Triple(
                        s.name.ifEmpty { tr(SportsText.spotKind(s.kind)) },
                        tr(SportsText.spotKind(s.kind)),
                        (if (SportsText.isBikeService(s.kind)) "#0f8b8d" else "#FF7241") to SportsDotStyle.CIRCLE,
                    )
                }
        } ?: return
    val (title, sub, dotSpec) = details

    Surface(
        modifier =
            Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp).testTag("sports-selection-card"),
        shape = RoundedCornerShape(16.dp),
        color = palette.cardBg,
        border = BorderStroke(0.5.dp, palette.hair),
    ) {
        Column(Modifier.padding(start = 14.dp, end = 6.dp, top = 8.dp, bottom = 10.dp)) {
            Row(verticalAlignment = Alignment.Top, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Box(Modifier.padding(top = 7.dp)) {
                    SportsDot(dotSpec.first, dotSpec.second, size = 10)
                }
                TwoLines(
                    title = title,
                    subtitle = sub,
                    modifier = Modifier.weight(1f).padding(top = 2.dp),
                    titleMaxLines = 2,
                    subtitleMaxLines = 4,
                )
                SportsCircleButton(
                    glyphPath = SportsGlyphs.Close,
                    contentDescriptionText = tr("Close"),
                    onClick = { c.pick(null) },
                    visualSize = 32.dp,
                    iconSize = 15.dp,
                    stroke = 2.6f,
                )
            }
            val dest = c.endpoint(p, false)
            val from = c.endpoint(p, true)
            FlowRow(
                modifier = Modifier.fillMaxWidth().padding(top = 6.dp, end = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                SportsActionPill(
                    label = tr(if (sport == Sport.SKI) "Ski here" else "Ride here"),
                    glyphPath = SportsGlyphs.RouteGo,
                    onClick = { c.beginRoute(to = dest) },
                    primary = true,
                    mirrorGlyphInRtl = true,
                )
                SportsActionPill(
                    label = tr("Start here"),
                    glyphPath = SportsGlyphs.Locate,
                    onClick = { c.beginRoute(from = from) },
                    primary = false,
                )
                if (dest != null) {
                    SportsActionPill(
                        label = tr("Public transport"),
                        glyphPath = SportsGlyphs.Train,
                        onClick = { onDirections(dest) },
                        primary = false,
                    )
                }
            }
        }
    }
}

// ---- a route (web .ski-panel / .mtb-panel hierarchy) ----

@Composable
internal fun RouteScreen(
    c: SportsController,
    onDirections: (Endpoint) -> Unit,
    onWeb: (() -> Unit)? = null,
    onClose: () -> Unit = { c.closeArea() },
    onTransport: (() -> Unit)? = null,
    transportTime: String = "",
    modifier: Modifier = Modifier,
) {
    val palette = rememberSportsPalette()
    val reduced = isReducedMotion
    val sport = c.sport
    var choose by remember { mutableStateOf<Side?>(null) }
    var lastPicking by remember { mutableStateOf(c.picking) }
    if (c.picking != null) lastPicking = c.picking

    val routeHeading =
        c.end?.let { if (it.you) tr(it.title) else it.title }
            ?: tr(if (sport == Sport.SKI) "Way on skis" else "Way by bike")
    val routeSubtitle =
        if (c.end != null && c.start != null) {
            val fromName = if (c.start!!.you) tr(c.start!!.title) else c.start!!.title
            "${tr("from")} $fromName"
        } else {
            (c.routedIn ?: c.open)?.shortName.orEmpty()
        }

    Column(modifier) {
        SportsHeaderBar(
            title = routeHeading,
            subtitle = routeSubtitle,
            onBack = { c.back() },
            onWeb = onWeb,
            onClose = onClose,
            onTransport = onTransport,
            transportTime = transportTime,
        )
        LazyColumn(
            modifier = Modifier.fillMaxSize().testTag("sports-route-list"),
            contentPadding = PaddingValues(top = 2.dp, bottom = 16.dp),
        ) {
            item(key = "endpoints") {
                EndpointsCard(
                    c = c,
                    onChooseStart = { choose = Side.START },
                    onChooseEnd = { choose = Side.END },
                )
            }
            item(key = "picking-banner") {
                SantiagoSectionVisibility(visible = c.picking != null) {
                    val side = lastPicking
                    if (side != null) {
                        Row(
                            modifier =
                                Modifier.fillMaxWidth()
                                    .padding(horizontal = 16.dp, vertical = 6.dp)
                                    .clip(RoundedCornerShape(12.dp))
                                    .background(palette.bannerBg)
                                    .padding(start = 12.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text =
                                    tr(
                                        if (side == Side.START) "Tap the map to set the start."
                                        else "Tap the map to set the end.",
                                    ),
                                modifier = Modifier.weight(1f),
                                fontSize = 13.5.sp,
                                lineHeight = 18.sp,
                                color = palette.barText,
                            )
                            TextButton(onClick = { c.picking = null }) {
                                Text(tr("Cancel"), color = palette.accentInk, fontWeight = FontWeight.SemiBold)
                            }
                        }
                    }
                }
            }
            if (c.computing) {
                item(key = "computing") { Loading(tr("Working out the way…")) }
            }
            c.note?.let { n ->
                item(key = "note") {
                    Text(
                        text = tr(n),
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                        fontSize = 14.sp,
                        lineHeight = 19.sp,
                        color = palette.barSecondary,
                    )
                }
            }
            if (c.options.isNotEmpty()) {
                item(key = "options") {
                    RouteOptionsGrid(
                        sport = sport,
                        options = c.options,
                        chosen = c.chosen,
                        onChoose = { c.choose(it) },
                        modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    )
                }
                val chosenRoute = c.options.getOrNull(c.chosen) ?: c.options.first()
                item(key = "summary") {
                    AnimatedContent(
                        targetState = chosenRoute,
                        transitionSpec = {
                            if (reduced) EnterTransition.None togetherWith ExitTransition.None
                            else fadeIn(tween(150)) togetherWith fadeOut(tween(110))
                        },
                        label = "routeSummary",
                    ) { r ->
                        RouteSummaryLine(sport = sport, route = r)
                    }
                }
                item(key = "speed") { SpeedSegmentedRow(c) }
                item(key = "measure") { MeasureRow(c) }
                item(key = "steps") {
                    StepsDisclosure(
                        sport = sport,
                        route = chosenRoute,
                        open = c.stepsOpen,
                        onToggle = { c.stepsOpen = !c.stepsOpen },
                        liftStatusOn = sport == Sport.SKI && c.liftStatusOn,
                    )
                }
            }
            c.end?.let { e ->
                item(key = "public-transport") {
                    Box(Modifier.padding(horizontal = 16.dp, vertical = 6.dp)) {
                        SportsActionPill(
                            label = tr("Get there by public transport"),
                            glyphPath = SportsGlyphs.Train,
                            onClick = { onDirections(e) },
                            primary = false,
                        )
                    }
                }
            }
            item(key = "route-attr") { Attribution(c, true) }
        }
    }
    choose?.let { side -> PlacePicker(c, side) { choose = null } }
}

@Composable
private fun EndpointsCard(
    c: SportsController,
    onChooseStart: () -> Unit,
    onChooseEnd: () -> Unit,
) {
    val palette = rememberSportsPalette()
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
        shape = RoundedCornerShape(14.dp),
        color = palette.cardBg,
        border = BorderStroke(0.5.dp, palette.hair),
    ) {
        Column(Modifier.fillMaxWidth().padding(vertical = 2.dp)) {
            EndpointRow(c, Side.START, onChooseStart)
            Row(
                modifier = Modifier.fillMaxWidth().padding(start = 36.dp, end = 6.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                SportsHairline(Modifier.weight(1f), startIndent = 0.dp)
                SportsCircleButton(
                    glyphPath = SportsGlyphs.Swap,
                    contentDescriptionText = tr("Swap start and end"),
                    onClick = { c.swap() },
                    visualSize = 30.dp,
                    iconSize = 15.dp,
                    stroke = 2.1f,
                    containerColor = palette.sheetBg,
                )
            }
            EndpointRow(c, Side.END, onChooseEnd)
        }
    }
}

@Composable
private fun EndpointRow(c: SportsController, side: Side, onChoose: () -> Unit) {
    val palette = rememberSportsPalette()
    val e = if (side == Side.START) c.start else c.end
    val picking = c.picking == side
    val fontScale = LocalDensity.current.fontScale
    Row(
        modifier =
            Modifier.fillMaxWidth()
                .defaultMinSize(minHeight = 48.dp)
                .clickable(role = Role.Button, onClick = onChoose)
                .padding(start = 14.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        SportsEndpointMarker(isStart = side == Side.START)
        Column(Modifier.weight(1f).padding(start = 12.dp, end = 4.dp)) {
            Text(
                text = tr(if (side == Side.START) "From" else "To"),
                fontSize = 11.5.sp,
                lineHeight = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.barSecondary,
            )
            Text(
                text =
                    if (picking) tr("Tap the map…")
                    else e?.let { if (it.you) tr(it.title) else it.title } ?: tr("Not set"),
                fontSize = 15.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.Medium,
                color = if (picking) palette.accentInk else palette.barText,
                maxLines = if (fontScale >= 1.35f) 2 else 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        if (side == Side.START && c.yourPosition() != null) {
            SportsCircleButton(
                glyphPath = SportsGlyphs.Locate,
                contentDescriptionText = tr("Use my position"),
                onClick = { c.setEndpoint(Side.START, c.yourPosition()) },
                visualSize = 32.dp,
                iconSize = 16.dp,
                stroke = 2.1f,
                containerColor = Color.Transparent,
                contentColor = palette.accentInk,
            )
        }
        SportsCircleButton(
            glyphPath = SportsGlyphs.Search,
            contentDescriptionText = tr("Choose a place, lift or run"),
            onClick = onChoose,
            visualSize = 32.dp,
            iconSize = 16.dp,
            stroke = 2.1f,
            containerColor = Color.Transparent,
            contentColor = palette.barSecondary,
        )
        SportsCircleButton(
            glyphPath = SportsGlyphs.Pin,
            contentDescriptionText = tr("Pick on the map"),
            onClick = { c.beginPicking(side) },
            visualSize = 32.dp,
            iconSize = 16.dp,
            stroke = 2.1f,
            containerColor = if (picking) palette.optionSelectedBg else Color.Transparent,
            contentColor = if (picking) palette.accentInk else palette.barSecondary,
        )
    }
}

/**
 * Web `.ski-options` / `.mtb-options` responsive grid of route cards: dot + bold duration on top, kind + lifts below,
 * animated `1.5dp` `--user-blue` border and tinted background when chosen.
 */
@Composable
private fun RouteOptionsGrid(
    sport: Sport,
    options: List<Route>,
    chosen: Int,
    onChoose: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    val fontScale = maxOf(LocalConfiguration.current.fontScale, LocalDensity.current.fontScale)
    BoxWithConstraints(modifier.fillMaxWidth()) {
        val cols =
            when {
                fontScale >= 1.35f || maxWidth < 290.dp -> 1
                options.size <= 2 || maxWidth < 340.dp -> minOf(options.size, 2)
                else -> minOf(options.size, 3)
            }
        val rows = options.indices.chunked(cols)
        Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
            for (rowIndices in rows) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    for (idx in rowIndices) {
                        RouteOptionCard(
                            sport = sport,
                            route = options[idx],
                            isSelected = idx == chosen,
                            onClick = { onChoose(idx) },
                            modifier = Modifier.weight(1f).testTag("sports-route-option-$idx"),
                        )
                    }
                    repeat(cols - rowIndices.size) {
                        Spacer(Modifier.weight(1f))
                    }
                }
            }
        }
    }
}

@Composable
private fun RouteOptionCard(
    sport: Sport,
    route: Route,
    isSelected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val palette = rememberSportsPalette()
    val reduced = isReducedMotion
    val interaction = remember { MutableInteractionSource() }
    val scale by
        animateFloatAsState(
            targetValue = rememberPressScale(interaction, 0.97f),
            animationSpec = SantiagoMotion.springTween(180, reduced),
            label = "routeCardScale",
        )
    val borderColor by
        animateColorAsState(
            targetValue = if (isSelected) palette.userBlue else palette.hair,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "routeCardBorder",
        )
    val bgColor by
        animateColorAsState(
            targetValue = if (isSelected) palette.optionSelectedBg else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "routeCardBg",
        )
    val (dotHex, dotStyle) =
        remember(sport, route, palette.isDark) {
            routeDotSpec(sport, route, palette.isDark)
        }
    val hasTracks = route.legs.any { it.kind == LegKind.TRACK }
    val kindLabel =
        if (sport == Sport.BIKE && hasTracks && route.hardest > 0) {
            tr("Up to S{1}").replace("{1}", route.hardest.toString())
        } else {
            tr(routeKindKey(sport, route))
        }
    val lifts = route.liftCount
    val kindSubtitle =
        if (lifts > 0 && hasTracks) {
            "$kindLabel · $lifts ${tr(if (lifts == 1) "mountain lift" else "mountain lifts")}"
        } else {
            kindLabel
        }
    val durationText = trDuration(route.s)

    Column(
        modifier =
            modifier
                .scale(scale)
                .heightIn(min = 58.dp)
                .clip(RoundedCornerShape(14.dp))
                .background(bgColor)
                .border(1.5.dp, borderColor, RoundedCornerShape(14.dp))
                .clickable(
                    role = Role.RadioButton,
                    interactionSource = interaction,
                    indication = null,
                    onClick = onClick,
                )
                .semantics(mergeDescendants = true) { selected = isSelected }
                .padding(horizontal = 10.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(3.dp, Alignment.CenterVertically),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(7.dp),
        ) {
            SportsDot(dotHex, dotStyle, size = 10)
            Text(
                text = durationText,
                fontSize = 16.sp,
                lineHeight = 20.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.barText,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        }
        Text(
            text = kindSubtitle,
            fontSize = 12.sp,
            lineHeight = 16.sp,
            color = palette.barSecondary,
            maxLines = 2,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/** Web `.mtb-sum` / compact ski summary line right below the option cards. */
@Composable
private fun RouteSummaryLine(sport: Sport, route: Route) {
    val palette = rememberSportsPalette()
    val bike = sport == Sport.BIKE
    val parts = ArrayList<String>(5)
    parts.add(SportsText.distance(route.m))
    if (bike) {
        parts.add("↑ ${route.up.roundToInt()} m")
        parts.add("↓ ${route.down.roundToInt()} m")
    }
    if (route.hardest >= 0) {
        parts.add(tr("Hardest") + ": " + tr(SportsText.gradeName(sport, route.hardest)))
    }
    val lifts = route.liftCount
    if (lifts > 0) {
        parts.add("$lifts " + tr(if (lifts == 1) "mountain lift" else "mountain lifts"))
    }
    Text(
        text = parts.joinToString(" · "),
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 2.dp),
        fontSize = 13.5.sp,
        lineHeight = 18.sp,
        color = palette.barSecondary,
        style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
    )
}

/** Web `.t-seg.ski-speed` / `.t-seg.mtb-speed` segmented speed selector with subtle speed readout below. */
@Composable
private fun SpeedSegmentedRow(c: SportsController) {
    val palette = rememberSportsPalette()
    val mine = c.mineKmh
    val mineOn = c.useMine && mine != null
    val groupDesc = tr("Your speed")

    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp)) {
        if (c.sport == Sport.SKI) {
            val names = listOf("Relaxed", "Steady", "Fast")
            val segments = buildList {
                for (i in SkiRouter.SPEEDS.indices) {
                    val kmh = SkiRouter.SPEEDS[i]
                    val lbl = tr(names[i])
                    add(SportsSegment(i, lbl, "$lbl, ${kmhText(kmh)}"))
                }
                if (mine != null) {
                    val lbl = tr("Mine")
                    add(SportsSegment(-1, lbl, "$lbl, ${kmhText(mine)}"))
                }
            }
            val active =
                if (mineOn) -1
                else SkiRouter.SPEEDS.indices.minByOrNull { kotlin.math.abs(SkiRouter.SPEEDS[it] - c.skiKmh) } ?: 1
            SportsSegmentedBar(
                segments = segments,
                selectedValue = active,
                onSelect = { idx -> if (idx < 0) c.setMine(true) else c.setSkiSpeed(SkiRouter.SPEEDS[idx]) },
                groupLabel = groupDesc,
                modifier = Modifier.testTag("sports-speed-seg"),
            )
            Text(
                text = kmhText(c.skiSpeedInUse),
                modifier = Modifier.padding(top = 4.dp, start = 2.dp),
                fontSize = 12.sp,
                lineHeight = 16.sp,
                color = palette.barSecondary,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            )
        } else {
            val segments = buildList {
                for (i in MtbRouter.PRESETS.indices) {
                    val p = MtbRouter.PRESETS[i]
                    val lbl = tr(p.name)
                    add(SportsSegment(i, lbl, "$lbl, ${kmhText(p.kmh)} · ${p.climb.roundToInt()} m/h"))
                }
                if (mine != null) {
                    val (kmh, climb) =
                        c.bikeSpeedInUse.takeIf { mineOn }
                            ?: (mine to (c.speed?.climb ?: mine * MtbRouter.CLIMB_PER_KMH))
                    val lbl = tr("Mine")
                    add(SportsSegment(-1, lbl, "$lbl, ${kmhText(kmh)} · ${climb.roundToInt()} m/h"))
                }
            }
            val active = if (mineOn) -1 else c.bikePreset.coerceIn(MtbRouter.PRESETS.indices)
            SportsSegmentedBar(
                segments = segments,
                selectedValue = active,
                onSelect = { idx -> if (idx < 0) c.setMine(true) else c.setBikeSpeed(idx) },
                groupLabel = groupDesc,
                modifier = Modifier.testTag("sports-speed-seg"),
            )
            val (kmh, climb) = c.bikeSpeedInUse
            Text(
                text = "${kmhText(kmh)} · ${climb.roundToInt()} m/h",
                modifier = Modifier.padding(top = 4.dp, start = 2.dp),
                fontSize = 12.sp,
                lineHeight = 16.sp,
                color = palette.barSecondary,
                style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            )
        }
    }
}

/** Measuring your speed: off until you switch it on; then "Mine" comes once enough is measured. */
@Composable
private fun MeasureRow(c: SportsController) {
    val sp = c.speed ?: return
    if (sp.tracking && c.mineKmh != null) return
    val palette = rememberSportsPalette()
    Surface(
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp),
        shape = RoundedCornerShape(14.dp),
        color = palette.cardBg,
    ) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .toggleable(value = sp.tracking, role = Role.Switch, onValueChange = { sp.setTracking(it) })
                    .padding(horizontal = 14.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            SportsTileGlyph(SportsGlyphs.Speed, palette.userBlue)
            Column(Modifier.weight(1f)) {
                Text(
                    text = tr("Measure my speed"),
                    fontSize = 14.5.sp,
                    lineHeight = 19.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = palette.barText,
                )
                Text(
                    text =
                        tr(
                            if (!sp.tracking)
                                "From this device’s location, kept on it: a sum per day and kind of run, no track. “Mine” comes once you have skied or ridden enough."
                            else "Measuring. “Mine” comes after about 10 minutes on the move.",
                        ),
                    fontSize = 12.5.sp,
                    lineHeight = 17.sp,
                    color = palette.barSecondary,
                )
            }
            SantiagoSwitch(checked = sp.tracking, onCheckedChange = null)
        }
    }
}

/** Web `.ski-steps` / `.mtb-steps` foldable disclosure with rotating chevron and filtered leg list. */
@Composable
private fun StepsDisclosure(
    sport: Sport,
    route: Route,
    open: Boolean,
    onToggle: () -> Unit,
    liftStatusOn: Boolean,
) {
    val palette = rememberSportsPalette()
    val reduced = isReducedMotion
    val legs = remember(route) { routeVisibleLegs(route) }
    val countLabel = tr(if (legs.size == 1) "{1} step" else "{1} steps").replace("{1}", legs.size.toString())
    val stateLabel = tr(if (open) "Expanded" else "Collapsed")
    val chevronAngle by
        animateFloatAsState(
            targetValue = if (open) 90f else 0f,
            animationSpec = SantiagoMotion.springTween(220, reduced),
            label = "stepsChevron",
        )

    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp)) {
        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .heightIn(min = 44.dp)
                    .clip(RoundedCornerShape(10.dp))
                    .clickable(role = Role.Button, onClick = onToggle)
                    .semantics { stateDescription = stateLabel }
                    .testTag("sports-steps-toggle")
                    .padding(vertical = 8.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = countLabel,
                fontSize = 14.sp,
                lineHeight = 19.sp,
                fontWeight = FontWeight.SemiBold,
                color = palette.accentInk,
            )
            SportsGlyphIcon(
                path = SportsGlyphs.Right,
                tint = palette.accentInk,
                modifier = Modifier.size(14.dp).rotate(chevronAngle),
                stroke = 2.4f,
                mirrorInRtl = true,
            )
        }
        SantiagoSectionVisibility(visible = open) {
            Column(Modifier.fillMaxWidth().padding(bottom = 6.dp)) {
                for (leg in legs) {
                    StepRow(sport, leg)
                }
                Text(
                    text =
                        tr(
                            if (sport == Sport.SKI)
                                "Times are at your speed on an easy run; harder runs are slower, lifts count a wait."
                            else
                                "Times are at your speed and climbing rate; steeper trails are slower, lifts count 4 minutes to load the bike.",
                        ) + if (liftStatusOn) " " + tr("Closed lifts are left out; waits are estimates.") else "",
                    modifier = Modifier.padding(top = 6.dp, bottom = 2.dp),
                    fontSize = 12.5.sp,
                    lineHeight = 17.sp,
                    color = palette.barSecondary,
                )
            }
        }
    }
}

@Composable
private fun StepRow(sport: Sport, leg: Leg) {
    val palette = rememberSportsPalette()
    val dark = palette.isDark
    val fontScale = LocalDensity.current.fontScale
    val (dotHex, dotStyle) =
        when (leg.kind) {
            LegKind.TRACK -> SportsColors.grade(sport, leg.grade, dark) to dotStyleForTrack(sport, leg.grade)
            LegKind.LIFT -> SportsColors.lift(dark) to SportsDotStyle.LIFT
            LegKind.WALK -> SportsColors.other() to SportsDotStyle.WALK
        }
    val kindName =
        when (leg.kind) {
            LegKind.LIFT -> tr(SportsText.liftKind(leg.what.orEmpty()))
            LegKind.WALK -> tr(if (sport == Sport.BIKE) "Push the bike" else "Walk or sidestep")
            LegKind.TRACK -> tr(SportsText.gradeName(sport, leg.grade))
        }
    val primary = leg.name.ifEmpty { kindName }
    val secondary = if (leg.name.isNotEmpty() && leg.kind != LegKind.WALK) kindName else ""
    val dur = trDuration(leg.s)
    val trailing =
        if (sport == Sport.BIKE && leg.kind == LegKind.TRACK && leg.up >= 10) {
            "↑ ${leg.up.roundToInt()} m · $dur"
        } else {
            dur
        }

    Row(
        modifier = Modifier.fillMaxWidth().padding(vertical = 6.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        SportsDot(dotHex, dotStyle, size = 10)
        Column(Modifier.weight(1f)) {
            Text(
                text = primary,
                fontSize = 14.sp,
                lineHeight = 18.sp,
                fontWeight = FontWeight.Normal,
                color = palette.barText,
                maxLines = if (fontScale >= 1.35f) 2 else 1,
                overflow = TextOverflow.Ellipsis,
            )
            if (secondary.isNotEmpty()) {
                Text(
                    text = secondary,
                    fontSize = 12.sp,
                    lineHeight = 16.sp,
                    color = palette.barSecondary,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
        Text(
            text = trailing,
            fontSize = 13.sp,
            lineHeight = 17.sp,
            color = palette.barSecondary,
            style = LocalTextStyle.current.copy(fontFeatureSettings = "tnum"),
            maxLines = 1,
        )
    }
}

/** Choose a place, a lift or a run by name for the start or the end of a route. */
@Composable
private fun PlacePicker(c: SportsController, side: Side, onDismiss: () -> Unit) {
    val area = c.area ?: return
    val palette = rememberSportsPalette()
    val dark = palette.isDark
    var q by remember { mutableStateOf("") }
    val hits =
        remember(area, q) {
            if (q.isBlank()) {
                (area.spots.indices
                    .filter { area.spots[it].name.isNotEmpty() }
                    .take(30)
                    .map {
                        Hit(Pick(PickType.SPOT, it), area.spots[it].name, SportsText.spotKind(area.spots[it].kind))
                    } +
                    area.lifts.indices
                        .filter { area.lifts[it].name.isNotEmpty() }
                        .take(30)
                        .map {
                            Hit(Pick(PickType.LIFT, it), area.lifts[it].name, SportsText.liftKind(area.lifts[it].kind))
                        })
            } else searchArea(area, q)
        }
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = palette.sheetBg,
        title = {
            Text(
                text = tr(if (side == Side.START) "Start at…" else "End at…"),
                color = palette.barText,
                fontWeight = FontWeight.Bold,
            )
        },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                SearchField(q, { q = it }, tr("Search by name"))
                LazyColumn(Modifier.heightIn(max = 320.dp)) {
                    items(hits, key = { "${it.pick.type}${it.pick.index}" }) { h ->
                        val (hex, style) =
                            when (h.pick.type) {
                                PickType.TRACK ->
                                    area.tracks.getOrNull(h.pick.index)?.let {
                                        SportsColors.grade(area.sport, it.grade, dark) to
                                            dotStyleForTrack(area.sport, it.grade)
                                    } ?: (SportsColors.other() to SportsDotStyle.CIRCLE)
                                PickType.LIFT -> SportsColors.lift(dark) to SportsDotStyle.LIFT
                                PickType.SPOT ->
                                    area.spots.getOrNull(h.pick.index)?.let {
                                        (if (SportsText.isBikeService(it.kind)) "#0f8b8d" else "#FF7241") to
                                            SportsDotStyle.CIRCLE
                                    } ?: ("#FF7241" to SportsDotStyle.CIRCLE)
                            }
                        Column(Modifier.fillMaxWidth()) {
                            Row(
                                modifier =
                                    Modifier.fillMaxWidth()
                                        .defaultMinSize(minHeight = 48.dp)
                                        .clickable(role = Role.Button) {
                                            c.setEndpoint(side, c.endpoint(h.pick, side == Side.START))
                                            onDismiss()
                                        }
                                        .padding(vertical = 8.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                SportsDot(hex, style, size = 10)
                                TwoLines(h.title, tr(h.subtitle), Modifier.weight(1f))
                            }
                            SportsHairline(startIndent = 20.dp)
                        }
                    }
                    if (hits.isEmpty()) item { Empty(tr("Nothing matches.")) }
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text(tr("Close"), color = palette.accentInk, fontWeight = FontWeight.SemiBold)
            }
        },
    )
}
