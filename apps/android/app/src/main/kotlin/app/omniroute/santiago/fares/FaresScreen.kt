package app.omniroute.santiago.fares

import androidx.activity.compose.BackHandler
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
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
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.DeleteOutline
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CheckboxDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.lerp
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.ActionIcon
import app.omniroute.santiago.ui.SantiagoColors
import app.omniroute.santiago.ui.SantiagoMotion
import app.omniroute.santiago.ui.SantiagoPageHeader
import app.omniroute.santiago.ui.SantiagoSectionVisibility
import app.omniroute.santiago.ui.WebGlyph
import app.omniroute.santiago.ui.WebIcons
import app.omniroute.santiago.ui.WebSettingsToggle
import app.omniroute.santiago.ui.isReducedMotion
import app.omniroute.santiago.ui.santiagoColors
import app.omniroute.santiago.ui.settingsHorizontalPadding
import app.omniroute.santiago.ui.tr
import kante.v1.Journey
import kante.v1.Place
import kotlinx.coroutines.launch

@Composable
private fun farePhrase(pattern: String, vararg args: Any): String {
    var text = tr(pattern)
    args.forEachIndexed { index, arg ->
        text = text.replace("{${index + 1}}", arg.toString())
    }
    return text
}

@Composable
private fun localizedOfferLabel(offer: FareOffer): String =
    when (offer.id) {
        FareOfferId.BUY_HALF_FARE -> tr("Half Fare Travelcard + tickets")
        FareOfferId.ONE_MONTH_GA -> farePhrase("{1}-month GA Travelcard", 1)
        FareOfferId.ANNUAL_GA -> {
            val base = if (offer.url == SbbOffers.SENIOR_GA) tr("GA Travelcard for Seniors") else tr("GA Travelcard")
            farePhrase("{1}, annual payment", base)
        }
        FareOfferId.MONTHLY_GA -> {
            val base = if (offer.url == SbbOffers.SENIOR_GA) tr("GA Travelcard for Seniors") else tr("GA Travelcard")
            farePhrase("{1}, monthly payment", base)
        }
        FareOfferId.TICKETS -> tr(offer.label)
    }

/** Stacks two-column inputs on narrow phones and large accessibility text scales (mirrors `.fare-fields` auto-fit). */
internal fun shouldStackFareFields(screenWidthDp: Int, fontScale: Float): Boolean =
    screenWidthDp < 360 || fontScale >= 1.35f

/** Direction arrow for station pairs, flipped for RTL layouts so reading order stays start-to-end. */
internal fun routeDirectionArrow(isRtl: Boolean): String = if (isRtl) "←" else "→"

/** Web `color-mix(in srgb, var(--accent-ink) 9%, var(--sheet-bg))` highlight tint for the top recommendation card. */
internal fun fareHighlightSurfaceColor(colors: SantiagoColors): Color =
    lerp(colors.settingsCard, colors.accentInk, if (colors.isDark) 0.14f else 0.09f)

internal fun fareHighlightBorderColor(colors: SantiagoColors): Color =
    colors.accentInk.copy(alpha = if (colors.isDark) 0.34f else 0.22f)

@Composable
private fun isStackedFareLayout(): Boolean =
    shouldStackFareFields(LocalConfiguration.current.screenWidthDp, LocalDensity.current.fontScale)

@Composable
private fun currentRouteArrow(): String = routeDirectionArrow(LocalLayoutDirection.current == LayoutDirection.Rtl)

@Composable
private fun FareFieldPair(
    first: @Composable (Modifier) -> Unit,
    second: @Composable (Modifier) -> Unit,
    spacing: Dp = 10.dp,
) {
    if (isStackedFareLayout()) {
        Column(
            modifier = Modifier.fillMaxWidth(),
            verticalArrangement = Arrangement.spacedBy(spacing),
        ) {
            first(Modifier.fillMaxWidth())
            second(Modifier.fillMaxWidth())
        }
    } else {
        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(spacing),
        ) {
            first(Modifier.weight(1f))
            second(Modifier.weight(1f))
        }
    }
}

@Composable
private fun fareTextFieldColors(
    colors: SantiagoColors,
    emphasized: Boolean = false,
) =
    OutlinedTextFieldDefaults.colors(
        focusedContainerColor = colors.settingsCard,
        unfocusedContainerColor =
            if (emphasized) lerp(colors.settingsCard, colors.accentInk, if (colors.isDark) 0.10f else 0.05f)
            else colors.settingsCard,
        errorContainerColor = colors.settingsCard,
        focusedBorderColor = colors.accentInk,
        unfocusedBorderColor = if (emphasized) colors.accentInk.copy(alpha = 0.45f) else colors.hair,
        errorBorderColor = colors.alert,
        focusedLabelColor = colors.accentInk,
        unfocusedLabelColor = if (emphasized) colors.accentInk else colors.barSecondary,
        errorLabelColor = colors.alert,
        focusedTextColor = colors.barText,
        unfocusedTextColor = colors.barText,
        errorTextColor = colors.barText,
        cursorColor = colors.accentInk,
    )

@Composable
private fun FarePillBadge(
    text: String,
    accent: Boolean = true,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val bg = if (accent) colors.accentInk.copy(alpha = if (colors.isDark) 0.20f else 0.11f) else colors.settingsFill
    val fg = if (accent) colors.accentInk else colors.barSecondary
    Surface(
        color = bg,
        shape = RoundedCornerShape(999.dp),
        modifier = modifier,
    ) {
        Text(
            text = text,
            style = MaterialTheme.typography.labelMedium.copy(fontFeatureSettings = "tnum"),
            fontWeight = FontWeight.SemiBold,
            color = fg,
            modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
        )
    }
}

@Composable
private fun FareChoiceChip(
    label: String,
    selected: Boolean,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val bg by
        animateColorAsState(
            targetValue = if (selected) colors.userBlue else colors.settingsFill,
            animationSpec = SantiagoMotion.easeTween(160, reduced),
            label = "fareChoiceBg",
        )
    val fg by
        animateColorAsState(
            targetValue = if (selected) Color.White else colors.barText,
            animationSpec = SantiagoMotion.easeTween(160, reduced),
            label = "fareChoiceFg",
        )
    Row(
        modifier =
            modifier
                .heightIn(min = 44.dp)
                .clip(RoundedCornerShape(10.dp))
                .background(bg)
                .clickable(role = Role.RadioButton, onClick = onClick)
                .semantics { this.selected = selected }
                .padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        if (selected) {
            Icon(
                imageVector = Icons.Rounded.Check,
                contentDescription = null,
                tint = fg,
                modifier = Modifier.size(16.dp),
            )
        }
        Text(
            text = label,
            style = MaterialTheme.typography.bodyMedium,
            fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
            color = fg,
        )
    }
}

/**
 * Native fare optimizer and optional local trip history screen, mirroring `apps/web/src/extensions/fares/`,
 * `apps/web/src/pricing-history.ts`, and `apps/web/src/app/journey-actions.ts`.
 */
@Composable
fun FaresScreen(
    journey: Journey?,
    from: Place?,
    to: Place?,
    enabled: Boolean,
    onEnable: (Boolean) -> Unit,
    onBack: () -> Unit,
    onWeb: () -> Unit,
    modifier: Modifier = Modifier,
) {
    BackHandler(onBack = onBack)

    val context = LocalContext.current
    val uriHandler = LocalUriHandler.current
    val store = remember(context) { FareHistoryStore.from(context) }
    val lookup = remember { PublicFareLookup() }
    val revision by FareHistoryRevision.updates.collectAsState()

    val trips = remember(store, revision) { store.list() }
    val profile = remember(store, revision) { store.profile() }
    val recommendation = remember(trips, profile) { recommendFromHistory(trips, profile) }
    val extractedJourney =
        remember(journey, from, to) {
            journey?.let { extractJourneyTrip(it, from, to) }
        }
    val stationFrom = remember(journey, from) { if (journey == null) safeStationNameFromPlace(from) else null }
    val stationTo = remember(journey, to) { if (journey == null) safeStationNameFromPlace(to) else null }
    val hasSelectedStations =
        journey == null &&
            stationFrom != null &&
            stationTo != null &&
            normalizeRouteKey(stationFrom) != normalizeRouteKey(stationTo)
    val hasContextCard = journey != null || hasSelectedStations

    var profileExpanded by rememberSaveable { mutableStateOf(false) }
    var tripsExpanded by rememberSaveable { mutableStateOf(false) }
    var alternativesExpanded by rememberSaveable { mutableStateOf(false) }
    var statusBanner by rememberSaveable { mutableStateOf("") }

    val listState = rememberLazyListState()
    val scope = rememberCoroutineScope()
    val colors = santiagoColors
    val reduced = isReducedMotion
    val hPad = settingsHorizontalPadding()

    val profileItemIndex = if (hasContextCard) 3 else 2
    val tripHistoryItemIndex = profileItemIndex + 1

    fun scrollToSection(index: Int) {
        scope.launch {
            if (reduced) listState.scrollToItem(index) else listState.animateScrollToItem(index)
        }
    }

    fun openExternalUrl(url: String) {
        runCatching { uriHandler.openUri(url) }
    }

    Box(
        modifier = modifier.fillMaxSize().background(colors.settingsBg).safeDrawingPadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier.widthIn(max = 600.dp).fillMaxSize().imePadding(),
        ) {
            SantiagoPageHeader(
                title = tr("Fare suggestions"),
                onBack = onBack,
                backLabel = "Close fare suggestions",
            ) {
                ActionIcon(
                    icon = Icons.Rounded.Language,
                    label = "Open in web view",
                    action = onWeb,
                )
            }

            LazyColumn(
                state = listState,
                modifier = Modifier.weight(1f).fillMaxWidth().testTag("fares-list"),
                contentPadding = PaddingValues(start = hPad, end = hPad, top = 4.dp, bottom = 20.dp),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                item(key = "tracking_toggle") {
                    TripHistoryToggleCard(
                        enabled = enabled,
                        tripCount = trips.size,
                        onEnable = onEnable,
                    )
                }

                if (journey != null) {
                    item(key = "current_journey") {
                        if (extractedJourney != null) {
                            val savedForJourney =
                                remember(trips, extractedJourney.id) {
                                    trips.firstOrNull { it.id == extractedJourney.id }
                                }
                            val previousRouteFare =
                                remember(store, revision, extractedJourney.from, extractedJourney.to) {
                                    store.routeFare(extractedJourney.from, extractedJourney.to)
                                }
                            CurrentJourneyFareCard(
                                extracted = extractedJourney,
                                savedTrip = savedForJourney,
                                previousRouteFare = previousRouteFare,
                                hasHalfFare = profile.hasHalfFare == true,
                                enabled = enabled,
                                onEnable = onEnable,
                                lookup = lookup,
                                onOpenUrl = ::openExternalUrl,
                                onSaveTrip = { full, half ->
                                    val outcome =
                                        store.confirmTrip(
                                            extracted = extractedJourney,
                                            fare = full,
                                            halfFare = half,
                                            preserveExistingFaresWhenBlank = false,
                                        )
                                    statusBanner =
                                        when (outcome) {
                                            ConfirmOutcome.SAVED -> "Trip saved to your trip history"
                                            ConfirmOutcome.UPDATED -> "Saved fares updated"
                                            ConfirmOutcome.DUPLICATE -> "Trip already saved"
                                            ConfirmOutcome.UNAVAILABLE -> "Could not save fares."
                                        }
                                },
                            )
                        } else {
                            WalkOnlyJourneyNotice()
                        }
                    }
                } else if (hasSelectedStations) {
                    item(key = "selected_route_context") {
                        val routeSaved =
                            remember(store, revision, stationFrom, stationTo) {
                                store.routeFare(stationFrom!!, stationTo!!)
                            }
                        SelectedStationsCard(
                            fromStation = stationFrom!!,
                            toStation = stationTo!!,
                            savedFare = routeSaved,
                            hasHalfFare = profile.hasHalfFare == true,
                            onAddManual = {
                                tripsExpanded = true
                                scrollToSection(tripHistoryItemIndex)
                            },
                        )
                    }
                }

                item(key = "recommendations") {
                    RecommendationsSection(
                        recommendation = recommendation,
                        trips = trips,
                        profile = profile,
                        alternativesExpanded = alternativesExpanded,
                        onToggleAlternatives = { alternativesExpanded = !alternativesExpanded },
                        onOpenUrl = ::openExternalUrl,
                        onEditTripFares = {
                            tripsExpanded = true
                            scrollToSection(tripHistoryItemIndex)
                        },
                        onEditProfile = {
                            profileExpanded = true
                            scrollToSection(profileItemIndex)
                        },
                    )
                }

                item(key = "travel_profile") {
                    val rateBadge = tr(if (profile.hasHalfFare == true) "Half Fare" else "Full fare")
                    SectionDisclosureCard(
                        title = tr("Travel profile"),
                        badge = rateBadge,
                        badgeAccent = true,
                        expanded = profileExpanded,
                        onToggle = { profileExpanded = !profileExpanded },
                    ) {
                        TravelProfileForm(
                            profile = profile,
                            onSave = { updated ->
                                val saved = store.saveProfile(updated)
                                statusBanner =
                                    if (saved) "Travel profile saved." else "Could not save your travel profile."
                            },
                            onValidationError = { msg -> statusBanner = msg },
                        )
                    }
                }

                item(key = "trip_history_header") {
                    SectionDisclosureCard(
                        title = tr("Trip history"),
                        badge = trips.size.toString(),
                        badgeAccent = trips.isNotEmpty(),
                        expanded = tripsExpanded,
                        onToggle = { tripsExpanded = !tripsExpanded },
                    ) {
                        TripHistoryHeaderContent(
                            tripsEmpty = trips.isEmpty(),
                            enabled = enabled,
                            prefillFrom = if (journey == null) safeStationNameFromPlace(from).orEmpty() else "",
                            prefillTo = if (journey == null) safeStationNameFromPlace(to).orEmpty() else "",
                            onAddManualTrip = { mFrom, mTo, mDate, mFull, mHalf ->
                                val outcome =
                                    store.addManualTrip(
                                        from = mFrom,
                                        to = mTo,
                                        date = mDate,
                                        fare = mFull,
                                        halfFare = mHalf,
                                    )
                                statusBanner =
                                    when (outcome) {
                                        ConfirmOutcome.SAVED -> "Trip saved to your trip history"
                                        ConfirmOutcome.DUPLICATE -> "Trip already saved"
                                        ConfirmOutcome.UPDATED -> "Saved fares updated"
                                        ConfirmOutcome.UNAVAILABLE -> "Could not save fares."
                                    }
                                outcome == ConfirmOutcome.SAVED || outcome == ConfirmOutcome.UPDATED
                            },
                            onValidationError = { msg -> statusBanner = msg },
                        )
                    }
                }

                if (tripsExpanded && trips.isNotEmpty()) {
                    items(items = trips, key = { it.id }) { trip ->
                        val itemMod =
                            if (reduced) {
                                Modifier
                            } else {
                                Modifier.animateItem(
                                    fadeInSpec = tween(180),
                                    fadeOutSpec = tween(140),
                                    placementSpec = SantiagoMotion.springTween<IntOffset>(260, false),
                                )
                            }
                        SavedTripItemCard(
                            trip = trip,
                            hasHalfFare = profile.hasHalfFare == true,
                            lookup = lookup,
                            onSaveFares = { full, half ->
                                val ok = store.updateFares(trip.id, full, half)
                                statusBanner = if (ok) "Fares saved." else "Could not save fares."
                            },
                            onRemove = {
                                val ok = store.remove(trip.id)
                                statusBanner = if (ok) "Trip removed." else "Could not remove this trip."
                            },
                            onValidationError = { msg -> statusBanner = msg },
                            modifier = itemMod,
                        )
                    }

                    item(key = "clear_trip_history") {
                        ClearTripHistoryCard(
                            onClearAll = {
                                val ok = store.clear()
                                statusBanner = if (ok) "Trip history cleared." else "Could not clear trip history."
                            },
                        )
                    }
                }
            }

            StickyFareStatusBar(
                message = statusBanner,
                horizontalPadding = hPad,
                onDismiss = { statusBanner = "" },
            )
        }
    }
}

@Composable
private fun StickyFareStatusBar(
    message: String,
    horizontalPadding: Dp,
    onDismiss: () -> Unit,
) {
    val colors = santiagoColors
    var displayed by remember { mutableStateOf(message) }
    if (message.isNotBlank()) displayed = message
    val tone = fareStatusTone(displayed)
    val bg =
        when (tone) {
            FareStatusTone.ERROR -> lerp(colors.settingsCard, colors.alert, if (colors.isDark) 0.22f else 0.11f)
            FareStatusTone.POSITIVE -> lerp(colors.settingsCard, colors.accentInk, if (colors.isDark) 0.22f else 0.10f)
            FareStatusTone.NEUTRAL -> colors.settingsCard
        }
    val border =
        when (tone) {
            FareStatusTone.ERROR -> colors.alert.copy(alpha = 0.40f)
            FareStatusTone.POSITIVE -> colors.accentInk.copy(alpha = 0.30f)
            FareStatusTone.NEUTRAL -> colors.hair
        }
    val textColor =
        when (tone) {
            FareStatusTone.ERROR -> colors.alert
            FareStatusTone.POSITIVE -> colors.accentInk
            FareStatusTone.NEUTRAL -> colors.barText
        }

    SantiagoSectionVisibility(visible = message.isNotBlank()) {
        Surface(
            color = bg,
            border = BorderStroke(1.dp, border),
            shape = RoundedCornerShape(14.dp),
            modifier =
                Modifier.fillMaxWidth().padding(horizontal = horizontalPadding, vertical = 8.dp).semantics {
                    liveRegion = LiveRegionMode.Polite
                },
        ) {
            Row(
                modifier = Modifier.fillMaxWidth().padding(start = 14.dp, end = 4.dp, top = 4.dp, bottom = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = tr(displayed),
                    style = MaterialTheme.typography.bodySmall,
                    fontWeight = FontWeight.SemiBold,
                    color = textColor,
                    modifier = Modifier.weight(1f).padding(vertical = 6.dp),
                )
                IconButton(onClick = onDismiss) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = tr("Close"),
                        tint = textColor,
                        modifier = Modifier.size(18.dp),
                    )
                }
            }
        }
    }
}

@Composable
private fun TripHistoryToggleCard(
    enabled: Boolean,
    tripCount: Int,
    onEnable: (Boolean) -> Unit,
) {
    val colors = santiagoColors
    Surface(
        color = colors.settingsCard,
        border = BorderStroke(1.dp, colors.hair),
        shape = RoundedCornerShape(18.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column {
            WebSettingsToggle(
                title = "Trip history",
                checked = enabled,
                iconPath = WebIcons.TripTicket,
                iconColor = colors.navy,
                detail = "Save rides you confirm on this device for fare suggestions.",
                onCheckedChange = onEnable,
            )
            HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
            val subNote =
                if (tripCount > 0) {
                    "$tripCount · " + tr("See how your saved trips compare")
                } else {
                    tr("Which travelcard or saver ticket would pay off for you.")
                }
            Text(
                text = subNote,
                style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                color = colors.barSecondary,
                modifier = Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
            )
        }
    }
}

@Composable
private fun WalkOnlyJourneyNotice() {
    val colors = santiagoColors
    Surface(
        color = colors.settingsCard,
        border = BorderStroke(1.dp, colors.hair),
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(14.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            WebGlyph(WebIcons.Walk, colors.settingsFill)
            Text(
                text = tr("On foot"),
                style = MaterialTheme.typography.bodyMedium,
                fontWeight = FontWeight.Medium,
                color = colors.barSecondary,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SelectedStationsCard(
    fromStation: String,
    toStation: String,
    savedFare: RouteSavedFare?,
    hasHalfFare: Boolean,
    onAddManual: () -> Unit,
) {
    val colors = santiagoColors
    val arrow = currentRouteArrow()
    val displayAmount = if (hasHalfFare) savedFare?.halfFare else savedFare?.fare
    Surface(
        color = colors.settingsCard,
        border = BorderStroke(1.dp, colors.hair),
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                WebGlyph(WebIcons.TripTicket, colors.navy)
                Text(
                    text = "$fromStation $arrow $toStation",
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.Bold,
                    color = colors.barText,
                    modifier = Modifier.weight(1f),
                )
            }
            if (isValidFare(displayAmount) && savedFare != null) {
                val rate = tr(if (hasHalfFare) "Half Fare" else "Full fare")
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = formatCompactChf(displayAmount!!),
                        style = MaterialTheme.typography.titleMedium.copy(fontFeatureSettings = "tnum"),
                        fontWeight = FontWeight.Bold,
                        color = colors.barText,
                        maxLines = 1,
                    )
                    FarePillBadge("$rate · ${tr("Saved price")}")
                }
                Text(
                    text = farePhrase("Saved on {1}. Enter the price for this trip.", savedFare.date),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                )
            } else {
                Text(
                    text = tr("Enter the price you paid, if known."),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                )
            }
            OutlinedButton(
                onClick = onAddManual,
                shape = RoundedCornerShape(12.dp),
                border = BorderStroke(1.dp, colors.hair),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.accentInk),
                modifier = Modifier.heightIn(min = 44.dp),
            ) {
                Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr("Trip fares"), fontWeight = FontWeight.SemiBold)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun CurrentJourneyFareCard(
    extracted: ExtractedJourneyTrip,
    savedTrip: SavedPricingTrip?,
    previousRouteFare: RouteSavedFare?,
    hasHalfFare: Boolean,
    enabled: Boolean,
    onEnable: (Boolean) -> Unit,
    lookup: PublicFareLookup,
    onOpenUrl: (String) -> Unit,
    onSaveTrip: (Double?, Double?) -> Unit,
) {
    val colors = santiagoColors
    val arrow = currentRouteArrow()
    val scope = rememberCoroutineScope()

    var quotedFare by remember(extracted.id) { mutableStateOf<TicketFare?>(null) }
    var isLookingUp by remember(extracted.id) { mutableStateOf(false) }
    var lookupFeedback by remember(extracted.id) { mutableStateOf<String?>(null) }

    var fullText by
        remember(extracted.id, savedTrip?.fare) {
            mutableStateOf(formatEditableFare(savedTrip?.fare))
        }
    var halfText by
        remember(extracted.id, savedTrip?.halfFare) {
            mutableStateOf(formatEditableFare(savedTrip?.halfFare))
        }
    var fullEdited by remember(extracted.id) { mutableStateOf(false) }
    var halfEdited by remember(extracted.id) { mutableStateOf(false) }
    var inputError by remember(extracted.id) { mutableStateOf<String?>(null) }

    val rateLabel = tr(if (hasHalfFare) "Half Fare" else "Full fare")
    val liveAmount = if (hasHalfFare) quotedFare?.halfFare else quotedFare?.fare
    val savedAmount = if (hasHalfFare) savedTrip?.halfFare else savedTrip?.fare
    val previousAmount = if (hasHalfFare) previousRouteFare?.halfFare else previousRouteFare?.fare

    val displayAmount =
        when {
            isValidFare(savedAmount) -> savedAmount
            isValidFare(liveAmount) -> liveAmount
            isValidFare(previousAmount) -> previousAmount
            else -> null
        }
    val displayCaption =
        when {
            isValidFare(savedAmount) -> tr("Saved price")
            isValidFare(liveAmount) -> tr("2nd class")
            isValidFare(previousAmount) -> tr("Saved price")
            else -> null
        }

    Surface(
        color = colors.settingsCard,
        border = BorderStroke(1.dp, colors.hair),
        shape = RoundedCornerShape(18.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                WebGlyph(WebIcons.TripTicket, colors.navy)
                Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(6.dp),
                    ) {
                        Text(
                            text = "${extracted.from} $arrow ${extracted.to}",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.Bold,
                            color = colors.barText,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        if (savedTrip != null) {
                            Box(
                                modifier =
                                    Modifier.size(20.dp)
                                        .clip(CircleShape)
                                        .background(colors.accentInk.copy(alpha = 0.14f)),
                                contentAlignment = Alignment.Center,
                            ) {
                                Icon(
                                    imageVector = Icons.Rounded.Check,
                                    contentDescription = null,
                                    tint = colors.accentInk,
                                    modifier = Modifier.size(13.dp),
                                )
                            }
                        }
                    }
                    Text(
                        text = "${extracted.headline} · ${extracted.date}",
                        style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                        color = colors.barSecondary,
                    )
                }
            }

            if (displayAmount != null && displayCaption != null) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = formatCompactChf(displayAmount),
                        style = MaterialTheme.typography.titleLarge.copy(fontFeatureSettings = "tnum"),
                        fontWeight = FontWeight.Bold,
                        color = colors.barText,
                        maxLines = 1,
                    )
                    FarePillBadge("$rateLabel · $displayCaption")
                }
            } else {
                FarePillBadge(rateLabel)
            }

            val contextNote =
                when {
                    isValidFare(liveAmount) || isValidFare(savedAmount) -> null
                    isValidFare(previousAmount) && previousRouteFare != null ->
                        farePhrase("Saved on {1}. Enter the price for this trip.", previousRouteFare.date)
                    else -> tr("Enter the price you paid, if known.")
                }
            if (contextNote != null) {
                Text(
                    text = contextNote,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                if (extracted.sections.isNotEmpty()) {
                    OutlinedButton(
                        enabled = !isLookingUp,
                        shape = RoundedCornerShape(12.dp),
                        border = BorderStroke(1.dp, colors.hair),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.barText),
                        modifier = Modifier.heightIn(min = 44.dp),
                        onClick = {
                            isLookingUp = true
                            lookupFeedback = null
                            scope.launch {
                                val quote = lookup.lookupSections(extracted.sections)
                                isLookingUp = false
                                if (quote != null) {
                                    quotedFare = quote
                                    if (!fullEdited && isValidFare(quote.fare)) {
                                        fullText = formatEditableFare(quote.fare)
                                    }
                                    if (!halfEdited && isValidFare(quote.halfFare)) {
                                        halfText = formatEditableFare(quote.halfFare)
                                    }
                                    lookupFeedback = "2nd class"
                                } else {
                                    lookupFeedback = "Enter the price you paid, if known."
                                }
                            }
                        },
                    ) {
                        if (isLookingUp) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(16.dp),
                                strokeWidth = 2.dp,
                                color = colors.accentInk,
                            )
                            Spacer(Modifier.width(6.dp))
                            Text(tr("Checking the fare…"))
                        } else {
                            Icon(Icons.Rounded.Search, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(6.dp))
                            Text(tr("Look up public fare"), fontWeight = FontWeight.Medium)
                        }
                    }
                }
                if (extracted.sbbUrl != null) {
                    TextButton(
                        onClick = { onOpenUrl(extracted.sbbUrl) },
                        colors = ButtonDefaults.textButtonColors(contentColor = colors.accentInk),
                        modifier = Modifier.heightIn(min = 44.dp),
                    ) {
                        Text(tr("Check fare on SBB"), fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.width(4.dp))
                        Icon(
                            Icons.AutoMirrored.Filled.OpenInNew,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            }

            var lastLookupFeedback by remember(extracted.id) { mutableStateOf("") }
            if (lookupFeedback != null) lastLookupFeedback = lookupFeedback!!
            SantiagoSectionVisibility(visible = lookupFeedback != null) {
                Text(
                    text = tr(lastLookupFeedback),
                    style = MaterialTheme.typography.labelMedium,
                    color = if (lastLookupFeedback == "2nd class") colors.accentInk else colors.barSecondary,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
            }

            FareFieldPair(
                first = { mod ->
                    OutlinedTextField(
                        value = fullText,
                        onValueChange = {
                            fullText = it
                            fullEdited = true
                            inputError = null
                        },
                        label = { Text(tr("Full fare (CHF)")) },
                        singleLine = true,
                        textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                        shape = RoundedCornerShape(10.dp),
                        colors = fareTextFieldColors(colors, emphasized = !hasHalfFare),
                        modifier = mod,
                    )
                },
                second = { mod ->
                    OutlinedTextField(
                        value = halfText,
                        onValueChange = {
                            halfText = it
                            halfEdited = true
                            inputError = null
                        },
                        label = { Text(tr("Half Fare (CHF)")) },
                        singleLine = true,
                        textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                        shape = RoundedCornerShape(10.dp),
                        colors = fareTextFieldColors(colors, emphasized = hasHalfFare),
                        modifier = mod,
                    )
                },
            )

            var lastInputError by remember(extracted.id) { mutableStateOf("") }
            if (inputError != null) lastInputError = inputError!!
            SantiagoSectionVisibility(visible = inputError != null) {
                Text(
                    text = tr(lastInputError),
                    style = MaterialTheme.typography.bodySmall,
                    fontWeight = FontWeight.Medium,
                    color = colors.alert,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
            }

            if (enabled) {
                Button(
                    shape = RoundedCornerShape(12.dp),
                    colors =
                        ButtonDefaults.buttonColors(
                            containerColor = colors.navy,
                            contentColor = Color.White,
                        ),
                    modifier = Modifier.heightIn(min = 46.dp),
                    onClick = {
                        val parsedFull = if (fullText.isBlank()) null else parseEditableFare(fullText)
                        val parsedHalf = if (halfText.isBlank()) null else parseEditableFare(halfText)
                        if (
                            (fullText.isNotBlank() && parsedFull == null) ||
                                (halfText.isNotBlank() && parsedHalf == null)
                        ) {
                            inputError = "Could not save fares."
                            return@Button
                        }
                        inputError = null
                        fullEdited = false
                        halfEdited = false
                        onSaveTrip(parsedFull, parsedHalf)
                    },
                ) {
                    Text(
                        text = tr(if (savedTrip != null) "Save fares" else "Confirm trip"),
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            } else {
                FilledTonalButton(
                    onClick = { onEnable(true) },
                    shape = RoundedCornerShape(12.dp),
                    colors =
                        ButtonDefaults.filledTonalButtonColors(
                            containerColor = colors.settingsFill,
                            contentColor = colors.accentInk,
                        ),
                    modifier = Modifier.heightIn(min = 46.dp),
                ) {
                    Text(tr("Trip history"), fontWeight = FontWeight.SemiBold)
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun RecommendationsSection(
    recommendation: FareRecommendation,
    trips: List<SavedPricingTrip>,
    profile: PricingProfile,
    alternativesExpanded: Boolean,
    onToggleAlternatives: () -> Unit,
    onOpenUrl: (String) -> Unit,
    onEditTripFares: () -> Unit,
    onEditProfile: () -> Unit,
) {
    val colors = santiagoColors
    val stacked = isStackedFareLayout()
    val best = recommendation.ranked.firstOrNull()
    val alternatives = if (recommendation.ranked.size > 1) recommendation.ranked.drop(1) else emptyList()

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (best == null) {
            Surface(
                color = fareHighlightSurfaceColor(colors),
                border = BorderStroke(1.dp, fareHighlightBorderColor(colors)),
                shape = RoundedCornerShape(18.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text =
                            tr(
                                if (recommendation.tripCount > 0) "Add fares to compare tickets" else "No recent trips",
                            ),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                        color = colors.barText,
                    )
                    val guidance =
                        when {
                            recommendation.tripCount > 0 ->
                                tr("Enter ticket prices for your recent trips in Trip history.")
                            trips.isNotEmpty() ->
                                farePhrase(
                                    "Suggestions use confirmed rides that departed within the last {1} days.",
                                    30,
                                )
                            else -> tr("Tap the fare below Get ticket on a journey, then choose Confirm trip.")
                        }
                    Text(
                        text = guidance,
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.barSecondary,
                    )
                    if (
                        recommendation.tripCount > 0 &&
                            profile.hasHalfFare != true &&
                            trips.any { it.fare == null && it.halfFare != null }
                    ) {
                        Text(
                            text =
                                tr(
                                    "If you already have Half Fare, select it in your travel profile to use saved reduced fares.",
                                ),
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.barSecondary,
                        )
                    }
                    if (recommendation.tripCount > 0) {
                        FilledTonalButton(
                            onClick = onEditTripFares,
                            shape = RoundedCornerShape(12.dp),
                            colors =
                                ButtonDefaults.filledTonalButtonColors(
                                    containerColor = colors.settingsCard,
                                    contentColor = colors.accentInk,
                                ),
                            modifier = Modifier.heightIn(min = 44.dp),
                        ) {
                            Text(tr("Edit trip fares"), fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        } else {
            val months = profile.months ?: 1
            val periodText = if (months == 1) farePhrase("{1} month", 1) else farePhrase("{1} months", months)
            val bestTitle = localizedOfferLabel(best)

            Surface(
                color = fareHighlightSurfaceColor(colors),
                border = BorderStroke(1.dp, fareHighlightBorderColor(colors)),
                shape = RoundedCornerShape(18.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text =
                            tr(
                                if (alternatives.isNotEmpty()) {
                                    "Suggested for your second-class trips"
                                } else {
                                    "Your second-class ticket estimate"
                                },
                            ),
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.accentInk,
                    )
                    Text(
                        text = bestTitle,
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold,
                        color = colors.barText,
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                        itemVerticalAlignment = Alignment.CenterVertically,
                    ) {
                        Text(
                            text = formatChf(best.cost),
                            style = MaterialTheme.typography.headlineSmall.copy(fontFeatureSettings = "tnum"),
                            fontWeight = FontWeight.Bold,
                            color = colors.barText,
                            maxLines = 1,
                        )
                        FarePillBadge("· $periodText", accent = false)
                    }
                    Text(
                        text = best.detail,
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.barText,
                    )
                    val savings = roundMoney(recommendation.monthlySpend * months - best.cost)
                    if (savings > 0.0) {
                        Surface(
                            color = colors.accentInk.copy(alpha = if (colors.isDark) 0.22f else 0.12f),
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier.fillMaxWidth(),
                        ) {
                            Text(
                                text =
                                    farePhrase(
                                        "Estimated savings of {1} over {2} compared with buying the same route tickets.",
                                        formatChf(savings),
                                        periodText,
                                    ),
                                style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                                fontWeight = FontWeight.SemiBold,
                                color = colors.accentInk,
                                modifier = Modifier.padding(horizontal = 10.dp, vertical = 7.dp),
                            )
                        }
                    }
                    val viewDesc = farePhrase("View {1} on SBB", bestTitle)
                    TextButton(
                        onClick = { onOpenUrl(best.url) },
                        colors = ButtonDefaults.textButtonColors(contentColor = colors.accentInk),
                        contentPadding = PaddingValues(horizontal = 4.dp, vertical = 4.dp),
                        modifier = Modifier.heightIn(min = 44.dp).semantics { contentDescription = viewDesc },
                    ) {
                        Text(tr("View on SBB"), fontWeight = FontWeight.SemiBold)
                        Spacer(Modifier.width(4.dp))
                        Icon(
                            Icons.AutoMirrored.Filled.OpenInNew,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            }

            val dayNoun = if (recommendation.dayCount == 1) "day" else "days"
            val basis =
                "Last 30 days · ${recommendation.dayCount} priced travel $dayNoun " +
                    farePhrase("· {1} in estimated route tickets.", formatChf(recommendation.monthlySpend))
            val missingNote =
                if (recommendation.missingCount > 0) {
                    val missingPhrase =
                        tr(
                            if (recommendation.missingCount == 1) {
                                "travel day has missing fares"
                            } else {
                                "travel days have missing fares"
                            },
                        )
                    " ${recommendation.missingCount} $missingPhrase."
                } else ""
            Text(
                text = basis + missingNote,
                style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                color = colors.barSecondary,
                modifier = Modifier.padding(horizontal = 4.dp),
            )

            if (profile.age == null || profile.covered == null) {
                Surface(
                    color = colors.settingsCard,
                    border = BorderStroke(1.dp, colors.hair),
                    shape = RoundedCornerShape(14.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            text = tr("Add your age and route coverage to compare eligible passes."),
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.barSecondary,
                        )
                        FilledTonalButton(
                            onClick = onEditProfile,
                            shape = RoundedCornerShape(10.dp),
                            colors =
                                ButtonDefaults.filledTonalButtonColors(
                                    containerColor = colors.settingsFill,
                                    contentColor = colors.accentInk,
                                ),
                            modifier = Modifier.heightIn(min = 44.dp),
                        ) {
                            Text(tr("Set travel profile"), fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }

            if (alternatives.isNotEmpty()) {
                SectionDisclosureCard(
                    title = tr("Compare other options"),
                    badge = alternatives.size.toString(),
                    badgeAccent = false,
                    expanded = alternativesExpanded,
                    onToggle = onToggleAlternatives,
                ) {
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        alternatives.forEachIndexed { idx, offer ->
                            if (idx > 0) HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
                            val title = localizedOfferLabel(offer)
                            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                if (stacked) {
                                    Text(
                                        text = title,
                                        style = MaterialTheme.typography.bodyMedium,
                                        fontWeight = FontWeight.Bold,
                                        color = colors.barText,
                                    )
                                    Text(
                                        text = formatChf(offer.cost),
                                        style = MaterialTheme.typography.titleSmall.copy(fontFeatureSettings = "tnum"),
                                        fontWeight = FontWeight.Bold,
                                        color = colors.accentInk,
                                        maxLines = 1,
                                    )
                                } else {
                                    Row(
                                        modifier = Modifier.fillMaxWidth(),
                                        horizontalArrangement = Arrangement.SpaceBetween,
                                        verticalAlignment = Alignment.Top,
                                    ) {
                                        Text(
                                            text = title,
                                            style = MaterialTheme.typography.bodyMedium,
                                            fontWeight = FontWeight.Bold,
                                            color = colors.barText,
                                            modifier = Modifier.weight(1f).padding(end = 10.dp),
                                        )
                                        Text(
                                            text = formatChf(offer.cost),
                                            style =
                                                MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
                                            fontWeight = FontWeight.Bold,
                                            color = colors.barText,
                                            maxLines = 1,
                                        )
                                    }
                                }
                                Text(
                                    text = offer.detail,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = colors.barSecondary,
                                )
                                val altViewDesc = farePhrase("View {1} on SBB", title)
                                TextButton(
                                    onClick = { onOpenUrl(offer.url) },
                                    colors = ButtonDefaults.textButtonColors(contentColor = colors.accentInk),
                                    contentPadding = PaddingValues(horizontal = 2.dp, vertical = 2.dp),
                                    modifier =
                                        Modifier.heightIn(min = 44.dp).semantics { contentDescription = altViewDesc },
                                ) {
                                    Text(tr("View on SBB"), fontWeight = FontWeight.SemiBold)
                                    Spacer(Modifier.width(4.dp))
                                    Icon(
                                        Icons.AutoMirrored.Filled.OpenInNew,
                                        contentDescription = null,
                                        modifier = Modifier.size(15.dp),
                                    )
                                }
                            }
                        }
                    }
                }
            }

            Text(
                text = tr("Estimates repeat your recent travel pattern. Check fares and validity with SBB."),
                style = MaterialTheme.typography.bodySmall,
                color = colors.barSecondary,
                modifier = Modifier.padding(horizontal = 4.dp),
            )
        }

        val repeated = recommendation.repeatedRoute
        if (repeated != null) {
            Surface(
                color = colors.settingsCard,
                border = BorderStroke(1.dp, colors.hair),
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text =
                            farePhrase(
                                "{1} ↔ {2} on {3} of the last {4} days.",
                                repeated.from,
                                repeated.to,
                                repeated.dayCount,
                                30,
                            ),
                        style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                        fontWeight = FontWeight.SemiBold,
                        color = colors.barText,
                    )
                    TextButton(
                        onClick = { onOpenUrl(SbbOffers.REGIONAL_TRAVELCARDS) },
                        colors = ButtonDefaults.textButtonColors(contentColor = colors.accentInk),
                        contentPadding = PaddingValues(horizontal = 2.dp, vertical = 2.dp),
                        modifier = Modifier.heightIn(min = 44.dp),
                    ) {
                        Text(
                            text = tr("Check monthly or yearly point-to-point and regional travelcard prices on SBB"),
                            style = MaterialTheme.typography.bodySmall,
                            fontWeight = FontWeight.SemiBold,
                            modifier = Modifier.weight(1f, fill = false),
                        )
                        Spacer(Modifier.width(4.dp))
                        Icon(
                            Icons.AutoMirrored.Filled.OpenInNew,
                            contentDescription = null,
                            modifier = Modifier.size(15.dp),
                        )
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SectionDisclosureCard(
    title: String,
    badge: String? = null,
    badgeAccent: Boolean = true,
    expanded: Boolean,
    onToggle: () -> Unit,
    content: @Composable () -> Unit,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion
    val stateText = tr(if (expanded) "Expanded" else "Collapsed")
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val headerBg by
        animateColorAsState(
            targetValue = if (pressed) colors.settingsFill else Color.Transparent,
            animationSpec = SantiagoMotion.easeTween(120, reduced),
            label = "disclosureHeaderBg",
        )
    val chevronAngle by
        animateFloatAsState(
            targetValue = if (expanded) 180f else 0f,
            animationSpec = SantiagoMotion.springTween(240, reduced),
            label = "disclosureChevron",
        )

    Surface(
        color = colors.settingsCard,
        border = BorderStroke(1.dp, colors.hair),
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column {
            Row(
                modifier =
                    Modifier.fillMaxWidth()
                        .background(headerBg)
                        .defaultMinSize(minHeight = 52.dp)
                        .clickable(
                            role = Role.Button,
                            interactionSource = interaction,
                            indication = null,
                            onClick = onToggle,
                        )
                        .semantics { stateDescription = stateText }
                        .padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                FlowRow(
                    modifier = Modifier.weight(1f),
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp),
                    itemVerticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.barText,
                    )
                    if (!badge.isNullOrBlank()) {
                        FarePillBadge(text = badge, accent = badgeAccent)
                    }
                }
                Icon(
                    imageVector = Icons.Rounded.ExpandMore,
                    contentDescription = null,
                    tint = colors.barSecondary,
                    modifier = Modifier.size(20.dp).rotate(chevronAngle),
                )
            }
            SantiagoSectionVisibility(visible = expanded) {
                Column {
                    HorizontalDivider(thickness = 0.5.dp, color = colors.hair)
                    Column(modifier = Modifier.padding(14.dp)) {
                        content()
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TravelProfileForm(
    profile: PricingProfile,
    onSave: (PricingProfile) -> Unit,
    onValidationError: (String) -> Unit,
) {
    val colors = santiagoColors
    val reduced = isReducedMotion

    var hasHalfFare by remember(profile) { mutableStateOf(profile.hasHalfFare == true) }
    var ageText by remember(profile) { mutableStateOf(profile.age?.toString().orEmpty()) }
    var monthsText by remember(profile) { mutableStateOf((profile.months ?: 1).toString()) }
    var groupText by remember(profile) { mutableStateOf((profile.groupSize ?: 1).toString()) }
    var allUnder25 by remember(profile) { mutableStateOf(profile.allUnder25 == true) }
    var seniorEligibility by remember(profile) { mutableStateOf(profile.seniorEligibility) }
    var covered by remember(profile) { mutableStateOf(profile.covered == true) }
    var saverExpanded by rememberSaveable {
        mutableStateOf(profile.saver?.full != null || profile.saver?.half != null)
    }
    var saverFullText by remember(profile) { mutableStateOf(formatEditableFare(profile.saver?.full)) }
    var saverHalfText by remember(profile) { mutableStateOf(formatEditableFare(profile.saver?.half)) }

    val liveAge = ageText.trim().toIntOrNull()
    val liveGroup = groupText.trim().toIntOrNull() ?: 1
    val showGroup = liveAge != null && liveAge in 16..24
    val showYouth = showGroup && liveGroup > 1
    val showSenior64 = liveAge == 64

    val checkboxColors =
        CheckboxDefaults.colors(
            checkedColor = colors.userBlue,
            uncheckedColor = colors.barSecondary,
            checkmarkColor = Color.White,
        )
    val passHighlightBg by
        animateColorAsState(
            targetValue =
                if (hasHalfFare) {
                    colors.accentInk.copy(alpha = if (colors.isDark) 0.16f else 0.08f)
                } else {
                    colors.settingsFill.copy(alpha = 0.45f)
                },
            animationSpec = SantiagoMotion.easeTween(180, reduced),
            label = "halfFareCardBg",
        )

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Surface(
            color = passHighlightBg,
            shape = RoundedCornerShape(12.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 8.dp),
                verticalArrangement = Arrangement.spacedBy(4.dp),
            ) {
                Row(
                    modifier =
                        Modifier.fillMaxWidth()
                            .defaultMinSize(minHeight = 44.dp)
                            .clip(RoundedCornerShape(8.dp))
                            .clickable(role = Role.Checkbox) { hasHalfFare = !hasHalfFare },
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Checkbox(
                        checked = hasHalfFare,
                        onCheckedChange = null,
                        colors = checkboxColors,
                    )
                    Spacer(Modifier.width(8.dp))
                    Text(
                        text = tr("I have a valid Half Fare Travelcard for this period"),
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.barText,
                    )
                }
                Text(
                    text = tr("Select and save to show Half Fare ticket prices. Clear and save to show full fares."),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.barSecondary,
                    modifier = Modifier.padding(start = 6.dp, end = 6.dp, bottom = 2.dp),
                )
            }
        }

        HorizontalDivider(thickness = 0.5.dp, color = colors.hair)

        FareFieldPair(
            first = { mod ->
                OutlinedTextField(
                    value = ageText,
                    onValueChange = { ageText = it },
                    label = { Text(farePhrase("Age ({1}+)", 16)) },
                    singleLine = true,
                    textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    shape = RoundedCornerShape(10.dp),
                    colors = fareTextFieldColors(colors),
                    modifier = mod,
                )
            },
            second = { mod ->
                OutlinedTextField(
                    value = monthsText,
                    onValueChange = { monthsText = it },
                    label = { Text(tr("Months to compare")) },
                    singleLine = true,
                    textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    shape = RoundedCornerShape(10.dp),
                    colors = fareTextFieldColors(colors),
                    modifier = mod,
                )
            },
        )

        SantiagoSectionVisibility(visible = showGroup) {
            OutlinedTextField(
                value = groupText,
                onValueChange = { groupText = it },
                label = { Text(tr("Group size")) },
                singleLine = true,
                textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                shape = RoundedCornerShape(10.dp),
                colors = fareTextFieldColors(colors),
                modifier = Modifier.fillMaxWidth(),
            )
        }

        SantiagoSectionVisibility(visible = showYouth) {
            Row(
                modifier =
                    Modifier.fillMaxWidth()
                        .defaultMinSize(minHeight = 44.dp)
                        .clip(RoundedCornerShape(8.dp))
                        .clickable(role = Role.Checkbox) { allUnder25 = !allUnder25 }
                        .padding(vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Checkbox(checked = allUnder25, onCheckedChange = null, colors = checkboxColors)
                Spacer(Modifier.width(8.dp))
                Text(
                    text =
                        farePhrase(
                            "Everyone is under {1} and travels together on every projected travel day",
                            25,
                        ),
                    style = MaterialTheme.typography.bodyMedium,
                    color = colors.barText,
                )
            }
        }

        SantiagoSectionVisibility(visible = showSenior64) {
            Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                Text(
                    text = tr("Eligible for the GA Senior rate?"),
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                    color = colors.barText,
                )
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    verticalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    FareChoiceChip(
                        label = tr("Select eligibility"),
                        selected = seniorEligibility == null,
                        onClick = { seniorEligibility = null },
                    )
                    FareChoiceChip(
                        label = tr("Yes"),
                        selected = seniorEligibility == true,
                        onClick = { seniorEligibility = true },
                    )
                    FareChoiceChip(
                        label = tr("No"),
                        selected = seniorEligibility == false,
                        onClick = { seniorEligibility = false },
                    )
                }
            }
        }

        Row(
            modifier =
                Modifier.fillMaxWidth()
                    .defaultMinSize(minHeight = 44.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Checkbox) { covered = !covered }
                    .padding(vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Checkbox(checked = covered, onCheckedChange = null, colors = checkboxColors)
            Spacer(Modifier.width(8.dp))
            Text(
                text = tr("All routes are within the GA validity area"),
                style = MaterialTheme.typography.bodyMedium,
                color = colors.barText,
            )
        }

        SantiagoSectionVisibility(visible = covered) {
            val saverStateText = tr(if (saverExpanded) "Expanded" else "Collapsed")
            val saverChevron by
                animateFloatAsState(
                    targetValue = if (saverExpanded) 180f else 0f,
                    animationSpec = SantiagoMotion.springTween(240, reduced),
                    label = "saverChevron",
                )
            Surface(
                color = colors.rowBg,
                shape = RoundedCornerShape(12.dp),
                border = BorderStroke(1.dp, colors.hair),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column {
                    Row(
                        modifier =
                            Modifier.fillMaxWidth()
                                .defaultMinSize(minHeight = 48.dp)
                                .clickable(role = Role.Button) { saverExpanded = !saverExpanded }
                                .semantics { stateDescription = saverStateText }
                                .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = tr("Saver Day Pass quotes"),
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.SemiBold,
                            color = colors.barText,
                            modifier = Modifier.weight(1f),
                        )
                        Icon(
                            imageVector = Icons.Rounded.ExpandMore,
                            contentDescription = null,
                            tint = colors.barSecondary,
                            modifier = Modifier.size(20.dp).rotate(saverChevron),
                        )
                    }
                    SantiagoSectionVisibility(visible = saverExpanded) {
                        Column(
                            modifier = Modifier.padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text =
                                    tr("Optional. Enter quotes only if you expect those fares on the days you travel."),
                                style = MaterialTheme.typography.bodySmall,
                                color = colors.barSecondary,
                            )
                            FareFieldPair(
                                first = { mod ->
                                    OutlinedTextField(
                                        value = saverFullText,
                                        onValueChange = { saverFullText = it },
                                        label = { Text(tr("Full fare (CHF)")) },
                                        singleLine = true,
                                        textStyle =
                                            MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                        shape = RoundedCornerShape(10.dp),
                                        colors = fareTextFieldColors(colors),
                                        modifier = mod,
                                    )
                                },
                                second = { mod ->
                                    OutlinedTextField(
                                        value = saverHalfText,
                                        onValueChange = { saverHalfText = it },
                                        label = { Text(tr("Half Fare (CHF)")) },
                                        singleLine = true,
                                        textStyle =
                                            MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                        shape = RoundedCornerShape(10.dp),
                                        colors = fareTextFieldColors(colors),
                                        modifier = mod,
                                    )
                                },
                            )
                        }
                    }
                }
            }
        }

        Button(
            shape = RoundedCornerShape(12.dp),
            colors =
                ButtonDefaults.buttonColors(
                    containerColor = colors.navy,
                    contentColor = Color.White,
                ),
            modifier = Modifier.heightIn(min = 46.dp),
            onClick = {
                val parsedAge = if (ageText.isBlank()) null else ageText.trim().toIntOrNull()
                if (ageText.isNotBlank() && (parsedAge == null || parsedAge !in 16..130)) {
                    onValidationError("Could not save your travel profile.")
                    return@Button
                }
                val parsedMonths = if (monthsText.isBlank()) 1 else monthsText.trim().toIntOrNull()
                if (parsedMonths == null || parsedMonths !in 1..12) {
                    onValidationError("Could not save your travel profile.")
                    return@Button
                }
                val parsedGroup = if (!showGroup || groupText.isBlank()) 1 else groupText.trim().toIntOrNull()
                if (parsedGroup == null || parsedGroup !in 1..4) {
                    onValidationError("Could not save your travel profile.")
                    return@Button
                }
                val sFull = if (!covered || saverFullText.isBlank()) null else parseEditableFare(saverFullText)
                val sHalf = if (!covered || saverHalfText.isBlank()) null else parseEditableFare(saverHalfText)
                if (
                    covered &&
                        ((saverFullText.isNotBlank() && (sFull == null || sFull <= 0.0)) ||
                            (saverHalfText.isNotBlank() && (sHalf == null || sHalf <= 0.0)))
                ) {
                    onValidationError("Could not save your travel profile.")
                    return@Button
                }

                onSave(
                    PricingProfile(
                        age = parsedAge,
                        months = parsedMonths,
                        groupSize = parsedGroup,
                        hasHalfFare = hasHalfFare,
                        covered = covered,
                        allUnder25 = showYouth && allUnder25,
                        seniorEligibility = if (parsedAge == 64) seniorEligibility else null,
                        saver =
                            if (covered && (sFull != null || sHalf != null)) {
                                SaverQuotes(full = sFull, half = sHalf)
                            } else null,
                    ),
                )
            },
        ) {
            Text(tr("Save profile"), fontWeight = FontWeight.SemiBold)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun TripHistoryHeaderContent(
    tripsEmpty: Boolean,
    enabled: Boolean,
    prefillFrom: String,
    prefillTo: String,
    onAddManualTrip: (String, String, String, Double?, Double?) -> Boolean,
    onValidationError: (String) -> Unit,
) {
    val colors = santiagoColors
    var addingManual by rememberSaveable { mutableStateOf(false) }
    var fromText by rememberSaveable(prefillFrom) { mutableStateOf(prefillFrom) }
    var toText by rememberSaveable(prefillTo) { mutableStateOf(prefillTo) }
    var dateText by rememberSaveable { mutableStateOf(swissDateKey(System.currentTimeMillis())) }
    var fullText by rememberSaveable { mutableStateOf("") }
    var halfText by rememberSaveable { mutableStateOf("") }

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (tripsEmpty) {
            Text(
                text = tr("Confirmed journeys will appear here."),
                style = MaterialTheme.typography.bodySmall,
                color = colors.barSecondary,
            )
        }
        if (enabled) {
            if (!addingManual) {
                OutlinedButton(
                    onClick = { addingManual = true },
                    shape = RoundedCornerShape(12.dp),
                    border = BorderStroke(1.dp, colors.hair),
                    colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.accentInk),
                    modifier = Modifier.heightIn(min = 44.dp),
                ) {
                    Icon(Icons.Rounded.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr("Confirm trip"), fontWeight = FontWeight.SemiBold)
                }
            }
            SantiagoSectionVisibility(visible = addingManual) {
                Surface(
                    color = colors.rowBg,
                    shape = RoundedCornerShape(12.dp),
                    border = BorderStroke(1.dp, colors.hair),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier.padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        FareFieldPair(
                            spacing = 8.dp,
                            first = { mod ->
                                OutlinedTextField(
                                    value = fromText,
                                    onValueChange = { fromText = it },
                                    label = { Text(tr("From")) },
                                    singleLine = true,
                                    shape = RoundedCornerShape(10.dp),
                                    colors = fareTextFieldColors(colors),
                                    modifier = mod,
                                )
                            },
                            second = { mod ->
                                OutlinedTextField(
                                    value = toText,
                                    onValueChange = { toText = it },
                                    label = { Text(tr("To")) },
                                    singleLine = true,
                                    shape = RoundedCornerShape(10.dp),
                                    colors = fareTextFieldColors(colors),
                                    modifier = mod,
                                )
                            },
                        )
                        OutlinedTextField(
                            value = dateText,
                            onValueChange = { dateText = it },
                            label = { Text("YYYY-MM-DD") },
                            singleLine = true,
                            textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                            shape = RoundedCornerShape(10.dp),
                            colors = fareTextFieldColors(colors),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        FareFieldPair(
                            spacing = 8.dp,
                            first = { mod ->
                                OutlinedTextField(
                                    value = fullText,
                                    onValueChange = { fullText = it },
                                    label = { Text(tr("Full fare (CHF)")) },
                                    singleLine = true,
                                    textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                    shape = RoundedCornerShape(10.dp),
                                    colors = fareTextFieldColors(colors),
                                    modifier = mod,
                                )
                            },
                            second = { mod ->
                                OutlinedTextField(
                                    value = halfText,
                                    onValueChange = { halfText = it },
                                    label = { Text(tr("Half Fare (CHF)")) },
                                    singleLine = true,
                                    textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                    shape = RoundedCornerShape(10.dp),
                                    colors = fareTextFieldColors(colors),
                                    modifier = mod,
                                )
                            },
                        )
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Button(
                                shape = RoundedCornerShape(12.dp),
                                colors =
                                    ButtonDefaults.buttonColors(
                                        containerColor = colors.navy,
                                        contentColor = Color.White,
                                    ),
                                modifier = Modifier.heightIn(min = 44.dp),
                                onClick = {
                                    val full = if (fullText.isBlank()) null else parseEditableFare(fullText)
                                    val half = if (halfText.isBlank()) null else parseEditableFare(halfText)
                                    if (
                                        (fullText.isNotBlank() && full == null) ||
                                            (halfText.isNotBlank() && half == null)
                                    ) {
                                        onValidationError("Could not save fares.")
                                        return@Button
                                    }
                                    val ok = onAddManualTrip(fromText, toText, dateText, full, half)
                                    if (ok) {
                                        fullText = ""
                                        halfText = ""
                                        addingManual = false
                                    }
                                },
                            ) {
                                Text(tr("Save fares"), fontWeight = FontWeight.SemiBold)
                            }
                            TextButton(
                                onClick = { addingManual = false },
                                colors = ButtonDefaults.textButtonColors(contentColor = colors.barSecondary),
                                modifier = Modifier.heightIn(min = 44.dp),
                            ) {
                                Text(tr("Cancel"), fontWeight = FontWeight.Medium)
                            }
                        }
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun SavedTripItemCard(
    trip: SavedPricingTrip,
    hasHalfFare: Boolean,
    lookup: PublicFareLookup,
    onSaveFares: (Double?, Double?) -> Unit,
    onRemove: () -> Unit,
    onValidationError: (String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val colors = santiagoColors
    val arrow = currentRouteArrow()
    val scope = rememberCoroutineScope()

    var fullText by remember(trip.id, trip.fare) { mutableStateOf(formatEditableFare(trip.fare)) }
    var halfText by remember(trip.id, trip.halfFare) { mutableStateOf(formatEditableFare(trip.halfFare)) }
    var isLookingUp by remember(trip.id) { mutableStateOf(false) }

    val timeCaption =
        remember(trip.departure, trip.date) {
            val millis = trip.departure?.let(::parseIsoInstantMillis)
            if (millis != null) "${trip.date} · ${swissHm(millis / 1000L)}" else trip.date
        }
    val previewFare = if (hasHalfFare) trip.halfFare ?: trip.fare else trip.fare ?: trip.halfFare

    Surface(
        color = colors.settingsCard,
        border = BorderStroke(1.dp, colors.hair),
        shape = RoundedCornerShape(14.dp),
        modifier = modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalArrangement = Arrangement.spacedBy(4.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "${trip.from} $arrow ${trip.to}",
                    style = MaterialTheme.typography.bodyLarge,
                    fontWeight = FontWeight.Bold,
                    color = colors.barText,
                    modifier = Modifier.padding(end = 8.dp),
                )
                if (isValidFare(previewFare)) {
                    FarePillBadge(formatCompactChf(previewFare!!))
                }
            }
            Text(
                text = timeCaption,
                style = MaterialTheme.typography.bodySmall.copy(fontFeatureSettings = "tnum"),
                color = colors.barSecondary,
            )
            FareFieldPair(
                first = { mod ->
                    OutlinedTextField(
                        value = fullText,
                        onValueChange = { fullText = it },
                        label = { Text(tr("Full fare (CHF)")) },
                        singleLine = true,
                        textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                        shape = RoundedCornerShape(10.dp),
                        colors = fareTextFieldColors(colors, emphasized = !hasHalfFare),
                        modifier = mod,
                    )
                },
                second = { mod ->
                    OutlinedTextField(
                        value = halfText,
                        onValueChange = { halfText = it },
                        label = { Text(tr("Half Fare (CHF)")) },
                        singleLine = true,
                        textStyle = MaterialTheme.typography.bodyLarge.copy(fontFeatureSettings = "tnum"),
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                        shape = RoundedCornerShape(10.dp),
                        colors = fareTextFieldColors(colors, emphasized = hasHalfFare),
                        modifier = mod,
                    )
                },
            )
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
                itemVerticalAlignment = Alignment.CenterVertically,
            ) {
                FilledTonalButton(
                    shape = RoundedCornerShape(10.dp),
                    colors =
                        ButtonDefaults.filledTonalButtonColors(
                            containerColor = colors.settingsFill,
                            contentColor = colors.accentInk,
                        ),
                    modifier = Modifier.heightIn(min = 44.dp),
                    onClick = {
                        val full = if (fullText.isBlank()) null else parseEditableFare(fullText)
                        val half = if (halfText.isBlank()) null else parseEditableFare(halfText)
                        if ((fullText.isNotBlank() && full == null) || (halfText.isNotBlank() && half == null)) {
                            onValidationError("Could not save fares.")
                            return@FilledTonalButton
                        }
                        onSaveFares(full, half)
                    },
                ) {
                    Text(tr("Save fares"), fontWeight = FontWeight.SemiBold)
                }
                if (trip.sections.isNotEmpty()) {
                    OutlinedButton(
                        enabled = !isLookingUp,
                        shape = RoundedCornerShape(10.dp),
                        border = BorderStroke(1.dp, colors.hair),
                        colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.barText),
                        modifier = Modifier.heightIn(min = 44.dp),
                        onClick = {
                            isLookingUp = true
                            scope.launch {
                                val quote = lookup.lookupSections(trip.sections)
                                isLookingUp = false
                                if (quote != null) {
                                    if (isValidFare(quote.fare)) fullText = formatEditableFare(quote.fare)
                                    if (isValidFare(quote.halfFare)) halfText = formatEditableFare(quote.halfFare)
                                } else {
                                    onValidationError("Enter the price you paid, if known.")
                                }
                            }
                        },
                    ) {
                        if (isLookingUp) {
                            CircularProgressIndicator(
                                modifier = Modifier.size(15.dp),
                                strokeWidth = 2.dp,
                                color = colors.accentInk,
                            )
                            Spacer(Modifier.width(6.dp))
                            Text(tr("Checking the fare…"))
                        } else {
                            Icon(Icons.Rounded.Search, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text(tr("Look up public fare"), fontWeight = FontWeight.Medium)
                        }
                    }
                }
                val removeDescription = farePhrase("Remove {1} to {2} on {3}", trip.from, trip.to, trip.date)
                TextButton(
                    onClick = onRemove,
                    colors = ButtonDefaults.textButtonColors(contentColor = colors.alert),
                    modifier = Modifier.heightIn(min = 44.dp).semantics { contentDescription = removeDescription },
                ) {
                    Icon(Icons.Rounded.DeleteOutline, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(4.dp))
                    Text(tr("Remove"), fontWeight = FontWeight.Medium)
                }
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun ClearTripHistoryCard(
    onClearAll: () -> Unit,
) {
    val colors = santiagoColors
    var confirming by rememberSaveable { mutableStateOf(false) }

    Column(modifier = Modifier.fillMaxWidth()) {
        if (!confirming) {
            OutlinedButton(
                onClick = { confirming = true },
                shape = RoundedCornerShape(12.dp),
                border = BorderStroke(1.dp, colors.alert.copy(alpha = 0.45f)),
                colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.alert),
                modifier = Modifier.heightIn(min = 44.dp),
            ) {
                Icon(Icons.Rounded.DeleteOutline, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr("Clear trip history"), fontWeight = FontWeight.SemiBold)
            }
        }
        SantiagoSectionVisibility(visible = confirming) {
            Surface(
                color = lerp(colors.settingsCard, colors.alert, if (colors.isDark) 0.18f else 0.08f),
                border = BorderStroke(1.dp, colors.alert.copy(alpha = 0.40f)),
                shape = RoundedCornerShape(14.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Text(
                        text = tr("Remove all confirmed trips from this device?"),
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = FontWeight.Medium,
                        color = colors.barText,
                    )
                    FlowRow(
                        horizontalArrangement = Arrangement.spacedBy(10.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        OutlinedButton(
                            onClick = { confirming = false },
                            shape = RoundedCornerShape(10.dp),
                            border = BorderStroke(1.dp, colors.hair),
                            colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.barText),
                            modifier = Modifier.heightIn(min = 44.dp),
                        ) {
                            Text(tr("Cancel"))
                        }
                        Button(
                            shape = RoundedCornerShape(10.dp),
                            modifier = Modifier.heightIn(min = 44.dp),
                            onClick = {
                                confirming = false
                                onClearAll()
                            },
                            colors =
                                ButtonDefaults.buttonColors(
                                    containerColor = colors.alert,
                                    contentColor = Color.White,
                                ),
                        ) {
                            Text(tr("Clear all trips"), fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }
        }
    }
}
