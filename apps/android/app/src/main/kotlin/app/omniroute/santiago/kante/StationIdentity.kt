package app.omniroute.santiago.kante

/** The same sign and stop-register identities used by the station graph. */
internal object StationIdentity {
    // Building and drawing a station asks for each of a small set of labels many times.
    private val platforms = mutableMapOf<String, IdentityWire.Platform>()

    private fun platform(label: String?): IdentityWire.Platform? {
        if (label.isNullOrEmpty()) return null
        synchronized(platforms) {
            platforms[label]?.let {
                return it
            }
        }
        val value = IdentityWire.platform(label) ?: return null
        synchronized(platforms) {
            if (platforms.size >= 512) platforms.clear()
            platforms[label] = value
        }
        return value
    }

    fun key(label: String?) = platform(label)?.key.orEmpty()

    fun sectorKey(label: String) = platform(label)?.sectorKey.orEmpty()

    fun number(label: String) = platform(label)?.num ?: label

    fun sectors(label: String, explicit: String) = IdentityWire.quay(label to explicit)?.sectors ?: explicit

    fun refs(refs: List<String>) = IdentityWire.refs(refs).orEmpty()

    fun signKeys(label: String) = platform(label)?.keys.orEmpty()

    fun prefixed(label: String) = platform(label)?.prefixed == true

    fun same(a: String?, b: String?) = IdentityWire.same(a.orEmpty() to b.orEmpty()) == true

    fun changed(was: String?, now: String?) = IdentityWire.changed(was.orEmpty() to now.orEmpty()) == true

    /**
     * What the signs call these levels of a station ([floors]: its levels with their numbers) or places between two.
     */
    fun floorNumbers(floors: List<IdentityWire.Floor>, at: List<Double>) =
        IdentityWire.floorNumbers(IdentityWire.FloorNumbers(floors = floors, at = at)) ?: at

    fun uic(vararg ids: String?) = IdentityWire.uic(ids.filterNotNull())

    fun stationId(uic: String) = IdentityWire.stationIds(uic)?.firstOrNull()

    fun alternateId(id: String) = IdentityWire.candidates(id)?.getOrNull(1)
}
