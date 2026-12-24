package com.sidescreen.app

import com.sidescreen.app.ConnectionAttempts.Attempt
import com.sidescreen.app.ConnectionAttempts.Replaced
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.Closeable

class ConnectionAttemptsTest {
    private class FakeClient : Closeable {
        var closed = 0
        var onClose: () -> Unit = {}

        override fun close() {
            closed++
            onClose()
        }
    }

    private val attempts = ConnectionAttempts<FakeClient>()

    private fun begin(mode: ConnectionMode = ConnectionMode.USB): Attempt<FakeClient> =
        attempts.prepare(FakeClient(), mode).also { attempts.begin(it) }

    private fun beginLive(mode: ConnectionMode = ConnectionMode.USB) = begin(mode).also { attempts.connected(it) }

    @Test
    fun `an attempt goes from pending to live to ended`() {
        val a = begin()
        assertTrue(attempts.isPending)
        assertFalse(attempts.isLive)

        assertTrue(attempts.connected(a))
        assertFalse(attempts.isPending)
        assertTrue(attempts.isLive)

        assertTrue(attempts.ended(a))
        assertFalse(attempts.isPending)
        assertFalse(attempts.isLive)
        assertFalse(attempts.owns(a))
    }

    @Test
    fun `a late disconnect from a replaced attempt leaves the live one alone`() {
        val a = beginLive()
        val b = beginLive()
        assertFalse(attempts.ended(a))
        assertTrue(attempts.isLive)
        assertTrue(attempts.owns(b))
    }

    @Test
    fun `a replaced attempt finishing does not clear the pending state of the current one`() {
        val a = begin()
        begin()
        assertFalse(attempts.ended(a))
        assertTrue(attempts.isPending)
    }

    @Test
    fun `a late connect from a replaced attempt is ignored`() {
        val a = begin()
        begin()
        assertFalse(attempts.connected(a))
        assertFalse(attempts.isLive)
    }

    @Test
    fun `a connect that arrives after the attempt ended is ignored`() {
        val a = begin()
        attempts.ended(a)
        assertFalse(attempts.connected(a))
        assertFalse(attempts.isLive)
    }

    @Test
    fun `the end of an attempt is handled once`() {
        val a = beginLive()
        assertTrue(attempts.ended(a))
        assertFalse(attempts.ended(a))
    }

    @Test
    fun `replacing a live attempt closes its client and says so`() {
        val a = beginLive(ConnectionMode.USB)
        val b = attempts.prepare(FakeClient(), ConnectionMode.WIRELESS)
        assertEquals(Replaced(ConnectionMode.USB, wasLive = true), attempts.begin(b))
        assertEquals(1, a.client.closed)
        assertEquals(0, b.client.closed)
        assertSame(b, attempts.current)
    }

    @Test
    fun `replacing a pending attempt closes its client and says so`() {
        val a = begin(ConnectionMode.WIRELESS)
        val b = attempts.prepare(FakeClient(), ConnectionMode.USB)
        assertEquals(Replaced(ConnectionMode.WIRELESS, wasLive = false), attempts.begin(b))
        assertEquals(1, a.client.closed)
    }

    @Test
    fun `an attempt that already ended is not reported as replaced`() {
        attempts.ended(beginLive())
        assertNull(attempts.begin(attempts.prepare(FakeClient(), ConnectionMode.USB)))
    }

    @Test
    fun `a failed transport switch does not leave the app connected`() {
        beginLive(ConnectionMode.USB)
        val b = begin(ConnectionMode.WIRELESS)
        assertTrue(attempts.ended(b))
        assertFalse(attempts.isLive)
        assertFalse(attempts.isPending)
    }

    @Test
    fun `events the old client reports while it is being closed are already ignored`() {
        val a = beginLive()
        val b = attempts.prepare(FakeClient(), ConnectionMode.USB)
        var handled: Boolean? = null
        a.client.onClose = {
            handled = attempts.ended(a)
            assertSame(b, attempts.current)
        }
        attempts.begin(b)
        assertEquals(false, handled)
        assertTrue(attempts.isPending)
    }

    @Test
    fun `an attempt owns nothing until it has begun`() {
        val live = beginLive()
        val next = attempts.prepare(FakeClient(), ConnectionMode.USB)
        assertFalse(attempts.owns(next))
        assertFalse(attempts.connected(next))
        assertTrue(attempts.owns(live))
    }
}
