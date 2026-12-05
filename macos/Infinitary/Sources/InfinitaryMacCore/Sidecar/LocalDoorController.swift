import AppKit
import Foundation
import InfinitaryKit
import InfinitaryUI

public struct DictationSettingsState: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let key: String?

    public init(enabled: Bool, key: String? = nil) {
        self.enabled = enabled
        self.key = key
    }
}

/// Validates URLs before opening externally (`https:` or loopback `http:`).
public enum ExternalURLValidator {
    public static func isAllowed(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        if scheme == "https" { return true }
        if scheme == "http" {
            let host = url.host?.lowercased() ?? ""
            return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
        }
        return false
    }
}

/// Owns `ReadOnlySession(localDoorDirectory:)`, bridges sidecar readiness -> `session.start()`,
/// handles `onReached` handshakes, and routes Local Door pushes (`own-window:ask`, `presence:dock`, `open-page`, `settings:dictation`).
@MainActor @Observable
public final class LocalDoorController {
    public let session: ReadOnlySession
    public private(set) var isWindowKey = true
    public private(set) var dictationSettings = DictationSettingsState(enabled: true, key: "AltRight")

    public var onWindowFrontRequested: (@MainActor () -> Void)?
    public var onReachedRefresh: (@MainActor () async -> Void)?
    public var onDictationSettingsChanged: (@MainActor (DictationSettingsState) -> Void)?
    public var onStartAtLoginChanged: (@MainActor (Bool?) -> Bool)?
    public var onChooseFiles: (@MainActor (Bool) async -> [String])?
    public var onOpenExternalURL: (@MainActor (URL) -> Bool)?
    public var onLiveEvent: (@MainActor (String, PhoneJSON) -> Void)?
    public var onEmoteObserved: (@MainActor (String) -> Void)?
    public var onSceneSignalObserved: (@MainActor (PhoneSceneSignal) -> Void)?

    private var pushObservers: [UUID: @MainActor (String, PhoneJSON, Bool) -> Void] = [:]
    private var liveObservers: [UUID: @MainActor (String, PhoneJSON) -> Void] = [:]
    private var lastAskResult: Any?

    public init(localDoorDirectory: URL) {
        self.session = ReadOnlySession(localDoorDirectory: localDoorDirectory)
        configureCallbacks()
    }

    public convenience init(userDataDirectory: URL) {
        self.init(localDoorDirectory: LocalDoorConfig.doorDirectory(in: userDataDirectory))
    }

    public init(session: ReadOnlySession) {
        self.session = session
        configureCallbacks()
    }

    @discardableResult
    public func addPushObserver(_ observer: @escaping @MainActor (String, PhoneJSON, Bool) -> Void) -> UUID {
        let id = UUID()
        pushObservers[id] = observer
        return id
    }

    public func removePushObserver(_ id: UUID) {
        pushObservers.removeValue(forKey: id)
    }

    @discardableResult
    public func addLiveObserver(_ observer: @escaping @MainActor (String, PhoneJSON) -> Void) -> UUID {
        let id = UUID()
        liveObservers[id] = observer
        return id
    }

    public func removeLiveObserver(_ id: UUID) {
        liveObservers.removeValue(forKey: id)
    }

    private func configureCallbacks() {
        session.onReached = { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                await self.handleReached()
            }
        }

        session.onSignInPage = { [weak self] page in
            self?.openValidatedURL(page.url)
        }

        session.onEmote = { [weak self] emote in
            CharacterCues.reacted(emote)
            self?.onEmoteObserved?(emote)
        }

        session.onSceneSignal = { [weak self] signal in
            CharacterCues.signal(signal)
            self?.onSceneSignalObserved?(signal)
        }

        session.onLive = { [weak self] channel, payload in
            guard let self else { return }
            self.handleLive(channel: channel, payload: payload)
        }

        session.onPush = { [weak self] channel, payload, replayed in
            guard let self else { return }
            self.handlePush(channel: channel, payload: payload, replayed: replayed)
        }
    }

    public func startSession() {
        session.start()
    }

    public func stopSession() {
        session.stop()
    }

    public func restartSidecar(
        supervisor: SidecarSupervisor,
        config: AppLaunchConfig,
        extraEnvironment: [String: String] = [:]
    ) async throws {
        let mergedExtra = supervisor.lastExtraEnvironment.merging(extraEnvironment) { _, new in new }
        stopSession()
        await supervisor.stop()
        try await supervisor.start(config: config, extraEnvironment: mergedExtra) { [weak self] _ in
            self?.startSession()
        }
    }

    private func handleLive(channel: String, payload: PhoneJSON) {
        onLiveEvent?(channel, payload)
        for observer in liveObservers.values {
            observer(channel, payload)
        }
    }

    public func setWindowFocused(_ focused: Bool) {
        isWindowKey = focused
        guard session.contact == "in-reach" else { return }
        Task { @MainActor in
            if focused {
                _ = try? await session.homeRequest(.ownWindowFocused)
            }
            _ = try? await session.request(.windowFront, args: [focused])
        }
    }

    private func handleReached() async {
        _ = try? await session.homeRequest(.ownWindowHere)
        _ = try? await session.request(.windowFront, args: [isWindowKey])
        _ = try? await session.request(.windowSomeoneHere, args: [true])
        if let dictation = try? await session.homeRequest(.settingsDictationGet, as: DictationSettingsState.self) {
            dictationSettings = dictation
            onDictationSettingsChanged?(dictation)
        }
        await onReachedRefresh?()
    }

    func processPush(channel: String, payload: PhoneJSON, replayed: Bool) {
        handlePush(channel: channel, payload: payload, replayed: replayed)
    }

    private func handlePush(channel: String, payload: PhoneJSON, replayed: Bool) {
        switch channel {
        case LocalDoorPush.ownWindowAsk.rawValue:
            guard !replayed else { return }
            if let id = payload["id"].text {
                let ask = payload["ask"]
                Task { @MainActor in
                    await self.answerWindowAsk(id: id, ask: ask)
                }
            }
        case LocalDoorPush.presenceDock.rawValue:
            let showInDock = payload["showInDock"].flag
            NSApp?.setActivationPolicy(showInDock ? .regular : .accessory)
        case LocalDoorPush.appOpenPage.rawValue:
            guard !replayed else { return }
            if let raw = payload["url"].text, let url = URL(string: raw) {
                openValidatedURL(url)
            }
        case LocalDoorPush.settingsDictation.rawValue:
            let enabled = payload["enabled"] == .bool(true)
            let key = payload["key"].text
            let next = DictationSettingsState(enabled: enabled, key: key)
            dictationSettings = next
            onDictationSettingsChanged?(next)
        default:
            break
        }
        for observer in pushObservers.values {
            observer(channel, payload, replayed)
        }
    }

    nonisolated public static func buildUpdateStatusAnswer(
        currentVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    ) -> [String: Any] {
        [
            "kind": "update",
            "status": [
                "currentVersion": currentVersion,
                "channel": "stable",
                "latestVersion": NSNull(),
                "updateAvailable": false,
                "releaseUrl": NSNull(),
                "upgradeCommand": "",
                "phase": "idle",
            ] as [String: Any],
        ]
    }

    private func answerWindowAsk(id: String, ask: PhoneJSON) async {
        let kind = ask["kind"].text ?? ""
        let answer: [String: Any]
        switch kind {
        case "start-at-login":
            let setBool: Bool? = if case .bool(let v) = ask["set"] { v } else { nil }
            let enabled = onStartAtLoginChanged?(setBool) ?? false
            answer = ["kind": "start-at-login", "enabled": enabled]
        case "choose-files":
            let multiple = ask["multiple"].flag
            let paths = await (onChooseFiles?(multiple) ?? defaultChooseFiles(multiple: multiple))
            answer = ["kind": "choose-files", "paths": paths]
        case "update":
            answer = Self.buildUpdateStatusAnswer()
        default:
            answer = ["kind": "failed", "message": "Unsupported window ask: \(kind)"]
        }
        _ = try? await session.homeRequest(.ownWindowAnswer, args: [id, answer])
    }

    private func defaultChooseFiles(multiple: Bool) -> [String] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = multiple
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return [] }
        return panel.urls.map(\.path)
    }

    @discardableResult
    public func openValidatedURL(_ url: URL) -> Bool {
        guard ExternalURLValidator.isAllowed(url) else { return false }
        if let onOpenExternalURL {
            return onOpenExternalURL(url)
        }
        return NSWorkspace.shared.open(url)
    }

    public func bringWindowToFront() {
        if let onWindowFrontRequested {
            onWindowFrontRequested()
        } else {
            NSApp?.activate(ignoringOtherApps: true)
            NSApp?.keyWindow?.makeKeyAndOrderFront(nil)
        }
    }
}
