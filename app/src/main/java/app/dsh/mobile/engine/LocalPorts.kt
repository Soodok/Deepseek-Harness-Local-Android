package app.dsh.mobile.engine

import java.net.BindException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket

/** Select local listeners without sending requests to, or stopping, an existing listener. */
internal object LocalPorts {
    const val DEFAULT_WEB = 3080
    const val DEFAULT_BRIDGE = 3083

    @Volatile var web = DEFAULT_WEB
        private set

    // Prefer the same origin across warm restarts. Separate ranges keep the
    // Web UI, its optional Shizuku companion (+2), and the bridge distinct.
    private fun candidates(preferred: Int, standard: Int) = sequence {
        yield(preferred)
        yield(standard)
        for (i in 0 until 64) yield(standard + 10_000 + 10 * i)
    }.distinct()

    private fun listen(address: InetAddress, port: Int): ServerSocket {
        val socket = ServerSocket()
        try {
            socket.reuseAddress = true
            socket.bind(InetSocketAddress(address, port), 16)
            return socket
        } catch (e: Exception) {
            runCatching { socket.close() }
            throw e
        }
    }

    /** The returned socket is the actual bridge listener. Never probe and then re-bind it. */
    fun bindBridge(address: InetAddress, preferred: Int): ServerSocket {
        for (port in candidates(preferred, DEFAULT_BRIDGE)) {
            try {
                return listen(address, port)
            } catch (_: BindException) {
                // Another app owns this specific address/port.
            }
        }
        return listen(address, 0)
    }

    /** Node owns the final bind. The supervisor retries a lost race with the failed port excluded. */
    fun selectWeb(exclude: Int? = null, needShizuku: Boolean = false): Int {
        val address = InetAddress.getByName("127.0.0.1")
        for (port in candidates(web, DEFAULT_WEB) + List(16) { 0 }) {
            if (port != 0 && port == exclude) continue
            try {
                listen(address, port).use { listener ->
                    val selected = listener.localPort
                    if (selected != exclude && selected <= 65533) {
                        if (needShizuku) listen(address, selected + 2).close()
                        web = selected
                        return selected
                    }
                }
            } catch (_: BindException) {
                // Android reports EADDRINUSE as BindException.
            }
        }
        throw BindException("No available local web port")
    }
}
