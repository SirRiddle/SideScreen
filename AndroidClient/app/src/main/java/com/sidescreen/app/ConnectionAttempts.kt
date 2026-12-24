package com.sidescreen.app

import java.io.Closeable

/**
 * Decides which connection attempt the app is listening to.
 *
 * Connecting blocks on a background thread and can outlive its usefulness: the user switches
 * transport, or scans a new QR while a reconnect is still in its handshake. Every event therefore
 * names the [Attempt] it came from, and only the current, unfinished attempt may change app state.
 *
 * [begin], [connected] and [ended] belong to one thread (main). [owns], [isPending] and [isLive]
 * can be read from any.
 */
class ConnectionAttempts<C : Closeable> {
    enum class Phase { PENDING, LIVE, ENDED }

    /** One try at connecting [client] over [mode], from before the socket opens until it is gone. */
    class Attempt<C : Closeable> internal constructor(
        private val id: Int,
        val client: C,
        val mode: ConnectionMode,
    ) {
        @Volatile var phase = Phase.PENDING
            internal set

        override fun toString() = "$mode attempt $id"
    }

    /** An unfinished attempt that [begin] shut down. Its own "disconnected" event will be ignored. */
    data class Replaced(
        val mode: ConnectionMode,
        val wasLive: Boolean,
    )

    /** The newest attempt, finished or not. */
    @Volatile var current: Attempt<C>? = null
        private set

    private var lastId = 0

    val isPending get() = current?.phase == Phase.PENDING

    val isLive get() = current?.phase == Phase.LIVE

    /** An attempt whose callbacks can be wired up before [begin] makes it current. */
    fun prepare(
        client: C,
        mode: ConnectionMode,
    ) = Attempt(++lastId, client, mode)

    /**
     * Makes [next] current and closes the previous client. Returns what that cut short, if
     * anything: the caller has to undo it in the UI, because the old attempt no longer can.
     */
    fun begin(next: Attempt<C>): Replaced? {
        val previous = current
        val replaced =
            previous
                ?.takeIf { it.phase != Phase.ENDED }
                ?.let { Replaced(it.mode, wasLive = it.phase == Phase.LIVE) }
        // Before close(), which makes the old client report a disconnect.
        previous?.phase = Phase.ENDED
        current = next
        previous?.client?.close()
        return replaced
    }

    /** False when [attempt] was replaced or has already finished; the caller must then do nothing. */
    fun connected(attempt: Attempt<C>): Boolean {
        if (attempt !== current || attempt.phase != Phase.PENDING) return false
        attempt.phase = Phase.LIVE
        return true
    }

    /** True once per attempt, and only for the current one; otherwise the caller must do nothing. */
    fun ended(attempt: Attempt<C>): Boolean {
        if (!owns(attempt)) return false
        attempt.phase = Phase.ENDED
        return true
    }

    /** Whether events from [attempt] still count. */
    fun owns(attempt: Attempt<C>): Boolean = attempt === current && attempt.phase != Phase.ENDED
}
