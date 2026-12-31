package app.omniroute.santiago.kante

import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Base64
import org.json.JSONObject

/** One packed request per tile or mesh, shared by the map and the station viewer. */
internal object Scene {
    fun batch(operation: Int, bytes: Int = 0, write: ByteBuffer.() -> Unit): ByteBuffer? {
        val buffer = ByteBuffer.allocate(bytes + 8).order(ByteOrder.LITTLE_ENDIAN)
        buffer.putInt(0x31435300).putInt(operation)
        buffer.write()
        val packet = buffer.array()
        val answer =
            if (Rules.forTests != null) {
                val data = Base64.getEncoder().encodeToString(packet.copyOfRange(4, packet.size))
                val reply = Rules.ask(RuleName.SCENE, JSONObject().put("buffer", data)) as? String ?: return null
                Base64.getDecoder().decode(reply)
            } else if (EngineLibrary.isThere) {
                KanteNative.rules(packet)
            } else return null
        if (answer.isEmpty()) return null
        return ByteBuffer.wrap(answer).order(ByteOrder.LITTLE_ENDIAN)
    }

    fun ByteBuffer.write(data: FloatArray) {
        asFloatBuffer().put(data)
        position(position() + data.size * 4)
    }

    fun ByteBuffer.write(data: DoubleArray) {
        asDoubleBuffer().put(data)
        position(position() + data.size * 8)
    }

    fun ByteBuffer.write(data: IntArray) {
        asIntBuffer().put(data)
        position(position() + data.size * 4)
    }

    fun ByteBuffer.floats(n: Int) =
        FloatArray(n).also {
            asFloatBuffer().get(it)
            position(position() + n * 4)
        }

    fun ByteBuffer.ints(n: Int) =
        IntArray(n).also {
            asIntBuffer().get(it)
            position(position() + n * 4)
        }

    fun ByteBuffer.doubles(n: Int) =
        DoubleArray(n).also {
            asDoubleBuffer().get(it)
            position(position() + n * 8)
        }
}
