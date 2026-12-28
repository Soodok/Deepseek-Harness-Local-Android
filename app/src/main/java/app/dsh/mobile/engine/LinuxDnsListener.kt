package app.dsh.mobile.engine

import java.io.Closeable
import java.io.IOException
import java.net.BindException
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket

/** Publish a port only once both loopback transports own it. */
internal class LinuxDnsListener private constructor(
    val udp: DatagramSocket,
    val tcp: ServerSocket,
) : Closeable {
    val port: Int = udp.localPort

    override fun close() {
        try { tcp.close() } finally { udp.close() }
    }

    companion object {
        private val loopback = InetAddress.getByName("127.0.0.1")

        /** The loader caches DSH_DNS_PORT once per process. A live guest cannot follow a new port. */
        fun bind(preferred: Int, published: Int): LinuxDnsListener {
            if (published > 0) {
                // close() may return while the old accept/receive is still releasing its port.
                // Bound the wait under the start lock. A longer conflict waits for the watchdog.
                for (delay in longArrayOf(2, 5, 10)) {
                    try {
                        return bindPair(published)
                    } catch (busy: BindException) {
                        try {
                            Thread.sleep(delay)
                        } catch (_: InterruptedException) {
                            Thread.currentThread().interrupt()
                            throw busy
                        }
                    }
                }
                return bindPair(published)
            }
            try {
                return bindPair(preferred)
            } catch (_: IOException) {
                // An ephemeral UDP port may already be in use by TCP. Retry the whole pair.
                repeat(7) {
                    try { return bindPair(0) } catch (_: IOException) { }
                }
                return bindPair(0)
            }
        }

        private fun bindPair(candidate: Int): LinuxDnsListener {
            val udp = DatagramSocket(null)
            try {
                // Keep UDP exclusive, including across different app processes.
                udp.reuseAddress = false
                udp.bind(InetSocketAddress(loopback, candidate))
                val tcp = ServerSocket()
                try {
                    tcp.reuseAddress = true
                    tcp.bind(InetSocketAddress(loopback, udp.localPort), 8)
                    return LinuxDnsListener(udp, tcp)
                } catch (failure: Throwable) {
                    runCatching { tcp.close() }
                    throw failure
                }
            } catch (failure: Throwable) {
                udp.close()
                throw failure
            }
        }
    }
}
