import CryptoKit
import Foundation
import InfinitaryKit
import InfinitaryUI
import Network
import PhoneTestIdentity
import Security
import SwiftUI
import Synchronization
import Testing

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

#if os(macOS)
private final class F8LoopbackDoorServer: @unchecked Sendable {
    let port: UInt16
    let pin: String
    let key: String
    private let queue = DispatchQueue(label: "F8LoopbackDoorServer")
    private let listener: NWListener
    private let state = StateBox()

    private final class StateBox: @unchecked Sendable {
        let mutex = Mutex(State())
    }

    private struct State: Sendable {
        var refusedChannels: Set<String> = []
        var runbookEnabled = true
        var helloPayload: Data?
        var connections: [NWConnection] = []
        var sessions: [ObjectIdentifier: ConnectionSession] = [:]
        var stopped = false
    }

    init(expectedKey: String, homeName: String = "F8 Local Mac") async throws {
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

    func setRefusedChannels(_ channels: Set<String>) {
        state.mutex.withLock { $0.refusedChannels = channels }
    }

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
            homeName: String
        ) {
            self.connection = connection
            self.queue = queue
            self.state = state
            self.expectedKey = expectedKey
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

            guard let headerText = String(data: headerBytes, encoding: .utf8) ?? String(data: headerBytes, encoding: .isoLatin1),
                  let requestLine = headerText.components(separatedBy: "\r\n").first else {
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
            for line in headerText.components(separatedBy: "\r\n").dropFirst() {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    headers[name] = value
                }
            }

            guard method == "GET",
                  path == LocalDoorContract.connectionPath,
                  headers[LocalDoorContract.keyHeader] == expectedKey,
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
                case 0x8:
                    closed = true
                    let closeBody = payloadData.count >= 2 ? Data(payloadData.prefix(2)) : Data()
                    let conn = connection
                    releaseFromState()
                    F8LoopbackDoorServer.sendFrame(opcode: 0x8, payload: closeBody, on: conn) {
                        conn.cancel()
                    }
                    return false
                case 0x9:
                    F8LoopbackDoorServer.sendFrame(opcode: 0xA, payload: payloadData, on: connection)
                case 0x1, 0x2:
                    if fin {
                        if opcode == 0x1 { handleJSON(payloadData) }
                    } else {
                        fragmentOpcode = opcode
                        fragmentData = payloadData
                    }
                case 0x0:
                    if fragmentOpcode != nil {
                        fragmentData.append(payloadData)
                        if fin {
                            let assembled = fragmentOpcode
                            let data = fragmentData
                            fragmentOpcode = nil
                            fragmentData = Data()
                            if assembled == 0x1 { handleJSON(data) }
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
                  let type = json["t"] as? String else { return }

            if type == "hello" {
                state.mutex.withLock { $0.helloPayload = content }
                let welcome: [String: Any] = [
                    "t": "welcome",
                    "epoch": "epoch-f8-1",
                    "seq": 0,
                    "catchUp": "reload",
                    "access": "full",
                    "protocolVersion": LocalDoorContract.version,
                    "name": homeName,
                    "addresses": ["192.168.10.20:47623"],
                    "changes": LocalDoorContract.changes,
                    "laterChanges": LocalDoorContract.laterChanges,
                ]
                if let data = try? JSONSerialization.data(withJSONObject: welcome) {
                    F8LoopbackDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
                }
                return
            }

            guard type == "invoke",
                  let id = json["id"] as? Int,
                  let channel = json["channel"] as? String else { return }

            let isRefused = state.mutex.withLock { $0.refusedChannels.contains(channel) }
            if isRefused {
                let refused: [String: Any] = ["t": "result", "id": id, "ok": false, "error": "refused"]
                if let data = try? JSONSerialization.data(withJSONObject: refused) {
                    F8LoopbackDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
                }
                return
            }

            let value = replyValue(for: channel, args: json["args"] as? [Any] ?? [])
            let reply: [String: Any] = ["t": "result", "id": id, "ok": true, "value": value]
            if let data = try? JSONSerialization.data(withJSONObject: reply) {
                F8LoopbackDoorServer.sendFrame(opcode: 0x1, payload: data, on: connection)
            }
        }

        private func replyValue(for channel: String, args: [Any]) -> Any {
            switch channel {
            case PhoneContract.cards, PhoneContract.feed, PhoneRequest.computers.rawValue,
                 PhoneCardRequest.drafts.rawValue, PhoneRequest.accounts.rawValue,
                 PhoneRequest.providers.rawValue, PhoneRequest.automationProjects.rawValue,
                 PhoneRequest.projects.rawValue:
                return []
            case PhoneRequest.lastTurn.rawValue, PhoneRequest.firstmateAccount.rawValue:
                return NSNull()
            case PhoneRequest.board.rawValue:
                return ["seq": 1, "projects": [["id": "p1", "name": "Infinitary"]], "tasks": []]
            case PhoneRequest.conversationState.rawValue:
                return ["busy": false]
            case PhoneRequest.conversation.rawValue:
                return ["rounds": [], "more": false]
            case PhoneRequest.ownThemes.rawValue:
                return ["themes": []]
            case PhoneRequest.crewGrouping.rawValue:
                return ["grouping": "computer"]
            case PhoneRequest.quota.rawValue:
                return [
                    "generatedAt": "2026-12-04T12:00:00.000Z",
                    "fetchedAt": 1_700_000_000_000.0,
                    "providers": [],
                ]
            case PhoneRequest.devicesShown.rawValue:
                return ["shown": false]
            case PhoneRequest.automations.rawValue:
                return ["state": "ready", "rules": []]
            case PhoneRequest.projectsFolder.rawValue:
                return ["path": "/tmp/infinitary-projects"]
            case PhoneRequest.usageSummary.rawValue:
                let zeroAmount: [String: Any] = [
                    "tokens": ["input": 0, "output": 0, "cacheRead": 0, "cacheWrite": 0],
                    "records": 0,
                    "counted": 0,
                    "cost": NSNull(),
                    "priced": 0,
                    "costParts": ["input": NSNull(), "output": NSNull(), "cacheRead": NSNull(), "cacheWrite": NSNull()],
                    "split": 0,
                ]
                return [
                    "query": ["period": "30d", "scope": "all"],
                    "since": NSNull(),
                    "at": 1_700_000_000_000.0,
                    "total": zeroAmount,
                    "days": [],
                    "models": [],
                    "places": [],
                    "where": ["firstmate": zeroAmount, "projects": [], "other": zeroAmount],
                    "finished": 0,
                    "finishedEver": 0,
                ]
            case PhoneRequest.runbooks.rawValue:
                let enabled = state.mutex.withLock { $0.runbookEnabled }
                return [[
                    "id": "rb-1",
                    "name": "Lint",
                    "source": "builtin",
                    "enabled": enabled,
                    "description": "Run lint checks",
                ]]
            case PhoneRequest.runbookSet.rawValue:
                let nextEnabled = (args.dropFirst().first as? Bool) ?? false
                state.mutex.withLock { $0.runbookEnabled = nextEnabled }
                return [[
                    "id": "rb-1",
                    "name": "Lint",
                    "source": "builtin",
                    "enabled": nextEnabled,
                    "description": "Run lint checks",
                ]]
            case LocalDoorHomeRequest.settingsDictationGet.rawValue:
                return ["enabled": true, "key": "rightOption"]
            case LocalDoorHomeRequest.voiceStatus.rawValue:
                return ["ready": true, "model": "base.en"]
            case LocalDoorHomeRequest.presenceGet.rawValue:
                return ["status": "active"]
            default:
                return ["ok": true]
            }
        }
    }
}

private func writeF8DoorFiles(
    in doorDir: URL,
    address: String?,
    pin: String?,
    key: String?,
    run: LocalDoorRun? = nil,
    rawRun: String? = nil
) throws {
    try FileManager.default.createDirectory(at: doorDir, withIntermediateDirectories: true)
    if let address {
        try (address + "\n").write(to: doorDir.appendingPathComponent("address"), atomically: true, encoding: .utf8)
    }
    if let pin {
        try (pin + "\n").write(to: doorDir.appendingPathComponent("pin"), atomically: true, encoding: .utf8)
    }
    if let key {
        try (key + "\n").write(to: doorDir.appendingPathComponent("key"), atomically: true, encoding: .utf8)
    }
    if let rawRun {
        try rawRun.write(to: doorDir.appendingPathComponent("run"), atomically: true, encoding: .utf8)
    } else if let run {
        try JSONEncoder().encode(run).write(to: doorDir.appendingPathComponent("run"))
    }
}
#endif

private func locateInfinitaryKitBundle() -> Bundle? {
    if let match = Bundle.allBundles.first(where: { $0.bundleURL.lastPathComponent.contains("InfinitaryKit") && $0.localizations.contains("zh-Hans") }) {
        return match
    }
    let anchorURL = Bundle(for: PinnedTransport.self).bundleURL
    let candidates = [
        anchorURL.appendingPathComponent("InfinitaryKit_InfinitaryKit.bundle"),
        anchorURL.deletingLastPathComponent().appendingPathComponent("InfinitaryKit_InfinitaryKit.bundle"),
        Bundle.main.bundleURL.appendingPathComponent("InfinitaryKit_InfinitaryKit.bundle"),
        Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent("InfinitaryKit_InfinitaryKit.bundle"),
    ]
    for url in candidates {
        if let bundle = Bundle(url: url) {
            return bundle
        }
    }
    return nil
}

struct LocalDoorTests {
    // MARK: - Tier 1 (Happy Path)

    #if os(macOS)
    // F8-T1-01
    @MainActor
    @Test func localDoorUserDataSessionInvokesViewsAndHomeChannelsEndToEnd() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("infinitary-f8-t1-01-\(UUID().uuidString)", isDirectory: true)
        let doorDir = LocalDoorConfig.doorDirectory(in: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let key = String(repeating: "a", count: 64)
        let server = try await F8LoopbackDoorServer(expectedKey: key, homeName: "F8 Studio")
        defer { server.stop() }

        let run = LocalDoorRun(pid: Int(ProcessInfo.processInfo.processIdentifier), startedAt: "2026-12-04T12:00:00.000Z")
        try writeF8DoorFiles(in: doorDir, address: server.address, pin: server.pin, key: key, run: run)

        let session = ReadOnlySession(userDataDirectory: root)
        defer { session.stop() }
        session.start()

        for _ in 0..<200 {
            if session.contact == "in-reach" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.contact == "in-reach")
        #expect(session.access == "full")
        #expect(session.localDoorRun == run)
        #expect(session.mac.addresses == [server.address])

        let board = try await session.request(.board, as: PhoneBoard.self)
        #expect(board.seq == 1)
        #expect(board.projects.map(\.name) == ["Infinitary"])

        let dictation = try await session.homeRequest(.settingsDictationGet)
        #expect(dictation["enabled"].flag == true)
        #expect(dictation["key"].text == "rightOption")

        let voice = try await session.homeRequest(.voiceStatus)
        #expect(voice["ready"].flag == true)

        let presence = try await session.homeRequest(.presenceGet)
        #expect(presence["status"].text == "active")

        let hello = try #require(try server.helloObject())
        #expect(hello["system"] as? String == "macos")
        #expect(hello["as"] as? String == "view")
        #expect(hello["changes"] as? [String] == LocalDoorContract.changes)
        #expect(hello["laterChanges"] as? [String] == LocalDoorContract.laterChanges)
    }

    // F8-T1-02
    @MainActor
    @Test func localDoorPushesDriveLiveSessionStateAndSettingsRevision() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("infinitary-f8-t1-02-\(UUID().uuidString)", isDirectory: true)
        let doorDir = LocalDoorConfig.doorDirectory(in: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let key = String(repeating: "c", count: 64)
        let server = try await F8LoopbackDoorServer(expectedKey: key)
        defer { server.stop() }
        try writeF8DoorFiles(in: doorDir, address: server.address, pin: server.pin, key: key)

        let session = ReadOnlySession(userDataDirectory: root)
        defer { session.stop() }

        var liveFrames: [(String, PhoneJSON)] = []
        var pushFrames: [(String, PhoneJSON, Bool)] = []
        session.onLive = { channel, payload in liveFrames.append((channel, payload)) }
        session.onPush = { channel, payload, replayed in pushFrames.append((channel, payload, replayed)) }

        session.start()
        for _ in 0..<200 {
            if session.contact == "in-reach" && session.board?.seq == 1 { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.contact == "in-reach")
        #expect(session.board?.seq == 1)

        let initialRevision = session.settingsRevision
        let cardPayload: [[String: Any]] = [[
            "id": "c-live-1",
            "title": "Live Card",
            "body": "<p>Ready</p>",
            "author": "crewmate",
            "actions": [[String: Any]](),
        ]]

        server.sendText(["t": "push", "seq": 1, "channel": LocalDoorPush.cards.rawValue, "payload": cardPayload])
        server.sendText([
            "t": "push",
            "seq": 2,
            "channel": LocalDoorPush.tasksDelta.rawValue,
            "payload": [
                "baseSeq": 1,
                "seq": 2,
                "upserts": [],
                "removed": [],
                "projects": [["id": "p1", "name": "Infinitary"]],
                "links": ["added": [], "removed": []],
            ],
        ])
        server.sendText([
            "t": "push",
            "seq": 3,
            "channel": LocalDoorPush.quota.rawValue,
            "payload": [
                "generatedAt": "2026-12-04T12:00:00.000Z",
                "fetchedAt": 1_700_000_000_000.0,
                "providers": [],
            ],
        ])
        server.sendText(["t": "live", "channel": "inf:event", "payload": ["type": "text_delta", "delta": "hello"]])

        for _ in 0..<150 {
            if session.cards.count == 1 && session.settingsRevision > initialRevision && !liveFrames.isEmpty && pushFrames.count >= 3 {
                break
            }
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(session.cards.map(\.id) == ["c-live-1"])
        #expect(session.settingsRevision > initialRevision)
        #expect(pushFrames.count >= 3)
        #expect(pushFrames.allSatisfy { !$0.2 })
        #expect(liveFrames.first?.0 == "inf:event")
        #expect(liveFrames.first?.1["type"].text == "text_delta")
        #expect(liveFrames.first?.1["delta"].text == "hello")
    }

    // F8-T1-03
    @MainActor
    @Test func phoneSettingsRefreshesAllFiveSectionsAndTogglesRunbookOverLocalDoor() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("infinitary-f8-t1-03-\(UUID().uuidString)", isDirectory: true)
        let doorDir = LocalDoorConfig.doorDirectory(in: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let key = String(repeating: "d", count: 64)
        let server = try await F8LoopbackDoorServer(expectedKey: key)
        defer { server.stop() }
        try writeF8DoorFiles(in: doorDir, address: server.address, pin: server.pin, key: key)

        let session = ReadOnlySession(userDataDirectory: root)
        defer { session.stop() }
        session.start()
        for _ in 0..<200 {
            if session.contact == "in-reach" && session.access == "full" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.contact == "in-reach")

        let settings = PhoneSettings(session: session)
        await settings.refresh()

        #expect(settings.read)
        #expect(settings.intelligence != nil)
        #expect(settings.automation != nil)
        #expect(settings.usage != nil)
        #expect(settings.projects != nil)
        let initialRunbooks = try #require(settings.runbooks)
        #expect(initialRunbooks.groups.flatMap(\.books).first?.enabled == true)

        settings.setUsage(unit: "usd")
        #expect(settings.usage?.unit == "usd")

        await settings.setRunbook("rb-1", on: false)
        #expect(settings.changing.isEmpty)
        #expect(settings.problem == nil)
        let updatedRunbooks = try #require(settings.runbooks)
        #expect(updatedRunbooks.groups.flatMap(\.books).first?.enabled == false)
    }

    // F8-T1-04
    @MainActor
    @Test func phoneIdentityInMemoryProducesDistinctValid43CharSPKIPinsWithoutKeychain() throws {
        var pins: [String] = []
        for _ in 0..<3 {
            let identity = try PhoneIdentity.inMemory()
            var copiedCert: SecCertificate?
            #expect(SecIdentityCopyCertificate(identity.identity, &copiedCert) == errSecSuccess)
            #expect(copiedCert != nil)

            let pin = try #require(PhoneIdentity.pin(of: identity.certificate))
            #expect(pin.count == 43)
            #expect(JoinLink.validKey(pin))

            let secKey = try #require(SecCertificateCopyKey(identity.certificate))
            let point = try #require(SecKeyCopyExternalRepresentation(secKey, nil) as Data?)
            #expect(point.count == 65)
            let spkiHeader: [UInt8] = [
                0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
                0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0x00,
            ]
            let expectedPin = Data(SHA256.hash(data: Data(spkiHeader) + point)).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            #expect(pin == expectedPin)
            pins.append(pin)
        }
        #expect(Set(pins).count == 3)

        let scratch = try ScratchPhone.identity()
        let scratchPin = try #require(PhoneIdentity.pin(of: scratch.certificate))
        #expect(scratchPin.count == 43)
        #expect(JoinLink.validKey(scratchPin))
    }
    #endif

    // F8-T1-05
    @Test func phoneThemeAndPaletteResolveAllBuiltInThemesAndCSSColorsCrossPlatform() throws {
        for theme in PhoneColorTheme.allCases {
            let palette = PhoneTheme.palette(theme: theme.rawValue, dark: theme.isDark)
            let drawn = try #require(PhoneDrawnTheme.shown(theme.rawValue, dark: theme.isDark))
            #expect(drawn == .builtIn(theme))
            #expect(PhoneDrawnTheme.script(drawn) == "\"\(theme.rawValue)\"")
            #expect(palette.platformColor(.background) != palette.platformColor(.text))
            #if canImport(AppKit)
            let bg = try #require(palette.background.usingColorSpace(.sRGB))
            #expect(bg.alphaComponent > 0)
            #elseif canImport(UIKit)
            var alpha: CGFloat = 0
            #expect(palette.background.getRed(nil, green: nil, blue: nil, alpha: &alpha))
            #expect(alpha > 0)
            #endif
        }

        let hexColor = try #require(PhonePalette.color("#1a2b3c"))
        let rgbaColor = try #require(PhonePalette.color("rgba(10, 20, 30, 0.5)"))
        #if canImport(AppKit)
        let hexSRGB = try #require(hexColor.usingColorSpace(.sRGB))
        #expect(abs(hexSRGB.redComponent - 0x1a / 255.0) < 0.002)
        #expect(abs(hexSRGB.greenComponent - 0x2b / 255.0) < 0.002)
        #expect(abs(hexSRGB.blueComponent - 0x3c / 255.0) < 0.002)
        let rgbaSRGB = try #require(rgbaColor.usingColorSpace(.sRGB))
        #expect(abs(rgbaSRGB.redComponent - 10.0 / 255.0) < 0.002)
        #expect(abs(rgbaSRGB.alphaComponent - 0.5) < 0.002)
        #expect(PhoneThemeStyle.light.nsAppearanceName == .aqua)
        #expect(PhoneThemeStyle.dark.nsAppearanceName == .darkAqua)
        #elseif canImport(UIKit)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        #expect(hexColor.getRed(&r, green: &g, blue: &b, alpha: &a))
        #expect(abs(r - 0x1a / 255.0) < 0.002)
        #expect(PhoneThemeStyle.dark.uiUserInterfaceStyle == .dark)
        #endif
    }

    // F8-T1-06
    @Test func phoneMessagesAndBundledLocalesCoverEnglishPlusAllNineTranslations() throws {
        let requiredLocales = ["en", "ar", "de", "es", "fr", "ja", "ko", "pt-BR", "zh-Hans", "zh-Hant"]
        let kitBundle = try #require(locateInfinitaryKitBundle())
        let bundled = Set(kitBundle.localizations)
        for locale in requiredLocales {
            #expect(bundled.contains(locale), "Missing localization \(locale) in InfinitaryKit bundle")
            let stringsURL = kitBundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: locale)
            let dictURL = kitBundle.url(forResource: "Localizable", withExtension: "stringsdict", subdirectory: nil, localization: locale)
            #expect(stringsURL != nil, "Missing Localizable.strings for \(locale)")
            #expect(dictURL != nil, "Missing Localizable.stringsdict for \(locale)")
        }

        #expect(!PhoneMessages.phoneSessionOutOfReach().isEmpty)
        #expect(!PhoneMessages.cardNoteAnnotate().isEmpty)
        #expect(!PhoneMessages.phoneMediaTitlePicture().isEmpty)

        let placeOn = PhoneSaid(m: "placeOn", a: ["computer": .words("Studio")])
        let formattedPlace = try #require(PhoneWords.word(placeOn, locale: Locale(identifier: "en_US")))
        #expect(formattedPlace.contains("Studio"))

        let list = PhoneSaid(m: PhoneContract.saidList, a: ["0": .words("placeThisComputer"), "1": .words("placeHere")])
        #expect(list.m == PhoneContract.saidList)

        let placedLine = PhoneWords.line(
            "notes runs on this computer now.",
            said: PhoneSaid(m: "feedRunsOnHere", a: [
                "name": .words("notes"),
                "computer": .part(PhoneSaid(m: PhoneContract.placeThis)),
                "here": .part(PhoneSaid(m: PhoneContract.placeHere)),
            ]),
            here: true,
            home: "Studio",
            locale: Locale(identifier: "en_US")
        )
        #expect(placedLine.contains("Studio"))
        #expect(!placedLine.contains("this computer"))
    }

    // MARK: - Tier 2 (Boundary & Corner Cases)

    #if os(macOS)
    // F8-T2-01
    @Test func localDoorRejectsSPKIPinMismatchAndUnauthorizedUpgradeKey() async throws {
        let expectedKey = String(repeating: "e", count: 64)
        let server = try await F8LoopbackDoorServer(expectedKey: expectedKey)
        defer { server.stop() }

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

        let badKey = PinnedTransport(pin: server.pin, phone: nil, purpose: .connection)
        _ = try badKey.socket(
            at: server.address,
            path: LocalDoorContract.connectionPath,
            maxFrameBytes: LocalDoorContract.maxFrameBytes,
            headers: [LocalDoorContract.keyHeader: "invalid-upgrade-key"]
        )
        await #expect(throws: PhoneError.self) {
            try await badKey.opened()
        }
        #expect(!badKey.didRejectPin)
        badKey.close()

        let missingKey = PinnedTransport(pin: server.pin, phone: nil, purpose: .connection)
        _ = try missingKey.socket(
            at: server.address,
            path: LocalDoorContract.connectionPath,
            maxFrameBytes: LocalDoorContract.maxFrameBytes,
            headers: [:]
        )
        await #expect(throws: PhoneError.self) {
            try await missingKey.opened()
        }
        #expect(!missingKey.didRejectPin)
        missingKey.close()
    }
    #endif

    // F8-T2-02
    @MainActor
    @Test func remotePairedSessionRefusesAllLocalDoorHomeRequestsWithoutSendingWireFrame() async throws {
        let mac = JoinedMac(
            addresses: ["127.0.0.1:47623"],
            pin: String(repeating: "a", count: 43),
            deviceID: "9F1D2C3B-4A59-4E8F-9B7A-1C2D3E4F5A6B",
            name: "Remote Mac"
        )
        let sessions: [ReadOnlySession] = [
            ReadOnlySession.sample(),
            ReadOnlySession(mac: mac, phone: try ScratchPhone.identity()),
        ]
        let channels: [LocalDoorHomeRequest] = [
            .settingsAppearanceSet,
            .settingsDictationGet,
            .voiceEnsureModel,
            .ownWindowHere,
            .observeEnabled,
        ]
        for session in sessions {
            for channel in channels {
                do {
                    _ = try await session.homeRequest(channel)
                    Issue.record("Expected PhoneError.refused for \(channel.rawValue)")
                } catch let error as PhoneError {
                    if case .refused = error {
                        // Expected refusal.
                    } else {
                        Issue.record("Expected PhoneError.refused for \(channel.rawValue), got \(error)")
                    }
                }
            }
        }
    }

    // F8-T2-03
    @Test func localDoorConfigRejectsMalformedMissingAndNonLoopbackDoors() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("infinitary-f8-t2-03-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let validPin = String(repeating: "A", count: 43)
        let validKey = String(repeating: "k", count: 64)

        func makeDoor(_ name: String, address: String? = "127.0.0.1:47623", pin: String? = validPin, key: String? = validKey, rawRun: String? = nil) throws -> URL {
            let dir = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            if let address { try address.write(to: dir.appendingPathComponent("address"), atomically: true, encoding: .utf8) }
            if let pin { try pin.write(to: dir.appendingPathComponent("pin"), atomically: true, encoding: .utf8) }
            if let key { try key.write(to: dir.appendingPathComponent("key"), atomically: true, encoding: .utf8) }
            if let rawRun { try rawRun.write(to: dir.appendingPathComponent("run"), atomically: true, encoding: .utf8) }
            return dir
        }

        #expect(LocalDoorConfig.read(from: try makeDoor("missing-address", address: nil)) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("missing-pin", pin: nil)) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("missing-key", key: nil)) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("lan-address", address: "192.168.1.10:47623")) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("ipv6-loopback", address: "[::1]:47623")) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("port-zero", address: "127.0.0.1:0")) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("port-overflow", address: "127.0.0.1:65536")) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("short-pin", pin: String(repeating: "A", count: 42))) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("bad-pin-chars", pin: String(repeating: "!", count: 43))) == nil)
        #expect(LocalDoorConfig.read(from: try makeDoor("whitespace-key", key: "   \n\t  ")) == nil)

        let negPid = try #require(LocalDoorConfig.read(from: try makeDoor("neg-pid", rawRun: #"{"pid":-1,"startedAt":"2026-12-04T00:00:00Z"}"#)))
        #expect(negPid.run == nil)
        let zeroPid = try #require(LocalDoorConfig.read(from: try makeDoor("zero-pid", rawRun: #"{"pid":0,"startedAt":"2026-12-04T00:00:00Z"}"#)))
        #expect(zeroPid.run == nil)
        let badJson = try #require(LocalDoorConfig.read(from: try makeDoor("bad-json", rawRun: "{corrupt")))
        #expect(badJson.run == nil)
    }

    #if os(macOS)
    // F8-T2-04
    @MainActor
    @Test func phoneSettingsPreservesLastPageWhenAwayAndClearsSectionWhenRefused() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("infinitary-f8-t2-04-\(UUID().uuidString)", isDirectory: true)
        let doorDir = LocalDoorConfig.doorDirectory(in: root)
        defer { try? FileManager.default.removeItem(at: root) }

        let key = String(repeating: "f", count: 64)
        let server = try await F8LoopbackDoorServer(expectedKey: key)
        defer { server.stop() }
        try writeF8DoorFiles(in: doorDir, address: server.address, pin: server.pin, key: key)

        let session = ReadOnlySession(userDataDirectory: root)
        defer { session.stop() }
        session.start()
        for _ in 0..<200 {
            if session.contact == "in-reach" && session.access == "full" { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(session.contact == "in-reach")

        let settings = PhoneSettings(session: session)
        await settings.refresh(.intelligence)
        await settings.refresh(.runbooks)
        #expect(settings.intelligence != nil)
        #expect(settings.runbooks != nil)

        // Server refusal clears the refused section.
        server.setRefusedChannels([PhoneRequest.runbooks.rawValue])
        await settings.refresh(.runbooks)
        #expect(settings.runbooks == nil)

        // Away (disconnected / unreachable) preserves the last loaded intelligence page and refuses mutations.
        session.stop()
        #expect(!settings.canChange)
        await settings.refresh(.intelligence)
        #expect(settings.intelligence != nil)
        let turnedOn = await settings.turnOn()
        #expect(!turnedOn)
    }
    #endif

    // F8-T2-05
    @Test func phoneThemeMismatchedBaseAndInvalidCSSColorsFallBackCleanly() {
        #expect(PhoneColorTheme.shown("dracula", dark: false) == nil)
        #expect(PhoneDrawnTheme.shown("unknown-theme-id", dark: true) == nil)
        #expect(PhoneDrawnTheme.script(nil) == "null")

        for invalid in ["#123", "#zzzzzz", "rgb(1,2,3)", "rgba(1,2,3)", ""] {
            #expect(PhonePalette.color(invalid) == nil, "Expected nil for \(invalid)")
        }

        let fallback = PhoneTheme.palette(theme: "dracula", dark: false)
        let light = PhoneTheme.palette(theme: nil, dark: false)
        #expect(fallback.background == light.background)
    }

    // F8-T2-06
    @Test func iosPhoneRequestViewsOnlyInvariantExcludesAllHomeChannels() throws {
        #expect(LocalDoorHomeRequest.allCases.count >= 38)
        #expect(LocalDoorHomeRequest.allCases.count == LocalDoorRequest.homeRequests.count)
        for homeOnly in LocalDoorHomeRequest.allCases {
            #expect(PhoneRequest(rawValue: homeOnly.rawValue) == nil)
            #expect(PhoneCardRequest(rawValue: homeOnly.rawValue) == nil)
            #expect(PhonePanelRequest(rawValue: homeOnly.rawValue) == nil)
        }

        let viewsOnlyRequests: [PhoneRequest] = [
            .converse, .board, .accounts, .quota, .providers, .automations,
            .usageSummary, .projects, .runbooks, .ownThemes, .crewGrouping,
        ]
        for phoneReq in viewsOnlyRequests {
            let local = try #require(LocalDoorRequest(rawValue: phoneReq.rawValue))
            #expect(local.reach == LocalDoorReach.views)
            #expect(local.changes == phoneReq.changes)
        }

        let viewsCount = LocalDoorRequest.allCases.filter { $0.reach == LocalDoorReach.views }.count
        #expect(viewsCount > 0)
        #expect(viewsCount + LocalDoorHomeRequest.allCases.count == LocalDoorRequest.allCases.count)

        #expect(PhoneLimits.images == 4)
        #expect(PhoneLimits.messagePictures == 26_214_400)
        #expect(PhoneLimits.text == 20_000)
        #expect(PhoneLimits.reply == 4_000)
    }
}
