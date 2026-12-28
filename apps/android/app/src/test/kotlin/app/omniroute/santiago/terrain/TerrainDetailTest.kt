package app.omniroute.santiago.terrain

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class TerrainDetailTest {
    @Test
    fun reliefAvoidsPrintedRoofsInTownAndRetainsMapNamesForTrailsAndWideViews() {
        assertFalse(nationalMapDefault(15.5, trails = false, buildings = true))
        assertTrue(nationalMapDefault(15.5, trails = true, buildings = true))
        assertTrue(nationalMapDefault(12.0, trails = false, buildings = true))
        assertTrue(nationalMapDefault(16.0, trails = false, buildings = false))
    }

    @Test
    fun nightColorsRespectImageryAndUseTheSameHazeAcrossSurfaces() {
        assertEquals(0f, tileColorStyle(TerrainLayer.PHOTO), 0f)
        assertEquals(1f, tileColorStyle(null), 0f)
        assertEquals(1f, tileColorStyle(TerrainLayer.MAP), 0f)
        assertEquals(2f, tileColorStyle(TerrainLayer.RELIEF), 0f)
        for (shader in listOf(TerrainShaders.TERRAIN_FRAGMENT, TerrainShaders.SKY_FRAGMENT, BuildingShaders.FRAGMENT)) {
            assertTrue(shader.contains("uniform float uNight;"))
            assertTrue(shader.contains(TerrainShaders.HAZE))
        }
        val normal = BuildingShaders.color(false)
        val dark = BuildingShaders.color(false, dark = true)
        assertTrue(dark[2] > dark[0] && dark.indices.all { dark[it] in 0.3f..normal[it] })
        assertArrayEquals(BuildingShaders.color(true), BuildingShaders.color(true, dark = true), 0f)
    }

    private class FakeTileState(
        val meshes: MutableSet<TileXY> = HashSet(),
        val images: MutableSet<TileKey> = HashSet(),
    ) : TileState {
        override fun hasMesh(t: TileXY) = t in meshes

        override fun hasImage(layer: TerrainLayer, t: TileXY) = TileKey(layer, t) in images
    }

    @Test
    fun tiersClassifyDevicesAndKeepBudgetsBounded() {
        assertEquals(
            TerrainTier.LOW,
            TerrainTier.of(lowMemory = true, memoryClassMb = 512, totalMemBytes = 12_000_000_000L),
        )
        assertEquals(
            TerrainTier.HIGH,
            TerrainTier.of(lowMemory = false, memoryClassMb = 256, totalMemBytes = 8_000_000_000L),
        )
        assertEquals(
            TerrainTier.NORMAL,
            TerrainTier.of(lowMemory = false, memoryClassMb = 192, totalMemBytes = 8_000_000_000L),
        )
        assertEquals(
            TerrainTier.NORMAL,
            TerrainTier.of(lowMemory = false, memoryClassMb = 512, totalMemBytes = 6_000_000_000L),
        )

        assertEquals(128, TerrainTier.LOW.demSize(13))
        assertEquals(256, TerrainTier.NORMAL.demSize(13))
        assertEquals(256, TerrainTier.HIGH.demSize(12))
        assertEquals(512, TerrainTier.HIGH.demSize(13))
        assertFalse(TerrainTier.LOW.trueColour)
        assertFalse(TerrainTier.NORMAL.trueColour)
        assertTrue(TerrainTier.HIGH.trueColour)

        for (tier in TerrainTier.entries) {
            assertTrue("$tier gpuTileCap >= tileBudget", tier.gpuTileCap >= tier.tileBudget)
            assertTrue("$tier elevationCapacity > 0", tier.elevationCapacity > 0)
            assertTrue("$tier imageryCapacity > 0", tier.imageryCapacity > 0)
            assertTrue("$tier imageryMaxZoom <= 18", tier.imageryMaxZoom <= TerrainLayer.MAP.maxZoom)
        }
        assertTrue(TerrainTier.LOW.gpuTileCap < TerrainTier.NORMAL.gpuTileCap)
        assertTrue(TerrainTier.NORMAL.gpuTileCap < TerrainTier.HIGH.gpuTileCap)

        for (z in listOf(5.0, 9.5, 12.0, 15.2, 17.5)) {
            assertEquals(
                TerrainScale.imageryZoom(z, TerrainTier.LOW.imageryMaxZoom),
                TerrainTier.LOW.targetImageryZoom(z, 2.625f),
            )
            assertTrue(
                TerrainTier.NORMAL.targetImageryZoom(z, 2.625f) in
                    TerrainScale.imageryZoom(z, TerrainTier.NORMAL.imageryMaxZoom)..TerrainTier.NORMAL.imageryMaxZoom,
            )
            assertTrue(
                TerrainTier.HIGH.targetImageryZoom(z, 3.5f) in
                    TerrainScale.imageryZoom(z, TerrainTier.HIGH.imageryMaxZoom)..TerrainTier.HIGH.imageryMaxZoom,
            )
        }
        assertTrue(TerrainTier.NORMAL.splitPx(2.625f) <= 576.0)
        assertTrue(TerrainTier.HIGH.splitPx(2.625f) <= TerrainTier.NORMAL.splitPx(2.625f))
        assertTrue(TerrainTier.NORMAL.maxAnisotropy >= 8f)
        assertTrue(TerrainTier.HIGH.maxAnisotropy >= TerrainTier.NORMAL.maxAnisotropy)
    }

    @Test
    fun uvMapsChildIntoAncestorSubRects() {
        val parent = TileXY(10, 530, 360)
        assertArrayEquals(TileFallback.IDENTITY, TileFallback.uv(parent, parent), 0f)
        val kids = TileFallback.children(parent)
        assertEquals(4, kids.size)
        assertArrayEquals(floatArrayOf(0.5f, 0.5f, 0.0f, 0.0f), TileFallback.uv(kids[0], parent), 1e-6f)
        assertArrayEquals(floatArrayOf(0.5f, 0.5f, 0.5f, 0.0f), TileFallback.uv(kids[1], parent), 1e-6f)
        assertArrayEquals(floatArrayOf(0.5f, 0.5f, 0.0f, 0.5f), TileFallback.uv(kids[2], parent), 1e-6f)
        assertArrayEquals(floatArrayOf(0.5f, 0.5f, 0.5f, 0.5f), TileFallback.uv(kids[3], parent), 1e-6f)

        val grandchild = TileXY(12, 530 * 4 + 3, 360 * 4 + 1)
        assertArrayEquals(floatArrayOf(0.25f, 0.25f, 0.75f, 0.25f), TileFallback.uv(grandchild, parent), 1e-6f)

        try {
            TileFallback.uv(parent, kids[0])
            fail("Expected IllegalArgumentException for non-ancestor")
        } catch (_: IllegalArgumentException) {}
    }

    @Test
    fun fadeAndShadeBlendSmoothly() {
        assertEquals(0f, TileFallback.fade(-50L), 0f)
        assertEquals(0f, TileFallback.fade(0L), 0f)
        assertEquals(0.5f, TileFallback.fade(TileFallback.FADE_MS / 2), 1e-5f)
        assertEquals(1f, TileFallback.fade(TileFallback.FADE_MS), 0f)
        assertEquals(1f, TileFallback.fade(TileFallback.FADE_MS * 5), 0f)
        assertEquals(1f, TileFallback.fade(0L, durationMs = 0L), 0f)

        assertEquals(1f, TileFallback.blendShade(null, null, 1f), 0f)
        assertEquals(1f, TileFallback.blendShade(TerrainLayer.MAP, null, 0f), 1e-5f)
        assertEquals(0.8f, TileFallback.blendShade(TerrainLayer.MAP, null, 0.5f), 1e-5f)
        assertEquals(0.6f, TileFallback.blendShade(TerrainLayer.MAP, null, 1f), 1e-5f)
        assertEquals(0.6f, TileFallback.blendShade(TerrainLayer.PHOTO, TerrainLayer.MAP, 0f), 1e-5f)
        assertEquals(0.425f, TileFallback.blendShade(TerrainLayer.PHOTO, TerrainLayer.MAP, 0.5f), 1e-5f)
        assertEquals(0.25f, TileFallback.blendShade(TerrainLayer.PHOTO, TerrainLayer.MAP, 1f), 1e-5f)
    }

    @Test
    fun planShowsParentStandInAndCrossFadesWhenTargetArrives() {
        val parent = TileXY(12, 2135, 1445)
        val child = TileXY(14, 2135 * 4 + 1, 1445 * 4 + 2)
        val state =
            FakeTileState(
                meshes = hashSetOf(parent, child),
                images = hashSetOf(TileKey(TerrainLayer.MAP, parent)),
            )

        // Before child imagery loads: child mesh draws parent imagery (no blank patch, no fade).
        val pending = TileFallback.plan(listOf(child), TerrainLayer.MAP, TerrainLayer.PHOTO, state)
        assertEquals(0, pending.holes)
        assertEquals(
            listOf(TileDraw(child, TileKey(TerrainLayer.MAP, parent), under = null, fadeIn = false)),
            pending.draws,
        )

        // When child imagery arrives: fades in smoothly over the parent picture.
        state.images += TileKey(TerrainLayer.MAP, child)
        val arrived = TileFallback.plan(listOf(child), TerrainLayer.MAP, TerrainLayer.PHOTO, state)
        assertEquals(0, arrived.holes)
        assertEquals(
            listOf(
                TileDraw(
                    child,
                    TileKey(TerrainLayer.MAP, child),
                    under = TileKey(TerrainLayer.MAP, parent),
                    fadeIn = true,
                ),
            ),
            arrived.draws,
        )

        // Switching layer to PHOTO keeps MAP visible as stand-in until PHOTO arrives, then cross-fades.
        val switching = TileFallback.plan(listOf(child), TerrainLayer.PHOTO, TerrainLayer.MAP, state)
        assertEquals(
            listOf(TileDraw(child, TileKey(TerrainLayer.MAP, child), under = null, fadeIn = false)),
            switching.draws,
        )

        state.images += TileKey(TerrainLayer.PHOTO, child)
        val switched = TileFallback.plan(listOf(child), TerrainLayer.PHOTO, TerrainLayer.MAP, state)
        assertEquals(
            listOf(
                TileDraw(
                    child,
                    TileKey(TerrainLayer.PHOTO, child),
                    under = TileKey(TerrainLayer.MAP, child),
                    fadeIn = true,
                ),
            ),
            switched.draws,
        )
    }

    @Test
    fun planCoversMissingSiblingMeshWithParentWithoutOverlap() {
        val parent = TileXY(12, 100, 100)
        val kids = TileFallback.children(parent)
        val state =
            FakeTileState(
                meshes = hashSetOf(parent, kids[0], kids[1], kids[2]),
                images =
                    hashSetOf(
                        TileKey(TerrainLayer.MAP, parent),
                        TileKey(TerrainLayer.MAP, kids[0]),
                        TileKey(TerrainLayer.MAP, kids[1]),
                        TileKey(TerrainLayer.MAP, kids[2]),
                    ),
            )
        val covered = TileFallback.plan(kids, TerrainLayer.MAP, TerrainLayer.PHOTO, state)
        assertEquals(0, covered.holes)
        assertEquals(1, covered.draws.size)
        assertEquals(parent, covered.draws[0].mesh)

        // Once the last sibling mesh is built, all four children draw cleanly with zero overlap.
        state.meshes += kids[3]
        val ready = TileFallback.plan(kids, TerrainLayer.MAP, TerrainLayer.PHOTO, state)
        assertEquals(0, ready.holes)
        assertEquals(kids, ready.draws.map { it.mesh })
        assertEquals(TileKey(TerrainLayer.MAP, parent), ready.draws[3].top)
        assertFalse(ready.draws[3].fadeIn)
    }

    @Test
    fun planSwapsDirectlyFromFinerChildrenOnZoomOutWithoutBlurFlash() {
        val grand = TileXY(11, 50, 50)
        val parent = TileXY(12, 100, 100)
        val kids = TileFallback.children(parent)
        val state =
            FakeTileState(
                meshes = (kids + parent).toHashSet(),
                images = (kids.map { TileKey(TerrainLayer.MAP, it) } + TileKey(TerrainLayer.MAP, grand)).toHashSet(),
            )

        // Zoomed out before parent image arrives: keep the four crisp children instead of blurry grandparent.
        val holding = TileFallback.plan(listOf(parent), TerrainLayer.MAP, TerrainLayer.PHOTO, state)
        assertEquals(0, holding.holes)
        assertEquals(kids, holding.draws.map { it.mesh })

        // When parent image arrives while children are ready: swap directly (no fade from blurry grandparent).
        state.images += TileKey(TerrainLayer.MAP, parent)
        val swapped = TileFallback.plan(listOf(parent), TerrainLayer.MAP, TerrainLayer.PHOTO, state)
        assertEquals(0, swapped.holes)
        assertEquals(
            listOf(TileDraw(parent, TileKey(TerrainLayer.MAP, parent), under = null, fadeIn = false)),
            swapped.draws,
        )
    }

    @Test
    fun planCountsHolesAndFadesInOverPlainLandWhenCold() {
        val a = TileXY(14, 1000, 1000)
        val b = TileXY(14, 1001, 1000)
        val empty = TileFallback.plan(listOf(a, b), TerrainLayer.MAP, TerrainLayer.PHOTO, FakeTileState())
        assertTrue(empty.draws.isEmpty())
        assertEquals(2, empty.holes)

        val cold = FakeTileState(meshes = hashSetOf(a), images = hashSetOf(TileKey(TerrainLayer.MAP, a)))
        val plan = TileFallback.plan(listOf(a, b), TerrainLayer.MAP, TerrainLayer.PHOTO, cold)
        assertEquals(1, plan.holes)
        assertEquals(listOf(TileDraw(a, TileKey(TerrainLayer.MAP, a), under = null, fadeIn = true)), plan.draws)
    }

    @Test
    fun planUsesMeshedChildrenDuringLayerSwitchWithoutLeavingSkyHole() {
        val parent = TileXY(17, 68244, 46128)
        val kids = TileFallback.children(parent)
        val state =
            FakeTileState(
                meshes = kids.toHashSet(),
                images =
                    hashSetOf(
                        TileKey(TerrainLayer.RELIEF, kids[0]),
                        TileKey(TerrainLayer.RELIEF, kids[1]),
                        TileKey(TerrainLayer.RELIEF, kids[2]),
                        TileKey(TerrainLayer.MAP, kids[3]),
                    ),
            )
        val plan = TileFallback.plan(listOf(parent), TerrainLayer.RELIEF, TerrainLayer.MAP, state)
        assertEquals(0, plan.holes)
        assertEquals(kids, plan.draws.map { it.mesh })
        assertEquals(TileKey(TerrainLayer.RELIEF, kids[0]), plan.draws[0].top)
        assertEquals(TileKey(TerrainLayer.RELIEF, kids[1]), plan.draws[1].top)
        assertEquals(TileKey(TerrainLayer.RELIEF, kids[2]), plan.draws[2].top)
        assertEquals(TileKey(TerrainLayer.MAP, kids[3]), plan.draws[3].top)
        assertFalse(plan.draws[3].fadeIn)
    }

    @Test
    fun previewsPickCoarseParentsDeduplicatedAndBounded() {
        val parent = TileXY(12, 200, 300)
        val grandChildren = TileFallback.children(parent).flatMap { TileFallback.children(it) }
        val other = TileXY(14, 900, 1200)
        val coarse = TileXY(3, 4, 2)
        val tooCoarse = TileXY(2, 1, 1)

        // All 16 grandchildren share one z=12 preview; z=3 clamps to z=2; z<=2 is skipped.
        val picks = TileFallback.previews(grandChildren + listOf(other, coarse, tooCoarse), limit = 4) { false }
        assertEquals(listOf(parent, other.parent(12), coarse.parent(2)), picks)

        // Respects limit.
        assertEquals(listOf(parent), TileFallback.previews(grandChildren + other, limit = 1) { false })

        // Skips tiles whose ancestor within 3 levels is already ready.
        val alreadyCovered = TileFallback.previews(grandChildren, limit = 4) { it == parent.parent(11) }
        assertTrue(alreadyCovered.isEmpty())
    }

    @Test
    fun missingImageryKeepsTheSharpestParentAndCannotStarveOtherPreviews() {
        val child = TileXY(18, 136392, 92768)
        val other = TileXY(18, 136400, 92768)
        val nearby = child.parent(17)
        val coarse = child.parent(16)
        val failed = mutableSetOf(child)
        fun requests() = TileFallback.previews(listOf(child, other), 1, failed::contains) { it == coarse }
        assertEquals(listOf(nearby), requests())
        failed += nearby
        assertEquals(listOf(other.parent(16)), requests())
        failed += coarse
        failed += child.parent(15)
        assertEquals(
            listOf(other.parent(16)),
            TileFallback.previews(listOf(child, other), 1, failed::contains) { false },
        )
        assertEquals(listOf(child.parent(15)), TileFallback.previews(listOf(child), 1, { it == coarse }) { false })
    }

    @Test
    fun evictOldestBoundsCacheWhileProtectingActiveFrame() {
        val frames = mapOf("a" to 1L, "b" to 2L, "c" to 5L, "d" to 10L, "e" to 10L)
        assertTrue(TileFallback.evictOldest(frames, cap = 5, activeFrame = 10L).isEmpty())
        assertEquals(listOf("a", "b"), TileFallback.evictOldest(frames, cap = 3, activeFrame = 10L))
        // Even if cap is smaller than active entries, activeFrame entries are never dropped.
        assertEquals(listOf("a", "b", "c"), TileFallback.evictOldest(frames, cap = 1, activeFrame = 10L))
    }

    @Test
    fun eglPickPrefersClosestSamplesThenDepth24ThenOpaque() {
        val rgb565 = EglTraits(5, 6, 5, 0, 24, 4)
        val noDepth = EglTraits(8, 8, 8, 0, 0, 4)
        assertNull(EglPick.best(listOf(rgb565, noDepth), samples = 4))

        val msaa0D24 = EglTraits(8, 8, 8, 0, 24, 0)
        val msaa4D16Opaque = EglTraits(8, 8, 8, 0, 16, 4)
        val msaa4D24Alpha = EglTraits(8, 8, 8, 8, 24, 4)
        val msaa4D24Opaque = EglTraits(8, 8, 8, 0, 24, 4)

        // 24-bit depth beats 16-bit even if alpha is present.
        assertEquals(2, EglPick.best(listOf(msaa0D24, msaa4D16Opaque, msaa4D24Alpha), samples = 4))
        // Opaque 24-bit beats alpha 24-bit at same sample count.
        assertEquals(3, EglPick.best(listOf(msaa0D24, msaa4D16Opaque, msaa4D24Alpha, msaa4D24Opaque), samples = 4))
        // When requesting 0 samples, 0x MSAA beats 4x MSAA.
        assertEquals(0, EglPick.best(listOf(msaa0D24, msaa4D24Opaque), samples = 0))
    }
}
