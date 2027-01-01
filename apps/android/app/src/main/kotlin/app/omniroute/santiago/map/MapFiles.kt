package app.omniroute.santiago.map

import android.content.Context
import android.util.Log
import app.omniroute.santiago.kante.MapFilesWire
import app.omniroute.santiago.kante.MapFilesWire.Outcome
import app.omniroute.santiago.kante.MapFilesWire.Shelf
import app.omniroute.santiago.network.SharedHttp
import app.omniroute.santiago.system.hasLocation
import app.omniroute.santiago.terrain.TerrainNet
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicLong
import okhttp3.Call
import okhttp3.Callback
import okhttp3.Dispatcher
import okhttp3.Interceptor
import okhttp3.OkHttpClient
import okhttp3.Protocol
import okhttp3.Request
import okhttp3.Response
import okhttp3.ResponseBody.Companion.toResponseBody

/**
 * The map's files on this phone, for tunnels, mountains and abroad. Which are kept, on which shelf and for how long,
 * and which go when the app may not know the position any more, is decided in Rust
 * (engine/rust/crates/rules/src/map_files.rs). Here are the folders and the network.
 *
 * All that loads files of the map does it through [client]: what is there is not loaded again, and what two ask for at
 * once is loaded once. A shelf is a folder in [root], a file has the date it was loaded, and an empty one says that
 * there is no such tile.
 */
internal class MapFiles(
    private val root: File,
    private val isLocated: () -> Boolean,
    network: OkHttpClient = SharedHttp.client,
    /**
     * Forgets what others keep of these files. Called with what tells of a place, and once more if that was cut off.
     */
    private val others: () -> Unit = {},
    private val now: () -> Long = System::currentTimeMillis,
) {
    /** Another try for a file that is there, but old. */
    private object Again

    /** Asked for before the map does, for a shelf of its own. */
    private class Ahead(val shelf: Shelf, val since: Int)

    private val io = Executors.newSingleThreadExecutor { Thread(it, "map-files").apply { isDaemon = true } }
    private val policy by lazy { MapFilesWire.policy(MapFilesWire.Access(located = true)) }

    /** Of the shelves: what is moved or deleted there, and [forgotten]. */
    private val shelves = Any()
    /** How often the position was forgotten: what was asked for before does not come to its shelves any more. */
    @Volatile private var forgotten = 0
    private val loading = HashMap<String, CountDownLatch>()
    private val askedAgain = ConcurrentHashMap.newKeySet<String>()
    /** When a file could not be loaded, by its name. */
    private val failures = ConcurrentHashMap<String, Long>()
    /** (much at first: with the first file it is looked whether there is too much) */
    private val written = AtomicLong(Long.MAX_VALUE / 2)

    val client: OkHttpClient =
        network
            .newBuilder()
            // (as many as MapLibre has by itself; those who wait for the same file count too)
            .dispatcher(Dispatcher().apply { maxRequestsPerHost = 20 })
            .apply { interceptors().add(0, Interceptor(::answer)) }
            .build()

    init {
        io.execute {
            root
                .listFiles { f -> f.name.startsWith(NEW) && !f.name.startsWith(PROCESS_TEMP_PREFIX) }
                ?.forEach(File::delete)
            sweep()
        }
    }

    private fun answer(chain: Interceptor.Chain): Response {
        val request = chain.request()
        val ahead = request.tag(Ahead::class.java)
        val since = ahead?.since ?: forgotten
        val file =
            if (request.method != "GET") null
            else MapFilesWire.file(MapFilesWire.File(request.url.toString(), isLocated()))
        if (file == null) return chain.proceed(request)
        val kept = if (ahead == null) file else file.copy(shelf = ahead.shelf)
        val isAgain = request.tag(Again::class.java) != null
        while (true) {
            if (!isAgain)
                there(request, kept)?.let {
                    return it
                }
            val other = synchronized(loading) { loading.putIfAbsent(kept.name, CountDownLatch(1)) } ?: break
            if (isAgain) throw IOException("It is on its way")
            while (!other.await(WAIT_MS, TimeUnit.MILLISECONDS)) {
                if (chain.call().isCanceled()) throw IOException("Canceled")
            }
        }
        try {
            // (it may have come between the look and the turn)
            (if (isAgain) null else there(request, kept))?.let {
                return it
            }
            var isLoaded = false
            try {
                return load(chain, kept, isAgain, since).also { isLoaded = it.isSuccessful || it.code == NOT_MODIFIED }
            } finally {
                if (isLoaded || chain.call().isCanceled()) failures.remove(kept.name) else failures[kept.name] = now()
            }
        } finally {
            synchronized(loading) { loading.remove(kept.name) }?.countDown()
        }
    }

    private fun find(name: String): File? =
        policy?.shelves?.map { File(File(root, it.wire), name) }?.firstOrNull(File::exists)

    /** The file, if it is on the phone (empty: there is no such tile): nothing is loaded for it. */
    fun here(address: String): ByteArray? {
        val kept = MapFilesWire.file(MapFilesWire.File(address, isLocated())) ?: return null
        return try {
            find(kept.name)?.readBytes()
        } catch (_: IOException) {
            null // (it went just now)
        }
    }

    /** Somebody just tried to load it in vain: who can do without it does not try again. */
    fun hasJustFailed(address: String): Boolean {
        val kept = MapFilesWire.file(MapFilesWire.File(address, isLocated())) ?: return false
        val at = failures[kept.name] ?: return false
        return now() - at in 0 until FAILED_MS
    }

    private fun there(request: Request, kept: MapFilesWire.Kept): Response? {
        val file = find(kept.name) ?: return null
        val bytes =
            try {
                file.readBytes()
            } catch (_: IOException) {
                return null // (it went just now)
            }
        val age = now() - file.lastModified()
        if (age !in 0..TimeUnit.SECONDS.toMillis(kept.oldAfterS) && askedAgain.add(kept.name)) loadAgain(request)
        return response(request, bytes)
    }

    private fun load(chain: Interceptor.Chain, kept: MapFilesWire.Kept, isAgain: Boolean, since: Int): Response {
        val old = if (isAgain) find(kept.name) else null
        val request = chain.request()
        val asked =
            if (old == null) request
            else request.newBuilder().header("If-Modified-Since", httpDate(old.lastModified())).build()
        val response = chain.proceed(asked)
        if (old != null && response.code == NOT_MODIFIED) {
            old.setLastModified(now())
            return response
        }
        val bytes =
            when (response.code) {
                OK -> response.use { it.body?.bytes() } ?: throw IOException("Empty answer")
                in policy?.nothing.orEmpty().map(Long::toInt) -> response.use { ByteArray(0) }
                else -> return response
            }
        keep(old?.parentFile?.name ?: kept.shelf.wire, kept.name, bytes, since)
        return response(request, bytes)
    }

    /** What the next one gets who asks for this file. */
    private fun loadAgain(request: Request) {
        client
            .newCall(Request.Builder().url(request.url).tag(Again::class.java, Again).build())
            .enqueue(
                object : Callback {
                    override fun onFailure(call: Call, e: IOException) = Unit // (the old one stays)

                    override fun onResponse(call: Call, response: Response) = response.close()
                },
            )
    }

    /** Whole or not at all. On a full disk it is loaded again another time. */
    private fun keep(shelf: String, name: String, bytes: ByteArray, since: Int) {
        var fresh: File? = null
        try {
            root.mkdirs()
            fresh = File.createTempFile(PROCESS_TEMP_PREFIX, null, root)
            fresh.writeBytes(bytes)
            synchronized(shelves) {
                if (since != forgotten && told.any { it.wire == shelf }) return
                val folder = File(root, shelf)
                folder.mkdirs()
                if (!fresh.renameTo(File(folder, name))) throw IOException("A file of the map could not be moved")
                File(folder, name).setLastModified(now())
            }
        } catch (e: IOException) {
            Log.i("map", "a file is not kept", e)
        } finally {
            fresh?.delete()
        }
        val most = policy?.trimAfterBytes ?: return
        if (written.addAndGet(bytes.size.toLong()) >= most) {
            written.set(0)
            io.execute(::trim)
        }
    }

    /**
     * All of these are to lie on a shelf of their own, and nothing else there. One after the other: the service is for
     * everybody. What fails is passed over, but not for ever: the network may be gone.
     *
     * @param isDear nothing is loaded now
     * @param isWanted false: somebody gave it up
     */
    fun keep(
        wanted: List<MapFilesWire.Wanted>,
        shelf: Shelf,
        isDear: () -> Boolean = { false },
        isWanted: () -> Boolean = { true },
    ): Outcome {
        val since = forgotten
        val folder = File(root, shelf.wire)
        val policy = policy ?: return Outcome.FAILED
        var failures = 0L
        for (w in wanted) {
            if (!isWanted()) return Outcome.FAILED
            if (File(folder, w.name).exists()) continue
            if (find(w.name) == null && isDear()) return Outcome.DEAR
            if (!isSettled(w, shelf, since, policy) && ++failures >= policy.failures) return Outcome.FAILED
        }
        if (failures > 0 || !isWanted()) return Outcome.FAILED
        val names = wanted.mapTo(HashSet()) { it.name }
        synchronized(shelves) {
            if (since != forgotten && shelf in told) return Outcome.FAILED
            val leftovers = MapFilesWire.policy(MapFilesWire.Access(isLocated()))?.leftovers
            val to = leftovers?.let { File(root, it.wire).apply { mkdirs() } }
            folder
                .listFiles { f -> f.name !in names }
                ?.forEach { if (to == null || !it.renameTo(File(to, it.name))) it.delete() }
        }
        return Outcome.DONE
    }

    /** One of them. False: it is to be tried again. (What the service refuses for good does not come another time.) */
    private fun isSettled(w: MapFilesWire.Wanted, shelf: Shelf, since: Int, policy: MapFilesWire.Policy): Boolean {
        val file = File(File(root, shelf.wire), w.name)
        try {
            if (find(w.name) == null) {
                val ask = Request.Builder().url(w.address).tag(Ahead::class.java, Ahead(shelf, since)).build()
                val response = client.newCall(ask).execute().use { it }
                if (!response.isSuccessful) return response.code.toLong() !in policy.again
            }
            // (it was there for another reason, or came for one)
            if (!file.exists()) keep(shelf.wire, w.name, (find(w.name) ?: return false).readBytes(), since)
        } catch (_: IOException) {
            return false // (no network, or it went just now)
        }
        return file.exists()
    }

    private fun trim() {
        val held =
            policy?.shelves.orEmpty().flatMap { shelf ->
                File(root, shelf.wire).listFiles().orEmpty().map {
                    MapFilesWire.Held(
                        bytes = it.length(),
                        name = it.name,
                        shelf = shelf,
                        time = it.lastModified() / 1e3,
                    )
                }
            }
        MapFilesWire.trim(held)?.forEach { File(File(root, it.shelf.wire), it.name).delete() }
    }

    /** The shelves that tell where somebody was. (Without the rules none is known to be harmless.) */
    private val told by lazy { MapFilesWire.policy(MapFilesWire.Access(located = false))?.forget ?: Shelf.entries }

    /**
     * The app may not know the position any more: what tells of it goes. The shelves leave their place at once and as a
     * whole; what is not deleted when the app ends is deleted when it starts.
     */
    fun forget() {
        io.execute {
            // (before there were shelves, the others kept something already)
            if (!root.exists() && root.mkdirs()) others()
            synchronized(shelves) {
                forgotten++
                for (shelf in told) {
                    val folder = File(root, shelf.wire)
                    if (folder.exists() && !folder.renameTo(File(root, GONE + UUID.randomUUID())))
                        folder.deleteRecursively()
                }
            }
            sweep()
        }
    }

    private fun sweep() {
        val gone = root.listFiles { f -> f.name.startsWith(GONE) }.orEmpty()
        if (gone.isEmpty()) return
        others()
        gone.forEach(File::deleteRecursively)
    }

    /** Waits until what was to be done with the shelves is done. */
    internal fun flushForTests() {
        io.submit {}.get()
    }

    companion object {
        private const val NEW = "new-"
        // Startup cleanup can overlap the first writes. Only discard partial files from earlier processes.
        private val PROCESS_TEMP_PREFIX = "$NEW${UUID.randomUUID()}-"
        private const val GONE = "gone-"
        private const val WAIT_MS = 100L
        private const val FAILED_MS = 20_000L
        private const val OK = 200
        private const val NO_CONTENT = 204
        private const val NOT_MODIFIED = 304

        @Volatile private var instance: MapFiles? = null

        /** The app's. Not in the cache folder, which Android clears when it likes, and in no backup. */
        fun of(context: Context): MapFiles =
            instance
                ?: synchronized(this) {
                    instance
                        ?: context.applicationContext.let { app ->
                            MapFiles(
                                    root = File(app.noBackupFilesDir, "map-files"),
                                    isLocated = app::hasLocation,
                                    others = { TerrainNet.forget(app.cacheDir) },
                                )
                                .also { instance = it }
                        }
                }

        private fun response(request: Request, bytes: ByteArray): Response =
            Response.Builder()
                .request(request)
                .protocol(Protocol.HTTP_1_1)
                .code(if (bytes.isEmpty()) NO_CONTENT else OK)
                .message("")
                .body(bytes.toResponseBody())
                .build()

        private fun httpDate(at: Long): String =
            SimpleDateFormat("EEE, dd MMM yyyy HH:mm:ss 'GMT'", Locale.US)
                .apply { timeZone = TimeZone.getTimeZone("GMT") }
                .format(Date(at))
    }
}
