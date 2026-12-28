package app.omniroute.santiago.fares

import app.omniroute.santiago.network.SharedHttp
import java.io.IOException
import java.time.Instant
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.concurrent.TimeUnit
import kante.v1.Journey
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import org.json.JSONObject

private const val DEFAULT_FARE_API = "https://transport.opendata.ch/v1/"
private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()
private val SWISS_DATE_FMT = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.ROOT).withZone(SWISS_ZONE)
private val SWISS_TIME_FMT = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(SWISS_ZONE)
private val LEADING_ZEROS = Regex("^0+(?=\\d)")

/**
 * Optional, strictly user-triggered public station-pair fare lookup matching `quoteTicket` and `matchFareConnection` in
 * `apps/web/src/app/journey-actions.ts`.
 *
 * Queries `transport.opendata.ch/v1/connections` with only the transit boarding/alighting station UICs and timetabled
 * departure date/time, verifies an exact single-connection match across all ride sections (stops, scheduled timestamps,
 * and vehicle categories), and posts that matched timetable connection to `transport.opendata.ch/v1/fare` to obtain
 * 2nd-class CHF full and Half Fare quotes. Returns `null` whenever no exact single match or CHF price exists, without
 * guessing or assuming any fare. Requires no API keys or secrets.
 */
internal class PublicFareLookup(
    baseUrl: String = DEFAULT_FARE_API,
    http: OkHttpClient = SharedHttp.client,
) {
    private val base = baseUrl.trimEnd('/').toHttpUrl()
    private val client =
        http
            .newBuilder()
            .followRedirects(false)
            .followSslRedirects(false)
            .cookieJar(CookieJar.NO_COOKIES)
            .cache(null)
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(10, TimeUnit.SECONDS)
            .writeTimeout(10, TimeUnit.SECONDS)
            .callTimeout(10, TimeUnit.SECONDS)
            .build()

    suspend fun lookupJourney(journey: Journey): TicketFare? {
        val extracted = extractJourneyTrip(journey) ?: return null
        return lookupSections(extracted.sections)
    }

    suspend fun lookupSections(sections: List<FareSectionSpec>): TicketFare? {
        if (sections.isEmpty()) return null
        if (
            sections.any {
                it.fromStationId.isBlank() ||
                    it.toStationId.isBlank() ||
                    it.departureEpochSec <= 0L ||
                    it.arrivalEpochSec <= 0L
            }
        ) {
            return null
        }
        val matchedConnection = matchConnection(sections) ?: return null
        return quoteConnection(matchedConnection)
    }

    private suspend fun matchConnection(sections: List<FareSectionSpec>): JSONObject? {
        val first = sections.first()
        val last = sections.last()
        val depInstant = Instant.ofEpochSecond(first.departureEpochSec)

        val url =
            base
                .newBuilder()
                .addPathSegment("connections")
                .addQueryParameter("from", first.fromStationId)
                .addQueryParameter("to", last.toStationId)
                .addQueryParameter("date", SWISS_DATE_FMT.format(depInstant))
                .addQueryParameter("time", SWISS_TIME_FMT.format(depInstant))
                .addQueryParameter("limit", "5")
                .build()

        val request = Request.Builder().url(url).header("Accept", "application/json").get().build()

        val bodyText = executeText(request) ?: return null
        val root = runCatching { JSONObject(bodyText) }.getOrNull() ?: return null
        val connections = root.optJSONArray("connections") ?: return null

        val matches = mutableListOf<JSONObject>()
        for (cIdx in 0 until connections.length()) {
            val candidate = connections.optJSONObject(cIdx) ?: continue
            val candidateSections = candidate.optJSONArray("sections") ?: continue
            val rideSections = mutableListOf<JSONObject>()
            for (sIdx in 0 until candidateSections.length()) {
                val sec = candidateSections.optJSONObject(sIdx) ?: continue
                if (!sec.isNull("journey") && sec.optJSONObject("journey") != null) {
                    rideSections.add(sec)
                }
            }
            if (rideSections.size != sections.size) continue
            val allMatch =
                rideSections.indices.all { idx ->
                    val actual = rideSections[idx]
                    val expected = sections[idx]
                    val depObj = actual.optJSONObject("departure")
                    val arrObj = actual.optJSONObject("arrival")
                    val journeyObj = actual.optJSONObject("journey")
                    sameStopAndTime(depObj, expected.fromStationId, "departure", expected.departureEpochSec) &&
                        sameStopAndTime(arrObj, expected.toStationId, "arrival", expected.arrivalEpochSec) &&
                        (expected.category.isEmpty() || journeyObj?.optString("category") == expected.category)
                }
            if (allMatch) {
                matches.add(candidate)
            }
        }
        return matches.singleOrNull()
    }

    private fun sameStopAndTime(
        checkpoint: JSONObject?,
        expectedStationId: String,
        timeField: String,
        expectedEpochSec: Long,
    ): Boolean {
        if (checkpoint == null) return false
        val actualStationId =
            checkpoint.optJSONObject("station")?.optString("id").orEmpty().trim().replace(LEADING_ZEROS, "")
        val normalizedExpectedId = expectedStationId.trim().replace(LEADING_ZEROS, "")
        if (actualStationId.isEmpty() || actualStationId != normalizedExpectedId) return false
        val actualMillis = parseIsoInstantMillis(checkpoint.optString(timeField)) ?: return false
        return actualMillis / 1000L == expectedEpochSec
    }

    private suspend fun quoteConnection(connection: JSONObject): TicketFare? {
        val url = base.newBuilder().addPathSegment("fare").build()

        val request =
            Request.Builder()
                .url(url)
                .header("Accept", "application/json")
                .post(connection.toString().toRequestBody(JSON_MEDIA_TYPE))
                .build()

        val bodyText = executeText(request) ?: return null
        val data = runCatching { JSONObject(bodyText) }.getOrNull() ?: return null
        if (data.optString("currency") != "CHF") return null
        val second = data.optJSONObject("fares")?.optJSONObject("2nd") ?: return null

        val full =
            if (second.has("full") && !second.isNull("full")) {
                cleanFare(second.optDouble("full", Double.NaN))
            } else null
        val half =
            if (second.has("halfFare") && !second.isNull("halfFare")) {
                cleanFare(second.optDouble("halfFare", Double.NaN))
            } else null

        if (full == null && half == null) return null
        return TicketFare(fare = full, halfFare = half)
    }

    private suspend fun executeText(request: Request): String? = suspendCancellableCoroutine { cont ->
        val call = client.newCall(request)
        cont.invokeOnCancellation { call.cancel() }
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) cont.resume(null)
                }

                override fun onResponse(call: Call, response: Response) {
                    val payload = response.use { res ->
                        if (!res.isSuccessful) null else runCatching { res.body?.string() }.getOrNull()
                    }
                    if (cont.isActive) cont.resume(payload)
                }
            },
        )
    }
}
