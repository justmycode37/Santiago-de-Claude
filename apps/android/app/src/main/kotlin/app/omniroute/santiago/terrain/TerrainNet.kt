package app.omniroute.santiago.terrain

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Log
import app.omniroute.santiago.network.SharedHttp
import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asExecutor
import kotlinx.coroutines.suspendCancellableCoroutine
import okhttp3.Cache
import okhttp3.CacheControl
import okhttp3.Call
import okhttp3.Callback
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response

/** Tile downloads over OkHttp with a disk cache, so revisits and a lost GL context reload without network. */
internal class TerrainNet(cacheDir: File, cacheBytes: Long) {
    private val client = tiles(cacheDir, cacheBytes)

    suspend fun fetch(key: TileKey): Fetched = fetchBaseTile(key, ::fetchTile)

    private suspend fun fetchTile(key: TileKey): Fetched =
        try {
            read(key, CacheControl.Builder().maxStale(7, TimeUnit.DAYS).build())
        } catch (e: IOException) {
            // Offline: an older cached copy is better than nothing.
            try {
                read(key, CacheControl.FORCE_CACHE)
            } catch (_: IOException) {
                throw e
            }
        }

    /**
     * A swissBUILDINGS3D file (BuildingLayer): the same cache and client. 403, 404 and 204 mean no file there (an empty
     * cell), not a failure.
     */
    suspend fun fetchBuildings(url: String, maxBytes: Int): Fetched =
        try {
            readUrl(url, maxBytes, CacheControl.Builder().maxStale(30, TimeUnit.DAYS).build())
        } catch (e: IOException) {
            try {
                readUrl(url, maxBytes, CacheControl.FORCE_CACHE)
            } catch (_: IOException) {
                throw e
            }
        }

    private suspend fun readUrl(url: String, maxBytes: Int, policy: CacheControl): Fetched =
        suspendCancellableCoroutine { cont ->
            val call = client.newCall(Request.Builder().url(url).cacheControl(policy).build())
            cont.invokeOnCancellation { io.execute { call.cancel() } }
            call.enqueue(
                object : Callback {
                    override fun onFailure(call: Call, e: IOException) {
                        if (cont.isActive) cont.resumeWithException(e)
                    }

                    override fun onResponse(call: Call, response: Response) {
                        val result =
                            try {
                                response.use {
                                    if (it.code == 403 || it.code == 404 || it.code == 204) Fetched.Absent
                                    else {
                                        if (!it.isSuccessful) throw IOException("Buildings HTTP ${it.code}")
                                        val body = it.body ?: throw IOException("Empty buildings file")
                                        if (body.contentLength() > maxBytes)
                                            throw IOException("Buildings file too large")
                                        val source = body.source()
                                        if (source.request(maxBytes + 1L)) throw IOException("Buildings file too large")
                                        Fetched.Bytes(source.buffer.readByteArray())
                                    }
                                }
                            } catch (e: IOException) {
                                if (cont.isActive) cont.resumeWithException(e)
                                return
                            }
                        if (cont.isActive) cont.resume(result)
                    }
                },
            )
        }

    private suspend fun read(key: TileKey, policy: CacheControl): Fetched = suspendCancellableCoroutine { cont ->
        val request = Request.Builder().url(key.url).cacheControl(policy).build()
        val call = client.newCall(request)
        cont.invokeOnCancellation { io.execute { call.cancel() } }
        call.enqueue(
            object : Callback {
                override fun onFailure(call: Call, e: IOException) {
                    if (cont.isActive) cont.resumeWithException(e)
                }

                override fun onResponse(call: Call, response: Response) {
                    val result =
                        try {
                            response.use { accept(key, it) }
                        } catch (e: IOException) {
                            if (cont.isActive) cont.resumeWithException(e)
                            return
                        }
                    if (cont.isActive) cont.resume(result)
                }
            },
        )
    }

    companion object {
        // The terrain screen can be opened again before a TLS close finishes.
        // Reuse the pool and cache for the process lifetime. Each scene cancels
        // only its own requests when its coroutine scope is disposed.
        private val io = Dispatchers.IO.asExecutor()
        private var shared: OkHttpClient? = null
        private const val TILES = "terrain-tiles"

        @Synchronized
        private fun tiles(cacheDir: File, cacheBytes: Long): OkHttpClient =
            shared
                ?: SharedHttp.newBuilder()
                    .cache(Cache(File(cacheDir, TILES), cacheBytes))
                    .connectTimeout(8, TimeUnit.SECONDS)
                    .readTimeout(15, TimeUnit.SECONDS)
                    .callTimeout(25, TimeUnit.SECONDS)
                    .retryOnConnectionFailure(true)
                    .build()
                    .also { shared = it }

        /** Which tiles are kept tells where somebody was. */
        @Synchronized
        fun forget(cacheDir: File) {
            try {
                shared?.cache?.evictAll() ?: File(cacheDir, TILES).deleteRecursively()
            } catch (e: IOException) {
                Log.w("terrain", "tiles could not be deleted", e)
            }
        }

        /** 400/404/204: the service has no tile there (outside its coverage), so do not retry. */
        fun accept(key: TileKey, response: Response): Fetched {
            if (response.code == 204 || response.code == 400 || response.code == 404) return Fetched.Absent
            // Includes 504, OkHttp's answer when FORCE_CACHE finds nothing.
            if (!response.isSuccessful) throw IOException("Tile HTTP ${response.code}")
            val body = response.body ?: throw IOException("Empty tile")
            val length = body.contentLength()
            if (length > key.layer.maxBytes) throw IOException("Tile too large")
            val source = body.source()
            if (source.request(key.layer.maxBytes + 1L)) throw IOException("Tile too large")
            return Fetched.Bytes(source.buffer.readByteArray())
        }
    }
}

internal object TerrainDecode {
    fun elevation(key: TileKey, bytes: ByteArray, maxSize: Int): DemTile {
        val options =
            BitmapFactory.Options().apply {
                inPreferredConfig = Bitmap.Config.ARGB_8888
                inPremultiplied = false
                inScaled = false
            }
        val bitmap =
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                ?: throw IOException("Unreadable elevation tile")
        try {
            val w = bitmap.width
            val h = bitmap.height
            require(w in 2..1024 && h == w) { "Unexpected elevation tile size" }
            val pixels = IntArray(w * h)
            bitmap.getPixels(pixels, 0, w, 0, 0, w, h)
            return Terrarium.decode(key.tile, pixels, w, h, maxSize)
        } finally {
            bitmap.recycle()
        }
    }

    /**
     * RGB 565 halves the memory of a map or photo tile; GL uploads it as is. [trueColour] keeps 8 bits a channel for
     * devices with room for it (TerrainTier.HIGH): no banding in lakes, sky reflections and smooth map fills.
     */
    fun imagery(bytes: ByteArray, trueColour: Boolean = false): Bitmap {
        val options =
            BitmapFactory.Options().apply {
                inPreferredConfig = if (trueColour) Bitmap.Config.ARGB_8888 else Bitmap.Config.RGB_565
                inScaled = false
            }
        val bitmap =
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options) ?: throw IOException("Unreadable map tile")
        if (bitmap.width !in 16..1024 || bitmap.height != bitmap.width || bitmap.width and (bitmap.width - 1) != 0) {
            bitmap.recycle()
            throw IOException("Unexpected map tile size")
        }
        return bitmap
    }
}
