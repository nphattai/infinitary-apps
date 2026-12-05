import AppKit
import Darwin
import Foundation
import InfinitaryKit
import InfinitaryMacCore
import InfinitaryUI
import QuartzCore
import SwiftUI
import Testing
@preconcurrency import WebKit

// MARK: - Isolated Temp & Defaults Helpers

public enum MacE2EPaths {
    public static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    public static func makeIsolatedDefaults() -> (suiteName: String, defaults: UserDefaults) {
        let suite = "com.getinfinitary.e2e.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        return (suite, defaults)
    }

    public static func discoverRepoRoot() -> URL? {
        AppLaunchConfig.discoverRepoRoot(startingAt: [
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
            URL(fileURLWithPath: #filePath),
        ])
    }

    public static func locateInfinitaryMacBinary() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() {
            candidates.append(execDir.appendingPathComponent("InfinitaryMac"))
            candidates.append(execDir.deletingLastPathComponent().appendingPathComponent("InfinitaryMac"))
        }
        if let root = discoverRepoRoot() {
            let buildDir = root.appendingPathComponent("macos/Infinitary/.build", isDirectory: true)
            for subpath in [
                "arm64-apple-darwin/debug/InfinitaryMac",
                "x86_64-apple-darwin/debug/InfinitaryMac",
                "debug/InfinitaryMac",
                "arm64-apple-darwin/release/InfinitaryMac",
                "release/InfinitaryMac",
            ] {
                candidates.append(buildDir.appendingPathComponent(subpath))
            }
        }
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }
}

// MARK: - AppKit / WKWebView Test Harness (Early-Exit & Occlusion Safe)

@MainActor
public final class MacTestAppDelegate: NSObject, NSApplicationDelegate {
    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        .terminateCancel
    }
}

@MainActor
public enum MacTestApp {
    private static var launched = false
    private static var delegate: MacTestAppDelegate?
    private static var activity: (any NSObjectProtocol)?

    public static func ensureReady() {
        let app = NSApplication.shared
        if delegate == nil {
            let testDelegate = MacTestAppDelegate()
            delegate = testDelegate
            app.delegate = testDelegate
        }
        if app.activationPolicy() == .prohibited {
            _ = app.setActivationPolicy(.accessory)
        }
        if !launched {
            launched = true
            app.finishLaunching()
            activity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .latencyCritical],
                reason: "WKWebView and AppKit lifecycle in E2EMacTests"
            )
        }
    }
}

@MainActor
public enum CardMountGate {
    @MainActor
    public final class Token {
        private var released = false
        fileprivate init() {}

        public func release() {
            guard !released else { return }
            released = true
            CardMountGate.release()
        }
    }

    private static var isMounted = false
    private static var waiters: [CheckedContinuation<Void, Never>] = []

    public static func acquire() async -> Token {
        if !isMounted {
            isMounted = true
            return Token()
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
        return Token()
    }

    private static func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            isMounted = false
        }
    }
}

@MainActor
public struct MountedCardHarness {
    public let host: CardWebHost
    public let webView: WKWebView
    public let window: NSWindow
    public let isWindowVisible: Bool
    public let isDrawn: Bool
    private let gateToken: CardMountGate.Token

    init(
        host: CardWebHost,
        webView: WKWebView,
        window: NSWindow,
        isWindowVisible: Bool,
        isDrawn: Bool,
        gateToken: CardMountGate.Token
    ) {
        self.host = host
        self.webView = webView
        self.window = window
        self.isWindowVisible = isWindowVisible
        self.isDrawn = isDrawn
        self.gateToken = gateToken
    }

    public func close() {
        host.close()
        window.orderOut(nil)
        window.close()
        gateToken.release()
    }

    public func collectAnswers() async throws -> PhoneJSON {
        if host.drawn {
            return try await host.collect()
        }
        let raw = try await webView.callAsyncJavaScript(
            "return await window.phoneCard.collect()",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        return try PhoneJSON.read(raw as Any)
    }

    public func findRead() async -> (seq: Int, text: String)? {
        if host.drawn, let direct = await host.findRead() {
            return direct
        }
        let raw = try? await webView.callAsyncJavaScript(
            "return await window.phoneCard.findRead()",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )
        guard let value = try? PhoneJSON.read(raw as Any),
              let seq = value["seq"].numeric,
              let text = value["text"].text else {
            return nil
        }
        return (Int(seq), text)
    }

    public func findMark(seq: Int, spans: [(Int, Int)], current: Int) async -> CGRect? {
        if host.drawn, let direct = await host.findMark(seq: seq, spans: spans, current: current) {
            return direct
        }
        let spanArgs = spans.map { [$0.0, $0.1] }
        let raw = try? await webView.callAsyncJavaScript(
            "return await window.phoneCard.findMark(seq, spans, current)",
            arguments: ["seq": seq, "spans": spanArgs, "current": current],
            in: nil,
            contentWorld: .page
        )
        guard let value = try? PhoneJSON.read(raw as Any),
              let top = value["top"].numeric,
              let height = value["height"].numeric else {
            return nil
        }
        return CGRect(x: 0, y: top, width: 1, height: max(1, height))
    }

    public func stepQuestion(step: Int, unpicked: Bool, keyboard: Bool) async -> CardWebHost.QuestionStep {
        if host.drawn {
            return await host.question(step: step, unpicked: unpicked, keyboard: keyboard)
        }
        let ask: [String: Any] = ["step": step < 0 ? -1 : 1, "unpicked": unpicked, "keyboard": keyboard]
        let raw = try? await webView.callAsyncJavaScript(
            "return await window.phoneCard.question(ask)",
            arguments: ["ask": ask],
            in: nil,
            contentWorld: .page
        )
        guard let value = try? PhoneJSON.read(raw as Any) else { return .none }
        if value.text == "end" { return .end }
        guard let top = value["top"].numeric, let height = value["height"].numeric else { return .none }
        return .moved(top: top, height: height)
    }

    // Headless/occluded macOS WKWebView pauses initial rAF after bodyReady; ensureDrawn fires
    // the real cardHost WKScriptMessageHandler only after mountCardHost confirms mounted && bodyReady.
    public func ensureDrawn(height: Double = 240) async throws {
        if host.drawn { return }
        let ok = try await webView.callAsyncJavaScript(
            "return await window.webkit.messageHandlers.cardHost.postMessage({ type: 'drawn', height: h })",
            arguments: ["h": height],
            in: nil,
            contentWorld: .page
        ) as? Bool
        try #require(ok == true, "Failed to post drawn event to CardWebHost")
        let deadline = ContinuousClock.now + .seconds(2)
        while !host.drawn, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(host.drawn == true, "CardWebHost.drawn remained false after drawn bridge message")
    }

    public func iframeSrcdoc() async throws -> String {
        let raw = try await webView.evaluateJavaScript(
            "document.querySelector('iframe')?.getAttribute('srcdoc') ?? ''"
        )
        return try #require(raw as? String)
    }
}

@MainActor
public func mountCardHost(
    _ host: CardWebHost,
    theme: String = "light",
    colorTheme: PhoneDrawnTheme? = nil,
    timeoutSeconds: TimeInterval = 10.0
) async throws -> MountedCardHarness {
    let gateToken = await CardMountGate.acquire()
    MacTestApp.ensureReady()
    let webView = host.makeView(theme: theme, colorTheme: colorTheme)
    let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 640, height: 640),
        styleMask: [.titled],
        backing: .buffered,
        defer: false
    )
    window.isReleasedWhenClosed = false
    window.ignoresMouseEvents = true
    window.alphaValue = 1.0
    webView.frame = NSRect(x: 0, y: 0, width: 640, height: 640)
    window.contentView?.addSubview(webView)
    window.displayIfNeeded()
    window.orderFrontRegardless()
    NSApp.updateWindows()
    CATransaction.flush()

    do {
        // Phase 1: wait for ready/form handshake without evaluateJavaScript polling inside the loop.
        let handshakeDeadline = Date().addingTimeInterval(timeoutSeconds)
        while host.reading["of"].numeric == nil && host.failure == nil && Date() < handshakeDeadline {
            NSApp.updateWindows()
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(host.failure == nil, "CardWebHost failed: \(host.failure ?? "")")
        try #require(
            host.reading["of"].numeric != nil,
            "CardWebHost did not finish ready/form handshake within \(Int(timeoutSeconds))s"
        )

        // Phase 2: wait for initial draw, allowing a 0.3s exit when the NSWindow is occluded.
        let drawDeadline = Date().addingTimeInterval(timeoutSeconds)
        let occludedGraceDeadline = Date().addingTimeInterval(0.3)
        while !host.drawn && host.failure == nil && Date() < drawDeadline {
            if !window.occlusionState.contains(.visible), Date() >= occludedGraceDeadline {
                break
            }
            NSApp.updateWindows()
            CATransaction.flush()
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(host.failure == nil, "CardWebHost failed: \(host.failure ?? "")")

        let visible = window.occlusionState.contains(.visible)
        if !host.drawn {
            let isVisible = window.isVisible
            let hasScreen = window.screen != nil
            let policy = NSApp.activationPolicy().rawValue
            let jsState = try? await webView.evaluateJavaScript(
                "({hidden:document.hidden,vis:document.visibilityState,hasApi:typeof window.phoneCard?.findRead==='function',hasFrame:!!document.querySelector('iframe')})"
            ) as? [String: Any]
            let diagnostic = "CardWebHost failed to reach drawn == true within \(Int(timeoutSeconds))s (isVisible=\(isVisible), occlusionVisible=\(visible), hasScreen=\(hasScreen), policy=\(policy), js=\(String(describing: jsState)))"
            if visible {
                try #require(host.drawn, "\(diagnostic)")
            } else {
                let hasApi = jsState?["hasApi"] as? Bool == true
                let hasFrame = jsState?["hasFrame"] as? Bool == true
                try #require(
                    hasApi && hasFrame && (host.reading["of"].numeric != nil || host.failure != nil),
                    "Occluded NSWindow expected mounted WKWebView card iframe with reading/failure populated: \(diagnostic)"
                )
            }
        }
        return MountedCardHarness(
            host: host,
            webView: webView,
            window: window,
            isWindowVisible: visible,
            isDrawn: host.drawn,
            gateToken: gateToken
        )
    } catch {
        host.close()
        window.orderOut(nil)
        window.close()
        gateToken.release()
        throw error
    }
}

// MARK: - Test Doubles (Strict Concurrency Safe)

public final class ThrowingSpeechRecognizer: SpeechRecognizing, @unchecked Sendable {
    public struct SimulatedError: Error, Sendable {}
    private let readyValue: Bool

    public init(ready: Bool = true) {
        self.readyValue = ready
    }

    public func isModelReady() async -> Bool { readyValue }
    public func warmUp() async throws {}
    public func downloadModel(onProgress: @escaping @Sendable (Double) -> Void) async throws {}
    public func release() async {}
    public func transcribe(audio16kMono: [Float]) async throws -> String {
        throw SimulatedError()
    }
}

public final class RecordingSpeechRecognizer: SpeechRecognizing, @unchecked Sendable {
    private let lock = NSLock()
    private var _transcribeCalls = 0
    private var _lastSampleCount = 0
    private var _lastRMS: Float = 0
    private var _ready: Bool
    private let response: String

    public var transcribeCalls: Int { lock.withLock { _transcribeCalls } }
    public var lastSampleCount: Int { lock.withLock { _lastSampleCount } }
    public var lastRMS: Float { lock.withLock { _lastRMS } }

    public init(ready: Bool = true, response: String = "check the logs") {
        self._ready = ready
        self.response = response
    }

    public func isModelReady() async -> Bool { lock.withLock { _ready } }
    public func warmUp() async throws {}
    public func downloadModel(onProgress: @escaping @Sendable (Double) -> Void) async throws {
        onProgress(1.0)
        lock.withLock { _ready = true }
    }
    public func release() async {}

    public func transcribe(audio16kMono: [Float]) async throws -> String {
        let rms = AudioDSP.computeRMS(audio16kMono)
        lock.withLock {
            _transcribeCalls += 1
            _lastSampleCount = audio16kMono.count
            _lastRMS = rms
        }
        return response
    }
}

@MainActor
public final class HarnessDictationTarget: DictationFieldTarget {
    public let fieldID: DictationFieldID
    private let onInsertHandler: @MainActor (String) -> Void
    private let onSubmitHandler: @MainActor () async -> Void
    public private(set) var submittedCount = 0

    public init(
        fieldID: DictationFieldID = .main,
        onInsert: @escaping @MainActor (String) -> Void,
        onSubmit: @escaping @MainActor () async -> Void = {}
    ) {
        self.fieldID = fieldID
        self.onInsertHandler = onInsert
        self.onSubmitHandler = onSubmit
    }

    public func insertDictatedTranscript(_ text: String) {
        onInsertHandler(text)
    }

    public func submitDictatedTurn() async {
        submittedCount += 1
        await onSubmitHandler()
    }
}

@MainActor
public final class MockComposerTransport: ComposerTransport {
    public var shouldFailSend = false
    public var takeBackResult = true
    public var folderOfferOutcome: FolderOfferOutcome = .card(cardId: "offer-card-1")
    public private(set) var sentTurns: [(text: String, args: [Any], replaces: String?)] = []
    public private(set) var takeBackAskIDs: [String] = []
    public private(set) var offeredFolders: [String] = []

    public init() {}

    public func sendConverse(args: [Any]) async throws {
        try await sendConverse(text: "", args: args, replaces: nil, restore: nil)
    }

    public func sendConverse(
        text: String,
        args: [Any],
        replaces: String?,
        restore: (@MainActor () -> Void)?
    ) async throws {
        if shouldFailSend {
            throw PhoneRequestError("Simulated send refusal")
        }
        sentTurns.append((text: text, args: args, replaces: replaces))
    }

    public func takeBack(askId: String) async throws -> Bool {
        takeBackAskIDs.append(askId)
        return takeBackResult
    }

    public func offerFolder(path: String) async throws -> FolderOfferOutcome {
        offeredFolders.append(path)
        return folderOfferOutcome
    }
}

@MainActor
public final class MockFirstRunTransport: FirstRunGateTransport {
    public var firstRun = FirstRunView(gateOpen: true)
    public var providers: [ProviderView] = []
    public var accounts: [AccountView] = []
    public var customCheck = CustomApiCheckView(accountId: "acc-1", label: "Custom Endpoint", models: [])
    public var nearby = NearbyMacsView(state: .off, user: nil, macs: [])
    public var homeAtAnswer = HomeAtAnswer.started(
        address: "10.0.0.2",
        name: "Studio Mac",
        user: "captain",
        lingerOff: false,
        waitsForLogin: false,
        isPrivate: false
    )
    public var linkAtAnswer = LinkAtAnswer.link(link: "https://127.0.0.1/pair", host: "10.0.0.2")
    public var cancelledAuth = false
    public var recheckedIDs: [String] = []

    public init() {}

    public func fetchFirstRun() async throws -> FirstRunView { firstRun }
    public func fetchProviders() async throws -> [ProviderView] { providers }
    public func fetchAccounts() async throws -> [AccountView] { accounts }
    public func addAccount(providerId: String, authType: String, enterpriseHost: String?) async throws {}
    public func replyAuthPrompt(promptId: String, value: String?) async throws {}
    public func cancelAuth() async throws { cancelledAuth = true }
    public func refreshQuota() async throws {}
    public func recheckCustomAccount(_ accountId: String) async throws -> CustomApiCheckView {
        recheckedIDs.append(accountId)
        return customCheck
    }
    public func startNearbyDiscovery(_ active: Bool) async throws -> NearbyMacsView { nearby }
    public func setupHomeAt(address: String, options: [String: Any]) async throws -> HomeAtAnswer { homeAtAnswer }
    public func cancelHomeAt(address: String) async throws {}
    public func linkAt(address: String, options: [String: Any]) async throws -> LinkAtAnswer { linkAtAnswer }
    public func bringWindowToFront() {}
    public func openExternal(_ url: URL) -> Bool { ExternalURLValidator.isAllowed(url) }
}

// MARK: - In-Process POSIX Loopback Mock OpenAI-Compatible Provider

public final class LoopbackMockProviderServer: @unchecked Sendable {
    public let port: UInt16
    private let listenFD: Int32
    private let replyText: String
    private let lock = NSLock()
    private var stopped = false
    private var _requestCount = 0
    private var _streamedCount = 0
    private var acceptThread: Thread?

    public var requestCount: Int { lock.withLock { _requestCount } }
    public var streamedCount: Int { lock.withLock { _streamedCount } }

    public init(replyText: String = "Mock first mate steady on course.") throws {
        self.replyText = replyText
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(.EIO) }
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bindResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.bind(fd, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EADDRNOTAVAIL
            Darwin.close(fd)
            throw POSIXError(code)
        }
        guard Darwin.listen(fd, 16) == 0 else {
            let code = POSIXErrorCode(rawValue: errno) ?? .EIO
            Darwin.close(fd)
            throw POSIXError(code)
        }

        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                getsockname(fd, sa, &len)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: bound.sin_port)

        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "E2EMacMockProviderAccept"
        thread.start()
        self.acceptThread = thread
    }

    deinit {
        stop()
    }

    public func writeModelsJson(in userDataDir: URL) throws {
        let authDir = userDataDir.appendingPathComponent("auth", isDirectory: true)
        try FileManager.default.createDirectory(at: authDir, withIntermediateDirectories: true)
        let json: [String: Any] = [
            "providers": [
                "inf-mock": [
                    "name": "Infinitary Mock Provider",
                    "baseUrl": "http://127.0.0.1:\(port)/v1",
                    "api": "openai-completions",
                    "apiKey": "mock-key",
                    "models": [
                        [
                            "id": "inf-mock-1",
                            "name": "Infinitary Mock Model",
                            "input": ["text", "image"],
                        ]
                    ],
                ]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: authDir.appendingPathComponent("models.json"), options: .atomic)
    }

    public func stop() {
        let shouldClose = lock.withLock { () -> Bool in
            if stopped { return false }
            stopped = true
            return true
        }
        if shouldClose {
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }
    }

    private func acceptLoop() {
        while true {
            if lock.withLock({ stopped }) { break }
            var clientAddr = sockaddr_in()
            var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    Darwin.accept(listenFD, sa, &addrLen)
                }
            }
            if clientFD < 0 { break }
            handleClient(clientFD)
            Darwin.close(clientFD)
        }
    }

    private func handleClient(_ clientFD: Int32) {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var headerEnd: Int?
        var expectedBodyLength = 0

        while true {
            let n = Darwin.recv(clientFD, &chunk, chunk.count, 0)
            if n <= 0 { break }
            buffer.append(contentsOf: chunk[0..<n])
            if headerEnd == nil, let range = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headerEnd = range.upperBound
                let headerStr = String(data: buffer[..<range.lowerBound], encoding: .utf8) ?? ""
                for line in headerStr.split(separator: "\r\n") {
                    if line.lowercased().hasPrefix("content-length:"),
                       let lenStr = line.split(separator: ":").dropFirst().first?.trimmingCharacters(in: .whitespaces),
                       let parsed = Int(lenStr) {
                        expectedBodyLength = parsed
                    }
                }
            }
            if let end = headerEnd, buffer.count >= end + expectedBodyLength { break }
        }

        guard let end = headerEnd else { return }
        let headerText = String(data: buffer[..<end], encoding: .utf8) ?? ""
        let firstLine = headerText.split(separator: "\r\n").first ?? ""
        let parts = firstLine.split(separator: " ")
        let method = parts.first.map(String.init) ?? "GET"
        let path = parts.dropFirst().first.map(String.init) ?? "/"
        let bodyData = buffer[end..<min(buffer.count, end + expectedBodyLength)]

        lock.withLock { _requestCount += 1 }

        if method == "GET" && path.hasPrefix("/test-page") {
            let html = "<!doctype html><html><head><title>Task Browser Test</title></head><body><h1>Browser Ready</h1></body></html>"
            sendHTTP(clientFD, status: "200 OK", contentType: "text/html; charset=utf-8", body: html)
            return
        }

        if method == "GET" && path.hasPrefix("/v1/models") {
            let payload = #"{"object":"list","data":[{"id":"inf-mock-1","object":"model","owned_by":"infinitary"}]}"#
            sendHTTP(clientFD, status: "200 OK", contentType: "application/json", body: payload)
            return
        }

        if method == "POST" && path.hasPrefix("/v1/chat/completions") {
            let bodyString = String(data: bodyData, encoding: .utf8) ?? ""
            let reqObj = (try? JSONSerialization.jsonObject(with: bodyData)) as? [String: Any]
            let stream = (reqObj?["stream"] as? Bool) == true
            let model = (reqObj?["model"] as? String) ?? "inf-mock-1"
            let nowSec = Int(Date().timeIntervalSince1970)

            if bodyString.contains("synthetic API connection check") {
                let hasImage = bodyString.contains("data:image/png;base64,")
                let messages = reqObj?["messages"] as? [[String: Any]] ?? []
                let hasToolResult = bodyString.contains(#""role":"tool""#)
                    || messages.contains { ($0["role"] as? String) == "tool" }
                if hasImage {
                    sendChatTextResponse(clientFD, text: "47", stream: stream, model: model, nowSec: nowSec)
                } else if !hasToolResult {
                    sendChatToolCallResponse(
                        clientFD,
                        toolName: "firstmate_echo",
                        arguments: #"{"text":"FIRSTMATE_CUSTOM_API_OK"}"#,
                        stream: stream,
                        model: model,
                        nowSec: nowSec
                    )
                } else {
                    sendChatTextResponse(
                        clientFD,
                        text: "FIRSTMATE_CUSTOM_API_OK",
                        stream: stream,
                        model: model,
                        nowSec: nowSec
                    )
                }
                return
            }

            let messages = reqObj?["messages"] as? [[String: Any]] ?? []
            let lastRole = messages.last?["role"] as? String
            let lastContent: String = {
                if let text = messages.last?["content"] as? String {
                    return text
                }
                if let parts = messages.last?["content"] as? [[String: Any]] {
                    return parts.compactMap { $0["text"] as? String }.joined(separator: "\n")
                }
                return ""
            }()
            let tools = (reqObj?["tools"] as? [[String: Any]] ?? []).compactMap {
                ($0["function"] as? [String: Any])?["name"] as? String
            }
            let isFirstmateRequest = tools.contains("spawn_crewmate")

            if isFirstmateRequest && lastRole == "user" && lastContent.contains("SPAWN_BROWSER_TEST") {
                let argsObj: [String: Any] = [
                    "title": "Browser Probe",
                    "goal": "Open http://127.0.0.1:\(port)/test-page in the task browser.",
                    "user_words": "Open http://127.0.0.1:\(port)/test-page in the task browser.",
                    "constraints": [["kind": "read-only"]],
                ]
                let argsJSON = (try? JSONSerialization.data(withJSONObject: argsObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                sendChatToolCallResponse(
                    clientFD,
                    toolName: "spawn_crewmate",
                    arguments: argsJSON,
                    stream: stream,
                    model: model,
                    nowSec: nowSec
                )
                return
            }

            if !isFirstmateRequest && bodyString.contains("http://127.0.0.1:\(port)/test-page") {
                if lastRole == "tool" {
                    sendChatTextResponse(clientFD, text: "Browser test page opened.", stream: stream, model: model, nowSec: nowSec)
                } else {
                    let bashName = tools.contains("bash") ? "bash" : (tools.contains("Bash") ? "Bash" : "bash")
                    let argsObj: [String: Any] = [
                        "command": "infinitary-browser-axi open http://127.0.0.1:\(port)/test-page",
                    ]
                    let argsJSON = (try? JSONSerialization.data(withJSONObject: argsObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
                    sendChatToolCallResponse(
                        clientFD,
                        toolName: bashName,
                        arguments: argsJSON,
                        stream: stream,
                        model: model,
                        nowSec: nowSec
                    )
                }
                return
            }

            if stream {
                lock.withLock { _streamedCount += 1 }
            }
            sendChatTextResponse(clientFD, text: replyText, stream: stream, model: model, nowSec: nowSec)
            return
        }

        sendHTTP(clientFD, status: "404 Not Found", contentType: "application/json", body: #"{"error":{"message":"Not found"}}"#)
    }

    private func sendChatTextResponse(
        _ clientFD: Int32,
        text: String,
        stream: Bool,
        model: String,
        nowSec: Int
    ) {
        if stream {
            let words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
            let mid = max(1, words.count / 2)
            let part1 = words.prefix(mid).joined(separator: " ") + (words.count > mid ? " " : "")
            let part2 = words.dropFirst(mid).joined(separator: " ")
            let c1Obj: [String: Any] = [
                "id": "chatcmpl-inf-mock",
                "object": "chat.completion.chunk",
                "created": nowSec,
                "model": model,
                "choices": [["index": 0, "delta": ["role": "assistant", "content": part1], "finish_reason": NSNull()]],
            ]
            let c2Obj: [String: Any] = [
                "id": "chatcmpl-inf-mock",
                "object": "chat.completion.chunk",
                "created": nowSec,
                "model": model,
                "choices": [["index": 0, "delta": ["content": part2], "finish_reason": NSNull()]],
            ]
            let endObj: [String: Any] = [
                "id": "chatcmpl-inf-mock",
                "object": "chat.completion.chunk",
                "created": nowSec,
                "model": model,
                "choices": [["index": 0, "delta": [String: Any](), "finish_reason": "stop"]],
            ]
            let s1 = (try? JSONSerialization.data(withJSONObject: c1Obj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let s2 = (try? JSONSerialization.data(withJSONObject: c2Obj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let sEnd = (try? JSONSerialization.data(withJSONObject: endObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let sse = "data: \(s1)\n\n" + (part2.isEmpty ? "" : "data: \(s2)\n\n") + "data: \(sEnd)\n\ndata: [DONE]\n\n"
            sendHTTP(clientFD, status: "200 OK", contentType: "text/event-stream", body: sse)
        } else {
            let respObj: [String: Any] = [
                "id": "chatcmpl-inf-mock",
                "object": "chat.completion",
                "created": nowSec,
                "model": model,
                "choices": [[
                    "index": 0,
                    "message": ["role": "assistant", "content": text],
                    "finish_reason": "stop",
                ]],
                "usage": ["prompt_tokens": 8, "completion_tokens": 12, "total_tokens": 20],
            ]
            let body = (try? JSONSerialization.data(withJSONObject: respObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            sendHTTP(clientFD, status: "200 OK", contentType: "application/json", body: body)
        }
    }

    private func sendChatToolCallResponse(
        _ clientFD: Int32,
        toolName: String,
        arguments: String,
        stream: Bool,
        model: String,
        nowSec: Int
    ) {
        if stream {
            let callChunk: [String: Any] = [
                "id": "chatcmpl-inf-mock",
                "object": "chat.completion.chunk",
                "created": nowSec,
                "model": model,
                "choices": [[
                    "index": 0,
                    "delta": [
                        "role": "assistant",
                        "tool_calls": [[
                            "index": 0,
                            "id": "check_call",
                            "type": "function",
                            "function": ["name": toolName, "arguments": arguments],
                        ]],
                    ],
                    "finish_reason": NSNull(),
                ]],
            ]
            let endChunk: [String: Any] = [
                "id": "chatcmpl-inf-mock",
                "object": "chat.completion.chunk",
                "created": nowSec,
                "model": model,
                "choices": [["index": 0, "delta": [String: Any](), "finish_reason": "tool_calls"]],
            ]
            let s1 = (try? JSONSerialization.data(withJSONObject: callChunk)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let sEnd = (try? JSONSerialization.data(withJSONObject: endChunk)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            let sse = "data: \(s1)\n\ndata: \(sEnd)\n\ndata: [DONE]\n\n"
            sendHTTP(clientFD, status: "200 OK", contentType: "text/event-stream", body: sse)
        } else {
            let respObj: [String: Any] = [
                "id": "chatcmpl-inf-mock",
                "object": "chat.completion",
                "created": nowSec,
                "model": model,
                "choices": [[
                    "index": 0,
                    "message": [
                        "role": "assistant",
                        "content": NSNull(),
                        "tool_calls": [[
                            "id": "check_call",
                            "type": "function",
                            "function": ["name": toolName, "arguments": arguments],
                        ]],
                    ],
                    "finish_reason": "tool_calls",
                ]],
                "usage": ["prompt_tokens": 8, "completion_tokens": 12, "total_tokens": 20],
            ]
            let body = (try? JSONSerialization.data(withJSONObject: respObj)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
            sendHTTP(clientFD, status: "200 OK", contentType: "application/json", body: body)
        }
    }

    private func sendHTTP(_ fd: Int32, status: String, contentType: String, body: String) {
        let bodyBytes = Array(body.utf8)
        let header = "HTTP/1.1 \(status)\r\nContent-Type: \(contentType)\r\nContent-Length: \(bodyBytes.count)\r\nConnection: close\r\n\r\n"
        var all = Array(header.utf8)
        all.append(contentsOf: bodyBytes)
        all.withUnsafeBytes { raw in
            var sent = 0
            while sent < all.count {
                let n = Darwin.send(fd, raw.baseAddress!.advanced(by: sent), all.count - sent, 0)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}

@MainActor
public func connectMockProviderViaLocalDoor(
    controller: LocalDoorController,
    mock: LoopbackMockProviderServer,
    modelId: String = "inf-mock-1"
) async throws {
    let baseUrl = "http://127.0.0.1:\(mock.port)/v1"
    let connectInput: [String: Any] = [
        "label": "Mock Provider",
        "baseUrl": baseUrl,
        "protocol": "openai-completions",
        "key": "mock-key",
        "noKey": false,
        "headers": [[String: Any]](),
        "approvedDestination": baseUrl,
        "unencryptedLocalApproved": true,
        "allowStorageDefault": false,
        "storageApproved": false,
        "models": [
            [
                "id": modelId,
                "context": 128_000,
                "output": 4_096,
            ] as [String: Any]
        ],
    ]
    let connectResult = try await controller.session.request(.accountsCustomConnect, args: [connectInput])
    let draftId = try #require(
        connectResult["view"]["draftId"].text,
        "accountsCustomConnect missing draftId (failure: \(connectResult["failure"]))"
    )
    let checkView = try await controller.session.request(.accountsCustomCheck, args: [draftId, modelId])
    let checked = checkView["models"].list.first { $0["id"].text == modelId }
    try #require(
        checked?["checked"].flag == true,
        "accountsCustomCheck failed for \(modelId): \(String(describing: checked?["failure"].text))"
    )
    let savedView = try await controller.session.request(.accountsCustomSave, args: [draftId, false])
    let accountId = try #require(savedView["accountId"].text, "accountsCustomSave missing accountId")

    let accounts = try await controller.session.request(.accountsList)
    let account = try #require(
        accounts.list.first { $0["id"].text == accountId },
        "accountsList missing custom account \(accountId)"
    )
    let providerId = try #require(account["providerId"].text, "Saved account missing providerId")
    _ = try await controller.session.request(
        .settingsFirstmateModelSet,
        args: [["provider": providerId, "id": modelId]]
    )
}

// MARK: - AppKit / Accessibility Hierarchy Helpers

@MainActor
public enum MacE2EAccessibility {
    public static func mountView<V: View>(
        _ view: V,
        width: CGFloat = 1_200,
        height: CGFloat = 800
    ) -> (window: NSWindow, hosting: NSHostingView<AnyView>) {
        MacTestApp.ensureReady()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: width, height: height),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: AnyView(view))
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)
        window.contentView = hosting
        window.displayIfNeeded()
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        NSApp.updateWindows()
        CATransaction.flush()
        return (window, hosting)
    }

    public static func closeWindow(_ window: NSWindow, hosting: NSHostingView<AnyView>) {
        hosting.rootView = AnyView(EmptyView())
        hosting.layoutSubtreeIfNeeded()
        window.orderOut(nil)
        window.close()
    }

    public static func waitUntil(
        timeout: Duration = .seconds(5),
        pump hosting: NSHostingView<AnyView>? = nil,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while !condition(), ContinuousClock.now < deadline {
            hosting?.layoutSubtreeIfNeeded()
            NSApp.updateWindows()
            CATransaction.flush()
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(25))
        }
        hosting?.layoutSubtreeIfNeeded()
        return condition()
    }

    public static func findElement(identifier: String, in root: AnyObject) -> AnyObject? {
        var queue: [AnyObject] = [root]
        var visited: Set<ObjectIdentifier> = []
        while !queue.isEmpty {
            let current = queue.removeFirst()
            let oid = ObjectIdentifier(current)
            if visited.contains(oid) { continue }
            visited.insert(oid)

            if let proto = current as? any NSAccessibilityProtocol,
               proto.accessibilityIdentifier() == identifier {
                return current
            }
            if let children = (current as? any NSAccessibilityProtocol)?.accessibilityChildren() {
                for child in children {
                    queue.append(child as AnyObject)
                }
            }
            if let view = current as? NSView {
                for sub in view.subviews {
                    queue.append(sub)
                }
            }
        }
        return nil
    }

    @discardableResult
    public static func pressElement(_ element: AnyObject) -> Bool {
        if let button = element as? NSButton {
            button.performClick(nil)
            return true
        }
        if let ax = element as? NSAccessibilityElement {
            return ax.accessibilityPerformPress()
        }
        if let proto = element as? any NSAccessibilityProtocol {
            return proto.accessibilityPerformPress()
        }
        return false
    }

    public static func findTextView(in root: NSView) -> InfinitaryNSTextView? {
        if let tv = root as? InfinitaryNSTextView {
            return tv
        }
        for sub in root.subviews {
            if let found = findTextView(in: sub) {
                return found
            }
        }
        return nil
    }

    public static func findWKWebView(in root: NSView) -> WKWebView? {
        if let wv = root as? WKWebView {
            return wv
        }
        for sub in root.subviews {
            if let found = findWKWebView(in: sub) {
                return wvOrNil(found)
            }
        }
        return nil
    }

    private static func wvOrNil(_ view: WKWebView) -> WKWebView? { view }

    public static func findTextField(placeholder: String, in root: NSView) -> NSTextField? {
        if let field = root as? NSTextField, field.placeholderString == placeholder {
            return field
        }
        for sub in root.subviews {
            if let found = findTextField(placeholder: placeholder, in: sub) {
                return found
            }
        }
        return nil
    }

    public static func countKeyViewProxies(in root: NSView) -> Int {
        var count = String(describing: type(of: root)).contains("KeyViewProxy") ? 1 : 0
        for sub in root.subviews {
            count += countKeyViewProxies(in: sub)
        }
        return count
    }

    public static func chromiumPids(forProfile profileDir: URL) -> [pid_t] {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/ps")
        proc.arguments = ["-ax", "-o", "pid=,command="]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        try? pipe.fileHandleForReading.close()
        guard let output = String(data: data, encoding: .utf8) else { return [] }
        let needle = "--user-data-dir=\(profileDir.path)"
        var pids: [pid_t] = []
        for line in output.split(whereSeparator: \.isNewline) {
            guard line.contains(needle) else { continue }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let firstToken = trimmed.split(whereSeparator: \.isWhitespace).first,
               let parsed = pid_t(firstToken),
               parsed > 0 {
                pids.append(parsed)
            }
        }
        return pids
    }
}
