package app.omniroute.santiago.map

import app.omniroute.santiago.kante.OwnWire
import app.omniroute.santiago.tracking.LL
import app.omniroute.santiago.tracking.OwnVehicle
import app.omniroute.santiago.tracking.ll
import org.json.JSONArray

/** Has a say before each frame, on the map's thread. */
internal interface MapRider {
    /** For the `live` channel; null: nothing. [anew]: the map did not take the last one. */
    fun tells(anew: Boolean): String?

    /** How far each vehicle is drawn (`vehicles.shown`), and where the traveller's dot is (`along`); none: nobody sees the map. */
    fun sees(shown: String?, dot: String?)
}

/**
 * The vehicle somebody sits in, and the map: that draws it where their phone has it, and their phone goes by how the map
 * draws the others (docs/own-vehicle.md). What one tells the other goes through here unread.
 */
internal class OwnOnMap(private val vehicle: OwnVehicle) : MapRider, OwnVehicle.OnMap {
    private var carries = false
    @Volatile private var shown: String? = null
    @Volatile private var dot: String? = null

    override fun tells(anew: Boolean): String? {
        if (vehicle.key == null && !carries) return null
        val told = vehicle.drawn(anew) ?: NOBODY
        carries = told != NOBODY
        return told
    }

    override fun sees(shown: String?, dot: String?) {
        this.shown = shown
        this.dot = dot
    }

    override fun shown(): List<OwnWire.Shown>? = shown?.let { told ->
        val all = JSONArray(told)
        List(all.length()) { i ->
            all.getJSONObject(i).let { OwnWire.Shown(it.getString("id"), it.getLong("seq"), it.getDouble("share")) }
        }
    }

    /** None: they are where their fixes are. */
    override fun dot(): LL? = dot?.let { told -> JSONArray(told).let { listOf(it.getDouble(0), it.getDouble(1)).ll() } }

    private companion object {
        const val NOBODY = """{"own":null}"""
    }
}
