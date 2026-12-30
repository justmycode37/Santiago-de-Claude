package app.omniroute.santiago.indoor

import app.omniroute.santiago.kante.StationWire
import app.omniroute.santiago.stations.Station3D
import app.omniroute.santiago.stations.XY

/** A station on a [day]. The rules have its open ways, its floors and what its signs can name. */
class IndoorModel(val raw: Station3D.Model, val day: String) {
    val key: String
        get() = raw.key

    /** Its number at the rules; null: they do not know it. */
    internal val station: Long?
        get() = raw.rules.id

    fun fromLatLng(lat: Double, lng: Double): XY = raw.toLocal(lat, lng)

    fun toLatLng(px: Double, py: Double): Pair<Double, Double> = raw.toLatLng(XY(px, py))

    /** Metres outside of the station. */
    fun outside(px: Double, py: Double): Double? {
        return StationWire.outside(StationWire.Spot(station ?: return null, px, py))
    }
}
