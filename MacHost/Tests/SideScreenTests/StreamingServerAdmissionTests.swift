import XCTest
import Network
@testable import SideScreen

/// Issue #69: a new TCP connection used to evict the streaming client before
/// anything was known about it. Real loopback connections against a real
/// server: the newcomer must be admitted before it takes the slot.
final class StreamingServerAdmissionTests: XCTestCase {
    private let clientQueue = DispatchQueue(label: "StreamingServerAdmissionTests.client")

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var connected = 0
        private var disconnected = 0
        var connects: Int { lock.lock(); defer { lock.unlock() }; return connected }
        var disconnects: Int { lock.lock(); defer { lock.unlock() }; return disconnected }
        func didConnect() { lock.lock(); connected += 1; lock.unlock() }
        func didDisconnect() { lock.lock(); disconnected += 1; lock.unlock() }
    }

    private func connect(to port: UInt16) -> NWConnection {
        let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        conn.start(queue: clientQueue)
        return conn
    }

    /// Payload-free type 8 (frame-metadata opt-in): what every current client
    /// sends last in its capability adverts.
    private func advertise(on conn: NWConnection) {
        conn.send(content: Data([8]), completion: .contentProcessed { _ in })
    }

    private func waitUntil(_ timeout: TimeInterval, _ condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return condition()
    }

    /// A server with one live, streaming-ready loopback client.
    private func liveServer() async throws -> (server: StreamingServer, port: UInt16, counter: Counter, client: NWConnection) {
        let server = StreamingServer(port: 0)
        let counter = Counter()
        server.onClientConnected = { counter.didConnect() }
        server.onClientDisconnected = { counter.didDisconnect() }
        try await server.start()
        let port = try XCTUnwrap(server.boundPort)
        let client = connect(to: port)
        advertise(on: client)
        let ready = await waitUntil(3) { counter.connects == 1 }
        XCTAssertTrue(ready, "first client never became ready")
        return (server, port, counter, client)
    }

    func testSilentProbeThatClosesDoesNotDropTheStreamingClient() async throws {
        let (server, port, counter, client) = try await liveServer()
        defer { server.stop(); client.cancel() }

        // The tablet's USB checklist probe: connect, say nothing, close.
        let probe = connect(to: port)
        try await Task.sleep(nanoseconds: 300_000_000)
        probe.cancel()

        try await Task.sleep(nanoseconds: UInt64((StreamingServer.loopbackSilenceGrace + 0.5) * 1_000_000_000))
        XCTAssertEqual(counter.disconnects, 0, "the streaming client was dropped by a probe")
        XCTAssertEqual(counter.connects, 1)
    }

    func testNewcomerThatSpeaksReplacesTheStreamingClient() async throws {
        let (server, port, counter, client) = try await liveServer()
        defer { server.stop(); client.cancel() }

        // Auto-reconnect after a half-dead link: the new client advertises at once.
        let replacement = connect(to: port)
        defer { replacement.cancel() }
        advertise(on: replacement)

        let replaced = await waitUntil(3) { counter.connects == 2 && counter.disconnects >= 1 }
        XCTAssertTrue(replaced, "a speaking newcomer must take the slot (connects=\(counter.connects), disconnects=\(counter.disconnects))")
    }

    /// Records the order of the callbacks that drive the capture side.
    private final class Events: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        private var idle = true
        private var changes: [Bool] = []
        var log: [String] { lock.lock(); defer { lock.unlock() }; return names }
        var sendIdle: Bool { lock.lock(); defer { lock.unlock() }; return idle }
        /// Every idle report since the last `clearIdleChanges()`.
        var idleChanges: [Bool] { lock.lock(); defer { lock.unlock() }; return changes }
        func clearIdleChanges() { lock.lock(); changes = []; lock.unlock() }
        func add(_ name: String) { lock.lock(); names.append(name); lock.unlock() }
        func setIdle(_ value: Bool) { lock.lock(); idle = value; changes.append(value); lock.unlock() }
    }

    /// Collects everything the server sends to one client.
    private final class Inbox: @unchecked Sendable {
        private let lock = NSLock()
        private var bytes = Data()
        func contains(_ needle: Data) -> Bool { position(of: needle) != nil }
        func position(of needle: Data) -> Int? { lock.lock(); defer { lock.unlock() }; return bytes.range(of: needle)?.lowerBound }
        func read(from conn: NWConnection) {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [self] data, _, isComplete, error in
                if let data = data { lock.lock(); bytes.append(data); lock.unlock() }
                if !isComplete, error == nil { read(from: conn) }
            }
        }
    }

    /// The capture side encodes nothing while a send is in flight. A client
    /// replaced in the middle of one used to leave it waiting forever.
    func testReplacingAClientMidSendLetsFramesFlowAgain() async throws {
        let (server, port, counter, client) = try await liveServer()
        defer { server.stop(); client.cancel() }
        let events = Events()
        server.onSendIdleChanged = { events.setIdle($0) }

        // Far more than the socket buffers hold, to a client that reads nothing:
        // this send can't complete, so it is still in flight at the switch.
        server.sendFrame(Data(count: 64 << 20), timestamp: DispatchTime.now().uptimeNanoseconds, isKeyframe: true)
        let busy = await waitUntil(5) { !events.sendIdle }
        XCTAssertTrue(busy, "the send never started")

        let replacement = connect(to: port)
        defer { replacement.cancel() }
        let inbox = Inbox()
        inbox.read(from: replacement)
        XCTAssertFalse(events.sendIdle, "the old send must still be in flight at the switch")
        advertise(on: replacement)
        let replaced = await waitUntil(5) { counter.connects == 2 }
        XCTAssertTrue(replaced)
        let idle = await waitUntil(5) { events.sendIdle }
        XCTAssertTrue(idle, "still waiting for the replaced client's frame")
        events.clearIdleChanges()

        // The new client gets frames, starting with a keyframe.
        let early = Data("a frame before the keyframe".utf8)
        let keyframe = Data("the first keyframe".utf8)
        server.sendFrame(early, timestamp: DispatchTime.now().uptimeNanoseconds)
        server.sendFrame(keyframe, timestamp: DispatchTime.now().uptimeNanoseconds, isKeyframe: true)
        let received = await waitUntil(5) { inbox.contains(keyframe) }
        XCTAssertTrue(received, "the new client got no picture")
        XCTAssertFalse(inbox.contains(early), "the new client must start with a keyframe")

        // Its sends are counted from zero. With the lost one still counted, the
        // sender would never look busy again and nothing would hold back the capture.
        let counted = await waitUntil(5) { events.idleChanges == [false, true] }
        XCTAssertTrue(counted, "one send must report busy, then idle: \(events.idleChanges)")
    }

    /// The encoder keeps delivering while clients are swapped. Whatever it
    /// submits at the moment of the switch, a client's first frame is a keyframe.
    func testEveryClientStartsWithAKeyframeWhileFramesKeepComing() async throws {
        let (server, port, counter, client) = try await liveServer()
        let key = Data("<keyframe>".utf8)
        let delta = Data("<delta>".utf8)
        let running = Events() // `sendIdle` doubles as the encoder's off switch
        let encoderDone = expectation(description: "encoder stopped")
        DispatchQueue(label: "StreamingServerAdmissionTests.encoder").async {
            var frame = 0
            while running.sendIdle {
                let isKeyframe = frame % 8 == 0
                server.sendFrame(isKeyframe ? key : delta, timestamp: DispatchTime.now().uptimeNanoseconds, isKeyframe: isKeyframe)
                frame += 1
                usleep(100)
            }
            encoderDone.fulfill()
        }

        var clients = [client]
        for round in 2...21 {
            let replacement = connect(to: port)
            clients.append(replacement)
            let inbox = Inbox()
            inbox.read(from: replacement)
            advertise(on: replacement)
            let replaced = await waitUntil(5) { counter.connects == round }
            XCTAssertTrue(replaced)
            let streaming = await waitUntil(5) { inbox.contains(key) && inbox.contains(delta) }
            XCTAssertTrue(streaming, "client \(round) got no frames")
            if let firstKey = inbox.position(of: key), let firstDelta = inbox.position(of: delta) {
                XCTAssertLessThan(firstKey, firstDelta, "client \(round) started without a keyframe")
            }
        }
        running.setIdle(false)
        await fulfillment(of: [encoderDone], timeout: 5)
        server.stop()
        clients.forEach { $0.cancel() }
    }

    /// The end of the old client pauses the capture, so it must be reported
    /// before the new client's start, and never after it.
    func testReplacedClientIsReportedGoneBeforeTheNewOneStarts() async throws {
        let (server, port, _, client) = try await liveServer()
        let events = Events()
        server.onClientConnected = { events.add("connected") }
        server.onClientDisconnected = { events.add("disconnected") }

        // Every client stays open until the end, so only the server ends them.
        var clients = [client]
        defer { clients.forEach { $0.cancel() } }
        for round in 1...5 {
            let replacement = connect(to: port)
            clients.append(replacement)
            advertise(on: replacement)
            let replaced = await waitUntil(5) { events.log.filter { $0 == "connected" }.count == round }
            XCTAssertTrue(replaced)
        }
        // Time for a late second report to show up.
        try await Task.sleep(nanoseconds: 500_000_000)
        let swaps = Array(repeating: ["disconnected", "connected"], count: 5).flatMap { $0 }
        XCTAssertEqual(events.log, swaps)

        // One more swap right before stop(), so the replaced connection's own
        // "cancelled" is still on its way: the last client's end counts once.
        let last = connect(to: port)
        clients.append(last)
        advertise(on: last)
        let lastIn = await waitUntil(5) { events.log.filter { $0 == "connected" }.count == 6 }
        XCTAssertTrue(lastIn)
        server.stop()
        let gone = await waitUntil(5) { events.log.count >= swaps.count + 3 }
        XCTAssertTrue(gone, "the last client's end was never reported")
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(events.log, swaps + ["disconnected", "connected", "disconnected"])
    }

    func testSilentNewcomerThatStaysOpenIsTakenAsALegacyClient() async throws {
        let (server, port, counter, client) = try await liveServer()
        defer { server.stop(); client.cancel() }

        // Legacy clients send no capability adverts at all.
        let legacy = connect(to: port)
        defer { legacy.cancel() }

        try await Task.sleep(nanoseconds: UInt64((StreamingServer.loopbackSilenceGrace - 0.7) * 1_000_000_000))
        XCTAssertEqual(counter.disconnects, 0, "replaced before the silence grace ran out")

        let replaced = await waitUntil(StreamingServer.loopbackSilenceGrace + 2) { counter.connects == 2 }
        XCTAssertTrue(replaced, "a silent but open loopback newcomer must get the slot after the grace")
    }
}
