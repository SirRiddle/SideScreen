package com.sidescreen.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.IOException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.SocketTimeoutException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

class SocketSlotTest {
    private val slot = SocketSlot()

    @Test
    fun `close shuts the registered socket`() {
        val s = slot.open()
        assertSame(s, slot.socket)
        slot.close()
        assertTrue(s.isClosed)
        assertTrue(slot.isClosed)
        assertNull(slot.socket)
    }

    @Test
    fun `no socket can be opened after close`() {
        slot.close()
        assertThrows(IOException::class.java) { slot.open() }
        assertNull(slot.socket)
    }

    @Test
    fun `a second address gets a fresh socket and close reaches that one`() {
        slot.open().close()
        val second = slot.open()
        assertSame(second, slot.socket)
        slot.close()
        assertTrue(second.isClosed)
    }

    @Test
    fun `a socket closed before connect never reaches the server`() {
        ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { server ->
            val s = slot.open()
            slot.close()
            assertThrows(IOException::class.java) { s.connect(server.localSocketAddress, 1000) }
            assertFalse(s.isConnected)
        }
    }

    @Test
    fun `close from another thread ends a handshake read that is waiting for the server`() {
        ServerSocket(0, 1, InetAddress.getLoopbackAddress()).use { server ->
            val s = slot.open()
            s.connect(server.localSocketAddress, 1000)
            val reading = CountDownLatch(1)
            val ended = CountDownLatch(1)
            thread(isDaemon = true) {
                try {
                    reading.countDown()
                    s.getInputStream().read()
                } catch (_: IOException) {
                }
                ended.countDown()
            }
            reading.await()
            Thread.sleep(50)
            slot.close()
            assertTrue(ended.await(2, TimeUnit.SECONDS))
        }
    }

    @Test
    fun `closing while the first of several addresses is tried opens no socket for the others`() {
        val plan = HostFallback.plan("lan", listOf("vpn"), vpnActive = true, hostOnOwnSubnet = true)
        val tried = mutableListOf<String>()
        var opened = 0
        assertThrows(IOException::class.java) {
            HostFallback.connect(plan) {
                tried += it.host
                slot.open()
                opened++
                slot.close()
                throw SocketTimeoutException()
            }
        }
        // The fallback still walks its list, including the second go at the first address.
        assertEquals(listOf("lan", "vpn", "lan"), tried)
        assertEquals(1, opened)
    }

    @Test
    fun `close waits for a step that needs the socket open`() {
        val s = slot.open()
        val entered = CountDownLatch(1)
        val finish = CountDownLatch(1)
        val worker =
            thread(isDaemon = true) {
                slot.whileOpen {
                    entered.countDown()
                    finish.await()
                }
            }
        entered.await()
        val closer = thread(isDaemon = true) { slot.close() }
        try {
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
            while (closer.state != Thread.State.BLOCKED && System.nanoTime() < deadline) Thread.sleep(1)
            assertEquals(Thread.State.BLOCKED, closer.state)
            assertFalse(s.isClosed)
        } finally {
            finish.countDown()
        }
        worker.join(2000)
        closer.join(2000)
        assertTrue(s.isClosed)
        assertThrows(IOException::class.java) { slot.whileOpen { } }
    }

    @Test
    fun `closing twice is harmless`() {
        slot.open()
        slot.close()
        slot.close()
        assertTrue(slot.isClosed)
    }
}
