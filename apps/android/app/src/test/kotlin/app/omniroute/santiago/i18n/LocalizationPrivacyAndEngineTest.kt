package app.omniroute.santiago.i18n

import app.omniroute.santiago.SITE
import app.omniroute.santiago.kante.ENGINE
import java.io.ByteArrayInputStream
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.net.URI
import java.util.Collections
import java.util.concurrent.AbstractExecutorService
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import okhttp3.Dispatcher
import okhttp3.FormBody
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody
import org.json.JSONArray
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

private class MemoryAssetSource(
    private val files: Map<String, String>,
) : TranslationAssetSource {
    override fun list(path: String): List<String> {
        val prefix = if (path.isEmpty()) "" else "${path.trimEnd('/')}/"
        return files.keys
            .mapNotNull { key ->
                if (!key.startsWith(prefix)) null
                else key.removePrefix(prefix).substringBefore('/').takeIf { it.isNotEmpty() }
            }
            .distinct()
    }

    override fun open(path: String): InputStream {
        val content = files[path] ?: throw FileNotFoundException(path)
        return ByteArrayInputStream(content.toByteArray(Charsets.UTF_8))
    }
}

private class RepoAssetSource(private val repoRoot: File) : TranslationAssetSource {
    override fun list(path: String): List<String> {
        val dir = File(repoRoot, path)
        return dir.list()?.toList().orEmpty()
    }

    override fun open(path: String): InputStream {
        val candidates =
            listOf(
                File(repoRoot, path),
                File(repoRoot, "apps/android/app/build/santiagoAssets/$path"),
                File(repoRoot, "shared/$path"),
            )
        val found = candidates.firstOrNull { it.isFile } ?: throw FileNotFoundException(path)
        return found.inputStream()
    }
}

private class MemoryKeyValueStore : TranslationKeyValueStore {
    private val data = LinkedHashMap<String, String>()

    override fun get(key: String): String? = synchronized(data) { data[key] }

    override fun put(key: String, value: String?) =
        synchronized(data) {
            if (value == null) data.remove(key) else data[key] = value
            Unit
        }

    override fun keys(): Set<String> = synchronized(data) { data.keys.toSet() }
}

private class DirectExecutorService : AbstractExecutorService() {
    @Volatile private var terminated = false

    override fun shutdown() {
        terminated = true
    }

    override fun shutdownNow(): List<Runnable> {
        terminated = true
        return emptyList()
    }

    override fun isShutdown(): Boolean = terminated

    override fun isTerminated(): Boolean = terminated

    override fun awaitTermination(timeout: Long, unit: TimeUnit): Boolean = true

    override fun execute(command: Runnable) {
        command.run()
    }
}

private data class CapturedBatch(
    val targetLanguage: String?,
    val queries: List<String>,
)

class LocalizationPrivacyAndEngineTest {

    private val sampleLanguagesJson =
        """
        {
          "en": "English",
          "de": "German",
          "fr": "French",
          "it": "Italian",
          "es": "Spanish",
          "ja": "Japanese",
          "ar": "Arabic"
        }
        """
            .trimIndent()

    private val sampleAllowlist =
        listOf(
            "Saved",
            "Try again",
            "Directions",
            "{1} escalators",
            "in {1} min",
            "Reminder set for {1}",
            "Following your trip",
            "Arrived",
            "Platform",
            "Stop",
        )

    private fun testAssets(extraAllowlist: List<String> = emptyList()): MemoryAssetSource {
        val allKeys = JSONArray(sampleAllowlist + extraAllowlist).toString()
        val deJson =
            """
            {
              "Get ticket": "Billett lösen",
              "Saved": "Gespeichert",
              "Try again": "Erneut versuchen",
              "{1} escalators": "{1} Rolltreppen",
              "in {1} min": "in {1} min"
            }
            """
                .trimIndent()
        val frJson = """{"Get ticket": "Acheter un billet", "Saved": "Enregistré"}"""
        val itJson = """{"Get ticket": "Acquista biglietto", "Saved": "Salvato"}"""
        return MemoryAssetSource(
            mapOf(
                "languages.json" to sampleLanguagesJson,
                "translation-keys.json" to allKeys,
                "public/i18n-test123/de.json" to deJson,
                "public/i18n-test123/fr.json" to frJson,
                "public/i18n-test123/it.json" to itJson,
            ),
        )
    }

    private fun jsonOkResponse(request: Request, items: List<String>): Response {
        val body = JSONArray(items).toString()
        return Response.Builder()
            .request(request)
            .protocol(Protocol.HTTP_1_1)
            .code(200)
            .message("OK")
            .header("Content-Type", "application/json; charset=utf-8")
            .body(body.toResponseBody("application/json; charset=utf-8".toMediaType()))
            .build()
    }

    private fun extractFormQueries(request: Request): List<String> {
        val form = request.body as? FormBody ?: return emptyList()
        return (0 until form.size).filter { form.name(it) == "q" }.map { form.value(it) }
    }

    private fun findRepoRoot(): File? {
        var dir: File? = File("").absoluteFile
        repeat(5) {
            if (dir != null && File(dir, "shared/i18n/de.json").isFile) return dir
            dir = dir?.parentFile
        }
        return null
    }

    @Test
    fun offlineBundledDictionariesWorkWithoutInternetAndNeverCallGoogle() = runBlocking {
        val calls = AtomicInteger(0)
        val offlineHttp =
            OkHttpClient.Builder()
                .addInterceptor {
                    calls.incrementAndGet()
                    throw IOException("Internet unavailable")
                }
                .build()

        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val store = MemoryKeyValueStore()
            val engine =
                TranslationEngine(
                    assets = testAssets(),
                    store = store,
                    client = GoogleTranslateClient(offlineHttp),
                    scope = scope,
                    ioDispatcher = Dispatchers.Unconfined,
                    coalesceDelayMs = 0L,
                    saveCacheDelayMs = 0L,
                    retryDelayMs = 0L,
                )
            // Even if user previously opted in, bundled languages (en/de/fr/it) must stay 100% offline.
            engine.setMachineTranslationOptIn(true)

            engine.setLanguage("de")
            assertEquals("Billett lösen", engine.translate("Get ticket"))
            assertEquals("3 Rolltreppen", engine.format("{1} escalators", 3))
            assertEquals("Erinnerung für 14:35 gesetzt", engine.translate("Reminder set for 14:35"))
            assertEquals("Angekommen", engine.translate("Arrived"))
            assertEquals("Kante", engine.translate("Stand"))
            // Stop names and user strings pass through untouched.
            assertEquals("Zürich HB", engine.translate("Zürich HB"))

            engine.setLanguage("fr")
            assertEquals("Acheter un billet", engine.translate("Get ticket"))
            assertEquals("Quai", engine.translate("Stand"))

            engine.setLanguage("it")
            assertEquals("Acquista biglietto", engine.translate("Get ticket"))
            assertEquals("Corsia", engine.translate("Stand"))

            engine.setLanguage("en")
            assertEquals("Get ticket", engine.translate("Get ticket"))

            assertEquals("Bundled languages must make zero network requests", 0, calls.get())
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun realRepositoryDictionariesLoadOffline() = runBlocking {
        val root = findRepoRoot() ?: return@runBlocking
        val offlineHttp =
            OkHttpClient.Builder()
                .addInterceptor {
                    throw IOException("Offline")
                }
                .build()
        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val engine =
                TranslationEngine(
                    assets = RepoAssetSource(root),
                    store = MemoryKeyValueStore(),
                    client = GoogleTranslateClient(offlineHttp),
                    scope = scope,
                    ioDispatcher = Dispatchers.Unconfined,
                    coalesceDelayMs = 0L,
                    saveCacheDelayMs = 0L,
                    retryDelayMs = 0L,
                )
            engine.setLanguage("de")
            assertEquals("Billett lösen", engine.translate("Get ticket"))
            assertEquals("Wagen 4", engine.format("Coach {1}", 4))
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun privacyInvariantStrictlyBlocksStopCustomAndDynamicStringsAndRequiresOptIn() = runBlocking {
        val captured = Collections.synchronizedList(ArrayList<CapturedBatch>())
        val translationsEs =
            mapOf(
                "Saved" to "Guardado",
                "Try again" to "Intentar de nuevo",
                "{1} escalators" to "{1} escaleras mecánicas",
                "Reminder set for {1}" to "Recordatorio para las {1}",
            )
        val http =
            OkHttpClient.Builder()
                .addInterceptor { chain ->
                    val req = chain.request()
                    val queries = extractFormQueries(req)
                    captured.add(CapturedBatch(req.url.queryParameter("tl"), queries))
                    jsonOkResponse(req, queries.map { translationsEs[it] ?: "[$it]" })
                }
                .build()

        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val assets = testAssets()
            val store = MemoryKeyValueStore()
            val engine =
                TranslationEngine(
                    assets = assets,
                    store = store,
                    client = GoogleTranslateClient(http),
                    scope = scope,
                    ioDispatcher = Dispatchers.IO,
                    coalesceDelayMs = 15L,
                    saveCacheDelayMs = 0L,
                    retryDelayMs = 0L,
                )
            val allowlist = engine.staticAllowlist()

            // 1. Before opt-in: selecting Spanish must NEVER contact Google Translate.
            engine.setLanguage("es")
            assertEquals("Saved", engine.translateAsync("Saved", timeoutMs = 150L))
            assertEquals("Zürich HB", engine.translate("Zürich HB"))
            assertTrue("Zero network calls allowed before opt-in", captured.isEmpty())

            // 2. Opt in to Google machine translation.
            engine.setMachineTranslationOptIn(true)

            val privateAndDynamicInputs =
                listOf(
                    "Zürich HB",
                    "Bern Bahnhof",
                    "Genève Cornavin",
                    "Bahnhofstrasse 42, 8001 Zürich",
                    "Grandma's home",
                    "Walk to Alpenstrasse 17",
                    "Turn left onto Museumstrasse",
                    "46.94800, 7.44740",
                    "${SITE}#AbCdEf1234",
                    "secret.user@example.ch",
                    "620 m",
                    "CHF 16",
                    "IC 8",
                    "S12",
                )
            for (secret in privateAndDynamicInputs) {
                assertEquals("Private/dynamic text must stay untouched: $secret", secret, engine.translate(secret))
            }

            // Static allowlisted UI labels and number-masked static templates ARE translated.
            assertEquals("Guardado", engine.translateAsync("Saved"))
            assertEquals("Recordatorio para las 14:35", engine.translateAsync("Reminder set for 14:35"))
            // format() is synchronous and uses the current cache. Resolve this new
            // template first as the UI would, preserving the placeholder on the wire.
            assertEquals("{1} escaleras mecánicas", engine.translateAsync("{1} escalators"))
            assertEquals("2 escaleras mecánicas", engine.format("{1} escalators", 2))

            // Verify every single query sent on the wire:
            assertTrue("Expected at least one batch after opt-in", captured.isNotEmpty())
            val allSentQueries = captured.flatMap { it.queries }
            for (q in allSentQueries) {
                assertTrue("Wire query '$q' MUST be in static allowlist", q in allowlist)
                assertFalse("Raw dynamic time '14:35' must never be sent", q.contains("14:35"))
                for (secret in
                    listOf(
                        "Zürich",
                        "Bern",
                        "Genève",
                        "Bahnhofstrasse",
                        "Grandma",
                        "Alpenstrasse",
                        "Museumstrasse",
                        "46.948",
                        URI(ENGINE).host,
                        "example.ch",
                    )) {
                    assertFalse("Forbidden token '$secret' leaked in '$q'", q.contains(secret, ignoreCase = true))
                }
            }
            assertTrue(captured.all { it.targetLanguage == "es" })

            // 3. Direct transport-level defense-in-depth check on GoogleTranslateClient:
            val client = GoogleTranslateClient(http)
            val beforeDirect = captured.size
            val directOut =
                client.translateBatch(
                    language = "es",
                    queries = listOf("Zürich HB", "My secret note", "Try again", "46.94800, 7.44740"),
                    staticKeyAllowlist = allowlist,
                    allowedLanguages = engine.languageCatalog().keys,
                    consentGranted = true,
                )
            assertEquals(mapOf("Try again" to "Intentar de nuevo"), directOut)
            assertEquals(listOf("Try again"), captured[beforeDirect].queries)

            // Unlisted target language code is rejected before transport.
            val beforeInvalidLang = captured.size
            val rejectedLangOut =
                client.translateBatch(
                    language = "xx-evil",
                    queries = listOf("Saved"),
                    staticKeyAllowlist = allowlist,
                    allowedLanguages = engine.languageCatalog().keys,
                    consentGranted = true,
                )
            assertTrue(rejectedLangOut.isEmpty())
            assertEquals(beforeInvalidLang, captured.size)
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun cachesTranslationsOnDeviceForOfflineReuseAndClearsOnOptOut() = runBlocking {
        val networkCalls = AtomicInteger(0)
        val onlineHttp =
            OkHttpClient.Builder()
                .addInterceptor { chain ->
                    networkCalls.incrementAndGet()
                    val req = chain.request()
                    val queries = extractFormQueries(req)
                    jsonOkResponse(req, queries.map { if (it == "Saved") "Guardado" else "[$it]" })
                }
                .build()

        val store = MemoryKeyValueStore()
        val assets = testAssets()

        val scope1 = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val engine1 =
                TranslationEngine(
                    assets = assets,
                    store = store,
                    client = GoogleTranslateClient(onlineHttp),
                    scope = scope1,
                    ioDispatcher = Dispatchers.IO,
                    coalesceDelayMs = 10L,
                    saveCacheDelayMs = 5000L,
                    retryDelayMs = 0L,
                )
            engine1.setMachineTranslationOptIn(true)
            engine1.setLanguage("es")
            assertEquals("Guardado", engine1.translateAsync("Saved"))
            engine1.flushCacheNow()
        } finally {
            scope1.cancel()
        }
        assertTrue(networkCalls.get() >= 1)

        // New session completely offline: cached translation must still work without network.
        val offlineCalls = AtomicInteger(0)
        val offlineHttp =
            OkHttpClient.Builder()
                .addInterceptor {
                    offlineCalls.incrementAndGet()
                    throw IOException("Offline")
                }
                .build()

        val scope2 = CoroutineScope(SupervisorJob() + Dispatchers.Unconfined)
        try {
            val engine2 =
                TranslationEngine(
                    assets = assets,
                    store = store,
                    client = GoogleTranslateClient(offlineHttp),
                    scope = scope2,
                    ioDispatcher = Dispatchers.Unconfined,
                    coalesceDelayMs = 0L,
                    saveCacheDelayMs = 0L,
                    retryDelayMs = 0L,
                )
            assertTrue(engine2.machineTranslationOptIn)
            engine2.setLanguage("es")
            assertEquals("Guardado", engine2.translate("Saved"))

            // Revoking opt-in wipes cached machine translations and reverts to English.
            engine2.setMachineTranslationOptIn(false)
            assertFalse(engine2.machineTranslationOptIn)
            assertEquals("Saved", engine2.translate("Saved"))
        } finally {
            scope2.cancel()
        }
    }

    @Test
    fun partitionsBoundedBatchesAndCancelsSupersededLanguageRequests() = runBlocking {
        val extraKeys = (1..230).map { "Static label option $it for menu" }
        val batches = GoogleTranslateClient.partitionBatches(extraKeys)
        assertEquals(3, batches.size)
        for (b in batches) {
            assertTrue(b.size <= GoogleTranslateClient.MAX_BATCH_ITEMS)
            assertTrue(b.sumOf { it.length } <= GoogleTranslateClient.MAX_BATCH_CHARS)
        }

        // Verify char-limit splitting when strings are long (< 400 chars each, > 4500 total).
        val longKeys = (1..30).map { "A".repeat(200) + " label $it" }
        val charBatches = GoogleTranslateClient.partitionBatches(longKeys)
        assertTrue(charBatches.size >= 2)
        for (b in charBatches) {
            assertTrue(b.sumOf { it.length } <= GoogleTranslateClient.MAX_BATCH_CHARS)
        }

        // Verify in-flight request cancellation / generation isolation on rapid language switch.
        val startedEs = CountDownLatch(1)
        val releaseEs = CountDownLatch(1)
        val slowHttp =
            OkHttpClient.Builder()
                .addInterceptor { chain ->
                    val req = chain.request()
                    val queries = extractFormQueries(req)
                    if (req.url.queryParameter("tl") == "es") {
                        startedEs.countDown()
                        releaseEs.await(2, TimeUnit.SECONDS)
                        if (chain.call().isCanceled()) throw IOException("Canceled")
                        jsonOkResponse(req, queries.map { "ES:$it" })
                    } else {
                        jsonOkResponse(req, queries.map { "JA:$it" })
                    }
                }
                .build()

        val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
        try {
            val store = MemoryKeyValueStore().apply { put(TranslationEngine.OPT_IN_KEY, "true") }
            val engine =
                TranslationEngine(
                    assets = testAssets(),
                    store = store,
                    client = GoogleTranslateClient(slowHttp),
                    scope = scope,
                    ioDispatcher = Dispatchers.IO,
                    coalesceDelayMs = 5L,
                    saveCacheDelayMs = 0L,
                    retryDelayMs = 0L,
                )
            engine.setLanguage("es")
            engine.translate("Saved")
            assertTrue("Expected Spanish request to start", startedEs.await(2, TimeUnit.SECONDS))

            // Switch immediately to offline German before Spanish finishes.
            engine.setLanguage("de")
            releaseEs.countDown()
            delay(60L)

            assertEquals("de", engine.currentLanguage)
            assertEquals("Gespeichert", engine.translate("Saved"))
        } finally {
            releaseEs.countDown()
            scope.cancel()
        }
    }

    @Test
    @OptIn(ExperimentalCoroutinesApi::class)
    fun returningBetweenBatchesDoesNotRetryTheFirstBatchEarly() {
        val dispatcher = StandardTestDispatcher()
        val scope = TestScope(dispatcher)
        try {
            lateinit var engine: TranslationEngine
            val batches = mutableListOf<List<String>>()
            val offline =
                OkHttpClient.Builder()
                    .dispatcher(Dispatcher(DirectExecutorService()))
                    .addInterceptor { chain ->
                        batches.add(extractFormQueries(chain.request()))
                        if (batches.size == 2) {
                            engine.setForeground(false)
                            engine.setForeground(true)
                        }
                        throw IOException("Offline")
                    }
                    .build()
            val keys =
                List(GoogleTranslateClient.MAX_BATCH_ITEMS + 1) { "Station label " + ('a' + it / 26) + ('a' + it % 26) }
            engine =
                TranslationEngine(
                    assets = testAssets(keys),
                    store = MemoryKeyValueStore().apply { put(TranslationEngine.OPT_IN_KEY, "true") },
                    client = GoogleTranslateClient(offline),
                    scope = scope,
                    ioDispatcher = dispatcher,
                    coalesceDelayMs = 15L,
                    retryDelayMs = 250L,
                )
            engine.setLanguage("es")
            scope.runCurrent()
            keys.forEach { engine.translate(it) }
            scope.advanceTimeBy(15L)
            scope.runCurrent()
            assertEquals(2, batches.size)
            assertTrue(batches.flatten().containsAll(keys))
            scope.advanceTimeBy(249L)
            scope.runCurrent()
            assertEquals(2, batches.size)
            scope.advanceTimeBy(16L)
            scope.runCurrent()
            assertEquals(batches.take(2), batches.drop(2))
        } finally {
            scope.cancel()
        }
    }

    @Test
    fun pausesRetriesWhileBackgroundedRespectsCooldownAndResumesAfterCooldown() =
        checkRetryCooldown(failedInBackground = false)

    @Test fun aFailureAfterLeavingTheAppAlsoRespectsCooldownOnReturn() = checkRetryCooldown(failedInBackground = true)

    @OptIn(ExperimentalCoroutinesApi::class)
    private fun checkRetryCooldown(failedInBackground: Boolean) {
        val attempts = AtomicInteger(0)
        val offlineHttp =
            OkHttpClient.Builder()
                .dispatcher(Dispatcher(DirectExecutorService()))
                .addInterceptor {
                    attempts.incrementAndGet()
                    throw IOException("Offline")
                }
                .build()

        val dispatcher = StandardTestDispatcher()
        val scope = TestScope(dispatcher)
        try {
            val store = MemoryKeyValueStore().apply { put(TranslationEngine.OPT_IN_KEY, "true") }
            val engine =
                TranslationEngine(
                    assets = testAssets(),
                    store = store,
                    client = GoogleTranslateClient(offlineHttp),
                    scope = scope,
                    ioDispatcher = dispatcher,
                    coalesceDelayMs = 15L,
                    saveCacheDelayMs = 0L,
                    retryDelayMs = 250L,
                )
            engine.setLanguage("es")
            engine.translate("Saved")
            scope.runCurrent()
            if (failedInBackground) engine.setForeground(false)
            scope.advanceTimeBy(15L)
            scope.runCurrent()
            assertEquals("Expected initial attempt", 1, attempts.get())
            assertTrue("Expected failure state after initial attempt", engine.state.value.failed)

            // Rapid background/reopen inside unelapsed cooldown must not add an immediate extra request.
            engine.setForeground(false)
            engine.setForeground(true)
            scope.advanceTimeBy(249L)
            scope.runCurrent()
            assertEquals("Rapid reopen must respect unelapsed cooldown", 1, attempts.get())

            // Background past multiple retry intervals must pause retries.
            engine.setForeground(false)
            scope.advanceTimeBy(1_000L)
            scope.runCurrent()
            assertEquals("Background must pause retries", 1, attempts.get())
            assertTrue(engine.state.value.failed)

            // Returning after cooldown elapsed retries failed keys promptly.
            engine.setForeground(true)
            scope.advanceTimeBy(15L)
            scope.runCurrent()
            assertEquals("Expected retry on foreground return", 2, attempts.get())
        } finally {
            scope.cancel()
        }
    }
}
