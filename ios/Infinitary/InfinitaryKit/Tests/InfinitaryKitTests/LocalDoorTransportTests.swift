import CryptoKit
import Foundation
import Network
import Security
import Synchronization
import Testing
@testable import InfinitaryKit

#if os(macOS)
private final class LocalDoorTestServer: @unchecked Sendable {
    let port: UInt16
    let pin: String
    let key: String
    private let queue = DispatchQueue(label: "LocalDoorTestServer")
    private final class StateBox: @unchecked Sendable {
        let mutex = Mutex(State())
    }

    private let listener: NWListener
    private let state = StateBox()

    private struct State: Sendable {
        var acceptedKeyHeaders: [String] = []
        var receivedFrames: [[String: String]] = []
        var receivedChannels: [String] = []
        var helloPayload: Data?
        var connections: [NWConnection] = []
        var sessions: [ObjectIdentifier: ConnectionSession] = [:]
        var stopped = false
    }

    init(
        expectedKey: String,
        rejectAllUpgrades: Bool = false,
        welcomeAddresses: [String] = ["192.168.1.99:47623", "100.101.7.3:47623"],
        homeName: String = "Local Test Mac"
    ) async throws {
        let serverIdentity = try PhoneIdentity.inMemory()
        guard let pin = PhoneIdentity.pin(of: serverIdentity.certificate) else {
            throw PhoneError.invalidReply
        }
        self.pin = pin
        self.key = expectedKey

        let tlsOptions = NWProtocolTLS.Options()
        if let secIdentity = sec_identity_create(serverIdentity.identity) {
            sec_protocol_options_set_local_identity(tlsOptions.securityProtocolOptions, secIdentity)
        }
        sec_protocol_options_set_min_tls_protocol_version(tlsOptions.securityProtocolOptions, .TLSv13)

        let params = NWParameters(tls: tlsOptions)
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)

        let listener = try NWListener(using: params)
        self.listener = listener

        let capturedQueue = queue
        let capturedState = state
        listener.newConnectionHandler = { connection in
            let session = ConnectionSession(
                connection: connection,
                queue: capturedQueue,
                state: capturedState,
                expectedKey: expectedKey,
                rejectAllUpgrades: rejectAllUpgrades,
                welcomeAddresses: welcomeAddresses,
                homeName: homeName
            )
            let sessionID = ObjectIdentifier(connection)
            let shouldStart = capturedState.mutex.withLock { state -> Bool in
                guard !state.stopped else { return false }
                state.connections.append(connection)
                state.sessions[sessionID] = session
                return true
            }
            if shouldStart {
                session.start()
            } else {
                connection.cancel()
            }
        }

        let boundPort: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let settled = Mutex(false)
            listener.stateUpdateHandler = { newState in
                switch newState {
                case .ready:
                    if let port = listener.port?.rawValue,
                       settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(returning: port)
                    }
                case .failed(let error):
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(throwing: error)
                    }
                case .cancelled:
                    if settled.withLock({ let was = $0; $0 = true; return !was }) {
                        continuation.resume(throwing: CancellationError())
                    }
                default:
                    break
                }
            }
            listener.start(queue: capturedQueue)
        }
        self.port = boundPort
    }

    var address: String { "127.0.0.1:\(port)" }

    var acceptedKeys: [String] { state.mutex.withLock { $0.acceptedKeyHeaders } }
    var receivedFrameTypes: [String] { state.mutex.withLock { $0.receivedFrames.compactMap { $0["t"] } } }
    var receivedChannels: [String] { state.mutex.withLock { $0.receivedChannels } }

    func helloObject() throws -> [String: Any]? {
        guard let data = state.mutex.withLock({ $0.helloPayload }) else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    func sendText(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let connection = state.mutex.withLock({ $0.connections.last })
        else { return }
        Self.sendFrame(opcode: 0x1, payload: data, on: connection)
    }

    func stop() {
        let connections = state.mutex.withLock {
            $0.stopped = true
            let list = $0.connections
            $0.connections.removeAll()
            $0.sessions.removeAll()
            return list
        }
        for conn in connections { conn.cancel() }
        listener.cancel()
    }

    private static func sendFrame(
        opcode: UInt8,
        payload: Data,
        on connection: NWConnection,
        completion: (@Sendable () -> Void)? = nil
    ) {
        var header: [UInt8] = [0x80 | (opcode & 0x0F)]
        let count = payload.count
        if count < 126 {
            header.append(UInt8(count))
        } else if count <= 0xFFFF {
            header.append(126)
            header.append(UInt8((count >> 8) & 0xFF))
            header.append(UInt8(count & 0xFF))
        } else {
            header.append(127)
            let len64 = UInt64(count)
            for shift in stride(from: 56, through: 0, by: -8) {
                header.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        var frame = Data(header)
        frame.append(payload)
        connection.send(content: frame, isComplete: true, completion: .contentProcessed { _ in
            completion?()
        })
    }

    private final class ConnectionSession: @unchecked Sendable {
        private static let wsMagicGUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        private static let headerTerminator: [UInt8] = [0x0D, 0x0A, 0x0D, 0x0A]
        private static let maxHTTPHeaderBytes = 64 * 1024

        private let connection: NWConnection
        private let queue: DispatchQueue
        private let state: StateBox
        private let expectedKey: String
        private let rejectAllUpgrades: Bool
        private let welcomeAddresses: [String]
        private let homeName: String

        private var buffer: [UInt8] = []
        private var upgraded = false
        private var closed = false
        private var fragmentOpcode: UInt8?
        private var fragmentData = Data()

        init(
            connection: NWConnection,
            queue: DispatchQueue,
            state: StateBox,
            expectedKey: String,
            rejectAllUpgrades: Bool,
            welcomeAddresses: [String],
            homeName: String
        ) {
            self.connection = connection
            self.queue = queue
            self.state = state
            self.expectedKey = expectedKey
            self.rejectAllUpgrades = rejectAllUpgrades
            self.welcomeAddresses = welcomeAddresses
            self.homeName = homeName
        }

        private func releaseFromState() {
            let id = ObjectIdentifier(connection)
            state.mutex.withLock {
                _ = $0.sessions.removeValue(forKey: id)
                $0.connections.removeAll { ObjectIdentifier($0) == id }
            }
        }

        func start() {
            connection.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }
                switch newState {
                case .failed, .cancelled:
                    self.closed = true
                    self.releaseFromState()
                default:
                    break
                }
            }
            connection.start(queue: queue)
            readNext()
        }

        private func readNext() {
            guard !closed else { return }
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] content, _, isComplete, error in
                guard let self, !self.closed else { return }
                if let content, !content.isEmpty {
                    self.buffer.append(contentsOf: content)
                }
                if !self.upgraded {
                    if !self.processHTTPUpgrade(isComplete: isComplete, error: error) {
                        return
                    }
                } else {
                    if !self.processWebSocketFrames() {
                        return
                    }
                }
                if isComplete || error != nil {
                    self.closed = true
                    self.connection.cancel()
                    self.releaseFromState()
                    return
                }
                self.readNext()
            }
        }

        private func findHeaderEnd() -> Int? {
            guard buffer.count >= Self.headerTerminator.count else { return nil }
            let limit = buffer.count - Self.headerTerminator.count
            for i in 0...limit {
                if buffer[i] == 0x0D && buffer[i + 1] == 0x0A && buffer[i + 2] == 0x0D && buffer[i + 3] == 0x0A {
                    return i
                }
            }
            return nil
        }

        private func rejectUpgrade() {
            closed = true
            let response = Data("HTTP/1.1 401 Unauthorized\r\nConnection: close\r\nContent-Length: 0\r\n\r\n".utf8)
            let conn = connection
            releaseFromState()
            conn.send(content: response, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }

        private func processHTTPUpgrade(isComplete: Bool, error: NWError?) -> Bool {
            guard let headerEnd = findHeaderEnd() else {
                if buffer.count > Self.maxHTTPHeaderBytes || isComplete || error != nil {
                    rejectUpgrade()
                    return false
                }
                return true
            }

            let headerBytes = Data(buffer[0..<headerEnd])
            buffer.removeFirst(headerEnd + Self.headerTerminator.count)

            guard let headerText = String(data: headerBytes, encoding: .utf8) ?? String(data: headerBytes, encoding: .isoLatin1) else {
                rejectUpgrade()
                return false
            }

            let lines = headerText.components(separatedBy: "\r\n")
            guard let requestLine = lines.first else {
                rejectUpgrade()
                return false
            }
            let requestParts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
            guard requestParts.count >= 2 else {
                rejectUpgrade()
                return false
            }
            let method = String(requestParts[0])
            let rawTarget = String(requestParts[1])
            let path = rawTarget.split(separator: "?", maxSplits: 1).first.map(String.init) ?? rawTarget

            var headers: [String: String] = [:]
            for line in lines.dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    headers[name] = value
                }
            }

            let suppliedKey = headers[LocalDoorContract.keyHeader]
            if let suppliedKey {
                state.mutex.withLock { $0.acceptedKeyHeaders.append(suppliedKey) }
            }

            guard !rejectAllUpgrades,
                  method == "GET",
                  path == LocalDoorContract.connectionPath,
                  suppliedKey == expectedKey,
                  headers["upgrade"]?.lowercased() == "websocket",
                  let wsKey = headers["sec-websocket-key"],
                  !wsKey.isEmpty
            else {
                rejectUpgrade()
                return false
            }

            let accept = Data(Insecure.SHA1.hash(data: Data((wsKey + Self.wsMagicGUID).utf8))).base64EncodedString()
            let response = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(accept)\r\n\r\n"
            connection.send(content: Data(response.utf8), isComplete: true, completion: .contentProcessed { _ in })
            upgraded = true

            // Process any WebSocket frame bytes that were coalesced right after \r\n\r\n.
            return processWebSocketFrames()
        }

        private func processWebSocketFrames() -> Bool {
            while !closed {
                guard buffer.count >= 2 else { return true }
                let b0 = buffer[0]
                let b1 = buffer[1]
                let fin = (b0 & 0x80) != 0
                let opcode = b0 & 0x0F
                let masked = (b1 & 0x80) != 0
                let lenByte = b1 & 0x7F

                var offset = 2
                let payloadLength: Int
                if lenByte < 126 {
                    payloadLength = Int(lenByte)
                } else if lenByte == 126 {
                    guard buffer.count >= offset + 2 else { return true }
                    payloadLength = (Int(buffer[offset]) << 8) | Int(buffer[offset + 1])
                    offset += 2
                } else {
                    guard buffer.count >= offset + 8 else { return true }
                    var len64: UInt64 = 0
                    for i in 0..<8 {
                        len64 = (len64 << 8) | UInt64(buffer[offset + i])
                    }
                    offset += 8
                    guard (len64 >> 63) == 0, len64 <= UInt64(LocalDoorContract.maxFrameBytes) else {
                        closed = true
                        connection.cancel()
                        releaseFromState()
                        return false
                    }
                    payloadLength = Int(len64)
                }

                guard payloadLength <= LocalDoorContract.maxFrameBytes else {
                    closed = true
                    connection.cancel()
                    releaseFromState()
                    return false
                }

                var mask: [UInt8] = []
                if masked {
                    guard buffer.count >= offset + 4 else { return true }
                    mask = Array(buffer[offset..<(offset + 4)])
                    offset += 4
                }

                guard buffer.count >= offset + payloadLength else { return true }
                var payload = Array(buffer[offset..<(offset + payloadLength)])
                buffer.removeFirst(offset + payloadLength)

                if masked {
                    for i in 0..<payload.count {
                        payload[i] ^= mask[i & 3]
                    }
                }
                let payloadData = Data(payload)

                switch opcode {
                case 0x8: // Close
                    closed = true
                    let closeBody = payloadData.count >= 2 ? Data(payloadData.prefix(2)) : Data()
                    let conn = connection
                    releaseFromState()
                    LocalDoorTestServer.sendFrame(opcode: 0x8, payload: closeBody, on: conn) {
                        conn.cancel()
                    }
                    return false
                case 0x9: // Ping
                    LocalDoorTestServer.sendFrame(opcode: 0xA, payload: payloadData, on: connection)
                case 0xA: // Pong
                    break
                case 0x1, 0x2: // Text or Binary
                    if fin {
                        if opcode == 0x1 {
                            handleJSON(payloadData)
                        }
                    } else {
                        fragmentOpcode = opcode
                        fragmentData = payloadData
                    }
                case 0x0: // Continuation
                    if fragmentOpcode != nil {
                        if fragmentData.count + payloadData.count > LocalDoorContract.maxFrameBytes {
                            closed = true
                            connection.cancel()
                            releaseFromState()
                            return false
                        }
                        fragmentData.append(payloadData)
                        if fin {
                            let assembledOpcode = fragmentOpcode
                            let assembledData = fragmentData
                            fragmentOpcode = nil
                            fragmentData = Data()
                            if assembledOpcode == 0x1 {
                                handleJSON(assembledData)
                            }
                        }
                    }
                default:
                    break
                }
            }
            return !closed
        }

        private func handleJSON(_ content: Data) {
            guard let json = try? JSONSerialization.jsonObject(with: content) as? [String: Any],
                  let type = json["t"] as? String
            else { return }

            state.mutex.withLock {
                $0.receivedFrames.append(["t": type])
                if type == "hello" { $0.helloPayload = content }
            }

            switch type {
            case "hello":
                let welcome: [String: Any] = [
                    "t": "welcome",
                    "epoch": "epoch-local-1",
                    "seq": 0,
                    "catchUp": "reload",
                    "access": "full",
                    "protocolVersion": LocalDoorContract.version,
                    "name": homeName,
                    "addresses": welcomeAddresses,
                    "changes": LocalDoorContract.changes,
                    "laterChanges": LocalDoorContract.laterChanges,
                ]
                if let data = try? JSONSerialization.data(withJSONObject: welcome) {
                    LocalDoorTestServer.sendFrame(opcode: 0x1, payload: data, on: connection)
                }
            case "invoke":
                if let id = json["id"] as? Int, let channel = json["channel"] as? String {
                    state.mutex.withLock { $0.receivedChannels.append(channel) }
                    let value: Any
                    switch channel {
                    case PhoneContract.cards, PhoneContract.feed, PhoneRequest.computers.rawValue, PhoneCardRequest.drafts.rawValue:
                        value = []
                    case PhoneRequest.lastTurn.rawValue:
                        value = NSNull()
                    case PhoneRequest.board.rawValue:
                        value = ["seq": 1, "projects": [], "tasks": []]
                    case PhoneRequest.conversationState.rawValue:
                        value = ["busy": false]
                    case PhoneRequest.conversation.rawValue:
                        value = ["rounds": [], "more": false]
                    case PhoneRequest.ownThemes.rawValue:
                        value = ["themes": []]
                    case PhoneRequest.crewGrouping.rawValue:
                        value = ["grouping": "computer"]
                    case LocalDoorHomeRequest.settingsDictationGet.rawValue:
                        value = ["enabled": true, "key": "rightOption"]
                    default:
                        value = ["ok": true]
                    }
                    let reply: [String: Any] = ["t": "result", "id": id, "ok": true, "value": value]
                    if let data = try? JSONSerialization.data(withJSONObject: reply) {
                        LocalDoorTestServer.sendFrame(opcode: 0x1, payload: data, on: connection)
                    }
                }
            default:
                break
            }
        }
    }
}

private func writeLocalDoorFiles(
    in directory: URL,
    address: String?,
    pin: String?,
    key: String?,
    run: LocalDoorRun? = nil,
    rawRun: String? = nil
) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if let address {
        try (address + "\n").write(to: directory.appendingPathComponent("address"), atomically: true, encoding: .utf8)
    }
    if let pin {
        try (pin + "\n").write(to: directory.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
    }
    if let key {
        try (key + "\n").write(to: directory.appendingPathComponent("key"), atomically: true, encoding: .utf8)
    }
    if let rawRun {
        try rawRun.write(to: directory.appendingPathComponent("run"), atomically: true, encoding: .utf8)
    } else if let run {
        let data = try JSONEncoder().encode(run)
        try data.write(to: directory.appendingPathComponent("run"))
    }
}
#endif

struct LocalDoorTransportTests {
    @Test func readsAndValidatesLocalDoorDirectory() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("infinitary-local-door-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let doorDir = LocalDoorConfig.doorDirectory(in: root)
        #expect(doorDir.lastPathComponent == "local-door")
        #expect(LocalDoorConfig.read(from: doorDir) == nil)

        let validPin = String(repeating: "A", count: 43)
        let validKey = String(repeating: "b", count: 64)
        let run = LocalDoorRun(pid: 4242, startedAt: "2026-12-04T00:00:00.000Z")

        // Valid config with trailing newlines and valid run.
        let validDir = root.appendingPathComponent("valid", isDirectory: true)
        try FileManager.default.createDirectory(at: validDir, withIntermediateDirectories: true)
        try "127.0.0.1:49152\n".write(to: validDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        try "  \(validPin)\n".write(to: validDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
        try "\(validKey)\n".write(to: validDir.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        try JSONEncoder().encode(run).write(to: validDir.appendingPathComponent("run"))

        let readValid = try #require(LocalDoorConfig.read(from: validDir))
        #expect(readValid.address == "127.0.0.1:49152")
        #expect(readValid.pin == validPin)
        #expect(readValid.key == validKey)
        #expect(readValid.run == run)

        // Malformed or non-positive pid drops run while retaining config.
        try "{\"pid\":0,\"startedAt\":\"x\"}\n".write(to: validDir.appendingPathComponent("run"), atomically: true, encoding: .utf8)
        let zeroPid = try #require(LocalDoorConfig.read(from: validDir))
        #expect(zeroPid.run == nil)

        try "not-json".write(to: validDir.appendingPathComponent("run"), atomically: true, encoding: .utf8)
        let badJson = try #require(LocalDoorConfig.read(from: validDir))
        #expect(badJson.run == nil)

        // Rejects non-loopback address, bad port, bad SPKI pin, empty key, or missing files.
        try "localhost:49152\n".write(to: validDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        #expect(LocalDoorConfig.read(from: validDir) == nil)

        try "127.0.0.1:0\n".write(to: validDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        #expect(LocalDoorConfig.read(from: validDir) == nil)

        try "127.0.0.1:49152\n".write(to: validDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
        try "short-pin\n".write(to: validDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
        #expect(LocalDoorConfig.read(from: validDir) == nil)

        try "\(validPin)\n".write(to: validDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
        try "\n".write(to: validDir.appendingPathComponent("key"), atomically: true, encoding: .utf8)
        #expect(LocalDoorConfig.read(from: validDir) == nil)

        try FileManager.default.removeItem(at: validDir.appendingPathComponent("key"))
        #expect(LocalDoorConfig.read(from: validDir) == nil)
    }

    @Test func buildsLocalDoorHelloFrameAndTrimsInvokeArgs() throws {
        let info: [String: Any] = ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "45"]
        let frame = LocalDoorConfig.helloFrame(epoch: "ep-1", sequence: 7, info: info)
        #expect(frame["t"] as? String == "hello")
        #expect(frame["protocolVersion"] as? String == LocalDoorContract.version)
        #expect(frame["as"] as? String == LocalDoorContract.role)
        #expect(frame["viewFloor"] as? Int == LocalDoorContract.viewFloor)
        #expect(frame["system"] as? String == LocalDoorContract.system)
        #expect(frame["spellings"] as? [String] == ["inf"])
        #expect(frame["changes"] as? [String] == LocalDoorContract.changes)
        #expect(frame["laterChanges"] as? [String] == LocalDoorContract.laterChanges)
        #expect(frame["appVersion"] as? String == "1.2.3 (45)")
        let cursor = try #require(frame["cursor"] as? [String: Any])
        #expect(cursor["epoch"] as? String == "ep-1")
        #expect(cursor["seq"] as? Int == 7)
        #if arch(arm64)
        #expect(frame["chip"] as? String == "arm64")
        #elseif arch(x86_64)
        #expect(frame["chip"] as? String == "x64")
        #endif

        let noCursor = LocalDoorConfig.helloFrame(epoch: nil, sequence: 0, info: nil)
        #expect(noCursor["cursor"] == nil)
        #expect(noCursor["appVersion"] == nil)

        let trimmed = LocalDoorConfig.invokeArgs(["first", nil, "third", nil, nil])
        #expect(trimmed.count == 3)
        #expect(trimmed[0] as? String == "first")
        #expect(trimmed[1] is NSNull)
        #expect(trimmed[2] as? String == "third")

        #expect(LocalDoorConfig.invokeArgs([nil, nil]).isEmpty)
    }

    #if os(macOS)
    @Test func pinnedTransportAuthenticatesLocalDoorOverTLS13Loopback() async throws {
        let expectedKey = String(repeating: "f", count: 64)
        let server = try await LocalDoorTestServer(expectedKey: expectedKey)
        defer { server.stop() }

        // Valid pin + valid key without client cert succeeds.
        let good = PinnedTransport(pin: server.pin, phone: nil, purpose: .connection)
        let socket = try good.socket(
            at: server.address,
            path: LocalDoorContract.connectionPath,
            maxFrameBytes: LocalDoorContract.maxFrameBytes,
            headers: [LocalDoorContract.keyHeader: expectedKey]
        )
        try await good.opened()
        #expect(!good.didRejectPin)
        #expect(server.acceptedKeys == [expectedKey])
        socket.cancel(with: .normalClosure, reason: nil)
        good.close()

        // Wrong pin sets didRejectPin == true.
        let wrongPin = String(repeating: "Z", count: 43)
        let badPin = PinnedTransport(pin: wrongPin, phone: nil, purpose: .connection)
        _ = try badPin.socket(
            at: server.address,
            path: LocalDoorContract.connectionPath,
            maxFrameBytes: LocalDoorContract.maxFrameBytes,
            headers: [LocalDoorContract.keyHeader: expectedKey]
        )
        await #expect(throws: (any Error).self) {
            try await badPin.opened()
        }
        #expect(badPin.didRejectPin)
        badPin.close()

        // Wrong upgrade key fails without setting didRejectPin.
        let badKey = PinnedTransport(pin: server.pin, phone: nil, purpose: .connection)
        _ = try badKey.socket(
            at: server.address,
            path: LocalDoorContract.connectionPath,
            maxFrameBytes: LocalDoorContract.maxFrameBytes,
            headers: [LocalDoorContract.keyHeader: "wrong-key"]
        )
        await #expect(throws: (any Error).self) {
            try await badKey.opened()
        }
        #expect(!badKey.didRejectPin)
        badKey.close()
    }

    @MainActor
    @Test func readOnlySessionConnectsOverLocalDoorReceivesPushesAndRecovers() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("infinitary-local-door-session-\(UUID().uuidString)", isDirectory: true)
        let doorDir = LocalDoorConfig.doorDirectory(in: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let key1 = String(repeating: "1", count: 64)
        let server1 = try await LocalDoorTestServer(
            expectedKey: key1,
            welcomeAddresses: ["192.168.1.99:47623", "100.101.7.3:47623"],
            homeName: "Captain Mac"
        )
        defer { server1.stop() }
        let run1 = LocalDoorRun(pid: 1001, startedAt: "2026-12-04T01:00:00.000Z")
        try writeLocalDoorFiles(in: doorDir, address: server1.address, pin: server1.pin, key: key1, run: run1)

        // Home-reach requests must be refused on non-Local Door sessions.
        let sample = ReadOnlySession.sample()
        await #expect(throws: PhoneError.self) {
            _ = try await sample.request(.settingsDictationGet)
        }
        await #expect(throws: PhoneError.self) {
            _ = try await sample.homeRequest(.settingsDictationGet)
        }

        let session = ReadOnlySession(userDataDirectory: root)
        var lives: [(String, PhoneJSON)] = []
        var pushes: [(String, PhoneJSON, Bool)] = []
        session.onLive = { channel, payload in lives.append((channel, payload)) }
        session.onPush = { channel, payload, replayed in pushes.append((channel, payload, replayed)) }

        session.start()
        for _ in 0..<200 {
            if session.contact == "in-reach" { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(session.contact == "in-reach")
        #expect(session.access == "full")
        #expect(session.mac.name == "Captain Mac")
        #expect(session.localDoorRun == run1)
        // Must not merge LAN/Tailscale welcome addresses over loopback Local Door.
        #expect(session.mac.addresses == [server1.address])

        let hello = try #require(try server1.helloObject())
        #expect(hello["system"] as? String == "macos")
        #expect(hello["protocolVersion"] as? String == LocalDoorContract.version)
        #expect(hello["changes"] as? [String] == LocalDoorContract.changes)
        #expect(hello["laterChanges"] as? [String] == LocalDoorContract.laterChanges)

        // Execute a home-reach request via both LocalDoorRequest dot-shorthand and homeRequest(_:).
        let dictation = try await session.request(.settingsDictationGet)
        #expect(dictation["enabled"].flag == true)
        #expect(dictation["key"].text == "rightOption")

        let homeDictation = try await session.homeRequest(.settingsDictationGet)
        #expect(homeDictation["enabled"].flag == true)
        #expect(homeDictation["key"].text == "rightOption")

        // Deliver a live frame and a push frame.
        server1.sendText(["t": "live", "channel": "inf:event", "payload": ["type": "text_delta", "delta": "hi"]])
        server1.sendText(["t": "push", "seq": 1, "channel": LocalDoorPush.settingsDictation.rawValue, "payload": ["enabled": false]])
        for _ in 0..<100 {
            if !lives.isEmpty && !pushes.isEmpty { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(lives.first?.0 == "inf:event")
        #expect(lives.first?.1["delta"].text == "hi")
        #expect(pushes.first?.0 == LocalDoorPush.settingsDictation.rawValue)
        #expect(pushes.first?.1["enabled"] == .bool(false))
        #expect(pushes.first?.2 == false)

        // leave() in Local Door mode must stop without sending {"t":"leave"}.
        try await session.leave()
        #expect(!server1.receivedFrameTypes.contains("leave"))
        #expect(session.contact == "lost")
        #expect(!session.removed)

        // Simulate key/server rotation (401 on stale key -> re-read updated door files -> reconnect).
        let rejecting = try await LocalDoorTestServer(expectedKey: key1, rejectAllUpgrades: true)
        defer { rejecting.stop() }
        try writeLocalDoorFiles(in: doorDir, address: rejecting.address, pin: rejecting.pin, key: key1, run: run1)

        let recoverySession = ReadOnlySession(localDoorDirectory: doorDir)
        recoverySession.start()
        for _ in 0..<60 {
            if !rejecting.acceptedKeys.isEmpty { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(!recoverySession.removed)

        let key2 = String(repeating: "2", count: 64)
        let server2 = try await LocalDoorTestServer(expectedKey: key2, homeName: "Rotated Mac")
        defer { server2.stop() }
        let run2 = LocalDoorRun(pid: 2002, startedAt: "2026-12-04T02:00:00.000Z")
        try writeLocalDoorFiles(in: doorDir, address: server2.address, pin: server2.pin, key: key2, run: run2)

        for _ in 0..<250 {
            if recoverySession.contact == "in-reach" { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(recoverySession.contact == "in-reach")
        #expect(!recoverySession.removed)
        #expect(recoverySession.localDoorRun == run2)
        #expect(recoverySession.mac.addresses == [server2.address])
        recoverySession.stop()
    }
    #endif
}
