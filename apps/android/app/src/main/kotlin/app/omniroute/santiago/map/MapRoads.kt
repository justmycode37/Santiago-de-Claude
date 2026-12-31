package app.omniroute.santiago.map

import android.content.Context
import android.util.Base64
import app.omniroute.santiago.kante.RoadsWire
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import java.io.IOException
import java.util.concurrent.Executor
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.Request

/**
 * The map's tiles for the shared rules, which lay buses on the roads in them (engine/rust/crates/rules,
 * vehicle_map/roads.rs). Which tiles, for how long, and what road a bus is on is decided there. Here are the files.
 */
internal class MapRoads(
    private val worker: Executor,
    /** The map on screen loads these files itself. Else a few are loaded for the buses in view, if they may be. */
    private val loads: Boolean,
    /** Offline, or data is to be saved: nothing is loaded for the buses. */
    private val isDear: () -> Boolean,
    /**
     * A file of the map; empty: there is no such tile; null: it cannot be had. True: it is only looked for on the
     * phone.
     */
    private val file: (String, Boolean) -> ByteArray?,
) {
    private val laying = AtomicBoolean()
    private var lookedAt = Long.MIN_VALUE
    private var last: FleetView? = null

    /** Which tiles the buses in [view] need, twice a second at most: one that failed is due again some time. */
    @Synchronized
    fun look(view: FleetView) {
        last = view
        if (view.nowMs - lookedAt !in 0 until LOOK_MS) ask(view)
    }

    private fun ask(view: FleetView) {
        val bounds = view.bounds?.takeIf { it.southWest.usable() && it.northEast.usable() } ?: return
        lookedAt = view.nowMs
        val at =
            view.at?.takeIf { it.usable() }?.let { listOf(it.lat, it.lon) }
                ?: listOf(
                    (bounds.southWest.lat + bounds.northEast.lat) / 2,
                    (bounds.southWest.lon + bounds.northEast.lon) / 2,
                )
        val question =
            RoadsWire.View(
                at = at,
                clock = view.nowMs / 1000.0,
                dear = !loads && view.isPublic && isDear(),
                loads = loads,
                public = view.isPublic,
                tilted = view.tilted,
                view = with(bounds) { listOf(southWest.lat, southWest.lon, northEast.lat, northEast.lon) },
                zoom = view.zoom,
            )
        for (wanted in RoadsWire.tiles(question)?.ask.orEmpty()) worker.execute { bring(wanted, view.nowMs) }
    }

    private fun bring(wanted: RoadsWire.Wanted, nowMs: Long) {
        val bytes = file(wanted.address, wanted.local)
        if (bytes != null) {
            val text = Base64.encodeToString(bytes, Base64.NO_WRAP)
            if (RoadsWire.file(RoadsWire.File(file = text, tile = wanted.tile)) == true) return
        }
        RoadsWire.failed(RoadsWire.Failed(clock = nowMs / 1000.0, tile = wanted.tile))
    }

    /** Ways wait to be laid, as a picture of the fleet says: after their tiles were asked for. */
    fun lay() {
        synchronized(this) { last?.let(::ask) }
        if (!laying.compareAndSet(false, true)) return
        worker.execute {
            try {
                while (RoadsWire.lay() == true) Unit
            } finally {
                laying.set(false)
            }
        }
    }

    companion object {
        private const val LOOK_MS = 500L
        private const val THREADS = 4

        private val threads by lazy {
            Executors.newFixedThreadPool(THREADS) { Thread(it, "map-roads").apply { isDaemon = true } }
        }

        /** With the files the map draws as well: the flat one [loads] them itself, the 3D view has another ground. */
        fun of(context: Context, loads: Boolean): MapRoads {
            val files by lazy { MapFiles.of(context) }
            val app = context.applicationContext
            return MapRoads(threads, loads, { MapKeep.isDear(app) }) { address, isLocal ->
                if (isLocal) files.here(address) else load(files, address)
            }
        }

        internal fun load(files: MapFiles, address: String): ByteArray? =
            try {
                if (files.hasJustFailed(address)) return null
                files.client.newCall(Request.Builder().url(address).build()).execute().use {
                    if (it.isSuccessful) it.body?.bytes() ?: ByteArray(0) else null
                }
            } catch (_: IOException) {
                null
            }
    }
}
