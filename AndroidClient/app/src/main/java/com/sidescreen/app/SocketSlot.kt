package com.sidescreen.app

import java.io.Closeable
import java.io.IOException
import java.net.Socket
import java.net.SocketException

/**
 * The one socket of a [StreamClient] or checklist probe, registered before it blocks in connect(),
 * so that [close] works from any thread at any stage. Once closed, the slot opens no more sockets:
 * a client that was replaced while still resolving a host name must not reach the Mac afterwards.
 */
class SocketSlot : Closeable {
    @Volatile var isClosed = false
        private set

    @Volatile var socket: Socket? = null
        private set

    /** A new unconnected socket that [close] will close. Throws if this slot is already closed. */
    fun open(): Socket =
        whileOpen {
            val next = Socket()
            // Also creates the file descriptor. Without one, close() during connect() can be missed.
            next.tcpNoDelay = true
            socket = next
            next
        }

    /**
     * Runs [action] with [close] held off, or throws if this slot is already closed. For short steps
     * only, never connect(). Binding needs it: Android 8.0 passes the bare descriptor number on, and
     * after a close() that number can already belong to the next attempt's socket.
     */
    fun <T> whileOpen(action: () -> T): T =
        synchronized(this) {
            if (isClosed) throw SocketException("Connection closed before it was opened")
            action()
        }

    /** The socket is closed by the time any caller returns, also when two threads close at once. */
    override fun close() {
        synchronized(this) {
            isClosed = true
            try {
                socket?.close()
            } catch (_: IOException) {
            }
            socket = null
        }
    }
}
