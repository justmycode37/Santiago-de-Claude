package app.omniroute.santiago.terrain

// ---------- A Draco mesh decoder, just enough for swissBUILDINGS3D (docs/map-terrain.md, "Buildings in 3D") ----------
// swisstopo's 3D Tiles compress each building's glTF mesh with Draco (KHR_draco_mesh_compression): bitstream 2.2,
// edgebreaker connectivity (standard traversal, with topology splits), and the positions quantized and predicted by
// parallelogram over the decoded corner table, entropy coded with rANS. The web decodes them with Google's decoder
// (draco3d, WebAssembly); here, without a native library, the same steps are done in Kotlin. Only what a building needs
// is read: the triangles and their corners' positions. Normals (the layer shades by the face) and batch ids (each glTF
// mesh of swissBUILDINGS3D is one building) are left in the stream. Anything else (another encoder, method, prediction
// or version) throws DracoUnsupported, and the cell is left out: nothing is guessed.

/** The stream uses something this decoder does not read; the cell is left out. */
internal open class DracoUnsupported(message: String) : Exception(message)

/** The mesh holds more faces than the caller allows: refused before anything of that size is allocated. */
internal class DracoTooLarge(message: String) : DracoUnsupported(message)

/** Plausibility bounds, checked before any array of that size is made (BuildingDraco.decode). */
internal object DracoLimits {
    /** Faces of one mesh at most (the default `maxFaces`). */
    const val MAX_FACES = 2_000_000
    /**
     * Faces per byte of the stream at most, plus [FACES_SLACK]: a few bytes cannot claim millions of faces. The real
     * cells hold well under one face a byte (BuildingTilesTest); this leaves a wide margin.
     */
    const val FACES_PER_BYTE = 64L
    const val FACES_SLACK = 4096L
    /** Entries of an rANS probability table at most (and at most 64 a byte left, as Draco itself checks). */
    const val MAX_TABLE_SYMBOLS = 1 shl 20
    /** Bits of one tagged value at most. */
    const val MAX_TAG_BITS = 32
    /** How often (faces, symbols, values) the decoder calls `check`. */
    const val CHECK_EVERY = 4096
}

/** A decoded Draco mesh: positions (x, y, z as the glTF has them) and three corner indices a triangle. */
internal class DracoMesh(val positions: FloatArray, val indices: IntArray) {
    val vertexCount: Int
        get() = positions.size / 3

    val triangleCount: Int
        get() = indices.size / 3
}

private class DracoBuffer(val data: ByteArray, var pos: Int, val end: Int) {
    fun remaining() = end - pos

    fun u8(): Int {
        if (pos >= end) throw DracoUnsupported("truncated")
        return data[pos++].toInt() and 0xFF
    }

    fun i8(): Int = u8().toByte().toInt()

    fun u16(): Int = u8() or (u8() shl 8)

    fun i32(): Int = u8() or (u8() shl 8) or (u8() shl 16) or (u8() shl 24)

    fun f32(): Float = java.lang.Float.intBitsToFloat(i32())

    fun varint(): Long {
        var v = 0L
        var shift = 0
        while (true) {
            val b = u8()
            v = v or ((b and 0x7F).toLong() shl shift)
            if (b and 0x80 == 0) return v
            shift += 7
            if (shift > 63) throw DracoUnsupported("varint")
        }
    }

    fun varInt(): Int {
        val v = varint()
        if (v < 0 || v > Int.MAX_VALUE) throw DracoUnsupported("varint range")
        return v.toInt()
    }

    fun advance(n: Int) {
        if (n < 0 || n > remaining()) throw DracoUnsupported("truncated")
        pos += n
    }
}

/** LSB-first bit reader (Draco's BitDecoder). */
private class BitReader(val data: ByteArray, val start: Int, val end: Int) {
    var bit = 0L

    fun get(n: Int): Int {
        var v = 0
        for (i in 0 until n) {
            val byte = start + (bit ushr 3).toInt()
            val b = if (byte < end) (data[byte].toInt() shr (bit and 7).toInt()) and 1 else 0
            bit++
            v = v or (b shl i)
        }
        return v
    }

    fun bytesUsed(): Int = ((bit + 7) / 8).toInt()
}

private const val ANS_IO_BASE = 256

/** rANS reader of single bits with a fixed probability of zero (Draco's RAnsBitDecoder). */
private class RAnsBits(buf: DracoBuffer) {
    private val probZero = buf.u8()
    private val data = buf.data
    private val size = buf.varInt()
    private val start = buf.pos
    private var offset: Int
    private var state: Long

    init {
        if (size > buf.remaining()) throw DracoUnsupported("rans bits size")
        if (size < 1) {
            offset = 0
            state = 4096
        } else {
            val last = data[start + size - 1].toInt() and 0xFF
            when (last shr 6) {
                0 -> {
                    offset = size - 1
                    state = (last and 0x3F).toLong()
                }
                1 -> {
                    offset = size - 2
                    state = (le(start + size - 2, 2) and 0x3FFF)
                }
                2 -> {
                    offset = size - 3
                    state = (le(start + size - 3, 3) and 0x3FFFFF)
                }
                else -> throw DracoUnsupported("rans bits header")
            }
            state += 4096
        }
        buf.advance(size)
    }

    private fun le(at: Int, n: Int): Long {
        var v = 0L
        for (i in 0 until n) v = v or ((data[at + i].toLong() and 0xFF) shl (8 * i))
        return v
    }

    fun next(): Boolean {
        val p = 256 - probZero
        if (state < 4096 && offset > 0) state = state * ANS_IO_BASE + (data[start + --offset].toInt() and 0xFF)
        val x = state
        val quot = x / 256
        val rem = x % 256
        val xn = quot * p
        val v = rem < p
        state = if (v) xn + rem else x - xn - p
        return v
    }
}

/** rANS symbol reader (Draco's RAnsSymbolDecoder) with its probability table. */
private class RAnsSymbols(buf: DracoBuffer, uniqueSymbolsBits: Int) {
    private val precisionBits = ((3 * uniqueSymbolsBits) / 2).coerceIn(12, 20)
    private val precision = 1 shl precisionBits
    private val base = precision.toLong() * 4
    val numSymbols =
        buf.varInt().also {
            // Each table entry takes a byte, a run byte covers 64 (Draco's own check), and no more than
            // MAX_TABLE_SYMBOLS.
            if (it > DracoLimits.MAX_TABLE_SYMBOLS || it.toLong() > 64L * buf.remaining())
                throw DracoUnsupported("rans table size")
        }
    private val probs = IntArray(numSymbols)
    private val cums = IntArray(numSymbols)
    private val lut = IntArray(precision)
    private lateinit var data: ByteArray
    private var start = 0
    private var offset = 0
    private var state = 0L

    init {
        var i = 0
        while (i < numSymbols) {
            val b = buf.u8()
            val token = b and 3
            if (token == 3) {
                val run = b shr 2
                if (i + run >= numSymbols) throw DracoUnsupported("rans table")
                i += run + 1
            } else {
                var p = b shr 2
                for (e in 0 until token) p = p or (buf.u8() shl (8 * (e + 1) - 2))
                probs[i] = p
                i++
            }
        }
        var cum = 0
        for (s in 0 until numSymbols) {
            cums[s] = cum
            val next = cum + probs[s]
            if (next > precision) throw DracoUnsupported("rans probabilities")
            for (j in cum until next) lut[j] = s
            cum = next
        }
        if (numSymbols > 0 && cum != precision) throw DracoUnsupported("rans probabilities sum")
    }

    fun start(buf: DracoBuffer) {
        val size = buf.varint()
        if (size > buf.remaining() || size < 1) throw DracoUnsupported("rans size")
        val n = size.toInt()
        data = buf.data
        start = buf.pos
        val last = data[start + n - 1].toInt() and 0xFF
        fun le(at: Int, k: Int): Long {
            var v = 0L
            for (q in 0 until k) v = v or ((data[at + q].toLong() and 0xFF) shl (8 * q))
            return v
        }
        when (last shr 6) {
            0 -> {
                offset = n - 1
                state = (last and 0x3F).toLong()
            }
            1 -> {
                offset = n - 2
                state = le(start + n - 2, 2) and 0x3FFF
            }
            2 -> {
                offset = n - 3
                state = le(start + n - 3, 3) and 0x3FFFFF
            }
            else -> {
                offset = n - 4
                state = le(start + n - 4, 4) and 0x3FFFFFFF
            }
        }
        state += base
        if (state >= base * ANS_IO_BASE) throw DracoUnsupported("rans state")
        buf.advance(n)
    }

    fun next(): Int {
        while (state < base && offset > 0) state = state * ANS_IO_BASE + (data[start + --offset].toInt() and 0xFF)
        val quo = state / precision
        val rem = (state % precision).toInt()
        val s = lut[rem]
        state = quo * probs[s] + rem - cums[s]
        return s
    }
}

/** Draco's DecodeSymbols: `count` unsigned values, tagged or raw. */
private fun decodeSymbols(buf: DracoBuffer, count: Int, components: Int, out: IntArray, check: () -> Unit) {
    if (count == 0) return
    if (count > out.size || components < 1) throw DracoUnsupported("symbol count")
    when (buf.u8()) {
        0 -> { // tagged
            val tags = RAnsSymbols(buf, 5)
            tags.start(buf)
            if (tags.numSymbols == 0) throw DracoUnsupported("no tags")
            val bits = BitReader(buf.data, buf.pos, buf.end)
            var at = 0
            var i = 0
            while (i < count) {
                val len = tags.next()
                if (len > DracoLimits.MAX_TAG_BITS) throw DracoUnsupported("tag bits")
                for (j in 0 until components) {
                    if (at < count) out[at++] = bits.get(len)
                }
                if ((i / components) % DracoLimits.CHECK_EVERY == 0) check()
                i += components
            }
            buf.advance(bits.bytesUsed())
        }
        1 -> { // raw
            val maxBits = buf.u8()
            if (maxBits < 1 || maxBits > 18) throw DracoUnsupported("raw symbol bits")
            val dec = RAnsSymbols(buf, maxBits)
            if (dec.numSymbols == 0) throw DracoUnsupported("no symbols")
            dec.start(buf)
            for (i in 0 until count) {
                if (i % DracoLimits.CHECK_EVERY == 0) check()
                out[i] = dec.next()
            }
        }
        else -> throw DracoUnsupported("symbol scheme")
    }
}

/** The decoded corner table (Draco's CornerTable, as the edgebreaker decoder builds it). */
private class Corners(faces: Int, maxVertices: Int) {
    val vertexOf = IntArray(faces * 3) { -1 }
    val opposite = IntArray(faces * 3) { -1 }
    var leftMost = IntArray(maxVertices.coerceAtLeast(1)) { -1 }
    var vertices = 0

    fun next(c: Int) = if (c < 0) -1 else if (c % 3 == 2) c - 2 else c + 1

    fun prev(c: Int) = if (c < 0) -1 else if (c % 3 == 0) c + 2 else c - 1

    fun vertex(c: Int) = if (c < 0) -1 else vertexOf[c]

    fun opp(c: Int) = if (c < 0) -1 else opposite[c]

    fun setOpp(a: Int, b: Int) {
        opposite[a] = b
        opposite[b] = a
    }

    fun swingLeft(c: Int) = next(opp(next(c)))

    fun swingRight(c: Int) = prev(opp(prev(c)))

    fun addVertex(): Int {
        if (vertices >= leftMost.size) leftMost = leftMost.copyOf(leftMost.size * 2).also { it.fill(-1, leftMost.size) }
        return vertices++
    }

    fun leftMost(v: Int) = if (v < 0 || v >= vertices) -1 else leftMost[v]

    fun onBoundary(v: Int): Boolean {
        val c = leftMost(v)
        return c < 0 || swingLeft(c) < 0
    }
}

/** Decodes one Draco mesh (the bytes of a KHR_draco_mesh_compression buffer view). */
internal object BuildingDraco {
    /**
     * [maxFaces]: more faces than this throws [DracoTooLarge] before the mesh is allocated (also bounded by
     * [DracoLimits]). [check] is called every few thousand faces and symbols; whatever it throws (a coroutine's
     * cancellation) ends the decode and is passed on.
     */
    fun decode(
        bytes: ByteArray,
        from: Int = 0,
        length: Int = bytes.size - from,
        maxFaces: Int = DracoLimits.MAX_FACES,
        check: () -> Unit = {},
    ): DracoMesh =
        try {
            decodeChecked(bytes, from, length, maxFaces, check)
        } catch (e: IndexOutOfBoundsException) {
            throw DracoUnsupported("corrupt stream")
        } catch (e: NegativeArraySizeException) {
            throw DracoUnsupported("corrupt stream")
        }

    private fun decodeChecked(bytes: ByteArray, from: Int, length: Int, maxFaces: Int, check: () -> Unit): DracoMesh {
        if (from < 0 || length < 0 || from.toLong() + length > bytes.size) throw DracoUnsupported("range")
        check()
        val buf = DracoBuffer(bytes, from, from + length)
        if (length < 11 || String(bytes, from, 5, Charsets.US_ASCII) != "DRACO") throw DracoUnsupported("not Draco")
        buf.advance(5)
        val major = buf.u8()
        val minor = buf.u8()
        if (major != 2 || minor != 2) throw DracoUnsupported("bitstream $major.$minor")
        if (buf.u8() != 1) throw DracoUnsupported("not a triangle mesh")
        if (buf.u8() != 1) throw DracoUnsupported("not edgebreaker")
        if (buf.u16() and 0x8000 != 0) throw DracoUnsupported("metadata")
        // 0: standard traversal (sb3_0); 2: valence-coded symbols (sb2_0, the older cells).
        val traversalType = buf.u8()
        if (traversalType != 0 && traversalType != 2) throw DracoUnsupported("traversal $traversalType")
        val valence = traversalType == 2

        // ---- connectivity (MeshEdgebreakerDecoderImpl::DecodeConnectivity)
        val numEncodedVertices = buf.varInt()
        val numFaces = buf.varInt()
        val numAttributeData = buf.u8()
        val numSymbols = buf.varInt()
        val numSplitSymbols = buf.varInt()
        if (numFaces <= 0 || numSymbols < 1 || numSymbols > numFaces) throw DracoUnsupported("face count")
        // The faces past the symbols are interior start faces, at most one per E symbol, so at most numSymbols.
        if (numFaces - numSymbols > numSymbols) throw DracoUnsupported("start face count")
        if (
            numFaces > DracoLimits.MAX_FACES ||
                numFaces.toLong() > DracoLimits.FACES_PER_BYTE * length + DracoLimits.FACES_SLACK
        )
            throw DracoUnsupported("face count")
        if (numFaces > maxFaces) throw DracoTooLarge("$numFaces faces")
        // Each face brings at most three new vertices; each split symbol at most one.
        if (numEncodedVertices > 3L * numFaces || numSplitSymbols > numSymbols) throw DracoUnsupported("vertex count")
        val maxVertices = numEncodedVertices + numSplitSymbols
        // topology splits: each takes two varints (two bytes at least), sources rise and lie among the symbols
        val splits = buf.varInt()
        if (splits > numSymbols || splits.toLong() * 2 > buf.remaining()) throw DracoUnsupported("splits")
        val source = IntArray(splits)
        val split = IntArray(splits)
        val edge = IntArray(splits)
        var last = 0L
        for (i in 0 until splits) {
            val s = buf.varInt() + last
            val d = buf.varInt()
            if (s >= numSymbols || d > s) throw DracoUnsupported("split id")
            source[i] = s.toInt()
            split[i] = (s - d).toInt()
            last = s
        }
        if (splits > 0) {
            val bits = BitReader(buf.data, buf.pos, buf.end)
            for (i in 0 until splits) edge[i] = bits.get(1)
            buf.advance(bits.bytesUsed())
        }
        // traversal symbols, start faces, attribute seams
        var symbols: BitReader? = null
        if (!valence) {
            val traversalSize = buf.varInt()
            // a symbol takes one bit at least
            if (traversalSize > buf.remaining() || numSymbols.toLong() > 8L * traversalSize)
                throw DracoUnsupported("traversal size")
            symbols = BitReader(buf.data, buf.pos, buf.pos + traversalSize)
            buf.advance(traversalSize)
        }
        val startFaces = RAnsBits(buf)
        repeat(numAttributeData) { RAnsBits(buf) } // seams of the normals and batch ids: not needed for positions
        // Valence traversal (MeshEdgebreakerTraversalValenceDecoder, 2.2: valences 2 to 7): a symbol stream per context
        // (the valence of the active edge's next vertex), each read from its back.
        val valences = if (valence) IntArray(maxVertices.coerceAtLeast(1)) else IntArray(0)
        val contextSymbols = Array(if (valence) 6 else 0) { IntArray(0) }
        val contextLeft = IntArray(contextSymbols.size)
        if (valence) {
            var total = 0L
            for (i in 0 until 6) {
                val n = buf.varInt()
                total += n
                // every symbol but the first comes from one context
                if (total > numSymbols) throw DracoUnsupported("context symbols")
                if (n > 0) {
                    contextSymbols[i] = IntArray(n)
                    decodeSymbols(buf, n, 1, contextSymbols[i], check)
                    contextLeft[i] = n
                }
            }
        }
        var context = -1
        var lastSymbol = 7
        val topologyOf = intArrayOf(0, 1, 3, 5, 7) // C, S, L, R, E

        val ct = Corners(numFaces, maxVertices)
        val stack = ArrayList<Int>()
        val splitActive = HashMap<Int, Int>()
        var splitTop = splits - 1
        var faces = 0
        for (symbolId in 0 until numSymbols) {
            if (symbolId % DracoLimits.CHECK_EVERY == 0) check()
            val corner = 3 * faces++
            var checkSplit = false
            var sym: Int
            if (!valence) {
                sym = symbols!!.get(1)
                if (sym != 0) sym = sym or (symbols.get(2) shl 1)
            } else if (context < 0) {
                sym = 7 // the first symbol is E
            } else {
                val left = --contextLeft[context]
                if (left < 0) throw DracoUnsupported("context ran out")
                val id = contextSymbols[context][left]
                if (id !in 0..4) throw DracoUnsupported("valence symbol")
                sym = topologyOf[id]
            }
            lastSymbol = sym
            when (sym) {
                0 -> { // C
                    val a = stack.lastOrNull() ?: throw DracoUnsupported("C on empty stack")
                    val x = ct.vertex(ct.next(a))
                    val b = ct.next(ct.leftMost(x))
                    if (a == b || ct.opp(a) >= 0 || b < 0 || ct.opp(b) >= 0) throw DracoUnsupported("bad C")
                    ct.setOpp(a, corner + 1)
                    ct.setOpp(b, corner + 2)
                    val aPrev = ct.vertex(ct.prev(a))
                    val bNext = ct.vertex(ct.next(b))
                    if (x == aPrev || x == bNext) throw DracoUnsupported("degenerate C")
                    ct.vertexOf[corner] = x
                    ct.vertexOf[corner + 1] = bNext
                    ct.vertexOf[corner + 2] = aPrev
                    ct.leftMost[aPrev] = corner + 2
                    stack[stack.size - 1] = corner
                }
                3,
                5 -> { // L, R
                    val a = stack.lastOrNull() ?: throw DracoUnsupported("L/R on empty stack")
                    if (ct.opp(a) >= 0) throw DracoUnsupported("bad L/R")
                    val oppC: Int
                    val l: Int
                    val r: Int
                    if (sym == 5) {
                        oppC = corner + 2
                        l = corner + 1
                        r = corner
                    } else {
                        oppC = corner + 1
                        l = corner
                        r = corner + 2
                    }
                    ct.setOpp(oppC, a)
                    val v = ct.addVertex()
                    if (ct.vertices > maxVertices) throw DracoUnsupported("vertices")
                    ct.vertexOf[oppC] = v
                    ct.leftMost[v] = oppC
                    val vr = ct.vertex(ct.prev(a))
                    ct.vertexOf[r] = vr
                    ct.leftMost[vr] = r
                    ct.vertexOf[l] = ct.vertex(ct.next(a))
                    stack[stack.size - 1] = corner
                    checkSplit = true
                }
                1 -> { // S
                    if (stack.isEmpty()) throw DracoUnsupported("S on empty stack")
                    val b = stack.removeAt(stack.size - 1)
                    splitActive.remove(symbolId)?.let { stack.add(it) }
                    val a = stack.lastOrNull() ?: throw DracoUnsupported("S without a pair")
                    if (a == b || ct.opp(a) >= 0 || ct.opp(b) >= 0) throw DracoUnsupported("bad S")
                    ct.setOpp(a, corner + 2)
                    ct.setOpp(b, corner + 1)
                    val vp = ct.vertex(ct.prev(a))
                    ct.vertexOf[corner] = vp
                    ct.vertexOf[corner + 1] = ct.vertex(ct.next(a))
                    val bPrev = ct.vertex(ct.prev(b))
                    ct.vertexOf[corner + 2] = bPrev
                    ct.leftMost[bPrev] = corner + 2
                    var n = ct.next(b)
                    val vn = ct.vertex(n)
                    ct.leftMost[vp] = ct.leftMost(vn)
                    val first = n
                    var swings = 0
                    while (n >= 0) {
                        ct.vertexOf[n] = vp
                        n = ct.swingLeft(n)
                        if (n == first || ++swings > 3 * faces) throw DracoUnsupported("S loop")
                    }
                    ct.leftMost[vn] = -1
                    if (valence) valences[vp] += valences[vn]
                    stack[stack.size - 1] = corner
                }
                7 -> { // E
                    val v = ct.addVertex()
                    ct.addVertex()
                    ct.addVertex()
                    if (ct.vertices > maxVertices) throw DracoUnsupported("vertices")
                    for (k in 0..2) {
                        ct.vertexOf[corner + k] = v + k
                        ct.leftMost[v + k] = corner + k
                    }
                    stack.add(corner)
                    checkSplit = true
                }
                else -> throw DracoUnsupported("symbol $sym")
            }
            if (valence) {
                val top = stack[stack.size - 1]
                val nx = ct.vertex(ct.next(top))
                val pv = ct.vertex(ct.prev(top))
                val cv = ct.vertex(top)
                when (lastSymbol) {
                    0,
                    1 -> {
                        valences[nx] += 1
                        valences[pv] += 1
                    }
                    5 -> {
                        valences[cv] += 1
                        valences[nx] += 1
                        valences[pv] += 2
                    }
                    3 -> {
                        valences[cv] += 1
                        valences[nx] += 2
                        valences[pv] += 1
                    }
                    7 -> {
                        valences[cv] += 2
                        valences[nx] += 2
                        valences[pv] += 2
                    }
                }
                context = valences[nx].coerceIn(2, 7) - 2
            }
            if (checkSplit) {
                val encoderId = numSymbols - symbolId - 1
                while (splitTop >= 0) {
                    if (source[splitTop] > encoderId) throw DracoUnsupported("split order")
                    if (source[splitTop] != encoderId) break
                    val top = stack[stack.size - 1]
                    val active = if (edge[splitTop] == 1) ct.next(top) else ct.prev(top)
                    splitActive[numSymbols - split[splitTop] - 1] = active
                    splitTop--
                }
            }
        }
        check()
        while (stack.isNotEmpty()) {
            val a = stack.removeAt(stack.size - 1)
            if (startFaces.next()) { // interior start face
                if (faces >= numFaces) throw DracoUnsupported("start faces")
                val vn = ct.vertex(ct.next(a))
                val b = ct.next(ct.leftMost(vn))
                val vx = ct.vertex(ct.next(b))
                val c = ct.next(ct.leftMost(vx))
                if (b < 0 || c < 0 || a == b || a == c || b == c || ct.opp(a) >= 0 || ct.opp(b) >= 0 || ct.opp(c) >= 0)
                    throw DracoUnsupported("bad start face")
                val vp = ct.vertex(ct.next(c))
                val nc = 3 * faces++
                ct.setOpp(nc, a)
                ct.setOpp(nc + 1, b)
                ct.setOpp(nc + 2, c)
                ct.vertexOf[nc] = vx
                ct.vertexOf[nc + 1] = vp
                ct.vertexOf[nc + 2] = vn
            }
        }
        if (faces != numFaces) throw DracoUnsupported("face count mismatch")

        // ---- attributes (PointCloudDecoder::DecodePointAttributes): the descriptors of every decoder, then the
        // first decoder's values, which hold the positions (the encoder makes the position's decoder first).
        val numDecoders = buf.u8()
        if (numDecoders < 1 || numDecoders * 3 > buf.remaining()) throw DracoUnsupported("no attributes")
        val attData = IntArray(numDecoders)
        val decoderType = IntArray(numDecoders)
        val traversal = IntArray(numDecoders)
        for (d in 0 until numDecoders) {
            attData[d] = buf.i8()
            decoderType[d] = buf.u8()
            traversal[d] = buf.u8()
        }
        class Att(val type: Int, val dataType: Int, val components: Int, var seqType: Int = -1)
        val atts = ArrayList<List<Att>>()
        for (d in 0 until numDecoders) {
            val n = buf.varInt()
            if (n.toLong() * 6 > buf.remaining())
                throw DracoUnsupported("attribute count") // five bytes and a type each
            val list = ArrayList<Att>()
            repeat(n) {
                val t = buf.u8()
                val dt = buf.u8()
                val nc = buf.u8()
                buf.u8()
                buf.varint()
                list.add(Att(t, dt, nc))
            }
            for (a in list) a.seqType = buf.u8()
            atts.add(list)
        }
        val first = atts[0]
        if (attData[0] >= 0 || decoderType[0] != 0 || traversal[0] != 0) throw DracoUnsupported("position decoder")
        if (first.isEmpty() || first[0].type != 0 || first[0].components != 3 || first[0].seqType != 2)
            throw DracoUnsupported("positions not first or not quantized")

        // The order the positions are given in: a depth-first traversal over the faces (DepthFirstTraverser).
        val valueOf = IntArray(ct.vertices) { -1 }
        val cornerOfValue = IntArray(ct.vertices)
        var values = 0
        val faceSeen = BooleanArray(numFaces)
        fun visit(v: Int, c: Int) {
            if (v >= 0 && valueOf[v] < 0) {
                valueOf[v] = values
                cornerOfValue[values] = c
                values++
            }
        }
        fun faceVisited(c: Int) = c < 0 || faceSeen[c / 3]
        val dfs = ArrayList<Int>()
        var steps = 0L
        val maxSteps = 4L * numFaces + 4L * ct.vertices + 16
        for (f in 0 until numFaces) {
            var c = 3 * f
            if (f % DracoLimits.CHECK_EVERY == 0) check()
            if (faceSeen[f]) continue
            dfs.clear()
            dfs.add(c)
            visit(ct.vertex(ct.next(c)), ct.next(c))
            visit(ct.vertex(ct.prev(c)), ct.prev(c))
            while (dfs.isNotEmpty()) {
                c = dfs[dfs.size - 1]
                if (faceVisited(c)) {
                    dfs.removeAt(dfs.size - 1)
                    continue
                }
                while (true) {
                    if (++steps > maxSteps) throw DracoUnsupported("traversal loop")
                    if (steps % DracoLimits.CHECK_EVERY == 0L) check()
                    if (c < 0) throw DracoUnsupported("corner without face")
                    faceSeen[c / 3] = true
                    val v = ct.vertex(c)
                    if (v < 0) throw DracoUnsupported("corner without vertex")
                    if (valueOf[v] < 0) {
                        val boundary = ct.onBoundary(v)
                        visit(v, c)
                        if (!boundary) {
                            c = ct.opp(ct.next(c))
                            continue
                        } // GetRightCorner
                    }
                    val right = ct.opp(ct.next(c))
                    val left = ct.opp(ct.prev(c))
                    if (faceVisited(right)) {
                        if (faceVisited(left)) {
                            dfs.removeAt(dfs.size - 1)
                            break
                        }
                        c = left
                    } else if (faceVisited(left)) {
                        c = right
                    } else {
                        dfs[dfs.size - 1] = left
                        dfs.add(right)
                        break
                    }
                }
            }
        }

        // SequentialIntegerAttributeDecoder::DecodeValues for the positions.
        val method = buf.i8()
        var transform = -1
        if (method != -2) transform = buf.i8()
        if (method != -2 && method != 1) throw DracoUnsupported("position prediction $method")
        if (method == 1 && transform != 1) throw DracoUnsupported("position transform $transform")
        val nc = 3
        val q = IntArray(values * nc)
        check()
        if (buf.u8() > 0) decodeSymbols(buf, values * nc, nc, q, check)
        else {
            val bytesPer = buf.u8()
            if (bytesPer !in 1..4 || q.size.toLong() * bytesPer > buf.remaining()) throw DracoUnsupported("raw values")
            for (i in q.indices) {
                var v = 0
                for (k in 0 until bytesPer) v = v or (buf.u8() shl (8 * k))
                q[i] = v
            }
        }
        for (i in q.indices) {
            val s = q[i]
            q[i] = if (s and 1 != 0) -(s ushr 1) - 1 else s ushr 1
        }
        if (method == 1) {
            val minV = buf.i32()
            val maxV = buf.i32()
            val maxDif = maxV.toLong() - minV + 1
            val pred = IntArray(nc)
            fun original(predFrom: IntArray?, predAt: Int, at: Int) {
                for (k in 0 until nc) {
                    var p = if (predFrom == null) pred[k] else predFrom[predAt + k]
                    p = p.coerceIn(minV, maxV)
                    var o = p.toLong() + q[at + k]
                    if (o > maxV) o -= maxDif else if (o < minV) o += maxDif
                    q[at + k] = o.toInt()
                }
            }
            java.util.Arrays.fill(pred, 0)
            if (values > 0) original(null, 0, 0)
            for (p in 1 until values) {
                if (p % DracoLimits.CHECK_EVERY == 0) check()
                val ci = cornerOfValue[p]
                val oc = ct.opp(ci)
                var ok = false
                if (oc >= 0) {
                    val vo = valueOf[ct.vertex(oc)]
                    val vn = valueOf[ct.vertex(ct.next(oc))]
                    val vp = valueOf[ct.vertex(ct.prev(oc))]
                    if (vo in 0 until p && vn in 0 until p && vp in 0 until p) {
                        for (k in 0 until nc) pred[k] = q[vn * nc + k] + q[vp * nc + k] - q[vo * nc + k]
                        ok = true
                    }
                }
                if (ok) original(null, 0, p * nc) else original(q, (p - 1) * nc, p * nc)
            }
        }
        // AttributeQuantizationTransform::DecodeParameters
        val min = FloatArray(nc) { buf.f32() }
        val range = buf.f32()
        val qbits = buf.u8()
        if (qbits < 1 || qbits > 30) throw DracoUnsupported("quantization bits")
        val delta = range / ((1 shl qbits) - 1).toFloat()

        val positions = FloatArray(values * nc)
        for (i in 0 until values * nc) positions[i] = q[i].toFloat() * delta + min[i % nc]
        val indices = IntArray(numFaces * 3)
        for (c in indices.indices) {
            val v = valueOf[ct.vertex(c)]
            if (v < 0) throw DracoUnsupported("corner without value")
            indices[c] = v
        }
        return DracoMesh(positions, indices)
    }
}
