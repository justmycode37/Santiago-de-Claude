package app.omniroute.santiago.fares

import app.omniroute.santiago.kante.Rules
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

private const val DEFAULT_FARE_API = "https://transport.opendata.ch/v1/"
private val JSON_MEDIA_TYPE = "application/json; charset=utf-8".toMediaType()
private val SWISS_DATE_FMT = DateTimeFormatter.ofPattern("yyyy-MM-dd", Locale.ROOT).withZone(SWISS_ZONE)
private val SWISS_TIME_FMT = DateTimeFormatter.ofPattern("HH:mm", Locale.ROOT).withZone(SWISS_ZONE)

/**
 * Optional, strictly user-triggered public station-pair fare lookup matching `quoteTicket` in
 * `apps/web/src/app/journey-actions.ts`. Here are the requests; the answers are read by the shared rules
 * ([fareConnection], [fareQuote]).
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
        // (without the shared rules nobody could read the answer)
        if (sections.isEmpty() || !Rules.isThere) return null
        val matchedConnection = matchConnection(sections) ?: return null
        return quoteConnection(matchedConnection)
    }

    private suspend fun matchConnection(sections: List<FareSectionSpec>): String? {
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

        return executeText(request)?.let { fareConnection(it, sections) }
    }

    private suspend fun quoteConnection(connection: String): TicketFare? {
        val url = base.newBuilder().addPathSegment("fare").build()

        val request =
            Request.Builder()
                .url(url)
                .header("Accept", "application/json")
                .post(connection.toRequestBody(JSON_MEDIA_TYPE))
                .build()

        return executeText(request)?.let(::fareQuote)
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
