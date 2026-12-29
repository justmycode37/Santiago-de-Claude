package app.omniroute.santiago.kante

import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.util.Log
import app.omniroute.santiago.network.SharedHttp
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Call
import okhttp3.Callback
import okhttp3.CookieJar
import okhttp3.Dispatcher
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import okhttp3.Response

/** Memory and storage gates for the on-device engine. Measured: docs/engine.md. */
internal object EngineRoom {
    /** (a phone sold with 4 GB says 3.7; below this, pass tighter working limits instead of locking it out) */
    const val SMALL_BYTES = 3_500_000_000L
    const val PLENTY_BYTES = 5_300_000_000L

    /** Headroom above Android's low-memory threshold to open the engine and to keep it open. */
    const val FREE_BYTES = 150_000_000L
    const val SPARE_BYTES = 80_000_000L

    /** To unpack a timetable the first time takes more for a moment (178 MB) than to open one that is unpacked. */
    const val UNPACK_BYTES = 250_000_000L

    /** For the timetable (14 MB), unpacked files (~100 MB), footpaths and line shapes, with margin. */
    const val STORAGE_BYTES = 200_000_000L

    /**
     * Every supported phone (Android 8.0+, including 2 GB, low-RAM and 32-bit) may open the engine when memory is free.
     */
    fun isIn(isSmall: Boolean, bytes: Long) = bytes > 0L

    /**
     * How much of the map one question may need before falling back to the server or estimated walks; 0: engine default
     * (300,000).
     */
    fun ways(isSmall: Boolean, bytes: Long) =
        when {
            isSmall || bytes < SMALL_BYTES -> 75_000
            bytes < PLENTY_BYTES -> 150_000
            else -> 0
        }

    /** Worker threads for the engine's Rayon pool: 1 on low-RAM / < 4 GB phones to limit stack and scratch memory. */
    fun threads(isSmall: Boolean, bytes: Long, cores: Int = Runtime.getRuntime().availableProcessors()): Int =
        if (isSmall || bytes < SMALL_BYTES) 1 else (cores - 2).coerceIn(1, 4)

    private fun left(app: Context): Long {
        val phone = app.getSystemService(ActivityManager::class.java) ?: return 0L
        val now = ActivityManager.MemoryInfo()
        phone.getMemoryInfo(now)
        return if (now.lowMemory) 0L else (now.availMem - now.threshold).coerceAtLeast(0L)
    }

    fun isFree(app: Context, isUnpacked: Boolean) = left(app) >= if (isUnpacked) FREE_BYTES else UNPACK_BYTES

    /**
     * The newest release in the engine's [folder] is unpacked, whole and for this app ([updatedMs]: when that was
     * installed). In doubt it is not: the library unpacks again what is cut off or laid out in another way, and needs
     * the memory for it. (base.sum is written last, and touched whenever it was opened: see [wasOpen].)
     */
    fun isUnpacked(folder: File, updatedMs: Long = 0): Boolean =
        folder.listFiles()?.filter(File::isDirectory)?.maxByOrNull(File::lastModified)?.let {
            val (kept, sum) = File(it, "base.kept") to File(it, "base.sum")
            kept.length() > 0 &&
                sum.length() == SUM_BYTES &&
                sum.lastModified() >= maxOf(kept.lastModified(), updatedMs)
        } == true

    /** The library has opened what lies in the folder of this [release]. */
    fun wasOpen(release: File) {
        File(release, "base.sum").takeIf { it.length() == SUM_BYTES }?.setLastModified(System.currentTimeMillis())
    }

    private const val SUM_BYTES = 8L

    /** (since Android 14 nobody tells an app on the screen that memory is short: it has to look) */
    fun isShort(app: Context) = left(app) < SPARE_BYTES
}

/**
 * The engine in the app, one for the process, with the files of [ENGINE]. Null only in JVM unit tests or without an
 * engine address. (In a debug build without its library it never opens.)
 */
internal object OwnEngine {
    private const val TAG = "Engine"
    private var isMade = false
    private var made: EngineSides? = null

    @Synchronized
    fun of(context: Context): EngineSides? {
        if (!isMade) {
            isMade = true
            made = make(context.applicationContext ?: context)
        }
        return made
    }

    private fun make(app: Context): EngineSides? {
        if (System.getProperty("java.vm.name") != "Dalvik" || ENGINE.isEmpty()) return null
        return EngineSides(
            local(app, ENGINE) ?: return null,
            // adb shell setprop log.tag.Engine DEBUG
            log = if (Log.isLoggable(TAG, Log.DEBUG)) { said -> Log.i(TAG, said) } else null,
        )
    }

    /** With the files of [server]. Defers cacheDir and memory inspection off the UI thread. */
    fun local(app: Context, server: String): LocalEngine? {
        val url = server.toHttpUrl()
        val dirName = "Kante/${url.host}_${url.port}"
        val folder = lazy { File(app.cacheDir, dirName) }
        val updatedMs by lazy {
            runCatching { app.packageManager.getPackageInfo(app.packageName, 0).lastUpdateTime }
                .getOrDefault(Long.MAX_VALUE)
        }
        return LocalEngine(
            LocalEngine.Parts(
                folderProvider = { folder.value },
                session = { dir, noted, now ->
                    val phone = app.getSystemService(ActivityManager::class.java)
                    val memory = ActivityManager.MemoryInfo().also { phone?.getMemoryInfo(it) }
                    val isSmall = phone?.isLowRamDevice ?: true
                    if (!EngineRoom.isIn(isSmall, memory.totalMem)) return@Parts null
                    EngineLibrary.open(
                        dir,
                        noted,
                        EngineRoom.threads(isSmall, memory.totalMem),
                        EngineRoom.ways(isSmall, memory.totalMem),
                        now,
                    )
                },
                get = EngineFiles(app, server)::get,
                hasRoom = { EngineRoom.isFree(app, EngineRoom.isUnpacked(folder.value, updatedMs)) },
                hasStorage = {
                    (folder.value.takeIf(File::exists)?.usableSpace ?: app.cacheDir.usableSpace) >=
                        EngineRoom.STORAGE_BYTES
                },
                log = { Log.i(TAG, it) },
                savesData = { EngineFiles.savesData(app) },
            ),
        )
    }
}

/** Fetches the engine's files and its live data from the server. */
internal class EngineFiles(private val app: Context, private val server: String) {
    private class Pause(val ms: Int)

    private val http by lazy {
        SharedHttp.newBuilder()
            // (many small pieces of the map at a time)
            .dispatcher(Dispatcher().apply { maxRequestsPerHost = 24 })
            .followRedirects(false)
            .followSslRedirects(false)
            .cookieJar(CookieJar.NO_COOKIES)
            .cache(null)
            // (however slowly the timetable comes: it ends once nothing has come for a while)
            .callTimeout(0, TimeUnit.SECONDS)
            .addInterceptor {
                val ms = it.request().tag(Pause::class.java)?.ms ?: 20_000
                it.withConnectTimeout(ms.coerceAtMost(8_000), TimeUnit.MILLISECONDS)
                    .withReadTimeout(ms, TimeUnit.MILLISECONDS)
                    .proceed(it.request())
            }
            .build()
    }

    suspend fun get(path: String, pauseMs: Int, etag: String?): EngineFile {
        if (savesData(app)) throw IOException("Data Saver is on")
        val request =
            Request.Builder()
                .url("$server/$path")
                .header("Cache-Control", "no-cache")
                .apply { if (!etag.isNullOrEmpty()) header("If-None-Match", etag) }
                .tag(Pause::class.java, Pause(pauseMs))
                .build()
        val call = http.newCall(request)
        return coroutineScope {
            // (one address of the server after the other may be tried: not that long for each)
            val late = launch {
                delay(pauseMs.toLong())
                call.cancel()
            }
            suspendCancellableCoroutine { waiting ->
                waiting.invokeOnCancellation { call.cancel() }
                call.enqueue(
                    object : Callback {
                        override fun onFailure(call: Call, e: IOException) {
                            late.cancel()
                            waiting.resumeWithException(e)
                        }

                        override fun onResponse(call: Call, response: Response) {
                            late.cancel()
                            val came = EngineClock.elapsedMs()
                            try {
                                waiting.resume(response.use { read(it, came) })
                            } catch (e: IOException) {
                                waiting.resumeWithException(e)
                            }
                        }
                    },
                )
            }
        }
    }

    private fun read(reply: Response, came: Long): EngineFile {
        val date = reply.headers.getDate("Date")?.time
        // (the app's clock goes by the server's; its answers used to say what time it is there)
        val isAnswer = reply.code == 200 || reply.code == 304
        if (isAnswer && date != null && reply.handshake != null && server == ENGINE) EngineClock.note(date, came)
        val data =
            if (reply.code != 200) ByteArray(0)
            else {
                val source = reply.body!!.source()
                if (source.request(MOST_BYTES + 1L)) throw IOException("Too long")
                source.buffer.readByteArray()
            }
        return EngineFile(reply.code, data, reply.header("ETag").orEmpty(), (date ?: 0) / 1000, came)
    }

    companion object {
        private const val MOST_BYTES = 64 shl 20

        /** With Data Saver on a metered network, do not download engine files against the person's wish. */
        fun savesData(app: Context): Boolean {
            val net = app.getSystemService(ConnectivityManager::class.java) ?: return false
            return net.isActiveNetworkMetered &&
                net.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
        }
    }
}
