package app.omniroute.santiago.bridges

import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * The terrain viewer's hook: the meshes of the measured bridges over a box, within a budget, nearest [nearLon],
 * [nearLat] first. Cancellable between bridges; run it off the GL and main threads (Dispatchers.Default), then upload
 * the meshes on the GL thread. Build again when the box changes or when [BridgeMesh.partial] ones' terrain comes in.
 */
class BridgeScene(private val source: BridgeSource) {
    suspend fun meshes(
        west: Double, south: Double, east: Double, north: Double,
        ground: BridgeGround, frame: BridgeFrame,
        nearLon: Double = (west + east) / 2, nearLat: Double = (south + north) / 2,
        maxBridges: Int = 600, maxBytes: Long = 6L * 1024 * 1024,
    ): List<BridgeMesh> {
        val bridges = source.around(west, south, east, north)
        val kx = kotlin.math.cos(nearLat * kotlin.math.PI / 180)
        val ordered = bridges.sortedBy {
            val dx = ((it.west + it.east) / 2 - nearLon) * kx; val dy = (it.south + it.north) / 2 - nearLat
            dx * dx + dy * dy
        }
        val out = ArrayList<BridgeMesh>()
        var bytes = 0L
        for (b in ordered) {
            if (out.size >= maxBridges) break
            currentCoroutineContext().ensureActive()
            val m = BridgeMeshes.build(b, ground, frame) ?: continue
            if (bytes + m.bytes > maxBytes) break
            bytes += m.bytes
            out += m
        }
        return out
    }
}
