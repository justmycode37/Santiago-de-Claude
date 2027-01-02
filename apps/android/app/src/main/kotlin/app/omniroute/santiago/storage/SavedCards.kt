package app.omniroute.santiago.storage

import android.content.Context
import app.omniroute.santiago.journeys.asPlanned
import app.omniroute.santiago.journeys.compact
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.plan
import app.omniroute.santiago.journeys.relaid
import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import java.io.DataInputStream
import java.io.DataOutputStream
import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption.ATOMIC_MOVE
import java.nio.file.StandardCopyOption.REPLACE_EXISTING
import kante.v1.Journey
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

internal data class SavedCard(
    val journey: Journey,
    val at: Int,
    val live: Boolean = journey.legsList.any { it.hasRide() && (it.ride.from.live || it.ride.to.live) },
    val fromBoarding: Boolean = false,
)

/** Only native protobuf decoding and encoding stay here. Rust admits the layout and chooses card flags. */
private fun Journey.layout(input: JSONObject): JSONObject? {
    val legs = JSONArray()
    for (leg in plan.legsList) {
        when {
            leg.hasWalk() -> legs.put(JSONObject.NULL)
            leg.hasRide() -> legs.put(JSONArray(listOf(leg.ride.tripId, leg.ride.serviceDate)))
            else -> return null
        }
    }
    input.put("legs", legs).put("ranges", JSONArray(said.ridesList.map { JSONArray(listOf(it.firstLeg, it.lastLeg)) }))
    return Rules.ask(RuleName.SAVED_TRIPS, JSONObject().put("layout", input)) as? JSONObject
}

internal fun SavedTrip.snapshot(journey: Journey, at: Int): SavedCard? {
    val boarding = journey.legsList.firstOrNull { it.hasRide() }?.ride?.from?.departure
    val request = JSONObject().put("dep", journey.dep).put("savedDep", dep).put("boarding", boarding)
    val layout = journey.layout(request) ?: return null
    return SavedCard(journey, at, fromBoarding = layout.getBoolean("board"))
}

private val disk = Dispatchers.IO.limitedParallelism(1)
private val saves = CoroutineScope(SupervisorJob() + disk)

/** A disposable local copy. Only the bookmark in the library is shared or backed up. */
internal class SavedCards(app: Context) {
    private val directory by lazy { File(app.noBackupFilesDir, "saved-cards") }

    private fun file(saved: SavedTrip): File? {
        if (!saved.id.matches(Regex("[a-z0-9]{1,16}"))) return null
        return File(directory, saved.id)
    }

    fun keep(ids: List<String>) = saves.launch {
        directory.listFiles()?.forEach { file -> if (file.name !in ids) file.delete() }
    }

    fun write(saved: SavedTrip, card: SavedCard?) = saves.launch {
        val file = file(saved) ?: return@launch
        if (card == null) {
            file.delete()
            return@launch
        }
        val compact = card.journey.compact() ?: return@launch
        val layout =
            compact.layout(JSONObject().put("board", card.fromBoarding).put("live", card.live)) ?: return@launch
        directory.mkdirs()
        val pending = File(directory, "${saved.id}.new")
        try {
            DataOutputStream(pending.outputStream().buffered()).use { out ->
                out.writeUTF(saved.trip.rides.orEmpty())
                out.writeInt(card.at)
                out.writeByte(layout.getInt("flags"))
                compact.writeTo(out)
            }
            Files.move(pending.toPath(), file.toPath(), ATOMIC_MOVE, REPLACE_EXISTING)
        } catch (_: IOException) {
            pending.delete() // The written bookmark can still be opened.
        }
    }

    suspend fun read(saved: SavedTrip): SavedCard? =
        withContext(disk) {
            try {
                file(saved)?.inputStream()?.use { stream ->
                    val input = DataInputStream(stream)
                    // Renewal keeps the ID. An interrupted save could leave the old timetable on disk.
                    val identity = JSONArray(listOf(input.readUTF(), saved.trip.rides))
                    val at = input.readInt()
                    val flags = input.readUnsignedByte()
                    // (the released version wrote it with its legs as they ran then)
                    val journey = Journey.parseFrom(input).relaid(asPlanned)
                    val layout =
                        journey.layout(JSONObject().put("flags", flags).put("identity", identity)) ?: return@use null
                    SavedCard(journey, at, live = layout.getBoolean("live"), fromBoarding = layout.getBoolean("board"))
                }
            } catch (_: IOException) {
                null
            }
        }
}
