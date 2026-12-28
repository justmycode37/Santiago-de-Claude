package app.omniroute.santiago.map

import kante.v1.Line
import kante.v1.Mode

/** The map's symbolic cab profiles, from apps/web/src/app/live-vehicles.ts. */
internal enum class VehicleDesign(val height: Double, val nose: Double, val tipWidth: Double, val tipTop: Double) {
    TRAIN(4.1, 2.6, 0.7, 0.45),
    TRAM(3.4, 1.1, 0.8, 0.72),
    BUS(3.1, 0.45, 0.9, 0.9),
}

/**
 * Articulation positions from src/live-layout.ts. The source describes each vehicle back to front. Motion samples run
 * front to back, with a joint exactly at the centre of each gap.
 */
internal class Body(
    val design: VehicleDesign?,
    val width: Double,
    val twoCabs: Boolean,
    val gap: Double,
    spans: DoubleArray,
    centres: Boolean = false,
    /** Published door centres from the rear of the vehicle in metres (src/live-layout.ts). */
    val doors: DoubleArray? = null,
) {
    val cars = spans.size
    private val ends = DoubleArray(cars + 1)
    val length: Double

    init {
        for (i in 0 until cars) {
            val extra = if (centres || cars == 1) 0.0 else if (i == 0 || i == cars - 1) gap / 2 else gap
            ends[i + 1] = ends[i] + spans[cars - i - 1] + extra
        }
        length = ends.last()
    }

    fun joint(index: Int) = length / 2 - ends[index]

    /** Rigid body length of carriage [car] (0 = front) excluding half-bellows at internal joints. */
    fun partLength(car: Int): Double =
        (ends[car + 1] - ends[car]) - (if (car > 0) gap / 2 else 0.0) - (if (car < cars - 1) gap / 2 else 0.0)
}

internal object VehicleBodies {
    private val longDistance = setOf("IC", "ICE", "ICN", "IR", "IRE", "EC", "EN", "NJ", "TGV", "RJ", "RJX", "PE", "EXT")
    private val postBus = Regex("PostAuto|CarPostal|AutoPostale", RegexOption.IGNORE_CASE)
    private val flexity = setOf("2", "4", "7", "11", "13", "14", "17")

    private fun train(width: Double, n: Int, span: Double, gap: Double) =
        Body(VehicleDesign.TRAIN, width, true, gap, DoubleArray(n) { span })

    private fun tram(width: Double, two: Boolean, vararg lengths: Double, doors: DoubleArray? = null) =
        Body(VehicleDesign.TRAM, width, two, 0.4, lengths, centres = true, doors = doors)

    private val express = train(2.9, 12, 25.0, 0.9)
    private val local = train(2.9, 4, 25.0, 0.9)
    private val metro = train(2.7, 3, 20.0, 0.8)
    private val rack = train(2.65, 2, 24.0, 0.8)
    private val funicular = train(2.6, 1, 25.0, 0.0)
    private val bus = Body(VehicleDesign.BUS, 2.55, false, 0.6, doubleArrayOf(10.5, 7.2))
    private val post = Body(VehicleDesign.BUS, 2.55, false, 0.6, doubleArrayOf(12.0))
    private val boat = Body(null, 9.0, false, 0.0, doubleArrayOf(50.0))
    private val cableway = Body(null, 3.0, true, 0.0, doubleArrayOf(8.0))
    private val other = Body(null, 2.5, false, 0.0, doubleArrayOf(12.0))
    private val genericTram = Body(VehicleDesign.TRAM, 2.4, true, 0.5, doubleArrayOf(9.5, 5.5, 9.0, 5.5, 9.5))

    private val m1 = Body(VehicleDesign.TRAIN, 2.65, true, 0.4, doubleArrayOf(15.5, 15.5), centres = true)
    private val m2 = Body(VehicleDesign.TRAIN, 2.5, true, 0.4, doubleArrayOf(15.0, 15.0), centres = true)
    private val bvbShort =
        tram(
            2.3,
            false,
            6.89,
            6.62,
            4.61,
            6.62,
            6.89,
            doors = doubleArrayOf(2.08, 8.49, 11.91, 19.72, 23.14, 29.55),
        )
    private val bvb =
        tram(
            2.3,
            false,
            6.89,
            6.62,
            4.61,
            6.62,
            4.61,
            6.62,
            6.89,
            doors = doubleArrayOf(2.08, 8.49, 11.91, 19.72, 23.14, 30.95, 34.37, 40.78),
        )
    private val blt19 = tram(2.4, true, 7.5, 6.74, 4.5, 6.7, 4.5, 6.74, 7.5)
    private val blt = tram(2.3, false, 10.155, 4.5, 7.79, 7.79, 4.5, 10.155)
    private val geneva = tram(2.3, true, 10.044, 4.278, 7.678, 7.678, 4.278, 10.044)
    private val bern6 = tram(2.3, true, 7.35, 6.82, 4.65, 4.86, 4.70, 6.82, 7.30)
    private val bern =
        tram(
            2.3,
            false,
            6.45,
            7.28,
            4.14,
            5.73,
            4.14,
            7.28,
            6.43,
            doors = doubleArrayOf(2.2, 8.5, 11.8, 20.7, 29.0, 33.0, 38.7),
        )
    private val zurich =
        tram(
            2.4,
            false,
            7.19,
            6.42,
            4.61,
            6.42,
            4.61,
            6.42,
            7.19,
            doors = doubleArrayOf(2.3, 8.8, 11.9, 19.8, 23.1, 30.9, 34.1, 40.6),
        )
    private val cobra = tram(2.4, false, 8.85, 6.00, 6.35, 5.95, 8.85)

    fun forLine(line: Line): Body {
        val op = line.operator.trim().lowercase()
        val name = line.name.trim().uppercase()
        if (line.mode != Mode.MODE_BUS && "région lausannoise" in op) {
            if (name == "M1") return m1
            if (name == "M2") return m2
        }
        return when (line.mode) {
            Mode.MODE_RAIL -> if (line.category.uppercase() in longDistance) express else local
            Mode.MODE_METRO -> metro
            Mode.MODE_RACK -> rack
            Mode.MODE_FUNICULAR -> funicular
            Mode.MODE_TRAM ->
                when {
                    op == "bvb" || "basler verkehrsbetriebe" in op || "basler verkehrs-betriebe" in op ->
                        if (name == "15" || name == "16") bvbShort else bvb
                    op == "blt" || "baselland transport" in op -> if (name == "19") blt19 else blt
                    op == "tpg" || "transports publics genevois" in op -> geneva
                    "bernmobil" in op || "städtische verkehrsbetriebe bern" in op -> if (name == "6") bern6 else bern
                    op == "vbz" || op == "verkehrsbetriebe zürich" || op == "verkehrsbetriebe zürich info+" ->
                        if (name in flexity) zurich else cobra
                    op == "vbg" || op == "verkehrsbetriebe glattal" -> cobra
                    else -> genericTram
                }
            Mode.MODE_BUS,
            Mode.MODE_ON_DEMAND -> if (postBus.containsMatchIn(op)) post else bus
            Mode.MODE_BOAT -> boat
            Mode.MODE_CABLEWAY,
            Mode.MODE_LIFT -> cableway
            else -> other
        }
    }
}
