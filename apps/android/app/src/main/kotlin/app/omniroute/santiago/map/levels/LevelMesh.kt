package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.Scene
import app.omniroute.santiago.kante.Scene.write
import app.omniroute.santiago.stations.header
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.json.JSONObject

/**
 * Triangles as the shared rules make them, outside of the heap for the graphics chip: corners of [STRIDE] bytes, and
 * which three make one. A corner is x, y, z (int16, [STEP] metres: local ones of the station's model, over its level
 * 0), its tone (`Tone` in engine/rust/crates/rules/src/architecture/levels/mesh.rs), its normal (int8) and u, v
 * (int16).
 */
internal class LevelMesh(val vertices: ByteBuffer, val indices: ByteBuffer) {
    val indexCount: Int
        get() = indices.capacity() / 4

    val byteSize: Long
        get() = vertices.capacity().toLong() + indices.capacity()

    companion object {
        const val STRIDE = 16
        const val STEP = 1f / 32

        /** The next so many bytes of an answer, and so many indices after them. */
        fun read(from: ByteBuffer, vertexBytes: Int, indices: Int) =
            LevelMesh(from.direct(vertexBytes), from.direct(indices * 4))
    }
}

/** The outline of a floor as the rules want it back: how many points each ring has, and four numbers a point. */
internal class LevelRings(val sizes: IntArray, val points: FloatArray)

/**
 * The cut through the ground round a floor, and the edge on it. (The map's ground is flat here: it lies at the
 * station's level 0.)
 */
internal fun levelRim(id: Double, top: Double, rings: LevelRings): LevelMesh? {
    val count = rings.points.size / 4
    val land = FloatArray(LAND_PLACES * count)
    val size = 12 + 4 * (rings.sizes.size + rings.points.size + land.size)
    val answer =
        Scene.batch(132, size) {
            putFloat(id.toFloat())
            putFloat(top.toFloat())
            putInt(rings.sizes.size)
            write(rings.sizes)
            write(rings.points)
            write(land)
        } ?: return null
    val head = answer.header() as JSONObject
    return LevelMesh.read(answer, head.getInt("vertices"), head.getInt("indices")).takeIf { it.indexCount > 0 }
}

/** At each point of a ring its cut asks for the land at so many places. */
internal const val LAND_PLACES = 3

private fun ByteBuffer.direct(bytes: Int): ByteBuffer {
    val out = ByteBuffer.allocateDirect(bytes).order(ByteOrder.nativeOrder())
    val part = slice().apply { limit(bytes) }
    out.put(part)
    out.position(0)
    position(position() + bytes)
    return out
}
