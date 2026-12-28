package app.dsh.mobile.engine

import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LinuxDnsListenerTest {
    private val host = InetAddress.getByName("127.0.0.1")

    private fun exercise(listener: LinuxDnsListener, client: DatagramSocket) {
        val port = listener.port
        assertEquals(port, listener.tcp.localPort)
        assertEquals(port, listener.udp.localPort)
        listener.udp.soTimeout = 2000
        listener.tcp.soTimeout = 2000
        client.send(DatagramPacket(byteArrayOf(9), 1, host, port))
        val received = DatagramPacket(ByteArray(1), 1)
        listener.udp.receive(received)
        assertEquals(9, received.data[0].toInt())
        Socket().use { socket ->
            socket.connect(InetSocketAddress(host, port), 2000)
            listener.tcp.accept().use { assertEquals(port, it.localPort) }
        }
    }

    @Test fun occupiedUdpFallsBackToOnePortAndTheSameClientSurvivesRebind() {
        DatagramSocket(0, host).use { client ->
            val port = LinuxDnsListener.bind(client.localPort, 0).use {
                assertTrue(it.port != client.localPort)
                exercise(it, client)
                it.port
            }
            LinuxDnsListener.bind(client.localPort, port).use {
                assertEquals(port, it.port)
                exercise(it, client)
            }
        }
    }

    @Test fun occupiedTcpDoesNotLeakUdpOrChangePublishedPort() {
        val port = ServerSocket(0, 1, host).use { blocker ->
            val busy = blocker.localPort
            LinuxDnsListener.bind(busy, 0).use { assertTrue(it.port != busy) }
            val attempt = runCatching { LinuxDnsListener.bind(0, busy).use { } }
            assertTrue(attempt.exceptionOrNull() is IOException)
            DatagramSocket(busy, host).use { assertEquals(busy, it.localPort) }
            busy
        }
        LinuxDnsListener.bind(0, port).use { assertEquals(port, it.port) }
    }
}
