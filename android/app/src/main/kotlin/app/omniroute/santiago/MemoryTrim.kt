package app.omniroute.santiago

import android.content.ComponentCallbacks2
import app.omniroute.santiago.community.CommunityEngine
import app.omniroute.santiago.community.clearAssetPictures
import app.omniroute.santiago.i18n.AppLocalization
import app.omniroute.santiago.map.MapStyles
import app.omniroute.santiago.map.StyleKey
import app.omniroute.santiago.map.clearPlatformIndex
import app.omniroute.santiago.network.SharedHttp
import app.omniroute.santiago.search.clearSearchVisualCaches
import app.omniroute.santiago.sports.SportsRepository
import app.omniroute.santiago.stations.StationCatalog
import app.omniroute.santiago.stations.StationRouter
import app.omniroute.santiago.terrain.clearTerrainStopCaches
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * Two-tier background memory trimming.
 *
 * - [onUiHidden]: drops caches never needed to resume the map frame (decoded event bitmaps,
 *   inactive theme/language caches, 3D station and sports graphs, idle HTTP sockets).
 * - [onBackgroundPressure]: also releases larger reloadable indexes (52k-edge offline platforms,
 *   all community place tiles/events, cached style strings) after sustained backgrounding or OS
 *   memory pressure without slowing return to the home map.
 */
internal object MemoryTrim {
    private val ioScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    fun onUiHidden(activeStyle: StyleKey? = null) {
        clearAssetPictures()
        MapStyles.clearMemory(keep = activeStyle)
        StationCatalog.clearModels()
        StationRouter.clearCache()
        SportsRepository.trimMemory()
        CommunityEngine.trimMemory(deep = false)
        AppLocalization.trimInactiveLanguages()
        clearSearchVisualCaches()
        clearTerrainStopCaches(deep = false)
        ioScope.launch { SharedHttp.evictIdleConnections() }
    }

    fun onBackgroundPressure() {
        onUiHidden(activeStyle = null)
        clearPlatformIndex()
        CommunityEngine.trimMemory(deep = true)
        clearTerrainStopCaches(deep = true)
    }

    @Suppress("DEPRECATION")
    fun onTrimMemory(level: Int, activeStyle: StyleKey? = null) {
        when {
            level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND -> onBackgroundPressure()
            level >= ComponentCallbacks2.TRIM_MEMORY_UI_HIDDEN -> onUiHidden(activeStyle)
            level >= ComponentCallbacks2.TRIM_MEMORY_RUNNING_LOW -> onUiHidden(activeStyle)
        }
    }
}
