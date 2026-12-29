package app.omniroute.santiago.i18n

import app.omniroute.santiago.network.SharedHttp
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.FormBody
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import org.json.JSONArray

/**
 * Limited, opt-in OkHttp client for Google Translate (`apps/web/src/translate.ts` `ENDPOINT`), restricted strictly to
 * static bundled UI keys from the allowlist and non-bundled target languages from `languages.json`.
 */
class GoogleTranslateClient(
    httpClient: OkHttpClient? = null,
    private val baseUrl: HttpUrl = DEFAULT_ENDPOINT,
) {
    // Build OkHttp lazily so bundled languages never initialize TLS/socket pools on the main thread.
    private val httpClient: OkHttpClient by lazy { httpClient ?: defaultOkHttpClient() }

    companion object {
        const val MAX_BATCH_ITEMS = 100
        const val MAX_BATCH_CHARS = 4500
        private const val MAX_RESPONSE_CHARS = 512 * 1024
        val DEFAULT_ENDPOINT: HttpUrl = "https://translate.googleapis.com/translate_a/t?client=gtx&sl=en".toHttpUrl()

        fun defaultOkHttpClient(): OkHttpClient =
            SharedHttp.newBuilder()
                .connectTimeout(8, TimeUnit.SECONDS)
                .readTimeout(10, TimeUnit.SECONDS)
                .writeTimeout(10, TimeUnit.SECONDS)
                .callTimeout(15, TimeUnit.SECONDS)
                .followRedirects(false)
                .followSslRedirects(false)
                .build()

        /**
         * Splits allowlisted keys into bounded batches (`<= 100` items and `<= 4500` characters per request), matching
         * `flush()` in `apps/web/src/translate.ts`.
         */
        fun partitionBatches(
            keys: Iterable<String>,
            maxItems: Int = MAX_BATCH_ITEMS,
            maxChars: Int = MAX_BATCH_CHARS,
        ): List<List<String>> {
            val batches = ArrayList<List<String>>()
            var current = ArrayList<String>()
            var chars = 0
            for (text in keys) {
                if (text.isEmpty() || text.length > maxChars) continue
                if (current.isNotEmpty() && (current.size >= maxItems || chars + text.length > maxChars)) {
                    batches.add(current)
                    current = ArrayList()
                    chars = 0
                }
                current.add(text)
                chars += text.length
            }
            if (current.isNotEmpty()) batches.add(current)
            return batches
        }
    }

    /**
     * Translates one bounded batch of static English UI keys into [language].
     *
     * Enforces all privacy invariants at the transport boundary:
     * 1. [consentGranted] must be `true`.
     * 2. [language] must NOT be a bundled language (`en`, `de`, `fr`, `it`) and must belong to [allowedLanguages].
     * 3. Every query string must literally belong to [staticKeyAllowlist] and pass [TranslateRules.isSafeStaticKey].
     * 4. Batch size is capped to [MAX_BATCH_ITEMS] and [MAX_BATCH_CHARS].
     */
    suspend fun translateBatch(
        language: String,
        queries: List<String>,
        staticKeyAllowlist: Set<String>,
        allowedLanguages: Set<String>,
        consentGranted: Boolean,
    ): Map<String, String> {
        if (!consentGranted) return emptyMap()
        if (isBundledLanguage(language) || !isAllowedLanguageCode(language, allowedLanguages)) return emptyMap()
        if (queries.isEmpty() || staticKeyAllowlist.isEmpty()) return emptyMap()

        // Hard transport-level allowlist filter: reject any dynamic, custom, stop, or unknown text.
        val safeBatch = ArrayList<String>(minOf(queries.size, MAX_BATCH_ITEMS))
        var totalChars = 0
        for (raw in queries) {
            if (safeBatch.size >= MAX_BATCH_ITEMS) break
            if (raw !in staticKeyAllowlist) continue
            if (!TranslateRules.isSafeStaticKey(raw) || !TranslateRules.isWorthTranslating(raw)) continue
            val maskedCheck = if (TranslateRules.hasPlaceholders(raw)) raw else TranslateRules.maskNumbers(raw).masked
            if (TranslateRules.isUnitsOrCodeOnly(maskedCheck)) continue
            if (safeBatch.isNotEmpty() && totalChars + raw.length > MAX_BATCH_CHARS) break
            if (raw.length > MAX_BATCH_CHARS) continue
            safeBatch.add(raw)
            totalChars += raw.length
        }
        if (safeBatch.isEmpty()) return emptyMap()

        val url =
            baseUrl
                .newBuilder()
                .setQueryParameter("client", "gtx")
                .setQueryParameter("sl", "en")
                .setQueryParameter("tl", language)
                .build()

        val form =
            FormBody.Builder(Charsets.UTF_8)
                .apply {
                    for (item in safeBatch) add("q", item)
                }
                .build()

        val request = Request.Builder().url(url).post(form).header("Accept", "application/json").build()

        val responseText = executeCancellable(request)
        return parseBatchResponse(language, safeBatch, responseText)
    }

    private suspend fun executeCancellable(request: Request): String = suspendCancellableCoroutine { continuation ->
        val call = httpClient.newCall(request)
        continuation.invokeOnCancellation { call.cancel() }
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (continuation.isActive) continuation.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    response.use { res ->
                        if (!continuation.isActive) return
                        if (!res.isSuccessful) {
                            continuation.resumeWithException(IOException("HTTP ${res.code}"))
                            return
                        }
                        val body = res.body
                        if (body == null) {
                            continuation.resumeWithException(IOException("Empty response"))
                            return
                        }
                        try {
                            val text =
                                body.charStream().use { reader ->
                                    val buf = CharArray(8192)
                                    val sb = StringBuilder()
                                    while (true) {
                                        val read = reader.read(buf)
                                        if (read < 0) break
                                        if (sb.length + read > MAX_RESPONSE_CHARS) {
                                            throw IOException("Response too large")
                                        }
                                        sb.append(buf, 0, read)
                                    }
                                    sb.toString()
                                }
                            if (continuation.isActive) continuation.resume(text)
                        } catch (e: IOException) {
                            if (continuation.isActive) continuation.resumeWithException(e)
                        }
                    }
                }
            },
        )
    }

    internal fun parseBatchResponse(
        language: String,
        sentBatch: List<String>,
        responseJson: String,
    ): Map<String, String> {
        val array =
            try {
                JSONArray(responseJson)
            } catch (e: Exception) {
                throw IOException("Malformed translation JSON", e)
            }
        if (array.length() != sentBatch.size) {
            throw IOException("Unexpected translation batch length: ${array.length()} != ${sentBatch.size}")
        }
        val out = LinkedHashMap<String, String>(sentBatch.size)
        for (i in sentBatch.indices) {
            val item = array.opt(i)
            val raw =
                when (item) {
                    is JSONArray -> if (item.length() > 0 && item.opt(0) is String) item.getString(0) else null
                    is String -> item
                    else -> null
                } ?: continue
            val cleaned = TranslateRules.cleanMachineTranslation(language, raw)
            if (cleaned.isNotEmpty()) {
                out[sentBatch[i]] = cleaned
            }
        }
        return out
    }
}
