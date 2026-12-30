package app.omniroute.santiago.storage

import android.content.Context
import app.omniroute.santiago.journeys.departure
import app.omniroute.santiago.journeys.held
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
import kante.v1.Leg
import kante.v1.RideLeg
import kante.v1.Walk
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
    for (leg in legsList) {
        when {
            leg.hasWalk() -> legs.put(JSONObject.NULL)
            leg.hasRide() -> legs.put(JSONArray(listOf(leg.ride.tripId, leg.ride.serviceDate)))
            else -> return null
        }
    }
    input
        .put("legs", legs)
        .put("held", JSONArray(held.legsList.map { it.hasRide() }))
        .put("ranges", JSONArray(said.ridesList.map { JSONArray(listOf(it.firstLeg, it.lastLeg)) }))
    return Rules.ask(RuleName.SAVED_TRIPS, JSONObject().put("layout", input)) as? JSONObject
}

internal fun SavedTrip.snapshot(journey: Journey, at: Int): SavedCard? {
    val boarding = journey.legsList.firstOrNull { it.hasRide() }?.ride?.from?.departure
    val request = JSONObject().put("dep", journey.dep).put("savedDep", dep).put("boarding", boarding)
    val layout = journey.held().layout(request) ?: return null
    return SavedCard(journey, at, fromBoarding = layout.getBoolean("board"))
}

/** Keep the engine's original walks and the calls needed for live updates. A walk may start at a private GPS fix. */
private fun Journey.forCard(): Journey {
    val card = Journey.newBuilder().setDep(dep).setArr(arr).setHeld(held().held)
    if (hasSaid()) card.setSaid(said)
    for (leg in legsList) {
        val part = Leg.newBuilder()
        if (leg.hasRide()) {
            val r = leg.ride
            part.setRide(
                RideLeg.newBuilder()
                    .setTripId(r.tripId)
                    .setServiceDate(r.serviceDate)
                    .setLine(r.line)
                    .setFrom(r.from)
                    .setTo(r.to)
                    .setCancelled(r.cancelled)
                    .setStayOnBoard(r.stayOnBoard)
                    .setOnboard(r.onboard),
            )
        } else if (leg.hasWalk()) {
            val w = leg.walk
            part.setWalk(
                Walk.newBuilder()
                    .setKind(w.kind)
                    .setDep(w.dep)
                    .setArr(w.arr)
                    .setDurationS(w.durationS)
                    .setDistanceM(w.distanceM),
            )
        }
        card.addLegs(part)
    }
    return card.build()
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
        val compact = card.journey.forCard()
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
                    val journey = Journey.parseFrom(input)
                    val layout =
                        journey.layout(JSONObject().put("flags", flags).put("identity", identity)) ?: return@use null
                    SavedCard(journey, at, live = layout.getBoolean("live"), fromBoarding = layout.getBoolean("board"))
                }
            } catch (_: IOException) {
                null
            }
        }
}
