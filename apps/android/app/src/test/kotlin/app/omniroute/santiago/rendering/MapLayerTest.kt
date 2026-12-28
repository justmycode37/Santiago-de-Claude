package app.omniroute.santiago.rendering

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MapLayerTest {
    @Test
    fun theFramesTiltIsGivenInDegrees() {
        val frame = MapLayerFrame()
        frame.values[0] = 412.0
        frame.values[1] = 915.0
        frame.values[2] = 47.4115
        frame.values[3] = 8.5442
        frame.values[4] = 16.0
        frame.values[5] = 33.0
        // MapLibre hands the bearing over in degrees and the tilt in radians.
        frame.values[6] = Math.PI / 4
        frame.values[7] = 0.6435
        frame.values[8 + 15] = 7.5
        assertEquals(45.0, frame.pitch, 1e-9)
        assertEquals(33.0, frame.bearing, 0.0)
        assertEquals(0.6435, frame.fieldOfView, 0.0)
        assertEquals(7.5, frame.projection(15), 0.0)
        assertEquals(412.0, frame.width, 0.0)
        assertEquals(915.0, frame.height, 0.0)
    }

    @Test
    fun worldPixelsRunEastAndSouthFromTheNorthWestCorner() {
        val frame = MapLayerFrame()
        frame.values[4] = 3.0
        assertEquals(4096.0, frame.worldSize, 0.0)
        assertEquals(0.0, frame.worldX(-180.0), 1e-9)
        assertEquals(2048.0, frame.worldX(0.0), 1e-9)
        assertEquals(2048.0, frame.worldY(0.0), 1e-9)
        // North is up the world: a smaller y.
        assertTrue(frame.worldY(47.0) < frame.worldY(46.0))
        // Web Mercator ends at about 85.05113°: the top edge.
        assertEquals(0.0, frame.worldY(85.0511287798066), 1e-6)
        assertEquals(4096.0 / (2 * Math.PI * 6_378_137.0), frame.pixelsPerMercatorMetre, 1e-15)
    }

    @Test
    fun aGpuThatResolvesItselfGetsFourSamplesWhateverTheSize() {
        assertEquals(4, MapLayerTargetPolicy.samples(1440, 3120, maxSamples = 8, implicit = true, lowMemory = false))
        assertEquals(2, MapLayerTargetPolicy.samples(1440, 3120, maxSamples = 2, implicit = true, lowMemory = false))
    }

    @Test
    fun explicitSampleBuffersHaveToFitTheirMemory() {
        // 1080 x 2400 at four samples: 83 MB of colour, depth and stencil.
        assertEquals(4, MapLayerTargetPolicy.samples(1080, 2400, maxSamples = 4, implicit = false, lowMemory = false))
        // 1440 x 3120 would take 144 MB: two samples (72 MB) instead.
        assertEquals(2, MapLayerTargetPolicy.samples(1440, 3120, maxSamples = 4, implicit = false, lowMemory = false))
        // A tablet too large even for two: none, the edges are left as they are.
        assertEquals(0, MapLayerTargetPolicy.samples(2960, 2560, maxSamples = 4, implicit = false, lowMemory = false))
    }

    @Test
    fun noSamplesOnAPhoneLowOnMemoryOrWithoutMultisampling() {
        assertEquals(0, MapLayerTargetPolicy.samples(1080, 2400, maxSamples = 4, implicit = true, lowMemory = true))
        assertEquals(0, MapLayerTargetPolicy.samples(1080, 2400, maxSamples = 1, implicit = false, lowMemory = false))
        assertEquals(0, MapLayerTargetPolicy.samples(0, 2400, maxSamples = 4, implicit = false, lowMemory = false))
    }

    @Test
    fun aCleanGlErrorQueueDrainsInOneRead() {
        var reads = 0
        assertTrue(
            MapLayerTargetPolicy.drainErrors {
                reads++
                0
            },
        )
        assertEquals(1, reads)
    }

    @Test
    fun transientGlErrorsDrainUntilCleanWithinTheBound() {
        val queued = intArrayOf(0x0500, 0x0502, 0x0505, 0)
        var reads = 0
        assertTrue(MapLayerTargetPolicy.drainErrors { queued[reads++] })
        assertEquals(4, reads)

        // Clearing on the last permitted read still succeeds.
        var boundaryReads = 0
        assertTrue(
            MapLayerTargetPolicy.drainErrors {
                boundaryReads++
                if (boundaryReads < MapLayerTargetPolicy.MAX_ERROR_DRAIN) 0x0502 else 0
            },
        )
        assertEquals(MapLayerTargetPolicy.MAX_ERROR_DRAIN, boundaryReads)
    }

    @Test
    fun aStickyOrUnboundedGlErrorStopsAtTheDrainBound() {
        assertEquals(16, MapLayerTargetPolicy.MAX_ERROR_DRAIN)

        var stickyReads = 0
        assertFalse(
            MapLayerTargetPolicy.drainErrors {
                stickyReads++
                0x0507
            },
        )
        assertEquals(MapLayerTargetPolicy.MAX_ERROR_DRAIN, stickyReads)

        // A clean status only available past the bound is not reached.
        var overflowReads = 0
        assertFalse(
            MapLayerTargetPolicy.drainErrors {
                overflowReads++
                if (overflowReads <= MapLayerTargetPolicy.MAX_ERROR_DRAIN) 0x0505 else 0
            },
        )
        assertEquals(MapLayerTargetPolicy.MAX_ERROR_DRAIN, overflowReads)

        var zeroBoundReads = 0
        assertFalse(
            MapLayerTargetPolicy.drainErrors(maxReads = 0) {
                zeroBoundReads++
                0
            },
        )
        assertEquals(0, zeroBoundReads)
    }
}
