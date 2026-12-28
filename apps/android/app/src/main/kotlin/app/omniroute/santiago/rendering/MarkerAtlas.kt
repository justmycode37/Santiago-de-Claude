package app.omniroute.santiago.rendering

import android.graphics.Bitmap

/**
 * The sprites of one marker layer in a single texture. The main thread gives every sprite a place ([slot]) and queues
 * its pixels; MapLibre's render thread uploads them ([drain]) before it draws a scene that uses them.
 *
 * When the texture is full it is emptied and laid out anew, larger while it may grow. That starts a new [generation]:
 * places of the one before are void, and a scene only draws sprites of its own generation.
 */
internal class MarkerAtlas(initialSize: Int = 1024, private val maxSize: Int = 2048) {
    /** The places of one generation: u0, v0, u1, v1 and the size in logical pixels of every slot. */
    class Table(val generation: Int, val size: Int, val rects: FloatArray)

    /** Work for the render thread: [bitmap] null empties the texture at [size], otherwise its pixels go to [x], [y]. */
    class Op(val generation: Int, val size: Int, val x: Int, val y: Int, val bitmap: Bitmap?)

    @Volatile
    var table = Table(0, initialSize, FloatArray(RECT * 64))
        private set

    val generation
        get() = table.generation

    /** A sprite found no room since the last [reset]: the caller empties the atlas and places its sprites again. */
    var overflowed = false
        private set

    private val slots = HashMap<Any, Int>()
    private val bitmaps = ArrayList<Bitmap>()
    private var count = 0
    private var shelfX = PAD
    private var shelfY = PAD
    private var shelfHeight = 0
    private val pending = ArrayList<Op>()

    init {
        pending.add(Op(0, initialSize, 0, 0, null))
    }

    /** Zero-lambda lookup for the existing place of [key]; -1 when not yet placed. */
    fun peek(key: Any): Int = slots[key] ?: -1

    /**
     * The place of the sprite [key], laid out on first use from [make] (its bitmap and its size in logical pixels; null
     * when there is none). -1 when it has no place: no bitmap, or no room left.
     */
    fun slot(key: Any, make: () -> Triple<Bitmap, Float, Float>?): Int {
        slots[key]?.let {
            return it
        }
        val (bitmap, width, height) = make() ?: return -1
        val current = table
        val w = bitmap.width
        val h = bitmap.height
        if (w + 2 * PAD > current.size || h + 2 * PAD > current.size) return -1
        if (shelfX + w + PAD > current.size) {
            shelfX = PAD
            shelfY += shelfHeight + PAD
            shelfHeight = 0
        }
        if (shelfY + h + PAD > current.size) {
            overflowed = true
            return -1
        }
        val x = shelfX
        val y = shelfY
        shelfX += w + PAD
        if (h > shelfHeight) shelfHeight = h
        var rects = current.rects
        if ((count + 1) * RECT > rects.size) {
            // (a new table, never a longer array under a scene the render thread is drawing)
            rects = rects.copyOf(rects.size * 2)
            table = Table(current.generation, current.size, rects)
        }
        val i = count * RECT
        val size = current.size.toFloat()
        rects[i] = x / size
        rects[i + 1] = y / size
        rects[i + 2] = (x + w) / size
        rects[i + 3] = (y + h) / size
        rects[i + 4] = width
        rects[i + 5] = height
        slots[key] = count
        bitmaps.add(bitmap)
        synchronized(pending) { pending.add(Op(current.generation, current.size, x, y, bitmap)) }
        return count++
    }

    /** The bitmap in [slot], for drawing without the texture. */
    fun bitmap(slot: Int): Bitmap? = bitmaps.getOrNull(slot)

    /** Empties the atlas into a new generation, twice the size when it overflowed and may still grow. */
    fun reset() {
        val old = table
        val size = if (overflowed && old.size < maxSize) old.size * 2 else old.size
        slots.clear()
        bitmaps.clear()
        count = 0
        shelfX = PAD
        shelfY = PAD
        shelfHeight = 0
        overflowed = false
        val next = Table(old.generation + 1, size, FloatArray(old.rects.size))
        synchronized(pending) {
            // (what was queued for the texture before is void with it)
            pending.clear()
            pending.add(Op(next.generation, size, 0, 0, null))
        }
        table = next
    }

    /** Render thread: moves the queued work for generations up to [generation] into [out], oldest first. */
    fun drain(generation: Int, out: ArrayList<Op>) {
        synchronized(pending) {
            var n = 0
            while (n < pending.size && pending[n].generation <= generation) out.add(pending[n++])
            if (n > 0) pending.subList(0, n).clear()
        }
    }

    /** Fills [out] with the place of [slot] in [table]; false when it has none. */
    fun sprite(table: Table, slot: Int, out: MarkerSprite): Boolean {
        val i = slot * RECT
        if (slot < 0 || i + RECT > table.rects.size) return false
        val r = table.rects
        out.u0 = r[i]
        out.v0 = r[i + 1]
        out.u1 = r[i + 2]
        out.v1 = r[i + 3]
        out.width = r[i + 4]
        out.height = r[i + 5]
        return out.width > 0f
    }

    companion object {
        const val RECT = 6
        /** Empty pixels between sprites, so smooth sampling never reaches a neighbour. */
        const val PAD = 2
    }
}
