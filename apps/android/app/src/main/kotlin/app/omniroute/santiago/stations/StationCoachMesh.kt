package app.omniroute.santiago.stations

import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.sqrt

/**
 * 3D mesh builder for station train coaches ([StationTrain.mesh]): shaped Swiss double-deck, single-deck/narrow-gauge
 * and locomotive cross-sections with smooth profile normals, watertight recessed window bays (never claiming individual
 * door locations), class and dining markings, bogies and underframe equipment on the track bed, inter-car gangway
 * diaphragms, aerodynamic driving cabs where justified, and platform-side coach selection and sector indicators.
 */
internal object StationCoachMesh {
    /** Selected coach accent (matches the amber chip border, floating label pill and coach card icon). */
    const val SELECTED_ARGB = 0xFFE8A317.toInt()

    private const val COUPLED_GAP_M = 0.24
    private const val OUTER_GAP_M = 0.28
    private const val NOSE_MAX_M = 3.25
    private const val MIN_CAB_CAR_M = 9.0
    private const val WIN_RECESS_M = 0.036

    /**
     * Half-profile from bottom-right skirt `r[0]` (`-lat`) up to roof crown `r[10]` (`lat = 0`), heights in metres
     * above rail head. Mirrored to 21 points (`0..20`) so right segment `k` (`0..9`) mirrors to left segment `19 - k`:
     * `0/19` skirt, `1/18` lower spandrel, `2/17` lower window band, `3/16` inter-deck belt, `4/15` upper window /
     * louvre band, `5/14` upper frieze, `6/13` class/dining stripe band, `7/12` cantrail shoulder, `8..11` arched roof
     * crown.
     */
    private class Profile(
        half: Array<DoubleArray>,
        val lowerWindows: Boolean,
        val upperWindows: Boolean,
        val locoLouvres: Boolean = false,
    ) {
        val pts =
            Array(21) { i ->
                if (i <= 10) half[i] else doubleArrayOf(-half[20 - i][0], half[20 - i][1])
            }
        val crownZ: Double = half[10][1]
        val skirtZ: Double = half[0][1]
        val waistHw: Double = half.maxOf { abs(it[0]) }

        /** Smooth outward unit normals `(nLat, nUp)` around the 21 profile vertices. */
        val normals =
            Array(21) { i ->
                fun segNormal(k: Int): DoubleArray {
                    val a = pts[k]
                    val b = pts[k + 1]
                    val dLat = b[0] - a[0]
                    val dUp = b[1] - a[1]
                    val l = hypot(dLat, dUp).takeIf { it > 1e-9 } ?: 1.0
                    return doubleArrayOf(-dUp / l, dLat / l)
                }
                when (i) {
                    0 -> segNormal(0)
                    20 -> segNormal(19)
                    else -> {
                        val n0 = segNormal(i - 1)
                        val n1 = segNormal(i)
                        val nx = n0[0] + n1[0]
                        val ny = n0[1] + n1[1]
                        val l = hypot(nx, ny).takeIf { it > 1e-9 } ?: 1.0
                        doubleArrayOf(nx / l, ny / l)
                    }
                }
            }

        fun segNormal(k: Int): DoubleArray {
            val a = pts[k]
            val b = pts[(k + 1) % 21]
            val dLat = b[0] - a[0]
            val dUp = b[1] - a[1]
            val l = hypot(dLat, dUp).takeIf { it > 1e-9 } ?: 1.0
            return doubleArrayOf(-dUp / l, dLat / l)
        }

        /** Half-profile indices (`0..10`) omitting strictly colinear interior vertices for clean convex end caps. */
        val capHalfIdx: IntArray = buildList {
            add(0)
            for (i in 1..9) {
                val a = pts[last()]
                val b = pts[i]
                val c = pts[i + 1]
                val cross = abs((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]))
                if (cross > 1e-4) add(i)
            }
            add(10)
        }
            .toIntArray()

        fun isColinearVertex(i: Int): Boolean {
            if (i <= 0 || i >= 20) return false
            val a = pts[i - 1]
            val b = pts[i]
            val c = pts[i + 1]
            return abs((b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0])) <= 1e-4
        }
    }

    /** SBB IC2000 / FV-Dosto Twindexx / KISS double-deck cross-section (~2.90 m wide, 4.58 m above rail). */
    private val PROFILE_DD =
        Profile(
            half =
                arrayOf(
                    doubleArrayOf(-1.28, 0.48), // 0 skirt bottom
                    doubleArrayOf(-1.43, 0.84), // 1 solebar
                    doubleArrayOf(-1.45, 1.16), // 2 lower window sill
                    doubleArrayOf(-1.45, 1.92), // 3 lower window lintel
                    doubleArrayOf(-1.45, 2.50), // 4 upper window sill
                    doubleArrayOf(-1.42, 3.26), // 5 upper window lintel
                    doubleArrayOf(-1.39, 3.50), // 6 class band bottom
                    doubleArrayOf(-1.35, 3.73), // 7 cantrail / class band top
                    doubleArrayOf(-1.14, 4.16), // 8 lower roof shoulder
                    doubleArrayOf(-0.74, 4.47), // 9 upper roof shoulder
                    doubleArrayOf(0.00, 4.58), // 10 roof crown
                ),
            lowerWindows = true,
            upperWindows = true,
        )

    /**
     * Standard-gauge single-deck coach (EW IV / EuroCity dining, sleeper, baggage: ~2.86 m wide, 4.05 m above rail).
     */
    private val PROFILE_SD =
        Profile(
            half =
                arrayOf(
                    doubleArrayOf(-1.26, 0.48),
                    doubleArrayOf(-1.41, 0.84),
                    doubleArrayOf(-1.43, 1.20), // 2 panoramic window sill
                    doubleArrayOf(-1.43, 2.34), // 3 panoramic window lintel
                    doubleArrayOf(-1.42, 2.54),
                    doubleArrayOf(-1.40, 2.72),
                    doubleArrayOf(-1.38, 2.86), // 6 stripe bottom
                    doubleArrayOf(-1.34, 3.08), // 7 cantrail / stripe top
                    doubleArrayOf(-1.12, 3.56),
                    doubleArrayOf(-0.70, 3.92),
                    doubleArrayOf(0.00, 4.05),
                ),
            lowerWindows = true,
            upperWindows = false,
        )

    /** Narrow-gauge regional unit (RBS / RhB / zb / MOB: ~2.66 m wide, 3.80 m above rail). */
    private val PROFILE_NARROW =
        Profile(
            half =
                arrayOf(
                    doubleArrayOf(-1.16, 0.44),
                    doubleArrayOf(-1.30, 0.78),
                    doubleArrayOf(-1.33, 1.12),
                    doubleArrayOf(-1.33, 2.22),
                    doubleArrayOf(-1.32, 2.40),
                    doubleArrayOf(-1.30, 2.54),
                    doubleArrayOf(-1.28, 2.66),
                    doubleArrayOf(-1.23, 2.88),
                    doubleArrayOf(-1.02, 3.36),
                    doubleArrayOf(-0.62, 3.69),
                    doubleArrayOf(0.00, 3.80),
                ),
            lowerWindows = true,
            upperWindows = false,
        )

    /** Mainline electric locomotive (SBB Re 460: ~2.96 m wide, 3.98 m above rail). */
    private val PROFILE_LOCO =
        Profile(
            half =
                arrayOf(
                    doubleArrayOf(-1.34, 0.52),
                    doubleArrayOf(-1.47, 0.90),
                    doubleArrayOf(-1.48, 1.35),
                    doubleArrayOf(-1.48, 1.95),
                    doubleArrayOf(-1.46, 2.12), // 4 cooling louvre bottom
                    doubleArrayOf(-1.42, 2.82), // 5 cooling louvre top
                    doubleArrayOf(-1.38, 3.02),
                    doubleArrayOf(-1.32, 3.22),
                    doubleArrayOf(-1.10, 3.64),
                    doubleArrayOf(-0.68, 3.89),
                    doubleArrayOf(0.00, 3.98),
                ),
            lowerWindows = false,
            upperWindows = false,
            locoLouvres = true,
        )

    private class Livery(
        val body: Int,
        val bodyLow: Int,
        val skirt: Int,
        val cantrail: Int,
        val roofSide: Int,
        val roofCrown: Int,
        val roofPod: Int,
        val glassTop: Int,
        val glassBot: Int,
        val frame: Int,
        val stripe: Int?,
        val stripeHalf: Boolean,
        val stripeSegmented: Boolean,
        val bogie: Int,
        val wheel: Int,
        val shadow: Int,
    )

    fun build(
        model: Station3D.Model,
        t: StationTrain.Layout,
        C: StationPalette,
        selected: Int? = null,
        focusSector: String? = null,
        solid: StationSolid? = null,
    ): MeshData {
        val estVerts = max(1024, t.cars.size * 1150 + 256)
        val m = MeshBuilder(estVerts)
        m.levels(t.level)
        m.material(StationMat.PLAIN)
        val h = model.z(t.level)
        val dark = luminance(C.background) < 0.4
        sectorMarks(m, t, h, C, dark, focusSector, selected)

        val bedDepth = (solid?.trackBedDepths?.get(t.level) ?: 1.1).coerceIn(0.55, 1.5)
        val bedZ = if (t.offTrack) h + 0.03 else h - bedDepth
        // When offTrack (drawn directly on the platform), lift railZ so the lower skirt clears the platform slab.
        val railZ = if (t.offTrack) h - 0.38 else bedZ + 0.18
        val hasSelection = selected != null && t.cars.any { it.index == selected && it.coach != null }

        for (i in t.cars.indices) {
            val car = t.cars[i]
            val d = car.b - car.a
            val fullLen = hypot(d.x, d.y)
            if (fullLen < 1.0) continue
            val u = d * (1.0 / fullLen)
            val n = XY(-u.y, u.x)
            val gapA = if (car.noseA) OUTER_GAP_M else COUPLED_GAP_M
            val gapB = if (car.noseB) OUTER_GAP_M else COUPLED_GAP_M
            val L = fullLen - gapA - gapB
            if (L < 0.5) continue
            val start = car.a + u * gapA
            val coach = car.coach
            val picked = hasSelection && car.index == selected && coach != null
            val prof = profileFor(t, coach)
            val liv = liveryFor(coach, C, dark, picked, hasSelection && !picked)
            val frame = CarFrame(m, start, u, n, railZ)

            val cabA = car.noseA && L >= MIN_CAB_CAR_M
            val cabB = car.noseB && L >= MIN_CAB_CAR_M
            val noseLen = if (cabA || cabB) min(NOSE_MAX_M, L * 0.27) else 0.0
            val x0 = if (cabA) noseLen else 0.0
            val x1 = if (cabB) L - noseLen else L
            // Detailed cab windscreen & Swiss A-headlights only when a known coach/loco justifies claiming a cab.
            val detailCab =
                coach != null &&
                    coach.kind != StationTrain.CoachKind.LUGGAGE &&
                    coach.kind != StationTrain.CoachKind.RESTAURANT &&
                    coach.kind != StationTrain.CoachKind.SLEEPER

            drawMainBody(frame, prof, liv, coach, x0, x1)
            if (cabA)
                drawNose(
                    frame,
                    prof,
                    liv,
                    atA = true,
                    L = L,
                    noseLen = noseLen,
                    detailed = detailCab && !coach.closed,
                    offTrack = t.offTrack,
                )
            else drawFlatEnd(frame, prof, liv, x = 0.0, dir = -1.0)

            if (cabB)
                drawNose(
                    frame,
                    prof,
                    liv,
                    atA = false,
                    L = L,
                    noseLen = noseLen,
                    detailed = detailCab && !coach.closed,
                    offTrack = t.offTrack,
                )
            else drawFlatEnd(frame, prof, liv, x = L, dir = 1.0)

            drawRoofEquipment(frame, prof, liv, coach, x0, x1)
            if (!t.offTrack) {
                drawUndercarriage(frame, prof, liv, L, bedZ, gauge = if (t.narrow) 0.50 else 0.72, picked = picked)
            }

            // Inter-car gangway diaphragm bridging to the next coupled coach.
            if (i + 1 < t.cars.size && !car.noseB) {
                val next = t.cars[i + 1]
                if (!next.noseA)
                    drawGangway(
                        m,
                        start + u * L,
                        next.a + nextDirection(next) * COUPLED_GAP_M,
                        railZ,
                        prof,
                        liv,
                        t.narrow,
                    )
            }
        }
        m.material(StationMat.PLAIN)
        return m.build()
    }

    private fun nextDirection(car: StationTrain.Car): XY {
        val d = car.b - car.a
        val l = hypot(d.x, d.y).takeIf { it > 1e-6 } ?: 1.0
        return d * (1.0 / l)
    }

    private fun profileFor(t: StationTrain.Layout, c: StationTrain.Coach?): Profile =
        when {
            c?.kind == StationTrain.CoachKind.LOCO -> PROFILE_LOCO
            t.narrow -> PROFILE_NARROW
            c?.kind == StationTrain.CoachKind.RESTAURANT ||
                c?.kind == StationTrain.CoachKind.SLEEPER ||
                c?.kind == StationTrain.CoachKind.LUGGAGE -> PROFILE_SD
            else -> PROFILE_DD
        }

    private fun liveryFor(
        c: StationTrain.Coach?,
        C: StationPalette,
        dark: Boolean,
        picked: Boolean,
        receded: Boolean,
    ): Livery {
        val muteTarget = if (dark) 0xFF4A505B.toInt() else 0xFF9AA1AC.toInt()
        fun calm(col: Int) = if (receded) blend(col, muteTarget, 0.24) else col

        val basePearl = if (dark) 0xFFDCE1E9.toInt() else 0xFFF3F5F8.toInt()
        val closedBody = if (dark) 0xFF565B64.toInt() else 0xFF9399A3.toInt()
        val locoRed = if (dark) 0xFFD9303A.toInt() else 0xFFCC1F2A.toInt()

        val rawBody =
            when {
                picked -> blend(basePearl, SELECTED_ARGB, 0.74)
                c?.closed == true -> closedBody
                c?.recommended == true -> blend(basePearl, C.route, 0.72)
                c?.kind == StationTrain.CoachKind.LOCO -> locoRed
                c == null -> if (dark) 0xFFAEB5C0.toInt() else 0xFFD7DCE3.toInt()
                else -> basePearl
            }
        val body = calm(rawBody)
        val bodyLow = scaleColor(body, 0.90)
        val skirt =
            calm(
                when {
                    picked -> 0xFF473A26.toInt()
                    c?.closed == true -> if (dark) 0xFF393C42.toInt() else 0xFF676C75.toInt()
                    else -> if (dark) 0xFF323740.toInt() else 0xFF454B55.toInt()
                },
            )
        val cantrail =
            calm(
                when {
                    picked -> SELECTED_ARGB
                    c?.closed == true -> scaleColor(closedBody, 0.88)
                    c?.recommended == true -> C.route
                    c?.kind == StationTrain.CoachKind.LOCO -> scaleColor(locoRed, 0.92)
                    else -> scaleColor(body, 0.95)
                },
            )
        val roofSide = calm(if (dark) 0xFF707884.toInt() else 0xFF858D99.toInt())
        val roofCrown = calm(if (dark) 0xFF636A76.toInt() else 0xFF777F8B.toInt())
        val roofPod = calm(if (dark) 0xFF4B515B.toInt() else 0xFF5E6570.toInt())

        val closedOrPlaceholder = c?.closed == true || c == null
        val glassTop =
            calm(
                when {
                    c?.closed == true -> if (dark) 0xFF383C44.toInt() else 0xFF5E646E.toInt()
                    c == null -> if (dark) 0xFF4A5564.toInt() else 0xFF687586.toInt()
                    dark -> 0xFF516F90.toInt()
                    else -> 0xFF425C78.toInt()
                },
            )
        val glassBot =
            calm(
                when {
                    closedOrPlaceholder -> scaleColor(glassTop, 0.78)
                    dark -> 0xFF1E2A38.toInt()
                    else -> 0xFF1C2633.toInt()
                },
            )
        val frame = calm(if (dark) 0xFF232830.toInt() else 0xFF2B313B.toInt())

        val rawStripe: Int? =
            when {
                c?.kind == StationTrain.CoachKind.RESTAURANT -> 0xFFE0343F.toInt()
                c?.kind == StationTrain.CoachKind.SLEEPER -> 0xFF2B4F91.toInt()
                c?.travelClass == 1 || c?.travelClass == 12 -> if (picked) 0xFFFFEA54.toInt() else 0xFFF5C400.toInt()
                c?.kind == StationTrain.CoachKind.LOCO -> 0xFFEAECEF.toInt()
                else -> null
            }
        val stripe = rawStripe?.let {
            when {
                c?.closed == true -> blend(it, closedBody, 0.5)
                receded -> blend(it, muteTarget, 0.12)
                else -> it
            }
        }
        val bogie = if (dark) 0xFF262A31.toInt() else 0xFF2E333B.toInt()
        val wheel = if (dark) 0xFF505763.toInt() else 0xFF58606D.toInt()
        val shadow = if (dark) 0xFF101216.toInt() else 0xFF3A3936.toInt()

        return Livery(
            body = body,
            bodyLow = bodyLow,
            skirt = skirt,
            cantrail = cantrail,
            roofSide = roofSide,
            roofCrown = roofCrown,
            roofPod = roofPod,
            glassTop = glassTop,
            glassBot = glassBot,
            frame = frame,
            stripe = stripe,
            stripeHalf = c?.travelClass == 12,
            stripeSegmented = c?.declassed == true,
            bogie = bogie,
            wheel = wheel,
            shadow = shadow,
        )
    }

    /** Local car frame: `along` (0..L along `u`), `lat` (`-hw..+hw` along `n`), `z` (metres above `railZ`). */
    private class CarFrame(
        val m: MeshBuilder,
        val start: XY,
        val u: XY,
        val n: XY,
        val railZ: Double,
    ) {
        fun vertex(
            along: Double,
            lat: Double,
            aboveRail: Double,
            nAlong: Double,
            nLat: Double,
            nUp: Double,
            argb: Int,
        ) {
            val mx = start.x + u.x * along + n.x * lat
            val my = start.y + u.y * along + n.y * lat
            val mz = railZ + aboveRail
            val nl = sqrt(nAlong * nAlong + nLat * nLat + nUp * nUp).takeIf { it > 1e-9 } ?: 1.0
            val mnx = (u.x * nAlong + n.x * nLat) / nl
            val mny = (u.y * nAlong + n.y * nLat) / nl
            val mnz = nUp / nl
            m.color(argb, 1f)
            m.vertex(mx, mz, -my, mnx.toFloat(), mnz.toFloat(), (-mny).toFloat())
        }

        /** Outward-wound quad `(p0, p1, p2, p3)` with smooth per-vertex normals and per-vertex colours. */
        fun quad(
            x0: Double,
            y0: Double,
            z0: Double,
            nx0: Double,
            ny0: Double,
            nz0: Double,
            c0: Int,
            x1: Double,
            y1: Double,
            z1: Double,
            nx1: Double,
            ny1: Double,
            nz1: Double,
            c1: Int,
            x2: Double,
            y2: Double,
            z2: Double,
            nx2: Double,
            ny2: Double,
            nz2: Double,
            c2: Int,
            x3: Double,
            y3: Double,
            z3: Double,
            nx3: Double,
            ny3: Double,
            nz3: Double,
            c3: Int,
        ) {
            vertex(x0, y0, z0, nx0, ny0, nz0, c0)
            vertex(x1, y1, z1, nx1, ny1, nz1, c1)
            vertex(x2, y2, z2, nx2, ny2, nz2, c2)
            vertex(x0, y0, z0, nx0, ny0, nz0, c0)
            vertex(x2, y2, z2, nx2, ny2, nz2, c2)
            vertex(x3, y3, z3, nx3, ny3, nz3, c3)
        }

        /** Flat-shaded quad with automatic outward cross-product normal `(p1 - p0) × (p2 - p0)`. */
        fun flatQuad(
            x0: Double,
            y0: Double,
            z0: Double,
            c0: Int,
            x1: Double,
            y1: Double,
            z1: Double,
            c1: Int = c0,
            x2: Double,
            y2: Double,
            z2: Double,
            c2: Int = c1,
            x3: Double,
            y3: Double,
            z3: Double,
            c3: Int = c0,
        ) {
            val ux = x1 - x0
            val uy = y1 - y0
            val uz = z1 - z0
            val vx = x2 - x0
            val vy = y2 - y0
            val vz = z2 - z0
            val nx = uy * vz - uz * vy
            val ny = uz * vx - ux * vz
            val nz = ux * vy - uy * vx
            if (nx * nx + ny * ny + nz * nz < 1e-18) return
            quad(
                x0,
                y0,
                z0,
                nx,
                ny,
                nz,
                c0,
                x1,
                y1,
                z1,
                nx,
                ny,
                nz,
                c1,
                x2,
                y2,
                z2,
                nx,
                ny,
                nz,
                c2,
                x3,
                y3,
                z3,
                nx,
                ny,
                nz,
                c3,
            )
        }

        /**
         * Axis-aligned box in car coordinates (`x0..x1`, `y0..y1`, `z0..z1` above rail), omitting any face hidden
         * inside adjacent geometry or resting flat against rails/roof/bulkheads.
         */
        fun localBox(
            x0: Double,
            x1: Double,
            y0: Double,
            y1: Double,
            z0: Double,
            z1: Double,
            topC: Int,
            sideC: Int = topC,
            botC: Int = scaleColor(sideC, 0.8),
            right: Boolean = true,
            left: Boolean = true,
            top: Boolean = true,
            bottom: Boolean = true,
            front: Boolean = true,
            back: Boolean = true,
        ) {
            // Right (y0, -lat), Left (y1, +lat), Top (z1, +z), Bottom (z0, -z), Front (x1, +x), Back (x0, -x)
            if (right) flatQuad(x0, y0, z0, sideC, x1, y0, z0, sideC, x1, y0, z1, sideC, x0, y0, z1, sideC)
            if (left) flatQuad(x1, y1, z0, sideC, x0, y1, z0, sideC, x0, y1, z1, sideC, x1, y1, z1, sideC)
            if (top) flatQuad(x0, y0, z1, topC, x1, y0, z1, topC, x1, y1, z1, topC, x0, y1, z1, topC)
            if (bottom) flatQuad(x0, y1, z0, botC, x1, y1, z0, botC, x1, y0, z0, botC, x0, y0, z0, botC)
            if (front) flatQuad(x1, y0, z0, sideC, x1, y1, z0, sideC, x1, y1, z1, sideC, x1, y0, z1, sideC)
            if (back) flatQuad(x0, y1, z0, sideC, x0, y0, z0, sideC, x0, y0, z1, sideC, x0, y1, z1, sideC)
        }
    }

    private fun drawMainBody(
        f: CarFrame,
        prof: Profile,
        liv: Livery,
        coach: StationTrain.Coach?,
        x0: Double,
        x1: Double,
    ) {
        if (x1 - x0 < 0.2) return
        val noSideWindows = coach?.kind == StationTrain.CoachKind.LUGGAGE
        for (k in 0 until 20) {
            val rk = if (k <= 9) k else 19 - k
            when {
                rk == 2 && prof.lowerWindows && !noSideWindows ->
                    drawWindowBand(f, prof, liv, k, x0, x1, bayPitch = 2.15, recess = WIN_RECESS_M, isLouvre = false)
                rk == 4 && prof.upperWindows && !noSideWindows ->
                    drawWindowBand(f, prof, liv, k, x0, x1, bayPitch = 2.15, recess = WIN_RECESS_M, isLouvre = false)
                rk == 4 && prof.locoLouvres ->
                    drawWindowBand(f, prof, liv, k, x0, x1, bayPitch = 1.85, recess = 0.022, isLouvre = true)
                rk == 6 && liv.stripe != null -> drawStripeBand(f, prof, liv, k, x0, x1)
                else -> {
                    val (cA, cB) = bandColors(rk, liv)
                    emitProfileStrip(f, prof, k, x0, x1, cA, cB)
                }
            }
        }
        // Underfloor closing plate from left skirt (20) back to right skirt (0).
        val pL = prof.pts[20]
        val pR = prof.pts[0]
        val underC = scaleColor(liv.skirt, 0.78)
        f.flatQuad(
            x0,
            pL[0],
            pL[1],
            underC,
            x1,
            pL[0],
            pL[1],
            underC,
            x1,
            pR[0],
            pR[1],
            underC,
            x0,
            pR[0],
            pR[1],
            underC,
        )
    }

    private fun bandColors(rk: Int, liv: Livery): Pair<Int, Int> =
        when (rk) {
            0 -> scaleColor(liv.skirt, 0.88) to liv.skirt
            1 -> liv.bodyLow to liv.body
            7 -> liv.cantrail to liv.roofSide
            8 -> liv.roofSide to liv.roofCrown
            9 -> liv.roofCrown to liv.roofCrown
            else -> liv.body to liv.body
        }

    private fun emitProfileStrip(f: CarFrame, prof: Profile, k: Int, x0: Double, x1: Double, cLow: Int, cHigh: Int) {
        val p0 = prof.pts[k]
        val p1 = prof.pts[k + 1]
        val n0 = prof.normals[k]
        val n1 = prof.normals[k + 1]
        val (c0, c1) = if (k <= 9) cLow to cHigh else cHigh to cLow
        f.quad(
            x0,
            p0[0],
            p0[1],
            0.0,
            n0[0],
            n0[1],
            c0,
            x1,
            p0[0],
            p0[1],
            0.0,
            n0[0],
            n0[1],
            c0,
            x1,
            p1[0],
            p1[1],
            0.0,
            n1[0],
            n1[1],
            c1,
            x0,
            p1[0],
            p1[1],
            0.0,
            n1[0],
            n1[1],
            c1,
        )
    }

    private fun drawStripeBand(f: CarFrame, prof: Profile, liv: Livery, k: Int, x0: Double, x1: Double) {
        val stripe =
            liv.stripe
                ?: run {
                    emitProfileStrip(f, prof, k, x0, x1, liv.body, liv.cantrail)
                    return
                }
        if (liv.stripeHalf) {
            val mid = (x0 + x1) * 0.5
            emitProfileStrip(f, prof, k, x0, mid, stripe, stripe)
            emitProfileStrip(f, prof, k, mid, x1, liv.body, liv.body)
        } else if (liv.stripeSegmented) {
            val n = max(3, ((x1 - x0) / 3.2).roundToInt())
            val step = (x1 - x0) / n
            for (i in 0 until n) {
                val a = x0 + i * step
                val b = a + step * 0.68
                emitProfileStrip(f, prof, k, a, b, stripe, stripe)
                emitProfileStrip(f, prof, k, b, a + step, liv.body, liv.body)
            }
        } else {
            emitProfileStrip(f, prof, k, x0, x1, stripe, stripe)
        }
    }

    /**
     * Watertight recessed window (or locomotive cooling louvre) band along segment `k`: uniform window rhythm with
     * proud body-coloured structural pillars, 3D sill/lintel reveals and vertical sky-reflection glass shading. Never
     * places door cutouts or claims individual door locations.
     */
    private fun drawWindowBand(
        f: CarFrame,
        prof: Profile,
        liv: Livery,
        k: Int,
        x0: Double,
        x1: Double,
        bayPitch: Double,
        recess: Double,
        isLouvre: Boolean,
    ) {
        val span = x1 - x0
        val endPier = min(1.05, span * 0.14)
        val wx0 = x0 + endPier
        val wx1 = x1 - endPier
        if (wx1 - wx0 < 1.1) {
            emitProfileStrip(f, prof, k, x0, x1, liv.body, liv.body)
            return
        }
        val winSpan = wx1 - wx0
        val bays = max(1, (winSpan / bayPitch).roundToInt())
        val pitch = winSpan / bays
        val pillarW = (pitch * 0.21).coerceIn(0.32, 0.52)
        val halfPillar = pillarW * 0.5
        val troughA = wx0 + halfPillar
        val troughB = wx1 - halfPillar
        if (troughB - troughA < 0.2) {
            emitProfileStrip(f, prof, k, x0, x1, liv.body, liv.body)
            return
        }

        // Merge each end pier with its adjacent half-pillar so no coplanar seam splits the outer wall.
        if (troughA > x0 + 1e-4) emitProfileStrip(f, prof, k, x0, troughA, liv.body, liv.body)
        if (x1 > troughB + 1e-4) emitProfileStrip(f, prof, k, troughB, x1, liv.body, liv.body)

        val rightSide = k <= 9
        val pA = prof.pts[k]
        val pB = prof.pts[k + 1]
        val pBot = if (rightSide) pA else pB
        val pTop = if (rightSide) pB else pA
        val sn = prof.segNormal(k)
        val inLat = -sn[0] * recess
        val inUp = -sn[1] * recess

        val paneTopC = if (isLouvre) scaleColor(liv.roofPod, 0.88) else liv.glassTop
        val paneBotC = if (isLouvre) scaleColor(liv.roofPod, 0.72) else liv.glassBot
        val sillC = scaleColor(liv.frame, 1.12)
        val lintelC = scaleColor(liv.frame, 0.78)
        val revealC = scaleColor(liv.body, 0.88)

        // Single continuous watertight recessed trough (glass, sill, lintel, end reveals) behind proud outer mullions.
        val yBotO = pBot[0]
        val zBotO = pBot[1]
        val yTopO = pTop[0]
        val zTopO = pTop[1]
        val yBotI = yBotO + inLat
        val zBotI = zBotO + inUp
        val yTopI = yTopO + inLat
        val zTopI = zTopO + inUp
        if (rightSide) {
            f.quad(
                troughA,
                yBotI,
                zBotI,
                0.0,
                sn[0],
                sn[1],
                paneBotC,
                troughB,
                yBotI,
                zBotI,
                0.0,
                sn[0],
                sn[1],
                paneBotC,
                troughB,
                yTopI,
                zTopI,
                0.0,
                sn[0],
                sn[1],
                paneTopC,
                troughA,
                yTopI,
                zTopI,
                0.0,
                sn[0],
                sn[1],
                paneTopC,
            )
            f.flatQuad(
                troughA,
                yBotO,
                zBotO,
                sillC,
                troughB,
                yBotO,
                zBotO,
                sillC,
                troughB,
                yBotI,
                zBotI,
                sillC,
                troughA,
                yBotI,
                zBotI,
                sillC,
            )
            f.flatQuad(
                troughA,
                yTopI,
                zTopI,
                lintelC,
                troughB,
                yTopI,
                zTopI,
                lintelC,
                troughB,
                yTopO,
                zTopO,
                lintelC,
                troughA,
                yTopO,
                zTopO,
                lintelC,
            )
            f.flatQuad(
                troughA,
                yBotO,
                zBotO,
                revealC,
                troughA,
                yBotI,
                zBotI,
                revealC,
                troughA,
                yTopI,
                zTopI,
                revealC,
                troughA,
                yTopO,
                zTopO,
                revealC,
            )
            f.flatQuad(
                troughB,
                yBotI,
                zBotI,
                revealC,
                troughB,
                yBotO,
                zBotO,
                revealC,
                troughB,
                yTopO,
                zTopO,
                revealC,
                troughB,
                yTopI,
                zTopI,
                revealC,
            )
        } else {
            f.quad(
                troughA,
                yTopI,
                zTopI,
                0.0,
                sn[0],
                sn[1],
                paneTopC,
                troughB,
                yTopI,
                zTopI,
                0.0,
                sn[0],
                sn[1],
                paneTopC,
                troughB,
                yBotI,
                zBotI,
                0.0,
                sn[0],
                sn[1],
                paneBotC,
                troughA,
                yBotI,
                zBotI,
                0.0,
                sn[0],
                sn[1],
                paneBotC,
            )
            f.flatQuad(
                troughA,
                yBotI,
                zBotI,
                sillC,
                troughB,
                yBotI,
                zBotI,
                sillC,
                troughB,
                yBotO,
                zBotO,
                sillC,
                troughA,
                yBotO,
                zBotO,
                sillC,
            )
            f.flatQuad(
                troughA,
                yTopO,
                zTopO,
                lintelC,
                troughB,
                yTopO,
                zTopO,
                lintelC,
                troughB,
                yTopI,
                zTopI,
                lintelC,
                troughA,
                yTopI,
                zTopI,
                lintelC,
            )
            f.flatQuad(
                troughA,
                yTopO,
                zTopO,
                revealC,
                troughA,
                yTopI,
                zTopI,
                revealC,
                troughA,
                yBotI,
                zBotI,
                revealC,
                troughA,
                yBotO,
                zBotO,
                revealC,
            )
            f.flatQuad(
                troughB,
                yTopI,
                zTopI,
                revealC,
                troughB,
                yTopO,
                zTopO,
                revealC,
                troughB,
                yBotO,
                zBotO,
                revealC,
                troughB,
                yBotI,
                zBotI,
                revealC,
            )
        }

        for (b in 0 until bays - 1) {
            val pilA = wx0 + (b + 1) * pitch - halfPillar
            val pilB = wx0 + (b + 1) * pitch + halfPillar
            emitProfileStrip(f, prof, k, pilA, pilB, liv.body, liv.body)
        }
    }

    /** Symmetric convex strip triangulation of a cross-section ring facing `dir` (`-1` at `x = 0`, `+1` at `x = L`). */
    private fun drawCap(
        f: CarFrame,
        x: Double,
        pts: Array<DoubleArray>,
        capHalfIdx: IntArray,
        dir: Double,
        color: Int,
    ) {
        val m = capHalfIdx.size
        for (j in 0 until m - 2) {
            val a = capHalfIdx[j]
            val b = capHalfIdx[j + 1]
            val pR = pts[a]
            val pL = pts[20 - a]
            val qR = pts[b]
            val qL = pts[20 - b]
            if (dir > 0) {
                f.quad(
                    x,
                    pR[0],
                    pR[1],
                    dir,
                    0.0,
                    0.0,
                    color,
                    x,
                    pL[0],
                    pL[1],
                    dir,
                    0.0,
                    0.0,
                    color,
                    x,
                    qL[0],
                    qL[1],
                    dir,
                    0.0,
                    0.0,
                    color,
                    x,
                    qR[0],
                    qR[1],
                    dir,
                    0.0,
                    0.0,
                    color,
                )
            } else {
                f.quad(
                    x,
                    pL[0],
                    pL[1],
                    dir,
                    0.0,
                    0.0,
                    color,
                    x,
                    pR[0],
                    pR[1],
                    dir,
                    0.0,
                    0.0,
                    color,
                    x,
                    qR[0],
                    qR[1],
                    dir,
                    0.0,
                    0.0,
                    color,
                    x,
                    qL[0],
                    qL[1],
                    dir,
                    0.0,
                    0.0,
                    color,
                )
            }
        }
        val topIdx = capHalfIdx[m - 2]
        val pR = pts[topIdx]
        val pL = pts[20 - topIdx]
        val crown = pts[10]
        if (dir > 0) {
            f.vertex(x, pR[0], pR[1], dir, 0.0, 0.0, color)
            f.vertex(x, pL[0], pL[1], dir, 0.0, 0.0, color)
            f.vertex(x, crown[0], crown[1], dir, 0.0, 0.0, color)
        } else {
            f.vertex(x, pL[0], pL[1], dir, 0.0, 0.0, color)
            f.vertex(x, pR[0], pR[1], dir, 0.0, 0.0, color)
            f.vertex(x, crown[0], crown[1], dir, 0.0, 0.0, color)
        }
    }

    /** Flat end bulkhead at a coupled or square coach end (`dir = -1` at `x = 0`, `dir = +1` at `x = L`). */
    private fun drawFlatEnd(f: CarFrame, prof: Profile, liv: Livery, x: Double, dir: Double) {
        drawCap(f, x, prof.pts, prof.capHalfIdx, dir, scaleColor(liv.body, 0.86))
    }

    /**
     * Multi-ring aerodynamic driving end (`atA`: `0..noseLen` facing `-u`; `!atA`: `L-noseLen..L` facing `+u`). When
     * [detailed] is true (a known passenger end-car or locomotive), includes flush-bonded panoramic cab windscreen,
     * driver side windows, snowplough apron and the Swiss 3-point A-headlight cluster.
     */
    private fun drawNose(
        f: CarFrame,
        prof: Profile,
        liv: Livery,
        atA: Boolean,
        L: Double,
        noseLen: Double,
        detailed: Boolean,
        offTrack: Boolean = false,
    ) {
        data class RingSpec(val fracFromJoin: Double, val sw: Double, val sh: Double, val baseZ: Double)

        val base0 = prof.skirtZ
        val drop = if (offTrack) 0.0 else 1.0
        // Ordered from body join (0.0) out to nose tip (1.0): brow -> windscreen base (hood) -> prow -> snowplough tip.
        val specs =
            arrayOf(
                RingSpec(0.00, 1.00, 1.00, base0),
                RingSpec(0.18, 0.97, 0.92, base0 - 0.03 * drop),
                RingSpec(0.62, 0.89, 0.56, base0 - 0.10 * drop),
                RingSpec(0.90, 0.77, 0.34, base0 - 0.16 * drop),
                RingSpec(1.00, 0.66, 0.22, base0 - 0.18 * drop),
            )
        class NoseRing(val x: Double, val pts: Array<DoubleArray>, val specIdx: Int)

        val ordered =
            Array(specs.size) { idx ->
                val sp = if (atA) specs[specs.size - 1 - idx] else specs[idx]
                val specIdx = if (atA) specs.size - 1 - idx else idx
                val x = if (atA) noseLen * (1.0 - sp.fracFromJoin) else (L - noseLen) + noseLen * sp.fracFromJoin
                val ringPts =
                    Array(21) { k ->
                        val p = prof.pts[k]
                        val t = ((p[1] - base0) / max(0.1, prof.crownZ - base0)).coerceIn(0.0, 1.0)
                        doubleArrayOf(p[0] * sp.sw, sp.baseZ + (prof.crownZ - base0) * sp.sh * t)
                    }
                NoseRing(x, ringPts, specIdx)
            }

        for (r in 0 until ordered.size - 1) {
            val ra = ordered[r]
            val rb = ordered[r + 1]
            // Stage between specIdx 1 (brow) and 2 (hood) is the raked cab windscreen slope.
            val minStage = min(ra.specIdx, rb.specIdx)
            val isWindscreenStage = detailed && minStage == 1
            val isApronStage = minStage >= 3
            fun segSpec(k: Int): Triple<Boolean, Int, Int> {
                val rk = if (k <= 9) k else 19 - k
                val isFrontScreen = isWindscreenStage && k in 8..11
                val isDriverSideWin = isWindscreenStage && (k == 4 || k == 15)
                val (cA, cB) =
                    when {
                        isFrontScreen || isDriverSideWin -> {
                            val hi = liv.glassTop
                            val lo = liv.glassBot
                            if (atA) lo to hi else hi to lo
                        }
                        isApronStage && rk <= 2 -> liv.skirt to liv.skirt
                        rk == 0 -> liv.skirt to liv.skirt
                        rk >= 8 && minStage == 0 -> liv.roofSide to liv.roofCrown
                        rk == 7 && minStage <= 1 -> liv.cantrail to liv.cantrail
                        else -> liv.body to liv.body
                    }
                return Triple(isFrontScreen, cA, cB)
            }
            var k = 0
            while (k < 20) {
                val (isFrontScreen, cA, cB) = segSpec(k)
                var kEnd = k + 1
                // Merge consecutive strictly coplanar same-colour nose wall segments on the same side.
                if (!isFrontScreen && cA == cB) {
                    val sideLimit = if (k <= 9) 10 else 20
                    while (kEnd < sideLimit && prof.isColinearVertex(kEnd)) {
                        val (nextScreen, ncA, ncB) = segSpec(kEnd)
                        if (nextScreen || ncA != cA || ncB != cB) break
                        kEnd++
                    }
                }
                val p00 = ra.pts[k]
                val p10 = rb.pts[k]
                val p11 = rb.pts[kEnd]
                val p01 = ra.pts[kEnd]
                // For front windscreen facets, cA is along ra.x and cB along rb.x; for body bands, radial low/high.
                if (isFrontScreen) {
                    f.flatQuad(
                        ra.x,
                        p00[0],
                        p00[1],
                        cA,
                        rb.x,
                        p10[0],
                        p10[1],
                        cB,
                        rb.x,
                        p11[0],
                        p11[1],
                        cB,
                        ra.x,
                        p01[0],
                        p01[1],
                        cA,
                    )
                } else {
                    val (c0, c1) = if (k <= 9) cA to cB else cB to cA
                    f.flatQuad(
                        ra.x,
                        p00[0],
                        p00[1],
                        c0,
                        rb.x,
                        p10[0],
                        p10[1],
                        c0,
                        rb.x,
                        p11[0],
                        p11[1],
                        c1,
                        ra.x,
                        p01[0],
                        p01[1],
                        c1,
                    )
                }
                k = kEnd
            }
        }

        // Front tip cap (coupler / bumper face)
        val tipRing = if (atA) ordered.first() else ordered.last()
        val tipDir = if (atA) -1.0 else 1.0
        drawCap(f, tipRing.x, tipRing.pts, prof.capHalfIdx, tipDir, liv.skirt)

        // Swiss 3-point A-headlight housings (two lower prow lamps + one upper brow lamp)
        if (detailed) {
            val prowRing = ordered.first { it.specIdx == 3 }
            val browRing = ordered.first { it.specIdx == 1 }
            val lampC = 0xFFFBF8EA.toInt()
            val bezelC = liv.frame
            fun emitLamp(lx0: Double, lx1: Double, y0: Double, y1: Double, z0: Double, z1: Double) {
                // Dark bezel surround (skipping the back face buried inside the nose)
                f.localBox(lx0, lx1, y0, y1, z0, z1, bezelC, bezelC, bezelC, front = false, back = false)
                f.m.material(StationMat.UNLIT)
                if (tipDir > 0) {
                    f.flatQuad(lx1, y0, z0, lampC, lx1, y1, z0, lampC, lx1, y1, z1, lampC, lx1, y0, z1, lampC)
                } else {
                    f.flatQuad(lx0, y1, z0, lampC, lx0, y0, z0, lampC, lx0, y0, z1, lampC, lx0, y1, z1, lampC)
                }
                f.m.material(StationMat.PLAIN)
            }
            val px = prowRing.x
            val pz = prowRing.pts[10][1] - 0.06
            val py = abs(prowRing.pts[7][0]) * 0.68
            for (sgn in listOf(-1.0, 1.0)) {
                val lx0 = min(px, px + tipDir * 0.09)
                val lx1 = max(px, px + tipDir * 0.09)
                emitLamp(lx0, lx1, sgn * py - 0.13, sgn * py + 0.13, pz - 0.08, pz + 0.08)
            }
            val bx = browRing.x + tipDir * 0.16
            val bz = browRing.pts[10][1] - 0.16
            val tx0 = min(bx - tipDir * 0.08, bx + tipDir * 0.05)
            val tx1 = max(bx - tipDir * 0.08, bx + tipDir * 0.05)
            emitLamp(tx0, tx1, -0.10, 0.10, bz - 0.06, bz + 0.06)
        }
    }

    /** Subtle low-profile HVAC roof pods on passenger coaches, or folded pantographs on locomotives. */
    private fun drawRoofEquipment(
        f: CarFrame,
        prof: Profile,
        liv: Livery,
        coach: StationTrain.Coach?,
        x0: Double,
        x1: Double,
    ) {
        val span = x1 - x0
        if (span < 6.0) return
        val z0 = prof.crownZ - 0.03
        if (coach?.kind == StationTrain.CoachKind.LOCO) {
            // Two folded silver-graphite pantograph frames near either cab end (bottom faces buried in roof / base)
            val pantoC = scaleColor(liv.roofSide, 1.1)
            val baseC = liv.roofPod
            for (frac in listOf(0.22, 0.78)) {
                val cx = x0 + span * frac
                f.localBox(cx - 1.1, cx + 1.1, -0.58, 0.58, z0, z0 + 0.09, baseC, baseC, bottom = false)
                f.localBox(cx - 0.85, cx + 0.85, -0.42, 0.42, z0 + 0.09, z0 + 0.19, pantoC, pantoC, bottom = false)
            }
        } else {
            val podLen = min(3.2, span * 0.18)
            for (frac in listOf(0.24, 0.76)) {
                val cx = x0 + span * frac
                f.localBox(
                    cx - podLen * 0.5,
                    cx + podLen * 0.5,
                    -0.54,
                    0.54,
                    z0,
                    z0 + 0.075,
                    liv.roofPod,
                    scaleColor(liv.roofPod, 0.9),
                    bottom = false,
                )
            }
        }
    }

    /** Bogies, wheelsets on the rails, central underframe equipment bay and track-bed contact shadow. */
    private fun drawUndercarriage(
        f: CarFrame,
        prof: Profile,
        liv: Livery,
        L: Double,
        bedZ: Double,
        gauge: Double,
        picked: Boolean,
    ) {
        // Track-bed contact shadow ribbon (and warm amber under-rim on the selected coach)
        val shZ = (bedZ - f.railZ) + 0.025
        val shHw = prof.waistHw * 0.94
        f.flatQuad(
            0.3,
            -shHw,
            shZ,
            liv.shadow,
            L - 0.3,
            -shHw,
            shZ,
            liv.shadow,
            L - 0.3,
            shHw,
            shZ,
            liv.shadow,
            0.3,
            shHw,
            shZ,
            liv.shadow,
        )
        if (picked) {
            f.m.material(StationMat.UNLIT)
            val rimHw = prof.waistHw + 0.16
            val rimZ = shZ + 0.012
            for (sgn in listOf(-1.0, 1.0)) {
                val yA = if (sgn < 0) -rimHw else shHw
                val yB = if (sgn < 0) -shHw else rimHw
                f.flatQuad(
                    0.2,
                    yA,
                    rimZ,
                    SELECTED_ARGB,
                    L - 0.2,
                    yA,
                    rimZ,
                    SELECTED_ARGB,
                    L - 0.2,
                    yB,
                    rimZ,
                    SELECTED_ARGB,
                    0.2,
                    yB,
                    rimZ,
                    SELECTED_ARGB,
                )
            }
            f.m.material(StationMat.PLAIN)
        }

        if (L < 7.0) return
        val bogieInset = min(3.55, L * 0.22)
        val bogieCenters = listOf(bogieInset, L - bogieInset)
        // Bolster sits cleanly between the wheels up to the skirt floor so wheel profiles remain visible on the rails.
        val bolsterHw = max(0.24, gauge - 0.09)
        val wheelTop = min(0.44, prof.skirtZ)
        for (bc in bogieCenters) {
            f.localBox(
                bc - 1.32,
                bc + 1.32,
                -bolsterHw,
                bolsterHw,
                0.16,
                prof.skirtZ,
                liv.bogie,
                liv.bogie,
                top = false,
                bottom = false,
            )
            // Two wheelsets resting down on the rail head (0.02..0.44 above rail); omit buried inner/top/rail faces.
            for (ax in listOf(bc - 0.88, bc + 0.88)) {
                for (sgn in listOf(-1.0, 1.0)) {
                    val wy = sgn * gauge
                    f.localBox(
                        ax - 0.38,
                        ax + 0.38,
                        wy - 0.09,
                        wy + 0.09,
                        0.02,
                        wheelTop,
                        liv.wheel,
                        liv.wheel,
                        right = sgn < 0,
                        left = sgn > 0,
                        top = false,
                        bottom = false,
                    )
                }
            }
        }
        // Central underframe equipment bay between the bogies (top buried in floor, bottom hidden above shadow)
        if (L >= 14.0) {
            val eqHw = min(0.98, prof.waistHw * 0.68)
            val eqC = scaleColor(liv.bogie, 1.12)
            f.localBox(L * 0.35, L * 0.65, -eqHw, eqHw, 0.20, prof.skirtZ, eqC, eqC, top = false, bottom = false)
        }
    }

    /** Dark rubber inter-car gangway diaphragm bridging two coupled coaches. */
    private fun drawGangway(
        m: MeshBuilder,
        endA: XY,
        startB: XY,
        railZ: Double,
        prof: Profile,
        liv: Livery,
        narrow: Boolean,
    ) {
        val d = startB - endA
        val gap = hypot(d.x, d.y)
        if (gap < 0.05 || gap > 1.8) return
        val u = d * (1.0 / gap)
        val n = XY(-u.y, u.x)
        val hw = if (narrow) 0.88 else 0.98
        val z0 = railZ + prof.skirtZ + 0.14
        val z1 = railZ + min(prof.crownZ - 0.52, 3.65)
        if (z1 <= z0) return
        val bellowC = scaleColor(liv.bogie, 0.92)
        val f = CarFrame(m, endA - u * 0.04, u, n, 0.0)
        // Front and back end caps sit embedded 4 cm inside the adjacent coaches' bulkheads.
        f.localBox(0.0, gap + 0.08, -hw, hw, z0, z1, bellowC, bellowC, front = false, back = false)
    }

    /**
     * Platform edge markings: sector divider ticks from the model's own sector ends, focused sector band in [C.route],
     * and a crisp platform-side selection bar beside the selected coach (spanning the whole coach, never claiming
     * doors).
     */
    private fun sectorMarks(
        m: MeshBuilder,
        t: StationTrain.Layout,
        h: Double,
        C: StationPalette,
        dark: Boolean,
        focus: String?,
        selected: Int?,
    ) {
        val near = if (t.offTrack) 0.2 else 1.8
        val far = near + 1.4
        val top = h + 0.04
        fun quad(a: XY, b: XY, n0: Double = near, n1: Double = far, z: Double = top) {
            if (hypot(b.x - a.x, b.y - a.y) < 1e-3) return
            val ring = listOf(a + t.side * n0, b + t.side * n0, b + t.side * n1, a + t.side * n1)
            // Renderer draws double-sided (GL_CULL_FACE disabled) and unlit here; one upward face avoids coplanar
            // Z-fighting.
            m.flat(ring, z)
        }
        m.material(StationMat.UNLIT)
        if (t.sectors.isNotEmpty()) {
            val key = focus?.let { StationTrain.sectorKey(it) }
            t.sectors
                .firstOrNull { key != null && StationTrain.sectorKey(it.name) == key }
                ?.let { s ->
                    m.color(C.route, 1f)
                    quad(s.a, s.b)
                }
            m.color(if (dark) 0xFFE6E6E6.toInt() else 0xFF30343A.toInt(), 1f)
            val ends = t.sectors.flatMap { listOf(it.s0, it.s1) }.distinctBy { (it * 10).roundToInt() }
            for (s in ends) {
                val sec = t.sectors.firstOrNull { abs(it.s0 - s) < 0.05 } ?: t.sectors.first { abs(it.s1 - s) < 0.05 }
                val p = if (abs(sec.s0 - s) < 0.05) sec.a else sec.b
                val d = (sec.b - sec.a).let { it * (1.0 / (hypot(it.x, it.y).takeIf { l -> l > 0 } ?: 1.0)) }
                quad(p - d * 0.2, p + d * 0.2, z = top + 0.004)
            }
        }
        // Platform-edge selection bar along the selected coach's span
        val selCar = selected?.let { idx -> t.cars.firstOrNull { it.index == idx && it.coach != null } }
        if (selCar != null) {
            val d = selCar.b - selCar.a
            val l = hypot(d.x, d.y)
            if (l > 1.0) {
                val u = d * (1.0 / l)
                m.color(SELECTED_ARGB, 1f)
                quad(selCar.a + u * 0.35, selCar.b - u * 0.35, n0 = near - 0.12, n1 = near + 0.36, z = top + 0.008)
            }
        }
        m.material(StationMat.PLAIN)
    }

    internal fun luminance(argb: Int): Double {
        val r = ((argb shr 16) and 0xFF) / 255.0
        val g = ((argb shr 8) and 0xFF) / 255.0
        val b = (argb and 0xFF) / 255.0
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    internal fun scaleColor(argb: Int, factor: Double): Int {
        val a = argb and 0xFF000000.toInt()
        val r = (((argb shr 16) and 0xFF) * factor).roundToInt().coerceIn(0, 255)
        val g = (((argb shr 8) and 0xFF) * factor).roundToInt().coerceIn(0, 255)
        val b = ((argb and 0xFF) * factor).roundToInt().coerceIn(0, 255)
        return a or (r shl 16) or (g shl 8) or b
    }

    internal fun blend(c0: Int, c1: Int, t: Double): Int {
        val f = t.coerceIn(0.0, 1.0)
        val r0 = (c0 shr 16) and 0xFF
        val g0 = (c0 shr 8) and 0xFF
        val b0 = c0 and 0xFF
        val r1 = (c1 shr 16) and 0xFF
        val g1 = (c1 shr 8) and 0xFF
        val b1 = c1 and 0xFF
        val r = (r0 + (r1 - r0) * f).roundToInt().coerceIn(0, 255)
        val g = (g0 + (g1 - g0) * f).roundToInt().coerceIn(0, 255)
        val b = (b0 + (b1 - b0) * f).roundToInt().coerceIn(0, 255)
        return 0xFF000000.toInt() or (r shl 16) or (g shl 8) or b
    }
}
