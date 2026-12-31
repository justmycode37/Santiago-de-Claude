package app.omniroute.santiago.stations

import app.omniroute.santiago.kante.Scene.floats
import org.json.JSONArray
import org.json.JSONObject

internal object StationCoachMesh {
    fun build(
        model: Station3D.Model,
        t: StationTrain.Layout,
        c: StationPalette,
        selected: Int?,
        focusSector: String?,
        solid: StationSolid?,
    ): MeshData {
        val focus = focusSector?.let(StationTrain::sectorKey)
        val payload =
            JSONObject()
                .put("compact", true)
                .put("kind", t.kind)
                .put("dark", c.background == StationPalette.DARK.background)
                .put("route", c.route)
                .put("level", t.level)
                .put("floor", model.z(t.level))
                .put("depth", solid?.trackBedDepths?.get(t.level))
                .put("offTrack", t.offTrack)
                .put("narrow", t.narrow)
                .put("side", t.side.pair())
                .put("targets", JSONArray(listOfNotNull(selected)))
                .put(
                    "sectors",
                    t.sectors.array {
                        JSONArray().put(it.a.pair()).put(it.b.pair()).put(StationTrain.sectorKey(it.name) == focus)
                    },
                )
                .put(
                    "cars",
                    t.cars.array { car ->
                        JSONObject()
                            .put("a", car.a.pair())
                            .put("b", car.b.pair())
                            .put("idx", car.index)
                            .put("noseA", car.noseA)
                            .put("noseB", car.noseB)
                            .put(
                                "coach",
                                car.coach?.let {
                                    JSONObject()
                                        .put("kind", it.kind.name.lowercase())
                                        .put("cls", it.travelClass)
                                        .put("closed", it.closed)
                                        .put("recommended", it.recommended)
                                        .put("declassed", it.declassed)
                                },
                            )
                    },
                )
        val buffer = StationViewer("train", payload).bytes
        val n = buffer.remaining() / 4
        return MeshData(buffer.floats(n), n / MeshData.STRIDE)
    }
}
