package app.omniroute.santiago.network

import java.util.concurrent.TimeUnit
import okhttp3.ConnectionPool
import okhttp3.OkHttpClient

/**
 * Process-wide OkHttp root so every client shares one socket pool, dispatcher and watchdog thread
 * instead of holding separate idle connections per feature. Callers customize timeouts, caches,
 * cookies and redirect rules via [newBuilder].
 */
internal object SharedHttp {
    // 2 min keep-alive releases idle radio/NAT sockets sooner than OkHttp's 5 min default.
    val client: OkHttpClient by lazy {
        OkHttpClient.Builder()
            .connectionPool(ConnectionPool(5, 2, TimeUnit.MINUTES))
            .build()
    }

    fun newBuilder(): OkHttpClient.Builder = client.newBuilder()
}
