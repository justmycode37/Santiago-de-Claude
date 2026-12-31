package app.omniroute.santiago.map.levels

import app.omniroute.santiago.kante.Scene
import app.omniroute.santiago.kante.Scene.write
import app.omniroute.santiago.stations.XY

/** One coach where it is this moment: its ends in the metres of the station's model. */
internal class LevelCoach(val rear: XY, val front: XY, val under: Boolean)

/** What is seen of a vehicle on the open level. */
internal class LevelLook(
    /** It is on this level, and some of it is in the station: it stands on its tracks. */
    val standsHere: Boolean,
    /** How much of its badge is there, 0…1. */
    val badge: Double,
    /** Which of its coaches are not there. */
    val hidden: List<Boolean>,
    /** Which of them are as clear as above the ground, though they are under it. */
    val clear: List<Boolean>,
)

/**
 * What of the vehicles is seen while one looks at a level. The shared rules decide (docs/shared-logic.md, "The level
 * map"); they keep the last few stations only, and are given this one again when they do not know it any more.
 */
internal class LevelSight(private val told: String, private val outlines: List<ByteArray>) {
    private var id: Int? = null

    private fun open(): Int? {
        val text = told.toByteArray()
        val padding = -text.size and 3
        return Scene.batch(OPEN, 4 + text.size + padding + outlines.sumOf { it.size }) {
                putInt(text.size).put(text).put(ByteArray(padding))
                for (outline in outlines) put(outline)
            }
            ?.getInt()
    }

    /**
     * On the flat map, which knows no heights: this app has none for its coaches in the pit either. It is at once what
     * it is; the map's engine lets its coaches come and go softly. Null: there is no answer. [marked]: it is followed.
     */
    @Synchronized
    fun look(floor: Int, coaches: List<LevelCoach>, marked: Boolean): LevelLook? {
        fun ask(id: Int): LevelLook? {
            val answer =
                Scene.batch(VEHICLES, HEAD_BYTES + COACH_BYTES * coaches.size) {
                    // (no eye, one level, one vehicle)
                    putInt(0).putInt(1).putInt(1)
                    putInt(id).putInt(floor)
                    // (the places are in the station's own metres; it is wide open)
                    write(doubleArrayOf(1.0, 0.0, 1.0, 0.0, 0.0, 1.0, 0.0, 0.0, 0.0))
                    putInt(if (marked) 1 else 0).putInt(coaches.size)
                    putFloat(0f).putFloat(NEVER)
                    for (c in coaches) {
                        for (end in arrayOf(c.rear, c.front)) {
                            putFloat(end.x.toFloat()).putFloat(end.y.toFloat()).putFloat(0f)
                        }
                        putInt(if (c.under) 1 else 0)
                    }
                } ?: return null
            answer.getFloat()
            val badge = answer.getFloat().toDouble()
            answer.getFloat()
            val clear = ArrayList<Boolean>(coaches.size)
            val hidden = ArrayList<Boolean>(coaches.size)
            repeat(coaches.size) {
                answer.getFloat()
                answer.getFloat()
                clear.add(maxOf(answer.getFloat(), answer.getFloat()) > 0f)
                hidden.add(answer.getFloat() <= 0f)
            }
            return LevelLook(clear.any { it }, badge, hidden, clear)
        }
        return id?.let(::ask) ?: open()?.also { id = it }?.let(::ask)
    }

    private companion object {
        const val OPEN = 133
        const val VEHICLES = 134
        const val HEAD_BYTES = 12 + 8 + 72 + 16
        const val COACH_BYTES = 28

        /** Seconds since it was asked for: it was not. */
        const val NEVER = -1f
    }
}
