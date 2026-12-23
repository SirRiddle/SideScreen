package com.sidescreen.app

import android.content.Context
import android.media.MediaFormat
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.Process
import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.withContext
import java.io.Closeable
import java.io.DataInputStream
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import java.net.SocketException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.TimeUnit

class StreamClient(
    private val host: String,
    private val port: Int,
    private val context: Context,
    /** Other addresses of the same Mac (wireless only): tried after [host], see [HostFallback]. */
    private val altHosts: List<String> = emptyList(),
) : Closeable {
    /** The address the wireless connection actually went to: [host] or one of [altHosts]. */
    @Volatile
    var connectedHost: String = host
        private set

    private val socketSlot = SocketSlot()
    private var inputStream: DataInputStream? = null
    private var outputStream: java.io.DataOutputStream? = null

    @Volatile private var streaming = false

    /** Never true again once closed, even if a connect was still finishing on another thread. */
    private val isConnected get() = streaming && !socketSlot.isClosed

    /** Dead-link watchdog state (LinkLiveness, issue #72). nanoTime; 0 = not armed. */
    @Volatile private var lastPongNs = 0L

    @Volatile private var lastPingCallNs = 0L

    // Callback includes actual frame size (may differ from buffer.size due to pooling),
    // receive timestamp, and whether the frame can restart HEVC decoding.
    var onFrameReceived: ((ByteArray, Int, Long, Boolean) -> Unit)? = null
    var onConnectionStatus: ((Boolean) -> Unit)? = null
    var onDisplaySize: ((Int, Int, Int, Boolean, Boolean) -> Unit)? = null

    /** Logical desktop size behind the stream. Display only; never size the decoder from it. */
    var onDesktopSize: ((Int, Int) -> Unit)? = null
    var onStats: ((Double, Double) -> Unit)? = null

    /** Invoked when the server confirms the stream codec (true = HEVC). */
    var onCodecSelected: ((Boolean) -> Unit)? = null

    /** Stream codec for sync-frame parsing. HEVC unless the server says otherwise. */
    @Volatile var streamCodecIsHevc = true
        private set

    /** True once a MESSAGE_CODEC_SELECTED arrived — distinguishes new Macs from old. */
    @Volatile var codecNegotiated = false
        private set

    private var bytesReceived = 0L
    private var framesReceived = 0L
    private var diagFrameCount = 0L
    private var lastStatsTime = System.currentTimeMillis()
    private val keyframeRequestLock = Any()
    private var lastKeyframeRequestNs = 0L
    private var lastKeyframeReceivedNs = 0L

    // Buffer pooling to reduce GC pressure from per-frame allocations
    // At 60fps with ~100KB frames, this prevents ~6MB/s of allocations
    private val bufferPool = ArrayDeque<ByteArray>(8)
    private val poolLock = Any()

    /**
     * Acquire a buffer from pool or allocate new one if needed
     * @param minSize Minimum size required for the buffer
     */
    private fun acquireBuffer(minSize: Int): ByteArray {
        synchronized(poolLock) {
            val iterator = bufferPool.iterator()
            while (iterator.hasNext()) {
                val buffer = iterator.next()
                if (buffer.size >= minSize) {
                    iterator.remove()
                    return buffer
                }
            }
        }
        // No suitable buffer found, allocate new one
        return ByteArray(minSize)
    }

    /**
     * Release a buffer back to the pool for reuse
     * Called after decode completes via onFrameDecoded callback
     */
    fun releaseBuffer(buffer: ByteArray) {
        synchronized(poolLock) {
            // Keep pool size limited to prevent memory bloat
            if (bufferPool.size < 8) {
                bufferPool.addLast(buffer)
            }
            // If pool is full, let buffer be GC'd
        }
    }

    // High-priority thread for touch events to minimize latency
    // Use THREAD_PRIORITY_DISPLAY instead of URGENT_DISPLAY to avoid starving system processes
    private val touchExecutor =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(
                {
                    // Use DISPLAY priority (less aggressive than URGENT_DISPLAY).
                    // ThreadFactory runs on the caller thread, so set Linux priority
                    // from inside the worker thread before processing touch writes.
                    try {
                        Process.setThreadPriority(Process.THREAD_PRIORITY_DISPLAY)
                    } catch (_: Exception) {
                    }
                    runnable.run()
                },
                "TouchThread",
            ).apply {
                priority = Thread.MAX_PRIORITY
            }
        }

    // The frame receive loop is the busiest stage in the app (read → parse →
    // memcpy → codec-queue for every video frame) yet previously ran on the
    // shared Dispatchers.IO pool at default priority — multi-ms scheduling
    // tail spikes under GC/UI load. Give it the same treatment as touch.
    private val receiveExecutor =
        Executors.newSingleThreadExecutor { runnable ->
            Thread(
                {
                    try {
                        Process.setThreadPriority(Process.THREAD_PRIORITY_DISPLAY)
                    } catch (_: Exception) {
                    }
                    runnable.run()
                },
                "ReceiveThread",
            ).apply {
                priority = Thread.MAX_PRIORITY
            }
        }
    private val receiveDispatcher = receiveExecutor.asCoroutineDispatcher()

    suspend fun connect() =
        withContext(Dispatchers.IO) {
            try {
                val s = openUsbSocket()
                inputStream = DataInputStream(java.io.BufferedInputStream(s.getInputStream(), 65536))
                outputStream = java.io.DataOutputStream(s.getOutputStream())
                streamCodecIsHevc = true
                codecNegotiated = false
                prepareAdvertisements()
                advertiseAvcOnlyIfNeeded() // MUST precede type 8: type 8 can trigger the server's early protocol finish
                advertiseDecoderLimits() // Also before type 8, for the same reason
                advertiseDesktopGeometrySupport() // Likewise
                advertiseIdentity() // Likewise: the Mac picks this tablet's profile when type 8 lands
                advertiseFrameMetadataSupport()
                lastPongNs = System.nanoTime() // arm the dead-link watchdog from connect time
                lastPingCallNs = 0L
                markStreaming()
                lastKeyframeReceivedNs = 0L
                synchronized(keyframeRequestLock) {
                    lastKeyframeRequestNs = 0L
                }

                diagLog("Connected to $host:$port")
                onConnectionStatus?.invoke(true)

                receiveData()
            } catch (e: Exception) {
                Log.e(TAG, "❌ Connection error", e)
                disconnect()
            }
        }

    /** Tries every address of [host] in turn, as Socket(host, port) does. */
    private fun openUsbSocket(): Socket {
        var failure = IOException("No address for $host")
        for (address in InetAddress.getAllByName(host)) {
            val s = socketSlot.open()
            try {
                s.connect(InetSocketAddress(address, port), CONNECT_TIMEOUT_MS)
                return s
            } catch (e: IOException) {
                s.close()
                failure = e
            }
        }
        throw failure
    }

    /** Throws if this client was closed while it was still connecting. */
    private fun markStreaming() {
        streaming = true
        if (socketSlot.isClosed) throw SocketException("Closed while connecting")
    }

    sealed class WirelessConnectError(msg: String) : Exception(msg) {
        object NetworkUnreachable : WirelessConnectError("Mac unreachable — check both on same WiFi")

        object TokenRejected : WirelessConnectError("Token rejected — re-pair required")

        object ProtocolError : WirelessConnectError("Connection error, please rescan QR")
    }

    /**
     * Code-pairing failures (issue #35). Kept OUT of [WirelessConnectError] on
     * purpose: these can only be thrown by [pairWithCode] and are handled in
     * the pairing dialog, so putting them in the shared sealed class would just
     * grow dead branches in every exhaustive `when` over connect errors.
     */
    sealed class PairingError(msg: String) : Exception(msg) {
        /** The Mac rejected the typed one-time code. */
        object CodeRejected : PairingError("Pairing code not accepted")

        /** The Mac runs a version that predates code pairing. */
        object HostTooOld : PairingError("Update Side Screen on the Mac to use code pairing")
    }

    data class PairingSuccess(val token: ByteArray, val macName: String)

    /**
     * Opens a TCP socket to host:port. When the Mac sits on a WiFi network's local
     * subnet, the socket is bound to that network: on some Android setups
     * (especially LG/Android 12), an app's default outbound socket may take a
     * route that silently drops LAN traffic, and binding avoids that. A WiFi
     * network without internet counts too: with mobile data on, Android makes
     * cellular the default network and an unbound socket would never reach the LAN.
     *
     * Any other destination uses default routing. A bound socket only consults
     * that network's routing table, so binding unconditionally broke two setups:
     * - a Mac reached over Tailscale or another VPN (issue #121): the VPN route
     *   is skipped and traffic leaves on WiFi. A VPN route more specific than the
     *   WiFi subnet also wins here ([WifiBindPolicy]).
     * - a Mac joined to the tablet's own hotspot while the tablet is also on an
     *   upstream WiFi: hotspot routes live in netd's local_network table, which
     *   only unbound sockets consult, so traffic goes to the upstream router.
     *
     * An always-on VPN that blocks bypass refuses the bound socket (EPERM), in
     * bind or in connect. That attempt is repeated on the default route, which may
     * still reach the Mac.
     */
    private fun openWirelessSocket(): Socket {
        try {
            return openSocket(host, HostFallback.FULL_TIMEOUT_MS)
        } catch (e: java.net.SocketTimeoutException) {
            Log.e(TAG, "openWirelessSocket: TCP connect timeout to $host:$port (5s)")
            throw WirelessConnectError.NetworkUnreachable
        } catch (e: IOException) {
            Log.e(TAG, "openWirelessSocket: TCP connect failed to $host:$port: ${e.javaClass.simpleName}: ${e.message}")
            throw WirelessConnectError.NetworkUnreachable
        }
    }

    /** [openWirelessSocket] for any of the Mac's addresses; failures come out as they are. */
    private fun openSocket(
        host: String,
        timeoutMs: Int,
    ): Socket {
        if (socketSlot.isClosed) throw SocketException("Closed while connecting") // before any name lookup
        // Resolved once: the route check and connect() must use the same address.
        val dest = java.net.InetAddress.getByName(host)
        val wifi = wifiNetworkToBind(dest)
        if (wifi == null) {
            Log.i(TAG, "openSocket: $host is not on a WiFi subnet or has a closer VPN route, using default routing")
            return connectSocket(dest, null, timeoutMs)
        }
        try {
            val sock = connectSocket(dest, wifi, timeoutMs)
            Log.i(TAG, "openSocket: $host is on WiFi $wifi's subnet, socket bound")
            return sock
        } catch (e: java.net.SocketTimeoutException) {
            throw e
        } catch (e: IOException) {
            if (socketSlot.isClosed) throw e
            Log.w(
                TAG,
                "openSocket: bound socket refused (${e.javaClass.simpleName}: ${e.message}), using default routing",
            )
            return connectSocket(dest, null, timeoutMs)
        }
    }

    /** The WiFi network to bind to for [dest], or null for default routing ([WifiBindPolicy]). */
    private fun wifiNetworkToBind(dest: java.net.InetAddress): Network? {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        var wifiNetwork: Network? = null
        var wifiPrefix: Int? = null
        var vpnPrefix: Int? = null
        for (net in cm.allNetworks) {
            val caps = cm.getNetworkCapabilities(net) ?: continue
            val prefix =
                cm.getLinkProperties(net)?.routes
                    ?.filter { !it.isDefaultRoute && it.matches(dest) }
                    ?.maxOfOrNull { it.destination.prefixLength }
                    ?: continue
            // VPN first: a VPN's capabilities also list its underlying WiFi transport.
            if (caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN)) {
                vpnPrefix = maxOf(vpnPrefix ?: prefix, prefix)
            } else if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) && prefix > (wifiPrefix ?: -1)) {
                wifiNetwork = net
                wifiPrefix = prefix
            }
        }
        return wifiNetwork.takeIf { WifiBindPolicy.shouldBind(wifiPrefix, vpnPrefix) }
    }

    /** A VPN is up on the tablet, so an address the Mac has on a VPN may answer. */
    private fun vpnActive(): Boolean {
        val cm = context.getSystemService(ConnectivityManager::class.java)
        return cm.allNetworks.any {
            cm.getNetworkCapabilities(it)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == true
        }
    }

    /**
     * Connects to [dest]:port, bound to [network] when one is given. Closes the socket on failure.
     * Once this client is closed every call fails at once, which also ends a [HostFallback] run.
     */
    private fun connectSocket(
        dest: java.net.InetAddress,
        network: Network?,
        timeoutMs: Int,
    ): Socket {
        val sock = socketSlot.open()
        try {
            if (network != null) socketSlot.whileOpen { network.bindSocket(sock) }
            sock.connect(java.net.InetSocketAddress(dest, port), timeoutMs)
            return sock
        } catch (e: IOException) {
            runCatching { sock.close() }
            throw e
        }
    }

    private fun readFully(
        s: Socket,
        buf: ByteArray,
    ): Boolean {
        var read = 0
        try {
            while (read < buf.size) {
                val r = s.getInputStream().read(buf, read, buf.size - read)
                if (r <= 0) break
                read += r
            }
        } catch (e: IOException) {
            return false
        }
        return read == buf.size
    }

    /**
     * Code pairing (issue #35): send the typed one-time code, receive the real
     * 32-byte token + Mac name, then close. The caller stores the result and
     * reconnects through the normal [connectWireless] handshake.
     * Throws [WirelessConnectError] or [PairingError] on failure. `use {}`
     * guarantees the socket closes on every path, including coroutine
     * cancellation and unexpected exceptions.
     */
    suspend fun pairWithCode(
        code: String,
        deviceName: String,
    ): PairingSuccess =
        withContext(Dispatchers.IO) {
            Log.i(TAG, "pairWithCode: trying $host:$port (device=$deviceName)")
            openWirelessSocket().use { s ->
                // A silent listener (user typed the wrong port) must not hang
                // the dialog forever: bound every blocking read.
                s.soTimeout = HANDSHAKE_READ_TIMEOUT_MS

                try {
                    s.getOutputStream().write(AuthHandshake.encodePairingRequest(code, deviceName))
                    s.getOutputStream().flush()
                } catch (e: IOException) {
                    throw WirelessConnectError.NetworkUnreachable
                }

                val header = ByteArray(5)
                if (!readFully(s, header)) {
                    throw WirelessConnectError.ProtocolError
                }
                val parsed =
                    AuthHandshake.parsePairingResponseHeader(header)
                        ?: throw WirelessConnectError.ProtocolError
                when (parsed) {
                    is AuthHandshake.PairingHeader.LegacyHost -> throw PairingError.HostTooOld
                    is AuthHandshake.PairingHeader.Pairing -> {
                        if (parsed.status != AuthHandshake.PairingStatus.OK) {
                            throw PairingError.CodeRejected
                        }
                    }
                }

                val token = ByteArray(32)
                val nameLenBuf = ByteArray(1)
                if (!readFully(s, token) || !readFully(s, nameLenBuf)) {
                    throw WirelessConnectError.ProtocolError
                }
                val nameLen = nameLenBuf[0].toInt() and 0xFF
                if (nameLen !in 1..64) {
                    throw WirelessConnectError.ProtocolError
                }
                val nameBuf = ByteArray(nameLen)
                if (!readFully(s, nameBuf)) {
                    throw WirelessConnectError.ProtocolError
                }
                val macName = String(nameBuf, Charsets.UTF_8)
                Log.i(TAG, "pairWithCode: token issued by $macName")
                PairingSuccess(token, macName)
            }
        }

    /**
     * Wireless connect: opens TCP, performs auth handshake, then resumes the existing receive loop on success.
     * Throws WirelessConnectError on any failure, with the socket closed.
     */
    suspend fun connectWireless(
        token: ByteArray,
        deviceName: String,
    ) = withContext(Dispatchers.IO) {
        try {
            openWirelessStream(token, deviceName)
        } catch (e: Exception) {
            close()
            throw e
        }
        receiveData()
    }

    private fun openWirelessStream(
        token: ByteArray,
        deviceName: String,
    ) {
        val plan =
            HostFallback.plan(
                host,
                altHosts,
                vpnActive = vpnActive(),
                hostOnOwnSubnet =
                    runCatching { wifiNetworkToBind(java.net.InetAddress.getByName(host)) != null }
                        .getOrDefault(false),
            )
        Log.i(
            TAG,
            "connectWireless: trying ${plan.joinToString { "${it.host} (${it.timeoutMs} ms)" }} port $port " +
                "(device=$deviceName, token bytes=${token.size})",
        )

        val won =
            try {
                HostFallback.connect(plan) { openSocket(it.host, it.timeoutMs) }
            } catch (e: IOException) {
                Log.e(TAG, "connectWireless: no address answered: ${e.javaClass.simpleName}: ${e.message}")
                throw WirelessConnectError.NetworkUnreachable
            }
        val s = won.connection
        connectedHost = won.host
        Log.i(
            TAG,
            "connectWireless: TCP connected to ${won.host}, " +
                "sending handshake (${37 + deviceName.toByteArray().size} bytes)",
        )

        val request = AuthHandshake.encodeRequest(token, deviceName)
        try {
            s.getOutputStream().write(request)
            s.getOutputStream().flush()
        } catch (e: IOException) {
            throw WirelessConnectError.NetworkUnreachable
        }

        val responseBuf = ByteArray(5)
        var read = 0
        try {
            s.soTimeout = HANDSHAKE_READ_TIMEOUT_MS // something that accepts but never answers is not the Mac
            while (read < 5) {
                val r = s.getInputStream().read(responseBuf, read, 5 - read)
                if (r <= 0) break
                read += r
            }
            s.soTimeout = 0 // the stream itself is watched by LinkLiveness
        } catch (e: IOException) {
            throw WirelessConnectError.NetworkUnreachable
        }
        if (read != 5) throw WirelessConnectError.ProtocolError

        val status = AuthHandshake.parseResponse(responseBuf) ?: throw WirelessConnectError.ProtocolError
        Log.i(TAG, "connectWireless: handshake response status=$status")
        when (status) {
            AuthHandshake.ResponseStatus.OK -> Unit
            AuthHandshake.ResponseStatus.INVALID_TOKEN -> throw WirelessConnectError.TokenRejected
            else -> throw WirelessConnectError.ProtocolError
        }

        inputStream = DataInputStream(java.io.BufferedInputStream(s.getInputStream(), 65536))
        outputStream = java.io.DataOutputStream(s.getOutputStream())
        streamCodecIsHevc = true
        codecNegotiated = false
        prepareAdvertisements()
        advertiseAvcOnlyIfNeeded() // MUST precede type 8: type 8 can trigger the server's early protocol finish
        advertiseDecoderLimits() // Also before type 8, for the same reason
        advertiseDesktopGeometrySupport() // Likewise
        advertiseIdentity() // Likewise: the Mac picks this tablet's profile when type 8 lands
        advertiseFrameMetadataSupport()
        lastPongNs = System.nanoTime() // arm the dead-link watchdog from connect time
        lastPingCallNs = 0L
        markStreaming()
        diagLog("Wireless connected to $connectedHost:$port")
        onConnectionStatus?.invoke(true)
    }

    private fun advertiseDesktopGeometrySupport() {
        outputStream?.let { out ->
            out.writeByte(MESSAGE_CLIENT_SUPPORTS_DESKTOP_GEOMETRY)
            out.flush()
            diagLog("Advertised desktop-geometry support")
        }
    }

    private fun advertiseFrameMetadataSupport() {
        outputStream?.let { out ->
            out.writeByte(MESSAGE_CLIENT_SUPPORTS_FRAME_METADATA)
            out.flush()
            diagLog("Advertised frame metadata support")
        }
    }

    /**
     * Type 18: who this tablet is, so the Mac can apply this tablet's own settings profile.
     * Before type 8, like every other capability message. Macs that predate the type skip it.
     */
    private fun advertiseIdentity() {
        val id = PreferencesManager(context).deviceId
        val name = WirelessTabController.defaultDeviceName(context)
        val payload = DeviceIdentityWire.encode(id, name) ?: return
        outputStream?.let { out ->
            out.writeByte(MESSAGE_CLIENT_IDENTITY)
            out.write(payload)
            out.flush()
            diagLog("Advertised identity $id ($name)")
        }
    }

    /** Panel and codec the current connection advertises; fixed once per connect so every message agrees. */
    private var panel: PanelGeometry? = null
    private var negotiationMime: String = MediaFormat.MIMETYPE_VIDEO_HEVC

    private fun prepareAdvertisements() {
        panel = PanelGeometry.ofDefaultDisplay(context)
        val fallback =
            if (CodecCapabilities.hasHevcDecoder) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
        negotiationMime = panel?.let { CodecCapabilities.preferredStreamMime(it.width, it.height) } ?: fallback
    }

    private fun advertiseAvcOnlyIfNeeded() {
        if (negotiationMime != MediaFormat.MIMETYPE_VIDEO_AVC) return
        outputStream?.let { out ->
            out.writeByte(MESSAGE_CLIENT_AVC_ONLY)
            out.flush()
            val why =
                if (CodecCapabilities.hasHevcDecoder) {
                    "H.264 sustains a larger picture than HEVC on this device"
                } else {
                    "no HEVC decoder on this device"
                }
            diagLog("Advertised AVC-only ($why)")
        }
    }

    private fun advertiseDecoderLimits() {
        val mime = negotiationMime
        // Nominal limit only as a fallback: it ignores blocks-per-second, so on most devices it is
        // far too high to protect anything.
        val limit =
            panel?.let { CodecCapabilities.maxStreamSize(mime, it.width, it.height, CodecCapabilities.REFERENCE_FPS) }
                ?: CodecCapabilities.nominalMaxDecodeSize(mime)
                ?: return
        val (maxW, maxH) = limit
        if (maxW < 256 || maxH < 256) return
        outputStream?.let { out ->
            out.writeByte(MESSAGE_CLIENT_DECODER_LIMITS)
            out.write(DecoderLimitWire.encodeSize(maxW, maxH))
            out.flush()
            val fps = CodecCapabilities.REFERENCE_FPS
            diagLog("Advertised stream limit ${maxW}x$maxH at $fps fps for $mime (panel=$panel)")
        }
        advertiseDecoderLimitTable(mime)
    }

    /**
     * Type 14: the sustainable size at each CodecCapabilities.TABLE_FPS rate, so the Mac can use
     * the figure for the rate it actually streams at instead of scaling the 60 fps one (issue
     * #78). Sent after type 11, which stays for Macs that predate this message and skip it.
     */
    private fun advertiseDecoderLimitTable(mime: String) {
        val p = panel ?: return
        val table = CodecCapabilities.streamLimitTable(mime, p.width, p.height) ?: return
        if (table.any { (w, h) -> w < 256 || h < 256 }) return
        outputStream?.let { out ->
            out.writeByte(MESSAGE_CLIENT_DECODER_LIMIT_TABLE)
            out.write(DecoderLimitWire.encodeTable(table))
            out.flush()
            val desc =
                CodecCapabilities.TABLE_FPS.zip(table).joinToString {
                        (fps, size) ->
                    "${fps}fps=${size.first}x${size.second}"
                }
            diagLog("Advertised stream limit table $desc for $mime")
        }
    }

    private suspend fun receiveData() =
        withContext(receiveDispatcher) {
            val input = inputStream ?: return@withContext

            try {
                while (isConnected) {
                    val type = input.readByte()

                    when (type.toInt()) {
                        MESSAGE_VIDEO_FRAME -> {
                            receiveVideoFrame(input, hasMetadata = false)
                        }

                        MESSAGE_VIDEO_FRAME_WITH_METADATA -> {
                            receiveVideoFrame(input, hasMetadata = true)
                        }

                        1 -> {
                            val width = input.readInt()
                            val height = input.readInt()
                            val transform = input.readInt()
                            val rotation = transform % 1000
                            val flags = transform / 1000
                            val flipHorizontal = flags and 1 == 1
                            val flipVertical = flags and 2 == 2
                            diagLog("Display config: ${width}x$height @ $rotation°, h=$flipHorizontal, v=$flipVertical")
                            onDisplaySize?.invoke(width, height, rotation, flipHorizontal, flipVertical)
                        }

                        5 -> { // Pong response — measure round-trip latency
                            val buf = ByteArray(8)
                            input.readFully(buf)
                            val sentTime = ByteBuffer.wrap(buf).order(ByteOrder.LITTLE_ENDIAN).long
                            val now = System.nanoTime()
                            lastPongNs = now
                            val rtt = (now - sentTime) / 1_000_000.0 // ms
                            onLatencyMeasured?.invoke(rtt)
                        }

                        MESSAGE_DESKTOP_GEOMETRY -> {
                            val dw = input.readInt()
                            val dh = input.readInt()
                            diagLog("Desktop geometry: ${dw}x$dh")
                            onDesktopSize?.invoke(dw, dh)
                        }

                        MESSAGE_CODEC_SELECTED -> {
                            val codecId = input.readByte().toInt()
                            streamCodecIsHevc = codecId == 0
                            codecNegotiated = true
                            diagLog("Server selected codec: ${if (streamCodecIsHevc) "HEVC" else "H.264"}")
                            onCodecSelected?.invoke(streamCodecIsHevc)
                        }

                        else -> {
                            Log.e(
                                TAG,
                                "Unknown message type: ${type.toInt()}, stream may be misaligned — disconnecting",
                            )
                            break
                        }
                    }
                }
            } catch (e: IOException) {
                if (isConnected) {
                    Log.e(TAG, "❌ Read error", e)
                }
            } finally {
                disconnect()
            }
        }

    // Latest-MOVE slot: single-finger move events are replaceable until actually
    // written — a slow link replays only the newest position instead of every
    // stale coordinate. DOWN/UP/CANCEL and pointer transitions are never
    // coalesced and always write in FIFO order (every event shares the same
    // executor task queue, so ordering holds across slots and controls).
    private val pendingMove = java.util.concurrent.atomic.AtomicReference<ByteArray?>(null)

    private fun writeRaw(bytes: ByteArray) {
        try {
            socketSlot.socket?.getOutputStream()?.let { out ->
                out.write(bytes)
                out.flush()
            }
        } catch (_: Exception) {
        }
    }

    /** The decoder, the ping timer and touch input can still call in while this client is being closed. */
    private fun enqueueWrite(task: () -> Unit) {
        try {
            touchExecutor.execute(task)
        } catch (_: RejectedExecutionException) {
        }
    }

    fun sendTouch(
        x: Float,
        y: Float,
        action: Int,
        pointerCount: Int = 1,
        x2: Float = 0f,
        y2: Float = 0f,
    ) {
        if (!isConnected) return
        val count = pointerCount.coerceIn(1, 2)
        val size = 6 + count * 8 // 1 type + 1 count + N*(4x+4y) + 4 action
        val buffer = ByteBuffer.allocate(size).order(ByteOrder.LITTLE_ENDIAN)
        buffer.put(2.toByte())
        buffer.put(count.toByte())
        buffer.putFloat(x)
        buffer.putFloat(y)
        if (count == 2) {
            buffer.putFloat(x2)
            buffer.putFloat(y2)
        }
        buffer.putInt(action)
        val bytes = buffer.array()

        if (action == 1 && count == 1) {
            // Coalesceable: replace any unsent move; the task drains the slot.
            pendingMove.set(bytes)
            enqueueWrite {
                pendingMove.getAndSet(null)?.let { writeRaw(it) }
            }
        } else {
            enqueueWrite { writeRaw(bytes) }
        }
    }

    // Callback for latency measurement (round-trip ping/pong)
    var onLatencyMeasured: ((Double) -> Unit)? = null

    /**
     * Ask the host to send an IDR/sync frame.
     *
     * Non-forced requests are rate-limited here so all callers share the same
     * backpressure guard. Forced requests are reserved for startup and hard
     * decoder recovery paths where waiting for the throttle would leave the
     * client black or unsynchronized.
     */
    fun requestKeyframe(
        force: Boolean = false,
        reason: String = "client request",
    ) {
        if (!isConnected) return
        val now = System.nanoTime()
        val shouldSend =
            synchronized(keyframeRequestLock) {
                if (!force &&
                    lastKeyframeRequestNs > 0L &&
                    now - lastKeyframeRequestNs < KEYFRAME_REQUEST_INTERVAL_NS
                ) {
                    false
                } else {
                    lastKeyframeRequestNs = now
                    true
                }
            }
        if (!shouldSend) return

        val flags = if (force) KEYFRAME_REQUEST_FLAG_FORCE else 0
        diagLog("Requesting keyframe: reason=$reason, force=$force")
        enqueueWrite { writeRaw(byteArrayOf(MESSAGE_KEYFRAME_REQUEST.toByte(), flags.toByte())) }
    }

    /**
     * Send a ping to measure round-trip latency through the USB connection
     */
    fun sendPing() {
        if (!isConnected) return
        val now = System.nanoTime()
        val previousCall = lastPingCallNs
        lastPingCallNs = now
        if (LinkLiveness.timerWasPaused(now, previousCall)) {
            // Our own process was not running; don't blame the link for that time.
            lastPongNs = now
        } else if (LinkLiveness.isDead(now, lastPongNs)) {
            val silentMs = (now - lastPongNs) / 1_000_000
            Log.w(TAG, "No pong for ${silentMs}ms — link is dead, closing the socket")
            diagLog("Dead link: no pong for ${silentMs}ms — closing socket (receive loop then reports the drop)")
            lastPongNs = 0L
            // Unblocks readByte() in the receive loop, whose finally{} runs the normal
            // disconnect path, so the app's involuntary-drop reconnect takes over.
            socketSlot.close()
            return
        }
        val buffer = ByteBuffer.allocate(9).order(ByteOrder.LITTLE_ENDIAN)
        buffer.put(4.toByte()) // Type 4: ping
        buffer.putLong(System.nanoTime())
        enqueueWrite { writeRaw(buffer.array()) }
    }

    private fun updateStats(bytes: Int) {
        bytesReceived += bytes
        framesReceived++

        val now = System.currentTimeMillis()
        val elapsed = now - lastStatsTime

        if (elapsed >= 1000) {
            val mbps = (bytesReceived * 8.0) / (elapsed / 1000.0) / 1_000_000
            val fps = (framesReceived * 1000.0) / elapsed
            onStats?.invoke(fps, mbps)

            bytesReceived = 0
            framesReceived = 0
            lastStatsTime = now
        }
    }

    private fun receiveVideoFrame(
        input: DataInputStream,
        hasMetadata: Boolean,
    ) {
        val frameSize = input.readInt()

        if (frameSize <= 0 || frameSize > MAX_FRAME_SIZE) {
            throw IOException("Invalid frame size: $frameSize")
        }

        var isKeyframe = false
        if (hasMetadata) {
            val flags = input.readUnsignedByte()
            input.readLong() // Host capture timestamp; clocks are not comparable with Android.
            isKeyframe = (flags and FRAME_FLAG_KEYFRAME) != 0
        }

        val frameData = acquireBuffer(frameSize)
        input.readFully(frameData, 0, frameSize)

        if (!hasMetadata && !isKeyframe) {
            isKeyframe = isSyncFrame(frameData, frameSize, streamCodecIsHevc)
        }

        // Capture timestamp after full frame received for accurate age tracking.
        val receiveTimestamp = System.nanoTime()
        checkKeyframeFreshness(receiveTimestamp, isKeyframe)
        diagFrameCount++
        if (diagFrameCount == 1L) {
            diagLog(
                "First video frame: size=$frameSize, keyframe=$isKeyframe, " +
                    "metadata=$hasMetadata, callback=${onFrameReceived != null}",
            )
        }
        if (diagFrameCount % 60L == 0L) {
            diagLog("Frames received: $diagFrameCount")
        }

        val callback = onFrameReceived
        if (callback != null) {
            callback.invoke(frameData, frameSize, receiveTimestamp, isKeyframe)
        } else {
            releaseBuffer(frameData)
        }
        updateStats(frameSize)
    }

    private fun checkKeyframeFreshness(
        receiveTimestamp: Long,
        isKeyframe: Boolean,
    ) {
        if (isKeyframe) {
            lastKeyframeReceivedNs = receiveTimestamp
            return
        }

        val lastKeyframeNs = lastKeyframeReceivedNs
        if (lastKeyframeNs <= 0L) return

        val keyframeAgeNs = receiveTimestamp - lastKeyframeNs
        if (keyframeAgeNs > KEYFRAME_STALE_INTERVAL_NS) {
            requestKeyframe(
                reason = "last keyframe ${keyframeAgeNs / 1_000_000L}ms ago",
            )
        }
    }

    private fun disconnect() {
        close()
        onConnectionStatus?.invoke(false)
        Log.d(TAG, "Disconnected")
    }

    private val cleanedUp = java.util.concurrent.atomic.AtomicBoolean(false)

    /**
     * Idempotent teardown of socket + both worker executors, at any stage of connecting; the
     * socket is closed by the time any caller returns. The receive loop
     * calls this from its own thread after an EOF/error — awaiting its executor's
     * termination there would deadlock, so it is shut down but not awaited.
     */
    override fun close() {
        streaming = false
        socketSlot.close()
        if (!cleanedUp.compareAndSet(false, true)) return
        try {
            val onReceiveWorker = Thread.currentThread().name == "ReceiveThread"

            // Nothing queued can be written any more, so don't wait for it.
            touchExecutor.shutdownNow()

            // Usually instant with the socket closed. The caller releases the decoder next, which
            // this thread may still be feeding. Never self-await (liveness beats tidiness).
            receiveExecutor.shutdown()
            if (!onReceiveWorker) {
                try {
                    receiveExecutor.awaitTermination(300, TimeUnit.MILLISECONDS)
                } catch (e: InterruptedException) {
                    Thread.currentThread().interrupt()
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error during cleanup", e)
        }
        outputStream = null
        inputStream = null
    }

    private fun diagLog(msg: String) = DiagLog.log("SC", msg)

    companion object {
        private const val TAG = "StreamClient"

        // Only a desync guard — acquireBuffer allocates the real frame size, so a generous bound
        // costs nothing. Must clear a keyframe at panel resolution and the highest offered bitrate.
        private const val MAX_FRAME_SIZE = 32 * 1024 * 1024 // 32MB
        private const val CONNECT_TIMEOUT_MS = 5_000
        private const val HANDSHAKE_READ_TIMEOUT_MS = 10_000
        private const val KEYFRAME_REQUEST_INTERVAL_NS = 500_000_000L
        private const val KEYFRAME_STALE_INTERVAL_NS = 1_500_000_000L
        private const val MESSAGE_VIDEO_FRAME = 0
        private const val MESSAGE_VIDEO_FRAME_WITH_METADATA = 6
        private const val MESSAGE_KEYFRAME_REQUEST = 7
        private const val MESSAGE_CLIENT_SUPPORTS_FRAME_METADATA = 8
        private const val MESSAGE_CLIENT_AVC_ONLY = 9
        private const val MESSAGE_CODEC_SELECTED = 10
        private const val MESSAGE_CLIENT_DECODER_LIMITS = 11
        private const val MESSAGE_CLIENT_SUPPORTS_DESKTOP_GEOMETRY = 12
        private const val MESSAGE_DESKTOP_GEOMETRY = 13
        private const val MESSAGE_CLIENT_DECODER_LIMIT_TABLE = 14
        private const val MESSAGE_CLIENT_IDENTITY = 18 // 15–17 reserved
        private const val FRAME_FLAG_KEYFRAME = 1
        private const val KEYFRAME_REQUEST_FLAG_FORCE = 1

        /**
         * Codec-aware sync-frame (keyframe) detection on the legacy
         * MESSAGE_VIDEO_FRAME path. HEVC: IRAP NAL types 16..21 from
         * (header and 0x7E) shr 1. H.264: IDR slice, (header and 0x1F) == 5.
         * Internal (not private) so unit tests can exercise both branches.
         */
        internal fun isSyncFrame(
            data: ByteArray,
            size: Int,
            isHevc: Boolean,
        ): Boolean {
            var i = 0
            while (i + 5 < size) {
                var start = -1
                var startCodeLength = 0

                while (i + 3 < size) {
                    if (data[i] == 0.toByte() && data[i + 1] == 0.toByte()) {
                        if (data[i + 2] == 1.toByte()) {
                            start = i
                            startCodeLength = 3
                            break
                        }
                        if (i + 3 < size && data[i + 2] == 0.toByte() && data[i + 3] == 1.toByte()) {
                            start = i
                            startCodeLength = 4
                            break
                        }
                    }
                    i++
                }

                if (start < 0) return false

                val nalStart = start + startCodeLength
                if (nalStart + 1 >= size) return false

                val header = data[nalStart].toInt()
                val isSync =
                    if (isHevc) {
                        ((header and 0x7E) shr 1) in 16..21
                    } else {
                        (header and 0x1F) == 5
                    }
                if (isSync) {
                    return true
                }

                i = nalStart + 2
            }
            return false
        }
    }
}
