package app.omniroute.santiago.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.MyLocation
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import app.omniroute.santiago.Panel
import app.omniroute.santiago.Planner
import app.omniroute.santiago.community.GlyphIcon
import app.omniroute.santiago.i18n.languageTagOf
import app.omniroute.santiago.places.localizedPlaceDetail
import app.omniroute.santiago.search.localizedPlaceSubtitle
import app.omniroute.santiago.sharing.shareFrom
import app.omniroute.santiago.sharing.shareTo
import app.omniroute.santiago.storage.SavedPlace
import app.omniroute.santiago.storage.SavedTrip
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale

internal val swissZone: ZoneId = ZoneId.of("Europe/Zurich")
private const val COLLAPSED_SAVED_HISTORY = 6

internal fun formatSwissDate(time: Int, pattern: String, language: String): String =
    Instant.ofEpochSecond(time.toLong())
        .atZone(swissZone)
        .format(DateTimeFormatter.ofPattern(pattern, Locale.forLanguageTag(languageTagOf(language))))

@Composable
internal fun formatted(time: Int, pattern: String): String =
    formatSwissDate(time, pattern, currentTranslationSnapshot().language)

/**
 * Flat saved row matching Settings' `.set-row` styling while keeping trailing actions outside the primary click target.
 */
@Composable
internal fun SavedFlatRow(
    title: String,
    iconPath: String,
    iconColor: Color = santiagoColors.navy,
    detail: String = "",
    onClick: (() -> Unit)? = null,
    end: (@Composable RowScope.() -> Unit)? = null,
    // Visual call to action inside the row's own click target, so it is one control, not two.
    hint: String? = null,
) {
    val colors = santiagoColors
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val bg by
        animateColorAsState(
            targetValue = if (pressed && onClick != null) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, isReducedMotion),
            label = "savedRowBg",
        )
    Row(
        modifier = Modifier.fillMaxWidth().padding(end = if (end != null) 4.dp else 0.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            modifier =
                Modifier.weight(1f)
                    .background(bg)
                    .then(
                        if (onClick != null) {
                            Modifier.clickable(
                                role = Role.Button,
                                interactionSource = interaction,
                                indication = null,
                                onClick = onClick,
                            )
                        } else {
                            Modifier
                        },
                    )
                    .heightIn(min = 60.dp)
                    .padding(
                        start = 16.dp,
                        end = if (end != null) 4.dp else 16.dp,
                        top = 10.dp,
                        bottom = 10.dp,
                    ),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            WebGlyph(iconPath, iconColor)
            Column(Modifier.weight(1f)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.bodyLarge,
                    fontSize = 17.sp,
                    lineHeight = 21.sp,
                    fontWeight = FontWeight.Normal,
                    color = colors.barText,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                if (detail.isNotBlank()) {
                    Muted(detail, Modifier.padding(top = 2.dp), lines = 2)
                }
            }
            if (hint != null && end == null) {
                Text(
                    text = hint,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.accentInk,
                    maxLines = 1,
                )
            } else if (end == null && onClick != null) {
                Icon(
                    imageVector = Icons.AutoMirrored.Rounded.KeyboardArrowRight,
                    contentDescription = null,
                    tint = colors.barSecondary.copy(alpha = 0.7f),
                    modifier = Modifier.size(18.dp),
                )
            }
        }
        if (end != null) {
            Row(verticalAlignment = Alignment.CenterVertically, content = end)
        }
    }
}

@Composable
internal fun TripEntry(trip: SavedTrip, open: () -> Unit, remove: (() -> Unit)? = null) {
    val label = shareFrom(trip.share).displayName() + " → " + shareTo(trip.share).displayName()
    SavedFlatRow(
        title = label,
        iconPath = WebIcons.Bookmark,
        iconColor = santiagoColors.navy,
        detail = formatted(trip.dep, "EEE d MMM · HH:mm") + " – " + formatted(trip.arr, "HH:mm"),
        onClick = open,
        end =
            if (remove != null) {
                { ActionIcon(Icons.Rounded.DeleteOutline, "Remove from saved journeys", action = remove) }
            } else {
                null
            },
    )
}

@Composable
private fun SectionCount(count: Int) {
    if (count <= 0) return
    val colors = santiagoColors
    Surface(
        shape = RoundedCornerShape(999.dp),
        color = colors.settingsFill,
    ) {
        Text(
            text = count.toString(),
            modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp),
            style = MaterialTheme.typography.labelSmall,
            fontWeight = FontWeight.SemiBold,
            color = colors.barSecondary,
        )
    }
}

@Composable
private fun SavedDialogActionRow(
    label: String,
    color: Color,
    onClick: () -> Unit,
) {
    Box(
        modifier =
            Modifier.fillMaxWidth()
                .heightIn(min = 48.dp)
                .clip(RoundedCornerShape(10.dp))
                .clickable(role = Role.Button, onClick = onClick)
                .padding(horizontal = 8.dp, vertical = 10.dp),
        contentAlignment = Alignment.CenterStart,
    ) {
        Text(
            text = label,
            style = MaterialTheme.typography.bodyLarge,
            fontWeight = FontWeight.Medium,
            color = color,
        )
    }
}

@Composable
internal fun SavedScreen(model: Planner, modifier: Modifier = Modifier) {
    val library = model.library
    val colors = santiagoColors
    val reduced = isReducedMotion
    val hPad = settingsHorizontalPadding()
    val language = currentTranslationSnapshot().language
    val compactOrLargeText = LocalConfiguration.current.screenWidthDp < 350 || LocalDensity.current.fontScale >= 1.35f

    var edit by remember { mutableStateOf<SavedPlace?>(null) }
    var removePlace by remember { mutableStateOf<SavedPlace?>(null) }
    var removeTrip by remember { mutableStateOf<SavedTrip?>(null) }
    var confirmClearHistory by remember { mutableStateOf(false) }
    var allHistory by remember { mutableStateOf(false) }

    HistoryUndoExpiry(library)
    val visibleRecents = library.recents
    val shownRecents =
        remember(visibleRecents, allHistory) {
            if (allHistory || visibleRecents.size <= COLLAPSED_SAVED_HISTORY) visibleRecents
            else visibleRecents.take(COLLAPSED_SAVED_HISTORY)
        }

    val origin = model.stack.filterIsInstance<Panel.Search>().lastOrNull()?.start == true
    val favs = remember(library.places) { library.places.filter { it.role == "fav" } }
    val bottomPad by
        animateDpAsState(
            targetValue = if (library.removedRecent != null) 92.dp else 28.dp,
            animationSpec = SantiagoMotion.springTween(220, reduced),
            label = "savedBottomPad",
        )

    LaunchedEffect(Unit) { library.refreshTrips() }

    Box(
        modifier = modifier.fillMaxSize().background(colors.settingsBg).navigationBarsPadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier.widthIn(max = 632.dp).fillMaxSize(),
        ) {
            SantiagoPageHeader(
                title = tr("Saved"),
                onBack = { model.back() },
            )
            LazyColumn(
                modifier = Modifier.weight(1f),
                contentPadding = PaddingValues(top = 4.dp, bottom = bottomPad),
            ) {
                if (origin) {
                    item(key = "origin-context") {
                        Surface(
                            modifier = Modifier.fillMaxWidth().padding(horizontal = hPad).padding(bottom = 6.dp),
                            shape = RoundedCornerShape(14.dp),
                            color = colors.settingsCard,
                        ) {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.MyLocation,
                                    contentDescription = null,
                                    tint = colors.accentInk,
                                    modifier = Modifier.size(18.dp),
                                )
                                Text(
                                    text = tr("Starting point"),
                                    style = MaterialTheme.typography.bodyMedium,
                                    fontWeight = FontWeight.SemiBold,
                                    color = colors.accentInk,
                                )
                            }
                        }
                    }
                }

                item(key = "places-head") {
                    Section("Saved places", actions = { SectionCount(library.places.size) })
                }
                item(key = "places-group") {
                    Group {
                        for ((index, role) in listOf("home", "work").withIndex()) {
                            if (index > 0) GroupDivider()
                            val place = library.places.firstOrNull { it.role == role }
                            val home = role == "home"
                            val detail =
                                when {
                                    place == null -> tr("Not set")
                                    place.name.isNotBlank() && place.name != place.place.name ->
                                        "${place.label} · ${place.place.name}"
                                    else -> place.label
                                }
                            SavedFlatRow(
                                title = tr(if (home) "Home" else "Work"),
                                iconPath = if (home) WebIcons.Home else WebIcons.Work,
                                iconColor = colors.navy,
                                detail = detail,
                                onClick = {
                                    if (place == null) model.search(false, role = role)
                                    else model.choose(place.place, origin)
                                },
                                end =
                                    if (place != null) {
                                        { ActionIcon(Icons.Rounded.Edit, "Edit") { edit = place } }
                                    } else {
                                        null
                                    },
                                hint = if (place == null && !compactOrLargeText) tr("Set") else null,
                            )
                        }
                        for (record in favs) {
                            GroupDivider()
                            val detail =
                                record.place.name.takeIf { record.name.isNotBlank() && it != record.label }
                                    ?: localizedPlaceDetail(record.place.detail, language)
                            SavedFlatRow(
                                title = record.label,
                                iconPath = WebIcons.Star,
                                iconColor = colors.sun,
                                detail = detail,
                                onClick = { model.choose(record.place, origin) },
                                end = {
                                    ActionIcon(Icons.Rounded.Edit, "Edit") { edit = record }
                                },
                            )
                        }
                        GroupDivider()
                        SavedFlatRow(
                            title = tr("Add a place"),
                            iconPath = WebIcons.Add,
                            iconColor = colors.navy,
                            onClick = { model.search(false, role = "fav") },
                        )
                    }
                    GroupFootnote(
                        tr(
                            "Home, Work and the places you star. Kept on this device; clearing the search history keeps them.",
                        ),
                    )
                }

                item(key = "trips-head") {
                    Section("Saved journeys", actions = { SectionCount(library.trips.size) })
                }
                if (library.trips.isEmpty()) {
                    item(key = "trips-empty") {
                        Group {
                            Row(
                                modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 14.dp),
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(14.dp),
                            ) {
                                Box(
                                    modifier =
                                        Modifier.size(32.dp).background(colors.settingsFill, RoundedCornerShape(9.dp)),
                                    contentAlignment = Alignment.Center,
                                ) {
                                    GlyphIcon(
                                        path = WebIcons.Bookmark,
                                        tint = colors.barSecondary,
                                        modifier = Modifier.size(18.dp),
                                        stroke = 2.0f,
                                    )
                                }
                                Text(
                                    text = tr("Save a journey to find it here until two hours after arrival."),
                                    modifier = Modifier.weight(1f),
                                    style = MaterialTheme.typography.bodySmall,
                                    color = colors.barSecondary,
                                )
                            }
                        }
                    }
                } else {
                    item(key = "trips-group") {
                        Group {
                            library.trips.forEachIndexed { index, trip ->
                                if (index > 0) GroupDivider()
                                TripEntry(
                                    trip = trip,
                                    open = { model.openShared(trip.share) },
                                    remove = { removeTrip = trip },
                                )
                            }
                        }
                    }
                }

                if (model.settings.prefs.searchHistory && visibleRecents.isNotEmpty()) {
                    item(key = "history-section") {
                        Column {
                            Section("Search history", actions = { SectionCount(visibleRecents.size) })
                            Group {
                                shownRecents.forEachIndexed { index, entry ->
                                    if (index > 0) GroupDivider()
                                    val from = entry.origin
                                    val to = entry.destination
                                    val title =
                                        when {
                                            from != null && to != null -> "${from.displayName()} → ${to.displayName()}"
                                            to != null -> to.displayName()
                                            else -> tr(entry.label)
                                        }
                                    val detail =
                                        when {
                                            from != null -> tr("Trip")
                                            to != null -> localizedPlaceSubtitle(to, to.displayName(), language)
                                            else -> tr("Category")
                                        }
                                    SavedFlatRow(
                                        title = title.ifBlank { tr(entry.label) },
                                        iconPath = WebIcons.History,
                                        iconColor = colors.navy,
                                        detail = detail,
                                        onClick = { model.startFromHistory(entry) },
                                        end = {
                                            ActionIcon(Icons.Rounded.Close, "Remove from history") {
                                                library.forget(entry.id)
                                            }
                                        },
                                    )
                                }
                                if (visibleRecents.size > COLLAPSED_SAVED_HISTORY) {
                                    GroupDivider(insetWithIcon = false)
                                    val toggle = tr(if (allHistory) "Show fewer" else "Show all")
                                    val historyTitle = tr("Search history")
                                    GroupActionButton(
                                        label = toggle,
                                        onClick = { allHistory = !allHistory },
                                        modifier = Modifier.semantics { contentDescription = "$historyTitle, $toggle" },
                                        destructive = false,
                                    )
                                }
                                GroupDivider(insetWithIcon = false)
                                GroupActionButton(
                                    label = tr("Clear search history"),
                                    onClick = { confirmClearHistory = true },
                                    destructive = true,
                                )
                            }
                        }
                    }
                }
            }
        }

        HistoryUndoBar(
            pending = library.removedRecent?.entry,
            onUndo = { library.undoForget() },
            onDismiss = { library.dismissForget() },
            modifier =
                Modifier.align(Alignment.BottomCenter)
                    .widthIn(max = 632.dp)
                    .padding(horizontal = hPad, vertical = 12.dp),
            containerColor = colors.settingsCard,
            textColor = colors.barText,
            secondaryColor = colors.barSecondary,
            accentColor = colors.accentInk,
            borderColor = colors.hair,
            reducedMotion = reduced,
        )
    }

    edit?.let { record ->
        var title by remember(record) { mutableStateOf(record.name) }
        val saveAndClose = {
            library.rename(record.id, title)
            edit = null
        }
        AlertDialog(
            onDismissRequest = { edit = null },
            title = { Text(record.place.name) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    OutlinedTextField(
                        value = title,
                        onValueChange = { title = it.take(60) },
                        label = { Text(tr("Name")) },
                        placeholder = { Text(record.place.name) },
                        singleLine = true,
                        shape = RoundedCornerShape(12.dp),
                        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
                        keyboardActions = KeyboardActions(onDone = { saveAndClose() }),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    Spacer(Modifier.height(8.dp))
                    HorizontalDivider(color = colors.hair, thickness = 0.5.dp)
                    Spacer(Modifier.height(4.dp))
                    SavedDialogActionRow(
                        label = tr("Show on map"),
                        color = colors.accentInk,
                        onClick = {
                            edit = null
                            model.show(record.place)
                        },
                    )
                    if (record.role != "fav") {
                        SavedDialogActionRow(
                            label = tr("Change address"),
                            color = colors.accentInk,
                            onClick = {
                                edit = null
                                model.search(false, role = record.role)
                            },
                        )
                    }
                    SavedDialogActionRow(
                        label = tr("Remove"),
                        color = colors.alert,
                        onClick = {
                            edit = null
                            removePlace = record
                        },
                    )
                }
            },
            confirmButton = {
                TextButton(onClick = saveAndClose) {
                    Text(
                        tr("Save"),
                        color = colors.accentInk,
                        fontWeight = FontWeight.Bold,
                    )
                }
            },
            dismissButton = {
                TextButton({ edit = null }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }

    removePlace?.let { record ->
        AlertDialog(
            onDismissRequest = { removePlace = null },
            title = { Text(record.label) },
            text = { Text(tr("Remove this saved place?")) },
            confirmButton = {
                TextButton(
                    onClick = {
                        library.removePlace(record.id)
                        removePlace = null
                    },
                ) {
                    Text(tr("Remove"), color = colors.alert, fontWeight = FontWeight.SemiBold)
                }
            },
            dismissButton = {
                TextButton(onClick = { removePlace = null }) {
                    Text(tr("Cancel"), color = colors.accentInk)
                }
            },
        )
    }

    removeTrip?.let { trip ->
        RemoveJourneyDialog(
            routeLabel = shareFrom(trip.share).displayName() + " → " + shareTo(trip.share).displayName(),
            onConfirm = {
                library.removeTrip(trip.id)
                removeTrip = null
            },
            onDismiss = { removeTrip = null },
            accentColor = colors.accentInk,
            alertColor = colors.alert,
        )
    }

    if (confirmClearHistory) {
        ClearHistoryDialog(
            onConfirm = {
                library.clear()
                confirmClearHistory = false
            },
            onDismiss = { confirmClearHistory = false },
            accentColor = colors.accentInk,
            alertColor = colors.alert,
        )
    }
}
