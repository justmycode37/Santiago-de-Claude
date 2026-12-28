package app.omniroute.santiago.kante

import android.app.ActivityManager
import android.content.Context
import android.net.ConnectivityManager
import android.os.Process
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

/** Whether a phone has the memory for the engine. Measured: docs/engine.md. */
internal object EngineRoom {
    /** (a phone sold with 4 GB says 3.7) */
    const val LEAST_BYTES = 3_500_000_000L
    const val PLENTY_BYTES = 5_300_000_000L

    /** What has to be free beyond the point at which Android begins to end apps, to open it and to go on with it. */
    const val FREE_BYTES = 450_000_000L
    const val SPARE_BYTES = 150_000_000L

    /** For the timetable (14 MB) and what is unpacked of it (100 MB), with something left. */
    const val STORAGE_BYTES = 300_000_000L

    fun isIn(isSmall: Boolean, bytes: Long) = !isSmall && bytes >= LEAST_BYTES

    /** How much of the map one question may need, beyond which the server answers it; 0: as the engine finds right. */
    fun ways(bytes: Long) = if (bytes >= PLENTY_BYTES) 0 else 150_000

    private fun left(app: Context): Long {
        val now = ActivityManager.MemoryInfo()
        app.getSystemService(ActivityManager::class.java).getMemoryInfo(now)
        return if (now.lowMemory) 0 else now.availMem - now.threshold
    }

    fun isFree(app: Context) = left(app) >= FREE_BYTES

    /** (since Android 14 nobody tells an app on the screen that memory is short: it has to look) */
    fun isShort(app: Context) = left(app) < SPARE_BYTES
}

/**
 * The engine in the app, one for the process, with the files of [ENGINE]. Null where it is not to run: on a phone with
 * little memory or of 32 bits, and in the tests. (In a build without its library it never opens.)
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

    /** With the files of [server]; null where this phone or this build has none. */
    fun local(app: Context, server: String): LocalEngine? {
        val phone = app.getSystemService(ActivityManager::class.java) ?: return null
        val memory = ActivityManager.MemoryInfo().also(phone::getMemoryInfo)
        if (!Process.is64Bit() || !EngineRoom.isIn(phone.isLowRamDevice, memory.totalMem)) return null
        val url = server.toHttpUrl()
        return LocalEngine(
            LocalEngine.Parts(
                folder = File(app.cacheDir, "Kante/${url.host}_${url.port}"),
                format = { EngineLibrary.format },
                open = { folder, release, base ->
                    folder.mkdirs()
                    val start = EngineClock.elapsedMs()
                    EngineLibrary.open(folder, release, base, EngineRoom.ways(memory.totalMem)).also {
                        if (it != null) Log.i(TAG, "Open, ${EngineClock.elapsedMs() - start} ms")
                    }
                },
                get = EngineFiles(app, server)::get,
                hasRoom = { EngineRoom.isFree(app) },
                hasStorage = { app.cacheDir.usableSpace >= EngineRoom.STORAGE_BYTES },
                log = { Log.i(TAG, it) },
            ),
        )
    }
}

/** Fetches the engine's files and its live data from the server. */
private class EngineFiles(private val app: Context, private val server: String) {
    private class Pause(val ms: Int)

    private val http by lazy {
        SharedHttp.newBuilder()
            // (many small pieces of the map at a time)
            .dispatcher(Dispatcher().apply { maxRequestsPerHost = 24 })
            .followRedirects(false)
            .followSslRedirects(false)
            .cookieJar(CookieJar.NO_COOKIES)
            .cache(null)
            .callTimeout(180, TimeUnit.SECONDS) // (what only trickles ends)
            .addInterceptor {
                val ms = it.request().tag(Pause::class.java)?.ms ?: 20_000
                it.withConnectTimeout(ms.coerceAtMost(8_000), TimeUnit.MILLISECONDS)
                    .withReadTimeout(ms, TimeUnit.MILLISECONDS)
                    .proceed(it.request())
            }
            .build()
    }

    /** With Data Saver on a mobile network the server does it all. */
    private fun savesData(): Boolean {
        val net = app.getSystemService(ConnectivityManager::class.java) ?: return false
        return net.isActiveNetworkMetered &&
            net.restrictBackgroundStatus == ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
    }

    suspend fun get(path: String, pauseMs: Int, etag: String?): EngineFile {
        if (savesData()) throw IOException("Data Saver is on")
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

    private companion object {
        const val MOST_BYTES = 64 shl 20
    }
}
