package app.dsh.mobile.engine

import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Test

class LocalPortsTest {
    private val loopback = InetAddress.getByName("127.0.0.1")

    private fun assertStillOwned(owner: ServerSocket) {
        Socket(loopback, owner.localPort).use { client ->
            owner.soTimeout = 2_000
            client.soTimeout = 2_000
            owner.accept().use { it.getOutputStream().write(42) }
            assertEquals(42, client.getInputStream().read())
        }
    }

    @Test fun webSkipsListenersAndReusesTheNewOrigin() {
        val previous = LocalPorts.selectWeb()
        ServerSocket(previous, 8, loopback).use { owner ->
            val selected = LocalPorts.selectWeb()
            assertNotEquals(previous, selected)
            assertEquals(selected, LocalPorts.selectWeb())
            assertNotEquals(selected, LocalPorts.selectWeb(exclude = selected))
            assertStillOwned(owner)
        }
    }

    @Test fun concurrentBridgeBindsCannotEvictTheFirstBridge() {
        LocalPorts.bindBridge(loopback, LocalPorts.DEFAULT_BRIDGE).use { first ->
            LocalPorts.bindBridge(loopback, first.localPort).use { second ->
                assertNotEquals(first.localPort, second.localPort)
                assertStillOwned(first)
                assertStillOwned(second)
            }
        }
    }

    @Test fun shizukuCompanionAlsoNeedsAFreePort() {
        val candidate = LocalPorts.selectWeb(needShizuku = true)
        ServerSocket(candidate + 2, 8, loopback).use { owner ->
            assertNotEquals(candidate, LocalPorts.selectWeb(needShizuku = true))
            assertStillOwned(owner)
        }
    }
}
