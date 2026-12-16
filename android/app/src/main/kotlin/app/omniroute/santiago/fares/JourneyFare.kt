package app.omniroute.santiago.fares

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.CreditCard
import androidx.compose.material.icons.rounded.ExpandLess
import androidx.compose.material.icons.rounded.ExpandMore
import androidx.compose.material3.Button
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import app.omniroute.santiago.ui.Muted
import app.omniroute.santiago.ui.Toggle
import app.omniroute.santiago.ui.tr
import kante.v1.Journey
import kante.v1.Place
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

// ---- The fare of the journey on show, in the journey's footer: `fareRow` (src/app/journey-actions.ts) and the fare
//      optimizer's `tripForm` (src/extensions/fares/index.ts).
//      Trip history off: the public 2nd-class price at the traveller's rate, only when there is an SBB ticket link,
//      and nothing at all while it loads or when none is known. Trip history on: a row with the price (live, else
//      the one saved for the route) that opens a form to confirm the trip into the trip history. A trip is kept only
//      when the rider presses Confirm trip / Save fares; nothing is saved on Start.
//      The lookup runs on its own once the footer shows a journey with a ticket link, as on the web, and sends only
//      the rides' public station UICs, timetabled times and categories (PublicFareLookup): never the trip's ends as
//      places, the position, walks or anything kept on the device. One lookup per journey's rides, kept for this
//      process (FareQuotes), at most 10 s, cancelled with the footer. ----

/** A finished fare lookup: [fare] null when there is no price (no exact match, no CHF fare, offline, timed out). */
internal data class QuotedFare(val fare: TicketFare?)

/**
 * The public fare lookups of this process, by the journey's ride sections (the web keeps one per Journey object):
 * one request at a time for the same rides, the answer kept (also "no price") for the [capacity] most recent.
 * A lookup cancelled before it answered is not kept, so the next showing asks again.
 */
internal class FareQuoteCache(
    private val capacity: Int = 32,
    private val timeoutMillis: Long = 10_000L,
    private val lookup: suspend (List<FareSectionSpec>) -> TicketFare?,
) {
    private val lock = Any()
    private val done = object : LinkedHashMap<List<FareSectionSpec>, QuotedFare>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<List<FareSectionSpec>, QuotedFare>?): Boolean =
            size > capacity
    }
    private val pending = HashMap<List<FareSectionSpec>, CompletableDeferred<TicketFare?>>()

    fun cached(sections: List<FareSectionSpec>): QuotedFare? = synchronized(lock) { done[sections] }

    suspend fun quote(sections: List<FareSectionSpec>): TicketFare? {
        if (sections.isEmpty()) return null
        while (true) {
            var owner = false
            val deferred = synchronized(lock) {
                done[sections]?.let { return it.fare }
                pending[sections] ?: CompletableDeferred<TicketFare?>().also {
                    pending[sections] = it
                    owner = true
                }
            }
            if (!owner) {
                try {
                    return deferred.await()
                } catch (e: CancellationException) {
                    // the lookup we waited on was cancelled with its footer: ask ourselves, unless we are cancelled too
                    currentCoroutineContext().ensureActive()
                    continue
                }
            }
            try {
                val result = withTimeoutOrNull(timeoutMillis) { lookup(sections) }
                synchronized(lock) {
                    done[sections] = QuotedFare(result)
                    pending.remove(sections)
                }
                deferred.complete(result)
                return result
            } catch (e: Throwable) {
                synchronized(lock) { pending.remove(sections) }
                deferred.cancel()
                if (e is CancellationException) throw e
                synchronized(lock) { done[sections] = QuotedFare(null) }
                return null
            }
        }
    }
}

internal object FareQuotes {
    private val publicLookup by lazy { PublicFareLookup() }
    val shared = FareQuoteCache { sections -> publicLookup.lookupSections(sections) }
}

/** Whether the journey's fare is looked up at all: only with an SBB ticket link (`fareRow(!!ticket)`) and every
 *  ride's two ends and times known (`quoteTicket`). */
internal fun fareQuoteEligible(extracted: ExtractedJourneyTrip): Boolean =
    extracted.sbbUrl != null && extracted.sections.isNotEmpty()

internal enum class FareField { FULL, HALF }

internal fun TicketFare.amount(field: FareField): Double? = if (field == FareField.HALF) halfFare else fare
internal fun SavedPricingTrip.amount(field: FareField): Double? = if (field == FareField.HALF) halfFare else fare
internal fun RouteSavedFare.amount(field: FareField): Double? = if (field == FareField.HALF) halfFare else fare
internal fun rateField(hasHalfFare: Boolean): FareField = if (hasHalfFare) FareField.HALF else FareField.FULL
internal fun rateLabel(hasHalfFare: Boolean): String = if (hasHalfFare) "Half Fare" else "Full fare"

/** Trip history off: the price core shows (the quote at the traveller's rate), null for no row. */
internal fun coreFareAmount(quote: TicketFare?, hasHalfFare: Boolean, hasTicket: Boolean): Double? {
    if (!hasTicket) return null
    return quote?.amount(rateField(hasHalfFare))?.takeIf(::isValidFare)
}

/** What the trip form's row says (`showFare` in tripForm). */
internal data class TripFareSummary(
    /** The price shown; null: [fallback] instead. */
    val amount: Double?,
    /** "Half Fare" / "Full fare". */
    val rate: String,
    /** "2nd class" (live) or "Saved price" (the route's last saved price). */
    val caption: String,
    val live: Boolean,
    /** Without a price: "Check fare on SBB" (there is a ticket link) or "Trip fares". */
    val fallback: String,
    /** Under the form's title; null while a live price shows (the fields hold it). */
    val detail: String?,
    /** The date [detail]'s "Saved on {1}" names. */
    val savedDate: String?,
)

internal fun tripFareSummary(
    quote: TicketFare?,
    previous: RouteSavedFare?,
    hasHalfFare: Boolean,
    hasTicket: Boolean,
): TripFareSummary {
    val field = rateField(hasHalfFare)
    val liveAmount = quote?.amount(field)
    val live = isValidFare(liveAmount)
    val amount = if (live) liveAmount else previous?.amount(field)
    val known = isValidFare(amount)
    return TripFareSummary(
        amount = if (known) amount else null,
        rate = rateLabel(hasHalfFare),
        caption = if (live) "2nd class" else "Saved price",
        live = live,
        fallback = if (hasTicket) "Check fare on SBB" else "Trip fares",
        detail = when {
            live -> null
            known -> "Saved on {1}. Enter the price for this trip."
            else -> "Enter the price you paid, if known."
        },
        savedDate = if (!live && known) previous?.date else null,
    )
}

/** A field's text when the rider has not typed in it: the saved trip's fare, else the quote's. */
internal fun shownFieldText(saved: SavedPricingTrip?, quote: TicketFare?, field: FareField): String =
    formatEditableFare(if (saved != null) saved.amount(field) else quote?.amount(field))

/** A field of the form as it is when Confirm is pressed. */
internal data class FareInput(val text: String, val edited: Boolean)

/** A quick confirmation can come before the price: it waits for the quote when a field is still empty and untouched
 *  and nothing is saved for the trip yet (the web's `needsQuote`). */
internal fun needsQuoteBeforeConfirm(saved: SavedPricingTrip?, quote: QuotedFare?, full: FareInput, half: FareInput): Boolean =
    saved == null && quote == null && listOf(full, half).any { it.text.isBlank() && !it.edited }

/** Text the visible field cannot be saved with (the web form's number check: a price of 0 or more, two decimals). */
internal fun invalidFareText(text: String): Boolean {
    if (text.isBlank()) return false
    val value = parseEditableFare(text) ?: return true
    return roundMoney(value) != value
}

/** The fares a confirmation saves: what the rider typed (or cleared), else the quote's for an untouched empty field. */
internal fun confirmedFares(saved: SavedPricingTrip?, quote: TicketFare?, full: FareInput, half: FareInput): TicketFare {
    fun amount(input: FareInput, field: FareField): Double? =
        if (input.text.isNotBlank() || input.edited || saved != null) parseEditableFare(input.text)
        else quote?.amount(field)
    return TicketFare(fare = cleanFare(amount(full, FareField.FULL)), halfFare = cleanFare(amount(half, FareField.HALF)))
}

/** Confirms the trip into the trip history: only while Trip history is on, never on its own. */
internal fun confirmJourneyFare(
    store: FareHistoryStore,
    extracted: ExtractedJourneyTrip,
    historyEnabled: Boolean,
    fares: TicketFare,
): ConfirmOutcome {
    if (!historyEnabled) return ConfirmOutcome.UNAVAILABLE
    return store.confirmTrip(extracted, fare = fares.fare, halfFare = fares.halfFare, preserveExistingFaresWhenBlank = false)
}

internal fun confirmMessage(outcome: ConfirmOutcome): String = when (outcome) {
    ConfirmOutcome.SAVED -> "Trip saved to your trip history"
    ConfirmOutcome.DUPLICATE -> "Trip already saved"
    ConfirmOutcome.UPDATED -> "Saved fares updated"
    ConfirmOutcome.UNAVAILABLE -> "Could not save this trip on this device"
}

/**
 * The fare of the journey on show, for the journey's footer. [historyEnabled]: the fare optimizer's Trip history is
 * on (then the trip can be confirmed into it; off, only the public price shows, as core's row on the web).
 * [onSuggestions] adds the form's "Fare suggestions" button when given.
 */
@Composable
fun JourneyFare(
    journey: Journey,
    from: Place?,
    to: Place?,
    historyEnabled: Boolean,
    modifier: Modifier = Modifier,
    onSuggestions: (() -> Unit)? = null,
) {
    val context = LocalContext.current
    val store = remember(context) { FareHistoryStore.from(context) }
    val extracted = remember(journey, from, to) { extractJourneyTrip(journey, from, to) } ?: return
    val hasTicket = extracted.sbbUrl != null
    val eligible = fareQuoteEligible(extracted)
    val sections = extracted.sections

    // the quote: null while it is asked for; QuotedFare(null) once there is no price
    var quote by remember(sections, eligible) {
        mutableStateOf(if (eligible) FareQuotes.shared.cached(sections) else QuotedFare(null))
    }
    LaunchedEffect(sections, eligible) {
        if (eligible && quote == null) quote = QuotedFare(FareQuotes.shared.quote(sections))
    }
    val revision by FareHistoryRevision.updates.collectAsState()
    val hasHalfFare = remember(store, revision) { store.profile().hasHalfFare == true }

    if (!historyEnabled) {
        val amount = coreFareAmount(quote?.fare, hasHalfFare, hasTicket) ?: return
        val money = formatCompactChf(amount)
        val rate = tr(rateLabel(hasHalfFare))
        val second = tr("2nd class")
        Row(
            modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)
                .heightIn(min = 40.dp)
                .clearAndSetSemantics { contentDescription = "$money, $rate · $second" },
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(money, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
            Muted("$rate · $second", Modifier.weight(1f))
        }
        return
    }

    TripFareForm(
        store = store,
        extracted = extracted,
        hasTicket = hasTicket,
        eligible = eligible,
        quote = quote,
        onQuote = { quote = it },
        hasHalfFare = hasHalfFare,
        revision = revision,
        historyEnabled = historyEnabled,
        onSuggestions = onSuggestions,
        modifier = modifier,
    )
}

@Composable
private fun TripFareForm(
    store: FareHistoryStore,
    extracted: ExtractedJourneyTrip,
    hasTicket: Boolean,
    eligible: Boolean,
    quote: QuotedFare?,
    onQuote: (QuotedFare) -> Unit,
    hasHalfFare: Boolean,
    revision: Long,
    historyEnabled: Boolean,
    onSuggestions: (() -> Unit)?,
    modifier: Modifier,
) {
    val scope = rememberCoroutineScope()
    val enabledNow by rememberUpdatedState(historyEnabled)
    val quoteNow by rememberUpdatedState(quote)
    val id = extracted.id
    val saved = remember(store, revision, id) { store.findConfirmed(id) }
    val previous = remember(store, revision, extracted.from, extracted.to) { store.routeFare(extracted.from, extracted.to) }
    val summary = tripFareSummary(quote?.fare, previous, hasHalfFare, hasTicket)

    var expanded by rememberSaveable(id) { mutableStateOf(false) }
    var fullText by rememberSaveable(id) { mutableStateOf(shownFieldText(saved, quote?.fare, FareField.FULL)) }
    var halfText by rememberSaveable(id) { mutableStateOf(shownFieldText(saved, quote?.fare, FareField.HALF)) }
    var fullEdited by rememberSaveable(id) { mutableStateOf(false) }
    var halfEdited by rememberSaveable(id) { mutableStateOf(false) }
    var status by rememberSaveable(id) { mutableStateOf("") }
    var working by remember(id) { mutableStateOf(false) }

    // the fields follow the saved trip and the quote while the rider has not typed in them (showFare)
    LaunchedEffect(id, saved, quote) {
        if (!fullEdited) fullText = shownFieldText(saved, quote?.fare, FareField.FULL)
        if (!halfEdited) halfText = shownFieldText(saved, quote?.fare, FareField.HALF)
    }

    val visible = rateField(hasHalfFare)
    val money = summary.amount?.let(::formatCompactChf)
    val rate = tr(summary.rate)
    val caption = tr(summary.caption)
    val fallback = tr(summary.fallback)
    val optionsLabel = tr("Fare options")
    val expandedState = tr(if (expanded) "Expanded" else "Collapsed")

    Column(modifier.fillMaxWidth().padding(horizontal = 12.dp)) {
        Row(
            Modifier
                .fillMaxWidth()
                .heightIn(min = 48.dp)
                .clickable(role = Role.Button, onClickLabel = optionsLabel) { expanded = !expanded }
                .semantics(mergeDescendants = true) { stateDescription = expandedState }
                .padding(horizontal = 4.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            if (money != null) {
                Text(money, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                Muted("$rate · $caption", Modifier.weight(1f))
            } else {
                Text(fallback, Modifier.weight(1f), style = MaterialTheme.typography.bodyMedium, fontWeight = FontWeight.Medium)
            }
            Icon(if (expanded) Icons.Rounded.ExpandLess else Icons.Rounded.ExpandMore, contentDescription = null,
                tint = MaterialTheme.colorScheme.outline)
        }
        if (!expanded) return@Column

        Column(Modifier.fillMaxWidth().padding(horizontal = 4.dp, vertical = 6.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)) {
            summary.detail?.let { detail ->
                Muted(tr(detail).replace("{1}", summary.savedDate.orEmpty()))
            }
            val text = if (visible == FareField.HALF) halfText else fullText
            val label = tr(if (visible == FareField.HALF) "Half Fare (CHF)" else "Full fare (CHF)")
            OutlinedTextField(
                value = text,
                onValueChange = {
                    if (visible == FareField.HALF) { halfText = it; halfEdited = true } else { fullText = it; fullEdited = true }
                    if (status.isNotEmpty() && !working) status = ""
                },
                label = { Text(label) },
                singleLine = true,
                isError = invalidFareText(text),
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                modifier = Modifier.fillMaxWidth(),
            )
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Button(
                    enabled = !working,
                    onClick = {
                        if (working) return@Button
                        if (invalidFareText(text)) {
                            status = "Enter a price in CHF, such as 12.40."
                            return@Button
                        }
                        working = true
                        scope.launch {
                            try {
                                val savedNow = store.findConfirmed(id)
                                val full = FareInput(fullText, fullEdited)
                                val half = FareInput(halfText, halfEdited)
                                var result = quoteNow
                                if (needsQuoteBeforeConfirm(savedNow, result, full, half)) {
                                    status = "Checking the fare…"
                                    result = if (eligible) QuotedFare(FareQuotes.shared.quote(extracted.sections)) else QuotedFare(null)
                                    onQuote(result)
                                }
                                val outcome = confirmJourneyFare(store, extracted, enabledNow,
                                    confirmedFares(savedNow, result?.fare, full, half))
                                status = confirmMessage(outcome)
                                if (outcome != ConfirmOutcome.UNAVAILABLE) {
                                    fullEdited = false
                                    halfEdited = false
                                    val after = store.findConfirmed(id)
                                    fullText = shownFieldText(after, result?.fare, FareField.FULL)
                                    halfText = shownFieldText(after, result?.fare, FareField.HALF)
                                }
                            } finally {
                                working = false
                            }
                        }
                    },
                ) {
                    if (working) {
                        CircularProgressIndicator(Modifier.size(16.dp), strokeWidth = 2.dp)
                    } else {
                        Text(tr(if (saved != null) "Save fares" else "Confirm trip"))
                    }
                }
                if (onSuggestions != null) {
                    OutlinedButton(onClick = onSuggestions) { Text(tr("Fare suggestions")) }
                }
            }
            if (status.isNotEmpty()) {
                Text(
                    tr(status),
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    modifier = Modifier.semantics { liveRegion = LiveRegionMode.Polite },
                )
            }
        }
    }
}

/** Settings › Tickets and travelcards: the Half Fare switch, the rate a journey's price shows (src/settings.ts). */
@Composable
fun HalfFareSetting(modifier: Modifier = Modifier) {
    val context = LocalContext.current
    val store = remember(context) { FareHistoryStore.from(context) }
    val revision by FareHistoryRevision.updates.collectAsState()
    val on = remember(store, revision) { store.profile().hasHalfFare == true }
    var failed by remember { mutableStateOf(false) }
    Column(modifier.fillMaxWidth()) {
        Toggle("Half Fare Travelcard", on, "Show reduced prices on journeys.", Icons.Rounded.CreditCard) { checked ->
            failed = !store.setHalfFare(checked)
        }
        if (failed) {
            Muted(
                tr("Could not save your ticket preference."),
                Modifier.padding(horizontal = 20.dp, vertical = 4.dp).semantics { liveRegion = LiveRegionMode.Polite },
            )
        }
    }
}
