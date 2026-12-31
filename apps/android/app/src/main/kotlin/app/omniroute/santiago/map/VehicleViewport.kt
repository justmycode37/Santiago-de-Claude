package app.omniroute.santiago.map

import app.omniroute.santiago.kante.RuleName
import app.omniroute.santiago.kante.Rules
import app.omniroute.santiago.kante.coord
import app.omniroute.santiago.kante.lat
import app.omniroute.santiago.kante.lon
import kante.v1.BBox
import org.json.JSONArray
import org.json.JSONObject

/** The box one map's subscription asks for: the last one as long as it covers the view (the shared `cover` rule). */
internal class VehicleViewport {
    private var had: BBox? = null
    private var size = 0.0

    fun cover(view: BBox?): BBox? {
        fun wire(b: BBox) =
            JSONArray().put(b.southWest.lat).put(b.southWest.lon).put(b.northEast.lat).put(b.northEast.lon)
        val query = view?.let {
            JSONObject().put("view", wire(it)).put("had", had?.let { box -> JSONArray().put(wire(box)).put(size) })
        }
        val got = query?.let { Rules.ask(RuleName.VEHICLE_MAP, JSONObject().put("cover", it)) as? JSONObject }
        if (got == null) had = null
        else if (!got.getBoolean("same")) {
            val box = got.getJSONArray("box")
            size = got.getDouble("size")
            had =
                BBox.newBuilder()
                    .setSouthWest(coord(box.getDouble(0), box.getDouble(1)))
                    .setNorthEast(coord(box.getDouble(2), box.getDouble(3)))
                    .build()
        }
        return had
    }

    companion object {
        // The engine allows 120 km corner to corner. Leave room for distance rounding.
        const val MAX_M = 119_000
    }
}
