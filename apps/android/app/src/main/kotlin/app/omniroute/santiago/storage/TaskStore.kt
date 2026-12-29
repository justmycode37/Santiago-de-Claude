package app.omniroute.santiago.storage

import android.content.Context
import android.util.AtomicFile
import app.omniroute.santiago.Panel
import java.io.File
import java.io.IOException
import java.util.UUID
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import santiago.android.v1.SessionPage
import santiago.android.v1.SessionPage.Type
import santiago.android.v1.SessionSnapshot

private const val EXPIRY = 12 * 60 * 60 * 1000L
private const val MAX_BYTES = 8 * 1024 * 1024
private const val CACHE_FILE = "planner.task"
private val disk = Dispatchers.IO.limitedParallelism(1)
private val saves = CoroutineScope(SupervisorJob() + disk)

/**
 * One short-lived, private, evictable snapshot. The random key goes in the Android task's state. A cold launch or
 * incoming shortcut cannot replay it. Large journey geometry must never be written into a Binder transaction.
 */
internal class TaskStore(context: Context) {
    private val app = context.applicationContext
    private val file by lazy { AtomicFile(File(app.cacheDir, CACHE_FILE)) }
    val key = UUID.randomUUID().toString()

    fun schedule(snapshot: SessionSnapshot?) = saves.launch {
        if (snapshot == null || snapshot.serializedSize > MAX_BYTES) {
            file.delete()
            return@launch
        }
        try {
            val stream = file.startWrite()
            try {
                snapshot.writeTo(stream)
                file.finishWrite(stream)
            } catch (e: IOException) {
                file.failWrite(stream)
            }
        } catch (_: IOException) {
            // Cache unavailable. Native settings, saved trips and the active
            // location service remain independent of this convenience copy.
        }
    }

    suspend fun restore(token: String?, now: Long = System.currentTimeMillis()): SessionSnapshot? {
        if (token == null) {
            // Cold launch never replays a prior task; delete any leftover copy on the
            // serialized disk queue so initialization finishes before the first frame.
            saves.launch { file.delete() }
            return null
        }
        return withContext(disk) {
            val snapshot =
                try {
                    file.openRead().use { input ->
                        if (input.channel.size() !in 1L..MAX_BYTES.toLong()) null else SessionSnapshot.parseFrom(input)
                    }
                } catch (_: IOException) {
                    null
                }
            if (snapshot == null || snapshot.key != token || now - snapshot.savedAtMs !in 0 until EXPIRY) {
                if (snapshot == null || snapshot.key == token) file.delete()
                return@withContext null
            }
            snapshot
        }
    }
}

internal fun Panel.savePage(sheetFraction: Float = 0f): SessionPage? {
    val page = SessionPage.newBuilder()
    if (sheetFraction in .1f..1f) page.sheetFraction = sheetFraction
    page.type =
        when (this) {
            Panel.Results -> Type.RESULTS
            Panel.Details -> Type.DETAILS
            Panel.FollowRide -> Type.FOLLOW
            Panel.Settings -> Type.SETTINGS
            Panel.Language -> Type.LANGUAGE
            Panel.Addons -> Type.ADDONS
            Panel.Saved -> Type.SAVED
            Panel.Menu -> Type.MENU
            Panel.Time -> Type.TIME
            Panel.Options -> Type.OPTIONS
            is Panel.Board -> {
                page.setPlace(station).setPlatform(filter.orEmpty()).setLocalOnly(localOnly)
                Type.BOARD
            }
            is Panel.TripInfo -> {
                page.setTrip(request).setPlatform(quayId.orEmpty()).setLocalOnly(localOnly)
                Type.TRIP
            }
            is Panel.Info -> {
                page.place = place
                Type.PLACE
            }
            // Never serialize an editable search, camera evidence or add-on form.
            else -> return null
        }
    return page.build()
}

internal fun SessionPage.restorePage(): Panel? =
    when (type) {
        Type.RESULTS -> Panel.Results
        Type.DETAILS -> Panel.Details
        Type.FOLLOW -> Panel.FollowRide
        Type.SETTINGS -> Panel.Settings
        Type.LANGUAGE -> Panel.Language
        Type.ADDONS -> Panel.Addons
        Type.SAVED -> Panel.Saved
        Type.MENU -> Panel.Menu
        Type.TIME -> Panel.Time
        Type.OPTIONS -> Panel.Options
        Type.BOARD -> if (hasPlace()) Panel.Board(place, platform.takeIf { it.isNotBlank() }, localOnly) else null
        Type.TRIP -> if (hasTrip()) Panel.TripInfo(trip, platform.takeIf { it.isNotBlank() }, localOnly) else null
        Type.PLACE -> if (hasPlace()) Panel.Info(place) else null
        else -> null
    }
