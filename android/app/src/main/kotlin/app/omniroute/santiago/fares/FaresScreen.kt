package app.omniroute.santiago.fares

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.defaultMinSize
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.DirectionsWalk
import androidx.compose.material.icons.automirrored.filled.OpenInNew
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ConfirmationNumber
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.ExpandLess
import androidx.compose.material.icons.filled.ExpandMore
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Search
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.heading
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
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
private fun localizedOfferLabel(offer: FareOffer): String = when (offer.id) {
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

/**
 * Native fare optimizer and optional local trip history screen, mirroring
 * `src/extensions/fares/`, `src/pricing-history.ts`, and `src/app/journey-actions.ts`.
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
    val extractedJourney = remember(journey, from, to) {
        journey?.let { extractJourneyTrip(it, from, to) }
    }

    var profileExpanded by rememberSaveable { mutableStateOf(false) }
    var tripsExpanded by rememberSaveable { mutableStateOf(false) }
    var alternativesExpanded by rememberSaveable { mutableStateOf(false) }
    var statusBanner by rememberSaveable { mutableStateOf("") }

    fun openExternalUrl(url: String) {
        runCatching { uriHandler.openUri(url) }
    }

    val colors = MaterialTheme.colorScheme

    Scaffold(
        modifier = modifier.fillMaxSize(),
        contentWindowInsets = WindowInsets.safeDrawing,
        containerColor = colors.background,
        topBar = {
            Surface(color = colors.surface, shadowElevation = 1.dp) {
                Column {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(horizontal = 4.dp, vertical = 4.dp),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        IconButton(onClick = onBack) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                                contentDescription = tr("Close fare suggestions"),
                            )
                        }
                        Column(
                            modifier = Modifier
                                .weight(1f)
                                .semantics(mergeDescendants = true) { heading() },
                        ) {
                            Text(
                                text = tr("Fare suggestions"),
                                style = MaterialTheme.typography.titleMedium,
                                fontWeight = FontWeight.Bold,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                            Text(
                                text = tr("Fare optimizer"),
                                style = MaterialTheme.typography.bodySmall,
                                color = colors.onSurfaceVariant,
                                maxLines = 1,
                                overflow = TextOverflow.Ellipsis,
                            )
                        }
                        IconButton(onClick = onWeb) {
                            Icon(
                                imageVector = Icons.Default.Language,
                                contentDescription = tr("Open in web view"),
                            )
                        }
                    }
                    HorizontalDivider(color = colors.outlineVariant)
                }
            }
        },
    ) { innerPadding ->
        LazyColumn(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .imePadding(),
            contentPadding = PaddingValues(horizontal = 16.dp, vertical = 14.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            item(key = "tracking_toggle") {
                TripHistoryToggleCard(
                    enabled = enabled,
                    tripCount = trips.size,
                    onEnable = onEnable,
                )
            }

            if (statusBanner.isNotBlank()) {
                item(key = "status_banner") {
                    Surface(
                        color = colors.secondaryContainer,
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .semantics { liveRegion = LiveRegionMode.Polite },
                    ) {
                        Text(
                            text = tr(statusBanner),
                            style = MaterialTheme.typography.bodySmall,
                            fontWeight = FontWeight.SemiBold,
                            color = colors.onSecondaryContainer,
                            modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                        )
                    }
                }
            }

            if (journey != null) {
                item(key = "current_journey") {
                    if (extractedJourney != null) {
                        val savedForJourney = remember(trips, extractedJourney.id) {
                            trips.firstOrNull { it.id == extractedJourney.id }
                        }
                        val previousRouteFare = remember(store, revision, extractedJourney.from, extractedJourney.to) {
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
                                val outcome = store.confirmTrip(
                                    extracted = extractedJourney,
                                    fare = full,
                                    halfFare = half,
                                    preserveExistingFaresWhenBlank = false,
                                )
                                statusBanner = when (outcome) {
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
            } else {
                val stationFrom = safeStationNameFromPlace(from)
                val stationTo = safeStationNameFromPlace(to)
                if (stationFrom != null && stationTo != null && normalizeRouteKey(stationFrom) != normalizeRouteKey(stationTo)) {
                    item(key = "selected_route_context") {
                        val routeSaved = remember(store, revision, stationFrom, stationTo) {
                            store.routeFare(stationFrom, stationTo)
                        }
                        SelectedStationsCard(
                            fromStation = stationFrom,
                            toStation = stationTo,
                            savedFare = routeSaved,
                            hasHalfFare = profile.hasHalfFare == true,
                            onAddManual = {
                                tripsExpanded = true
                            },
                        )
                    }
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
                    onEditTripFares = { tripsExpanded = true },
                    onEditProfile = { profileExpanded = true },
                )
            }

            item(key = "travel_profile") {
                val rateBadge = tr(if (profile.hasHalfFare == true) "Half Fare" else "Full fare")
                SectionDisclosureCard(
                    title = tr("Travel profile"),
                    badge = rateBadge,
                    expanded = profileExpanded,
                    onToggle = { profileExpanded = !profileExpanded },
                ) {
                    TravelProfileForm(
                        profile = profile,
                        onSave = { updated ->
                            val saved = store.saveProfile(updated)
                            statusBanner = if (saved) "Travel profile saved." else "Could not save your travel profile."


                        },
                        onValidationError = { msg -> statusBanner = msg },
                    )
                }
            }

            item(key = "trip_history_header") {
                SectionDisclosureCard(
                    title = tr("Trip history"),
                    badge = trips.size.toString(),
                    expanded = tripsExpanded,
                    onToggle = { tripsExpanded = !tripsExpanded },
                ) {
                    TripHistoryHeaderContent(
                        tripsEmpty = trips.isEmpty(),
                        enabled = enabled,
                        prefillFrom = if (journey == null) safeStationNameFromPlace(from).orEmpty() else "",
                        prefillTo = if (journey == null) safeStationNameFromPlace(to).orEmpty() else "",
                        onAddManualTrip = { mFrom, mTo, mDate, mFull, mHalf ->
                            val outcome = store.addManualTrip(
                                from = mFrom,
                                to = mTo,
                                date = mDate,
                                fare = mFull,
                                halfFare = mHalf,
                            )
                            statusBanner = when (outcome) {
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
                    SavedTripItemCard(
                        trip = trip,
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
    }
}

@Composable
private fun TripHistoryToggleCard(
    enabled: Boolean,
    tripCount: Int,
    onEnable: (Boolean) -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    Card(
        colors = CardDefaults.cardColors(containerColor = colors.surface),
        border = BorderStroke(1.dp, colors.outlineVariant),
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Switch) { onEnable(!enabled) },
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Column(modifier = Modifier.weight(1f).padding(end = 12.dp)) {
                    Text(
                        text = tr("Trip history"),
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                    Text(
                        text = tr("Save rides you confirm on this device for fare suggestions."),
                        style = MaterialTheme.typography.bodySmall,
                        color = colors.onSurfaceVariant,
                    )
                }
                Switch(checked = enabled, onCheckedChange = null)
            }
            val subNote = if (tripCount > 0) {
                "$tripCount · " + tr("See how your saved trips compare")
            } else {
                tr("Which travelcard or saver ticket would pay off for you.")
            }
            Text(
                text = subNote,
                style = MaterialTheme.typography.labelSmall,
                color = colors.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun WalkOnlyJourneyNotice() {
    val colors = MaterialTheme.colorScheme
    Card(
        colors = CardDefaults.cardColors(containerColor = colors.surface),
        border = BorderStroke(1.dp, colors.outlineVariant),
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Row(
            modifier = Modifier.padding(16.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = Icons.AutoMirrored.Filled.DirectionsWalk,
                contentDescription = null,
                tint = colors.onSurfaceVariant,
            )
            Text(
                text = tr("On foot"),
                style = MaterialTheme.typography.bodyMedium,
                color = colors.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun SelectedStationsCard(
    fromStation: String,
    toStation: String,
    savedFare: RouteSavedFare?,
    hasHalfFare: Boolean,
    onAddManual: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val displayAmount = if (hasHalfFare) savedFare?.halfFare else savedFare?.fare
    Card(
        colors = CardDefaults.cardColors(containerColor = colors.surface),
        border = BorderStroke(1.dp, colors.outlineVariant),
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                text = "$fromStation → $toStation",
                style = MaterialTheme.typography.titleSmall,
                fontWeight = FontWeight.Bold,
            )
            if (isValidFare(displayAmount) && savedFare != null) {
                val rate = tr(if (hasHalfFare) "Half Fare" else "Full fare")
                Text(
                    text = "${formatCompactChf(displayAmount!!)} · $rate · ${tr("Saved price")}",
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = colors.primary,
                )
                Text(
                    text = farePhrase("Saved on {1}. Enter the price for this trip.", savedFare.date),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.onSurfaceVariant,
                )
            } else {
                Text(
                    text = tr("Enter the price you paid, if known."),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.onSurfaceVariant,
                )
            }
            OutlinedButton(onClick = onAddManual) {
                Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text(tr("Trip fares"))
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
    val colors = MaterialTheme.colorScheme
    val scope = rememberCoroutineScope()

    var quotedFare by remember(extracted.id) { mutableStateOf<TicketFare?>(null) }
    var isLookingUp by remember(extracted.id) { mutableStateOf(false) }
    var lookupFeedback by remember(extracted.id) { mutableStateOf<String?>(null) }

    var fullText by remember(extracted.id, savedTrip?.fare) {
        mutableStateOf(formatEditableFare(savedTrip?.fare))
    }
    var halfText by remember(extracted.id, savedTrip?.halfFare) {
        mutableStateOf(formatEditableFare(savedTrip?.halfFare))
    }
    var fullEdited by remember(extracted.id) { mutableStateOf(false) }
    var halfEdited by remember(extracted.id) { mutableStateOf(false) }
    var inputError by remember(extracted.id) { mutableStateOf<String?>(null) }

    val rateLabel = tr(if (hasHalfFare) "Half Fare" else "Full fare")
    val liveAmount = if (hasHalfFare) quotedFare?.halfFare else quotedFare?.fare
    val savedAmount = if (hasHalfFare) savedTrip?.halfFare else savedTrip?.fare
    val previousAmount = if (hasHalfFare) previousRouteFare?.halfFare else previousRouteFare?.fare

    val summaryLine = when {
        isValidFare(savedAmount) -> "${formatCompactChf(savedAmount!!)} · $rateLabel · ${tr("Saved price")}"
        isValidFare(liveAmount) -> "${formatCompactChf(liveAmount!!)} · $rateLabel · ${tr("2nd class")}"
        isValidFare(previousAmount) -> "${formatCompactChf(previousAmount!!)} · $rateLabel · ${tr("Saved price")}"
        else -> null
    }

    Card(
        colors = CardDefaults.cardColors(containerColor = colors.surface),
        border = BorderStroke(1.dp, colors.outlineVariant),
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Icon(
                    imageVector = Icons.Default.ConfirmationNumber,
                    contentDescription = null,
                    tint = colors.primary,
                    modifier = Modifier.size(20.dp),
                )
                Text(
                    text = "${extracted.from} → ${extracted.to}",
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.Bold,
                )
            }
            Text(
                text = "${extracted.headline} · ${extracted.date}",
                style = MaterialTheme.typography.bodySmall,
                color = colors.onSurfaceVariant,
            )

            if (summaryLine != null) {
                Text(
                    text = summaryLine,
                    style = MaterialTheme.typography.titleSmall.copy(fontFeatureSettings = "tnum"),
                    fontWeight = FontWeight.SemiBold,
                    color = colors.primary,
                )
            }

            val contextNote = when {
                isValidFare(liveAmount) || isValidFare(savedAmount) -> null
                isValidFare(previousAmount) && previousRouteFare != null ->
                    farePhrase("Saved on {1}. Enter the price for this trip.", previousRouteFare.date)
                else -> tr("Enter the price you paid, if known.")
            }
            if (contextNote != null) {
                Text(
                    text = contextNote,
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.onSurfaceVariant,
                )
            }

            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (extracted.sections.isNotEmpty()) {
                    OutlinedButton(
                        enabled = !isLookingUp,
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
                            CircularProgressIndicator(modifier = Modifier.size(16.dp), strokeWidth = 2.dp)
                            Spacer(Modifier.width(6.dp))
                            Text(tr("Checking the fare…"))
                        } else {
                            Icon(Icons.Default.Search, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(6.dp))
                            Text(tr("Look up public fare"))
                        }
                    }
                }
                if (extracted.sbbUrl != null) {
                    TextButton(onClick = { onOpenUrl(extracted.sbbUrl) }) {
                        Text(tr("Check fare on SBB"))
                        Spacer(Modifier.width(4.dp))
                        Icon(
                            Icons.AutoMirrored.Filled.OpenInNew,
                            contentDescription = null,
                            modifier = Modifier.size(16.dp),
                        )
                    }
                }
            }

            if (lookupFeedback != null) {
                Text(
                    text = tr(lookupFeedback!!),
                    style = MaterialTheme.typography.labelMedium,
                    color = colors.onSurfaceVariant,
                )
            }

            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedTextField(
                    value = fullText,
                    onValueChange = {
                        fullText = it
                        fullEdited = true
                        inputError = null
                    },
                    label = { Text(tr("Full fare (CHF)")) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    modifier = Modifier.weight(1f),
                )
                OutlinedTextField(
                    value = halfText,
                    onValueChange = {
                        halfText = it
                        halfEdited = true
                        inputError = null
                    },
                    label = { Text(tr("Half Fare (CHF)")) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    modifier = Modifier.weight(1f),
                )
            }

            if (inputError != null) {
                Text(
                    text = tr(inputError!!),
                    style = MaterialTheme.typography.bodySmall,
                    color = colors.error,
                )
            }

            if (enabled) {
                Button(
                    onClick = {
                        val parsedFull = if (fullText.isBlank()) null else parseEditableFare(fullText)
                        val parsedHalf = if (halfText.isBlank()) null else parseEditableFare(halfText)
                        if ((fullText.isNotBlank() && parsedFull == null) || (halfText.isNotBlank() && parsedHalf == null)) {
                            inputError = "Could not save fares."
                            return@Button
                        }
                        inputError = null
                        fullEdited = false
                        halfEdited = false
                        onSaveTrip(parsedFull, parsedHalf)
                    },
                ) {
                    Text(tr(if (savedTrip != null) "Save fares" else "Confirm trip"))
                }
            } else {
                FilledTonalButton(onClick = { onEnable(true) }) {
                    Text(tr("Trip history"))
                }
            }
        }
    }
}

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
    val colors = MaterialTheme.colorScheme
    val best = recommendation.ranked.firstOrNull()
    val alternatives = if (recommendation.ranked.size > 1) recommendation.ranked.drop(1) else emptyList()

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (best == null) {
            Card(
                colors = CardDefaults.cardColors(containerColor = colors.surfaceContainerLow),
                border = BorderStroke(1.dp, colors.outlineVariant),
                shape = RoundedCornerShape(16.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(
                        text = tr(
                            if (recommendation.tripCount > 0) "Add fares to compare tickets" else "No recent trips",
                        ),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                    )
                    val guidance = when {
                        recommendation.tripCount > 0 ->
                            tr("Enter ticket prices for your recent trips in Trip history.")
                        trips.isNotEmpty() ->
                            farePhrase("Suggestions use confirmed rides that departed within the last {1} days.", 30)
                        else ->
                            tr("Tap the fare below Get ticket on a journey, then choose Confirm trip.")
                    }
                    Text(
                        text = guidance,
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.onSurfaceVariant,
                    )
                    if (recommendation.tripCount > 0 && profile.hasHalfFare != true &&
                        trips.any { it.fare == null && it.halfFare != null }
                    ) {
                        Text(
                            text = tr("If you already have Half Fare, select it in your travel profile to use saved reduced fares."),
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.onSurfaceVariant,
                        )
                    }
                    if (recommendation.tripCount > 0) {
                        FilledTonalButton(onClick = onEditTripFares) {
                            Text(tr("Edit trip fares"))
                        }
                    }
                }
            }
        } else {
            val months = profile.months ?: 1
            val periodText = if (months == 1) farePhrase("{1} month", 1) else farePhrase("{1} months", months)
            val bestTitle = localizedOfferLabel(best)

            Card(
                colors = CardDefaults.cardColors(containerColor = colors.primaryContainer.copy(alpha = 0.45f)),
                border = BorderStroke(1.dp, colors.primary.copy(alpha = 0.3f)),
                shape = RoundedCornerShape(16.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(16.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                    Text(
                        text = tr(
                            if (alternatives.isNotEmpty()) {
                                "Suggested for your second-class trips"
                            } else {
                                "Your second-class ticket estimate"
                            },
                        ),
                        style = MaterialTheme.typography.labelLarge,
                        fontWeight = FontWeight.SemiBold,
                        color = colors.primary,
                    )
                    Text(
                        text = bestTitle,
                        style = MaterialTheme.typography.titleLarge,
                        fontWeight = FontWeight.Bold,
                    )
                    Text(
                        text = "${formatChf(best.cost)} · $periodText",
                        style = MaterialTheme.typography.titleMedium.copy(fontFeatureSettings = "tnum"),
                        fontWeight = FontWeight.Bold,
                    )
                    Text(
                        text = best.detail,
                        style = MaterialTheme.typography.bodyMedium,
                        color = colors.onSurface,
                    )
                    val savings = roundMoney(recommendation.monthlySpend * months - best.cost)
                    if (savings > 0.0) {
                        Text(
                            text = farePhrase(
                                "Estimated savings of {1} over {2} compared with buying the same route tickets.",
                                formatChf(savings),
                                periodText,
                            ),
                            style = MaterialTheme.typography.bodySmall,
                            fontWeight = FontWeight.Medium,
                            color = colors.primary,
                        )
                    }
                    val viewDesc = farePhrase("View {1} on SBB", bestTitle)
                    TextButton(
                        onClick = { onOpenUrl(best.url) },
                        contentPadding = PaddingValues(horizontal = 4.dp, vertical = 2.dp),
                        modifier = Modifier.semantics { contentDescription = viewDesc },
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
            val basis = "Last 30 days · ${recommendation.dayCount} priced travel $dayNoun " +
                farePhrase("· {1} in estimated route tickets.", formatChf(recommendation.monthlySpend))
            val missingNote = if (recommendation.missingCount > 0) {
                val missingPhrase = tr(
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
                style = MaterialTheme.typography.bodySmall,
                color = colors.onSurfaceVariant,
            )

            if (profile.age == null || profile.covered == null) {
                Card(
                    colors = CardDefaults.cardColors(containerColor = colors.surface),
                    border = BorderStroke(1.dp, colors.outlineVariant),
                    shape = RoundedCornerShape(13.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text(
                            text = tr("Add your age and route coverage to compare eligible passes."),
                            style = MaterialTheme.typography.bodySmall,
                            color = colors.onSurfaceVariant,
                        )
                        FilledTonalButton(onClick = onEditProfile) {
                            Text(tr("Set travel profile"))
                        }
                    }
                }
            }

            if (alternatives.isNotEmpty()) {
                SectionDisclosureCard(
                    title = tr("Compare other options"),
                    badge = alternatives.size.toString(),
                    expanded = alternativesExpanded,
                    onToggle = onToggleAlternatives,
                ) {
                    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        alternatives.forEachIndexed { idx, offer ->
                            if (idx > 0) HorizontalDivider(color = colors.outlineVariant)
                            val title = localizedOfferLabel(offer)
                            Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    horizontalArrangement = Arrangement.SpaceBetween,
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = title,
                                        style = MaterialTheme.typography.bodyMedium,
                                        fontWeight = FontWeight.Bold,
                                        modifier = Modifier.weight(1f).padding(end = 8.dp),
                                    )
                                    Text(
                                        text = formatChf(offer.cost),
                                        style = MaterialTheme.typography.bodyMedium.copy(fontFeatureSettings = "tnum"),
                                        fontWeight = FontWeight.SemiBold,
                                    )
                                }
                                Text(
                                    text = offer.detail,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = colors.onSurfaceVariant,
                                )
                                val altViewDesc = farePhrase("View {1} on SBB", title)
                                TextButton(
                                    onClick = { onOpenUrl(offer.url) },
                                    contentPadding = PaddingValues(horizontal = 2.dp, vertical = 0.dp),
                                    modifier = Modifier.semantics { contentDescription = altViewDesc },
                                ) {
                                    Text(tr("View on SBB"))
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
                color = colors.onSurfaceVariant,
            )
        }

        val repeated = recommendation.repeatedRoute
        if (repeated != null) {
            Card(
                colors = CardDefaults.cardColors(containerColor = colors.surface),
                border = BorderStroke(1.dp, colors.outlineVariant),
                shape = RoundedCornerShape(13.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    Text(
                        text = farePhrase(
                            "{1} ↔ {2} on {3} of the last {4} days.",
                            repeated.from,
                            repeated.to,
                            repeated.dayCount,
                            30,
                        ),
                        style = MaterialTheme.typography.bodySmall,
                        fontWeight = FontWeight.Medium,
                    )
                    TextButton(
                        onClick = { onOpenUrl(SbbOffers.REGIONAL_TRAVELCARDS) },
                        contentPadding = PaddingValues(horizontal = 2.dp, vertical = 0.dp),
                    ) {
                        Text(
                            text = tr("Check monthly or yearly point-to-point and regional travelcard prices on SBB"),
                            style = MaterialTheme.typography.bodySmall,
                            fontWeight = FontWeight.SemiBold,
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun SectionDisclosureCard(
    title: String,
    badge: String? = null,
    expanded: Boolean,
    onToggle: () -> Unit,
    content: @Composable () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val stateText = tr(if (expanded) "Expanded" else "Collapsed")
    Card(
        colors = CardDefaults.cardColors(containerColor = colors.surface),
        border = BorderStroke(1.dp, colors.outlineVariant),
        shape = RoundedCornerShape(14.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 48.dp)
                    .clickable(role = Role.Button, onClick = onToggle)
                    .semantics { stateDescription = stateText }
                    .padding(horizontal = 14.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    modifier = Modifier.weight(1f),
                ) {
                    Text(
                        text = title,
                        style = MaterialTheme.typography.titleSmall,
                        fontWeight = FontWeight.SemiBold,
                    )
                    if (!badge.isNullOrBlank()) {
                        Text(
                            text = "· $badge",
                            style = MaterialTheme.typography.labelLarge,
                            color = colors.primary,
                        )
                    }
                }
                Icon(
                    imageVector = if (expanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                    contentDescription = null,
                    tint = colors.onSurfaceVariant,
                )
            }
            if (expanded) {
                HorizontalDivider(color = colors.outlineVariant)
                Column(modifier = Modifier.padding(14.dp)) {
                    content()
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
    val colors = MaterialTheme.colorScheme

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

    Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 44.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Checkbox) { hasHalfFare = !hasHalfFare },
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Checkbox(checked = hasHalfFare, onCheckedChange = null)
                Spacer(Modifier.width(8.dp))
                Text(
                    text = tr("I have a valid Half Fare Travelcard for this period"),
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                )
            }
            Text(
                text = tr("Select and save to show Half Fare ticket prices. Clear and save to show full fares."),
                style = MaterialTheme.typography.bodySmall,
                color = colors.onSurfaceVariant,
            )
        }

        HorizontalDivider(color = colors.outlineVariant)

        Row(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            OutlinedTextField(
                value = ageText,
                onValueChange = { ageText = it },
                label = { Text(farePhrase("Age ({1}+)", 16)) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                modifier = Modifier.weight(1f),
            )
            OutlinedTextField(
                value = monthsText,
                onValueChange = { monthsText = it },
                label = { Text(tr("Months to compare")) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                modifier = Modifier.weight(1f),
            )
        }

        if (showGroup) {
            OutlinedTextField(
                value = groupText,
                onValueChange = { groupText = it },
                label = { Text(tr("Group size")) },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                modifier = Modifier.fillMaxWidth(),
            )
        }

        if (showYouth) {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .defaultMinSize(minHeight = 44.dp)
                    .clip(RoundedCornerShape(8.dp))
                    .clickable(role = Role.Checkbox) { allUnder25 = !allUnder25 },
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Checkbox(checked = allUnder25, onCheckedChange = null)
                Spacer(Modifier.width(8.dp))
                Text(
                    text = farePhrase(
                        "Everyone is under {1} and travels together on every projected travel day",
                        25,
                    ),
                    style = MaterialTheme.typography.bodyMedium,
                )
            }
        }

        if (showSenior64) {
            Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(
                    text = tr("Eligible for the GA Senior rate?"),
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                )
                FlowRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(
                        selected = seniorEligibility == null,
                        onClick = { seniorEligibility = null },
                        label = { Text(tr("Select eligibility")) },
                    )
                    FilterChip(
                        selected = seniorEligibility == true,
                        onClick = { seniorEligibility = true },
                        label = { Text(tr("Yes")) },
                    )
                    FilterChip(
                        selected = seniorEligibility == false,
                        onClick = { seniorEligibility = false },
                        label = { Text(tr("No")) },
                    )
                }
            }
        }

        Row(
            modifier = Modifier
                .fillMaxWidth()
                .defaultMinSize(minHeight = 44.dp)
                .clip(RoundedCornerShape(8.dp))
                .clickable(role = Role.Checkbox) { covered = !covered },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Checkbox(checked = covered, onCheckedChange = null)
            Spacer(Modifier.width(8.dp))
            Text(
                text = tr("All routes are within the GA validity area"),
                style = MaterialTheme.typography.bodyMedium,
            )
        }

        if (covered) {
            Surface(
                color = colors.surfaceContainerLow,
                shape = RoundedCornerShape(12.dp),
                border = BorderStroke(1.dp, colors.outlineVariant),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(role = Role.Button) { saverExpanded = !saverExpanded }
                            .padding(horizontal = 12.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween,
                    ) {
                        Text(
                            text = tr("Saver Day Pass quotes"),
                            style = MaterialTheme.typography.bodyMedium,
                            fontWeight = FontWeight.SemiBold,
                        )
                        Icon(
                            imageVector = if (saverExpanded) Icons.Default.ExpandLess else Icons.Default.ExpandMore,
                            contentDescription = null,
                        )
                    }
                    if (saverExpanded) {
                        Column(
                            modifier = Modifier.padding(start = 12.dp, end = 12.dp, bottom = 12.dp),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Text(
                                text = tr("Optional. Enter quotes only if you expect those fares on the days you travel."),
                                style = MaterialTheme.typography.bodySmall,
                                color = colors.onSurfaceVariant,
                            )
                            Row(
                                modifier = Modifier.fillMaxWidth(),
                                horizontalArrangement = Arrangement.spacedBy(10.dp),
                            ) {
                                OutlinedTextField(
                                    value = saverFullText,
                                    onValueChange = { saverFullText = it },
                                    label = { Text(tr("Full fare (CHF)")) },
                                    singleLine = true,
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                    modifier = Modifier.weight(1f),
                                )
                                OutlinedTextField(
                                    value = saverHalfText,
                                    onValueChange = { saverHalfText = it },
                                    label = { Text(tr("Half Fare (CHF)")) },
                                    singleLine = true,
                                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                    modifier = Modifier.weight(1f),
                                )
                            }
                        }
                    }
                }
            }
        }

        Button(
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
                if (covered && ((saverFullText.isNotBlank() && (sFull == null || sFull <= 0.0)) ||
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
                        saver = if (covered && (sFull != null || sHalf != null)) {
                            SaverQuotes(full = sFull, half = sHalf)
                        } else null,
                    ),
                )
            },
        ) {
            Text(tr("Save profile"))
        }
    }
}

@Composable
private fun TripHistoryHeaderContent(
    tripsEmpty: Boolean,
    enabled: Boolean,
    prefillFrom: String,
    prefillTo: String,
    onAddManualTrip: (String, String, String, Double?, Double?) -> Boolean,
    onValidationError: (String) -> Unit,
) {
    val colors = MaterialTheme.colorScheme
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
                color = colors.onSurfaceVariant,
            )
        }
        if (enabled) {
            if (!addingManual) {
                OutlinedButton(onClick = { addingManual = true }) {
                    Icon(Icons.Default.Add, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(6.dp))
                    Text(tr("Confirm trip"))
                }
            } else {
                Surface(
                    color = colors.surfaceContainerLow,
                    shape = RoundedCornerShape(12.dp),
                    border = BorderStroke(1.dp, colors.outlineVariant),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    Column(
                        modifier = Modifier.padding(12.dp),
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            OutlinedTextField(
                                value = fromText,
                                onValueChange = { fromText = it },
                                label = { Text(tr("From")) },
                                singleLine = true,
                                modifier = Modifier.weight(1f),
                            )
                            OutlinedTextField(
                                value = toText,
                                onValueChange = { toText = it },
                                label = { Text(tr("To")) },
                                singleLine = true,
                                modifier = Modifier.weight(1f),
                            )
                        }
                        OutlinedTextField(
                            value = dateText,
                            onValueChange = { dateText = it },
                            label = { Text("YYYY-MM-DD") },
                            singleLine = true,
                            modifier = Modifier.fillMaxWidth(),
                        )
                        Row(
                            modifier = Modifier.fillMaxWidth(),
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            OutlinedTextField(
                                value = fullText,
                                onValueChange = { fullText = it },
                                label = { Text(tr("Full fare (CHF)")) },
                                singleLine = true,
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                modifier = Modifier.weight(1f),
                            )
                            OutlinedTextField(
                                value = halfText,
                                onValueChange = { halfText = it },
                                label = { Text(tr("Half Fare (CHF)")) },
                                singleLine = true,
                                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                                modifier = Modifier.weight(1f),
                            )
                        }
                        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            Button(
                                onClick = {
                                    val full = if (fullText.isBlank()) null else parseEditableFare(fullText)
                                    val half = if (halfText.isBlank()) null else parseEditableFare(halfText)
                                    if ((fullText.isNotBlank() && full == null) ||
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
                                Text(tr("Save fares"))
                            }
                            TextButton(onClick = { addingManual = false }) {
                                Text(tr("Cancel"))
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
    lookup: PublicFareLookup,
    onSaveFares: (Double?, Double?) -> Unit,
    onRemove: () -> Unit,
    onValidationError: (String) -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    val scope = rememberCoroutineScope()

    var fullText by remember(trip.id, trip.fare) { mutableStateOf(formatEditableFare(trip.fare)) }
    var halfText by remember(trip.id, trip.halfFare) { mutableStateOf(formatEditableFare(trip.halfFare)) }
    var isLookingUp by remember(trip.id) { mutableStateOf(false) }

    val timeCaption = remember(trip.departure, trip.date) {
        val millis = trip.departure?.let(::parseIsoInstantMillis)
        if (millis != null) "${trip.date} · ${swissHm(millis / 1000L)}" else trip.date
    }

    Card(
        colors = CardDefaults.cardColors(containerColor = colors.surface),
        border = BorderStroke(1.dp, colors.outlineVariant),
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text(
                text = "${trip.from} → ${trip.to}",
                style = MaterialTheme.typography.bodyLarge,
                fontWeight = FontWeight.Bold,
            )
            Text(
                text = timeCaption,
                style = MaterialTheme.typography.bodySmall,
                color = colors.onSurfaceVariant,
            )
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                OutlinedTextField(
                    value = fullText,
                    onValueChange = { fullText = it },
                    label = { Text(tr("Full fare (CHF)")) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    modifier = Modifier.weight(1f),
                )
                OutlinedTextField(
                    value = halfText,
                    onValueChange = { halfText = it },
                    label = { Text(tr("Half Fare (CHF)")) },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    modifier = Modifier.weight(1f),
                )
            }
            FlowRow(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                FilledTonalButton(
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
                    Text(tr("Save fares"))
                }
                if (trip.sections.isNotEmpty()) {
                    OutlinedButton(
                        enabled = !isLookingUp,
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
                            CircularProgressIndicator(modifier = Modifier.size(15.dp), strokeWidth = 2.dp)
                            Spacer(Modifier.width(6.dp))
                            Text(tr("Checking the fare…"))
                        } else {
                            Icon(Icons.Default.Search, contentDescription = null, modifier = Modifier.size(16.dp))
                            Spacer(Modifier.width(4.dp))
                            Text(tr("Look up public fare"))
                        }
                    }
                }
                val removeDescription = farePhrase("Remove {1} to {2} on {3}", trip.from, trip.to, trip.date)
                TextButton(
                    onClick = onRemove,
                    colors = ButtonDefaults.textButtonColors(contentColor = colors.error),
                    modifier = Modifier.semantics { contentDescription = removeDescription },
                ) {
                    Icon(Icons.Default.DeleteOutline, contentDescription = null, modifier = Modifier.size(18.dp))
                    Spacer(Modifier.width(4.dp))
                    Text(tr("Remove"))
                }
            }
        }
    }
}

@Composable
private fun ClearTripHistoryCard(
    onClearAll: () -> Unit,
) {
    val colors = MaterialTheme.colorScheme
    var confirming by rememberSaveable { mutableStateOf(false) }

    if (!confirming) {
        OutlinedButton(
            onClick = { confirming = true },
            colors = ButtonDefaults.outlinedButtonColors(contentColor = colors.error),
        ) {
            Icon(Icons.Default.DeleteOutline, contentDescription = null, modifier = Modifier.size(18.dp))
            Spacer(Modifier.width(6.dp))
            Text(tr("Clear trip history"))
        }
    } else {
        Card(
            colors = CardDefaults.cardColors(containerColor = colors.errorContainer.copy(alpha = 0.35f)),
            border = BorderStroke(1.dp, colors.error.copy(alpha = 0.4f)),
            shape = RoundedCornerShape(12.dp),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(modifier = Modifier.padding(14.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    text = tr("Remove all confirmed trips from this device?"),
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                )
                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    OutlinedButton(onClick = { confirming = false }) {
                        Text(tr("Cancel"))
                    }
                    Button(
                        onClick = {
                            confirming = false
                            onClearAll()
                        },
                        colors = ButtonDefaults.buttonColors(
                            containerColor = colors.error,
                            contentColor = colors.onError,
                        ),
                    ) {
                        Text(tr("Clear all trips"))
                    }
                }
            }
        }
    }
}
