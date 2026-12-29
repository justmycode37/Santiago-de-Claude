package app.omniroute.santiago.now

import android.content.Context
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import app.omniroute.santiago.search.coordinatePlace
import app.omniroute.santiago.storage.metres
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import kante.v1.Coord
import kante.v1.Place
import kante.v1.PlanOptions
import kante.v1.PlanResponse
import kotlin.math.abs
import kotlin.math.round
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking

/**
 * Last answers shown on the Now page, kept on this device so the page renders at once on reopen. Stored only while
 * "Remember searches" is on; cleared immediately when that setting is turned off, when search history is cleared, or
 * when location permission is revoked, and expired after 12 hours.
 */
internal class NowCache(private val directory: File) {
    private data class Entry(
        val key: String,
        val toId: String,
        val toLat: Double,
        val toLon: Double,
        val fromLat: Double,
        val fromLon: Double,
        val options: ByteArray,
        val lessOutside: Boolean,
        val eveningDay: String,
        val at: Int,
        val live: Boolean,
        val plan: ByteArray,
    ) {
        /** What it takes at most, here and in the file. */
        val bytes
            get() = plan.size + options.size + 3 * (key.length + toId.length + eveningDay.length) + FIELDS_BYTES
    }

    private val lock = Any()
    private var isWriting = false
    private var loaded = false
    private var entries = LinkedHashMap<String, Entry>()

    private val file: File
        get() = File(directory, FILE_NAME)

    private fun ensureLoadedLocked() {
        if (loaded) return
        loaded = true
        entries = readFromDisk(file)
    }

    /** Returns the cached snapshot if it is fresh (< 12 h) and matches destination, options, and location. */
    fun read(
        key: String,
        to: Place,
        from: Place?,
        options: PlanOptions,
        lessOutside: Boolean,
        evening: Evening?,
        now: Int,
        keep: Boolean,
    ): NowSnapshot? {
        if (!keep) return null
        val entry =
            synchronized(lock) {
                ensureLoadedLocked()
                entries[key]
            } ?: return null
        if (abs(now - entry.at) >= MAX_AGE_S) return null
        if (entry.lessOutside != lessOutside) return null
        if (entry.eveningDay != (evening?.day?.toString().orEmpty())) return null
        if (!entry.options.contentEquals(options.toByteArray())) return null
        if (!sameEnd(entry, to)) return null
        val cachedFrom = coord(entry.fromLat, entry.fromLon)
        if (from != null && from.hasPos()) {
            val threshold = if (evening == null) 200.0 else 500.0
            if (metres(cachedFrom, from.pos) >= threshold) return null
        }
        val plan =
            try {
                PlanResponse.parseFrom(entry.plan)
            } catch (_: IOException) {
                return null
            }
        val origin = from ?: coordinatePlace(cachedFrom, "Your location")
        val query = NowQuery(origin, to, options, lessOutside, evening)
        val answer = NowAnswer(query, plan, entry.live, page = 0)
        // Drop cached entries whose last viable connection has already gone.
        if (answer.read(now)?.selected == null) return null
        return NowSnapshot(answer, entry.at, stale = true)
    }

    /** Saves a fresh answer when [keep] is true; otherwise deletes any kept cache. */
    fun write(key: String, query: NowQuery, answer: NowAnswer, now: Int, keep: Boolean) {
        if (!keep) {
            clear()
            return
        }
        val fromPos = query.from.pos
        val toPos = query.to.pos
        val entry =
            Entry(
                key = key,
                toId = query.to.id,
                toLat = toPos.lat,
                toLon = toPos.lon,
                fromLat = round10m(fromPos.lat),
                fromLon = round10m(fromPos.lon),
                options = query.options.toByteArray(),
                lessOutside = query.lessOutside,
                eveningDay = query.evening?.day?.toString().orEmpty(),
                at = now,
                live = answer.live,
                plan = answer.plan.toByteArray(),
            )
        synchronized(lock) {
            ensureLoadedLocked()
            entries.remove(key)
            // (one that is too large by itself does not push out all the others)
            if (entry.bytes <= BUDGET) entries[key] = entry
            pruneLocked(now)
            persistLocked()
        }
    }

    /** Drops entries older than 12 hours when the app comes to the front. (Not at once: it reads the file first.) */
    fun dropExpired(now: Int) {
        ioScope.launch {
            synchronized(lock) {
                ensureLoadedLocked()
                val before = entries.size
                pruneLocked(now)
                if (entries.size != before) persistLocked()
            }
        }
    }

    /** Removes every cached answer from memory and disk immediately. */
    fun clear() {
        synchronized(lock) {
            loaded = true
            entries.clear()
            persistLocked()
        }
    }

    /** Waits until all that was to be written is on the disk (one after the other: two at once would share a file). */
    internal fun flushForTests() = runBlocking { ioScope.launch {}.join() }

    private fun pruneLocked(now: Int) {
        entries.entries.removeAll { abs(now - it.value.at) >= MAX_AGE_S }
        while (entries.size > MAX_ENTRIES || entries.values.sumOf { it.bytes } > BUDGET) {
            val first = entries.keys.firstOrNull() ?: break
            entries.remove(first)
        }
    }

    /** One write for all that changes until it begins: it takes what there is then. */
    private fun persistLocked() {
        if (isWriting) return
        isWriting = true
        ioScope.launch {
            val snapshot =
                synchronized(lock) {
                    isWriting = false
                    entries.values.toList()
                }
            writeToDisk(directory, file, snapshot)
        }
    }

    /** How many are kept, and what they take. */
    internal fun sizeForTests() = synchronized(lock) { entries.size to entries.values.sumOf { it.bytes } }

    companion object {
        const val MAX_AGE_S = 12 * 3600
        private const val MAX_ENTRIES = 12
        internal const val MAX_BYTES = 2 * 1024 * 1024
        /** More than the numbers and lengths of an entry take. */
        private const val FIELDS_BYTES = 128
        private const val BUDGET = MAX_BYTES - FIELDS_BYTES
        private const val VERSION = 1
        private const val FILE_NAME = "now-cache.bin"
        private const val SAME_END_M = 25.0

        private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO.limitedParallelism(1))

        @Volatile private var instance: NowCache? = null

        fun of(context: Context): NowCache {
            instance?.let {
                return it
            }
            return synchronized(this) {
                instance
                    ?: NowCache(File(context.applicationContext.noBackupFilesDir, "now-cache")).also { instance = it }
            }
        }

        fun clear(context: Context) {
            of(context).clear()
        }

        internal fun round10m(deg: Double): Double = round(deg * 1e4) / 1e4

        private fun sameEnd(entry: Entry, to: Place): Boolean {
            if (entry.toId != to.id) return false
            if (!to.hasPos()) return false
            return metres(coord(entry.toLat, entry.toLon), to.pos) < SAME_END_M
        }

        private fun writeToDisk(directory: File, target: File, snapshot: List<Entry>) {
            val pending = File(directory, "$FILE_NAME.new")
            if (snapshot.isEmpty()) {
                target.delete()
                pending.delete()
                return
            }
            directory.mkdirs()
            try {
                DataOutputStream(pending.outputStream().buffered()).use { out ->
                    out.writeInt(VERSION)
                    out.writeInt(snapshot.size)
                    for (e in snapshot) {
                        out.writeUTF(e.key)
                        out.writeUTF(e.toId)
                        out.writeDouble(e.toLat)
                        out.writeDouble(e.toLon)
                        out.writeDouble(e.fromLat)
                        out.writeDouble(e.fromLon)
                        out.writeInt(e.options.size)
                        out.write(e.options)
                        out.writeBoolean(e.lessOutside)
                        out.writeUTF(e.eveningDay)
                        out.writeInt(e.at)
                        out.writeBoolean(e.live)
                        out.writeInt(e.plan.size)
                        out.write(e.plan)
                    }
                }
                if (pending.length() > MAX_BYTES) {
                    pending.delete()
                    return
                }
                Files.move(pending.toPath(), target.toPath(), ATOMIC_MOVE, REPLACE_EXISTING)
            } catch (_: IOException) {
                pending.delete()
            }
        }

        private fun readFromDisk(target: File): LinkedHashMap<String, Entry> {
            val out = LinkedHashMap<String, Entry>()
            if (!target.isFile || target.length() !in 1L..MAX_BYTES.toLong()) return out
            try {
                DataInputStream(target.inputStream().buffered()).use { input ->
                    if (input.readInt() != VERSION) return out
                    val count = input.readInt().coerceIn(0, MAX_ENTRIES)
                    repeat(count) {
                        val key = input.readUTF()
                        val toId = input.readUTF()
                        val toLat = input.readDouble()
                        val toLon = input.readDouble()
                        val fromLat = input.readDouble()
                        val fromLon = input.readDouble()
                        val optLen = input.readInt()
                        if (optLen !in 0..65_536) return out
                        val options = ByteArray(optLen).also(input::readFully)
                        val lessOutside = input.readBoolean()
                        val eveningDay = input.readUTF()
                        val at = input.readInt()
                        val live = input.readBoolean()
                        val planLen = input.readInt()
                        if (planLen !in 0..MAX_BYTES) return out
                        val plan = ByteArray(planLen).also(input::readFully)
                        out[key] =
                            Entry(
                                key = key,
                                toId = toId,
                                toLat = toLat,
                                toLon = toLon,
                                fromLat = fromLat,
                                fromLon = fromLon,
                                options = options,
                                lessOutside = lessOutside,
                                eveningDay = eveningDay,
                                at = at,
                                live = live,
                                plan = plan,
                            )
                    }
                }
            } catch (_: IOException) {
                out.clear()
            }
            return out
        }
    }
}
