import AppKit
import Foundation
import InfinitaryKit

/// Abstraction over Local Door RPC calls used by `FirstRunGateStore` so unit tests run cleanly without a socket.
@MainActor
public protocol FirstRunGateTransport: AnyObject {
    func fetchFirstRun() async throws -> FirstRunView
    func fetchProviders() async throws -> [ProviderView]
    func fetchAccounts() async throws -> [AccountView]
    func addAccount(providerId: String, authType: String, enterpriseHost: String?) async throws
    func replyAuthPrompt(promptId: String, value: String?) async throws
    func cancelAuth() async throws
    func refreshQuota() async throws
    func recheckCustomAccount(_ accountId: String) async throws -> CustomApiCheckView
    func startNearbyDiscovery(_ active: Bool) async throws -> NearbyMacsView
    func setupHomeAt(address: String, options: [String: Any]) async throws -> HomeAtAnswer
    func cancelHomeAt(address: String) async throws
    func linkAt(address: String, options: [String: Any]) async throws -> LinkAtAnswer
    func bringWindowToFront()
    func openExternal(_ url: URL) -> Bool
}

@MainActor
public final class LocalDoorFirstRunTransport: FirstRunGateTransport {
    private let controller: LocalDoorController

    public init(controller: LocalDoorController) {
        self.controller = controller
    }

    public func fetchFirstRun() async throws -> FirstRunView {
        try await controller.session.request(.appFirstRun, as: FirstRunView.self)
    }

    public func fetchProviders() async throws -> [ProviderView] {
        try await controller.session.request(.authProviders, as: [ProviderView].self)
    }

    public func fetchAccounts() async throws -> [AccountView] {
        try await controller.session.request(.accountsList, as: [AccountView].self)
    }

    public func addAccount(providerId: String, authType: String, enterpriseHost: String?) async throws {
        let hostDict: [String: Any]? = enterpriseHost.map { ["enterpriseHost": $0] }
        let args = LocalDoorConfig.invokeArgs([providerId, authType, hostDict])
        _ = try await controller.session.request(.accountsAdd, args: args, waits: false)
    }

    nonisolated public static func authPromptReplyArgs(promptId: String, value: String?) -> [Any] {
        [promptId, value ?? NSNull()]
    }

    public func replyAuthPrompt(promptId: String, value: String?) async throws {
        let args = Self.authPromptReplyArgs(promptId: promptId, value: value)
        _ = try await controller.session.request(.authPromptReply, args: args)
    }

    public func cancelAuth() async throws {
        _ = try await controller.session.request(.authCancel)
    }

    public func refreshQuota() async throws {
        _ = try await controller.session.request(.quotaRefresh)
    }

    public func recheckCustomAccount(_ accountId: String) async throws -> CustomApiCheckView {
        try await controller.session.request(.accountsCustomRecheck, args: [accountId], as: CustomApiCheckView.self)
    }

    public func startNearbyDiscovery(_ active: Bool) async throws -> NearbyMacsView {
        try await controller.session.request(.devicesNearby, args: [active], as: NearbyMacsView.self)
    }

    public func setupHomeAt(address: String, options: [String: Any]) async throws -> HomeAtAnswer {
        let args = options.isEmpty ? [address] : [address, options]
        return try await controller.session.homeRequest(.devicesHomeAt, args: args, as: HomeAtAnswer.self)
    }

    public func cancelHomeAt(address: String) async throws {
        _ = try await controller.session.homeRequest(.devicesHomeAtCancel, args: [address])
    }

    public func linkAt(address: String, options: [String: Any]) async throws -> LinkAtAnswer {
        let args = options.isEmpty ? [address] : [address, options]
        return try await controller.session.homeRequest(.devicesLinkAt, args: args, as: LinkAtAnswer.self)
    }

    public func bringWindowToFront() {
        controller.bringWindowToFront()
    }

    public func openExternal(_ url: URL) -> Bool {
        controller.openValidatedURL(url)
    }
}

/// Manages `FirstRunGate` state, 700ms dissolve lifecycle, provider auth, FreshCheck, and SSH setup routes.
@MainActor @Observable
public final class FirstRunGateStore {
    public private(set) var firstRun = FirstRunView(gateOpen: false)
    public private(set) var shown = false
    public private(set) var dissolving = false

    public var picked: GateChoice?
    public var byCommands = false
    public var homeAddress: String?
    public var joinPasteMode = false
    public var joinAddress: String?

    public private(set) var providers: [ProviderView] = []
    public private(set) var accounts: [AccountView] = []
    public private(set) var busyProviderId: String?
    public var methodChoiceProvider: ProviderView?
    public private(set) var prompt: AuthPromptView?
    public var promptValue = ""
    public private(set) var notice: AuthNotice?
    public private(set) var error: String?

    public private(set) var checkingFresh = false
    public private(set) var freshCheckError: String?

    public private(set) var nearbyMacsView = NearbyMacsView(state: .off, user: nil, macs: [])
    public var nearbyMacs: [NearbyMacEntry] { nearbyMacsView.macs }
    public var nearbyUser: String? { nearbyMacsView.user }
    public var nearbyState: NearbyMacsState { nearbyMacsView.state }
    public private(set) var homeAtAnswer: HomeAtAnswer?
    public private(set) var homeAtBusy = false
    public private(set) var linkAtAnswer: LinkAtAnswer?
    public private(set) var linkAtBusy = false

    private let transport: (any FirstRunGateTransport)?
    private var dissolveTask: Task<Void, Never>?
    private var cancelledSignIn = false

    public static let dissolveDuration: Duration = .milliseconds(700)

    public init(transport: (any FirstRunGateTransport)? = nil) {
        self.transport = transport
    }

    public var isOpen: Bool { firstRun.gateOpen }

    public var effectiveChoice: GateChoice? {
        if firstRun.freshCheck != nil { return nil }
        return picked
    }

    public var isConnecting: Bool {
        methodChoiceProvider != nil || busyProviderId != nil || prompt != nil || notice != nil
    }

    public func applyFirstRun(_ next: FirstRunView, reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) {
        let wasOpen = firstRun.gateOpen
        firstRun = next
        if next.freshCheck == nil {
            freshCheckError = nil
        }

        if next.gateOpen {
            dissolveTask?.cancel()
            dissolveTask = nil
            dissolving = false
            shown = true
        } else if wasOpen || shown {
            dissolving = true
            dissolveTask?.cancel()
            if reduceMotion {
                finishDissolve()
            } else {
                dissolveTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: Self.dissolveDuration)
                    guard !Task.isCancelled else { return }
                    self?.finishDissolve()
                }
            }
        }
    }

    private func finishDissolve() {
        dissolving = false
        shown = false
        picked = nil
        byCommands = false
        homeAddress = nil
        joinPasteMode = false
        joinAddress = nil
    }

    public func refresh(reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion) async {
        guard let transport else { return }
        if let fetched = try? await transport.fetchFirstRun() {
            applyFirstRun(fetched, reduceMotion: reduceMotion)
        }
        if let loadedProviders = try? await transport.fetchProviders() {
            providers = loadedProviders
        }
        if let loadedAccounts = try? await transport.fetchAccounts() {
            accounts = loadedAccounts
        }
    }

    public func pick(_ choice: GateChoice?) {
        joinPasteMode = false
        joinAddress = nil
        byCommands = false
        homeAddress = nil
        homeAtAnswer = nil
        linkAtAnswer = nil
        error = nil
        picked = choice
    }

    public func connect(provider: ProviderView) {
        if provider.asksMethodFirst {
            methodChoiceProvider = provider
            error = nil
            return
        }
        let type = provider.authTypes.first ?? "api_key"
        startSignIn(provider: provider, authType: type)
    }

    public func startSignIn(provider: ProviderView, authType: String, enterpriseHost: String? = nil) {
        methodChoiceProvider = nil
        busyProviderId = provider.id
        error = nil
        notice = nil
        cancelledSignIn = false
        guard let transport else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await transport.addAccount(providerId: provider.id, authType: authType, enterpriseHost: enterpriseHost)
                transport.bringWindowToFront()
            } catch {
                if !self.cancelledSignIn {
                    self.error = error.localizedDescription
                }
            }
            self.busyProviderId = nil
            self.prompt = nil
            self.notice = nil
            await self.refresh()
            try? await transport.refreshQuota()
        }
    }

    public func handlePush(channel: String, payload: PhoneJSON) {
        switch channel {
        case LocalDoorPush.authPrompt.rawValue:
            if let decoded = decode(AuthPromptView.self, from: payload) {
                prompt = decoded
                promptValue = decoded.kind == "text" ? (decoded.value ?? "") : ""
            }
        case LocalDoorPush.authNotice.rawValue:
            if let decoded = decode(AuthNotice.self, from: payload) {
                notice = decoded
            }
        case LocalDoorPush.devicesNearby.rawValue:
            if let decoded = decode(NearbyMacsView.self, from: payload) {
                nearbyMacsView = decoded
            }
        case LocalDoorPush.devicesSignIns.rawValue, LocalDoorPush.modelsChanged.rawValue:
            Task { @MainActor in await self.refresh() }
        case LocalDoorPush.event.rawValue:
            let eventType = payload["type"].text ?? ""
            if eventType == "personalized" || eventType == "firstmate_state" {
                Task { @MainActor in await self.refresh() }
            }
        default:
            break
        }
    }

    public func answerPrompt(_ value: String?) async {
        guard let current = prompt else { return }
        if value == nil { cancelledSignIn = true }
        prompt = nil
        try? await transport?.replyAuthPrompt(promptId: current.promptId, value: value)
    }

    public func cancelSignIn() async {
        cancelledSignIn = true
        try? await transport?.cancelAuth()
        busyProviderId = nil
        prompt = nil
        notice = nil
        methodChoiceProvider = nil
    }

    @discardableResult
    public func openAuthURL(_ raw: String) -> Bool {
        guard let url = URL(string: raw) else { return false }
        return transport?.openExternal(url) ?? false
    }

    public func recheckFresh(_ check: FreshCheck) async {
        guard let transport else { return }
        checkingFresh = true
        freshCheckError = nil
        defer { checkingFresh = false }
        do {
            let result = try await transport.recheckCustomAccount(check.accountId)
            if let failed = result.models.first(where: { $0.failure != nil }), let failure = failed.failure {
                freshCheckError = "\(failed.id): \(failure)"
            }
        } catch {
            freshCheckError = error.localizedDescription
        }
        await refresh()
    }

    public func setupHomeAt(
        address: String,
        confirm: String? = nil,
        password: String? = nil,
        account: Bool = false
    ) async {
        guard let transport else { return }
        homeAtBusy = true
        error = nil
        defer { homeAtBusy = false }
        var opts: [String: Any] = [:]
        if let confirm { opts["confirm"] = confirm }
        if let password { opts["password"] = password }
        if account { opts["account"] = true }
        do {
            let answer = try await transport.setupHomeAt(address: address, options: opts)
            homeAtAnswer = answer
            if let addr = answer.addressValue {
                homeAddress = addr
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    public func cancelHomeAt(address: String) async {
        try? await transport?.cancelHomeAt(address: address)
        homeAtBusy = false
        homeAtAnswer = nil
    }

    public func linkAt(
        address: String,
        confirm: String? = nil,
        password: String? = nil
    ) async {
        guard let transport else { return }
        linkAtBusy = true
        error = nil
        joinAddress = address
        defer { linkAtBusy = false }
        var opts: [String: Any] = [:]
        if let confirm { opts["confirm"] = confirm }
        if let password { opts["password"] = password }
        do {
            let answer = try await transport.linkAt(address: address, options: opts)
            linkAtAnswer = answer
        } catch {
            self.error = error.localizedDescription
        }
    }

    public func clearLinkAt() {
        linkAtAnswer = nil
    }

    public func refreshNearby(_ active: Bool) async {
        guard let transport else { return }
        if let result = try? await transport.startNearbyDiscovery(active) {
            nearbyMacsView = result
        }
    }

    private func decode<T: Decodable>(_ type: T.Type, from json: PhoneJSON) -> T? {
        guard let data = try? JSONEncoder().encode(json) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
