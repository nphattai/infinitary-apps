import Foundation

public enum GateChoice: String, CaseIterable, Sendable, Identifiable {
    case here
    case another
    case running

    public var id: String { rawValue }
}

public struct FreshCheck: Codable, Equatable, Sendable {
    public let accountId: String
    public let label: String
    public let models: [String]

    public init(accountId: String, label: String, models: [String]) {
        self.accountId = accountId
        self.label = label
        self.models = models
    }
}

public struct FirstRunView: Codable, Equatable, Sendable {
    public let welcomedAt: Double?
    public let firstTurnAt: Double?
    public let gateOpen: Bool
    public let freshCheck: FreshCheck?
    public let untouched: Bool?

    public init(
        welcomedAt: Double? = nil,
        firstTurnAt: Double? = nil,
        gateOpen: Bool = true,
        freshCheck: FreshCheck? = nil,
        untouched: Bool? = nil
    ) {
        self.welcomedAt = welcomedAt
        self.firstTurnAt = firstTurnAt
        self.gateOpen = gateOpen
        self.freshCheck = freshCheck
        self.untouched = untouched
    }

    public var isFirstRunHint: Bool {
        welcomedAt != nil && firstTurnAt == nil
    }
}

public struct ProviderUnavailableInfo: Codable, Equatable, Sendable {
    public let note: String
    public let detail: String

    public init(note: String, detail: String) {
        self.note = note
        self.detail = detail
    }
}

public struct ProviderView: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let tier: String
    public let authTypes: [String]
    public let unavailable: ProviderUnavailableInfo?
    public let connected: Bool
    public let activeAuthType: String?
    public let billedPerToken: Bool

    public init(
        id: String,
        name: String,
        tier: String,
        authTypes: [String],
        unavailable: ProviderUnavailableInfo? = nil,
        connected: Bool = false,
        activeAuthType: String? = nil,
        billedPerToken: Bool = false
    ) {
        self.id = id
        self.name = name
        self.tier = tier
        self.authTypes = authTypes
        self.unavailable = unavailable
        self.connected = connected
        self.activeAuthType = activeAuthType
        self.billedPerToken = billedPerToken
    }

    public var asksMethodFirst: Bool {
        authTypes.contains("oauth") && authTypes.contains("api_key")
    }
}

public struct AccountView: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let providerId: String
    public let kind: String
    public let label: String
    public let enabled: Bool
    public let connected: Bool
    public let needsReauth: Bool?
    public let pinned: Bool

    public init(
        id: String,
        providerId: String,
        kind: String = "subscription_oauth",
        label: String,
        enabled: Bool = true,
        connected: Bool = true,
        needsReauth: Bool? = nil,
        pinned: Bool = false
    ) {
        self.id = id
        self.providerId = providerId
        self.kind = kind
        self.label = label
        self.enabled = enabled
        self.connected = connected
        self.needsReauth = needsReauth
        self.pinned = pinned
    }
}

public struct AuthPromptOption: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let description: String?

    public init(id: String, label: String, description: String? = nil) {
        self.id = id
        self.label = label
        self.description = description
    }
}

public struct AuthPromptView: Codable, Equatable, Sendable, Identifiable {
    public let promptId: String
    public let providerId: String
    public let accountId: String?
    public let kind: String
    public let message: String
    public let placeholder: String?
    public let value: String?
    public let options: [AuthPromptOption]?

    public var id: String { promptId }

    public init(
        promptId: String,
        providerId: String,
        accountId: String? = nil,
        kind: String,
        message: String,
        placeholder: String? = nil,
        value: String? = nil,
        options: [AuthPromptOption]? = nil
    ) {
        self.promptId = promptId
        self.providerId = providerId
        self.accountId = accountId
        self.kind = kind
        self.message = message
        self.placeholder = placeholder
        self.value = value
        self.options = options
    }
}

public struct AuthNotice: Codable, Equatable, Sendable {
    public let providerId: String
    public let accountId: String?
    public let kind: String
    public let message: String
    public let url: String?
    public let userCode: String?
    public let expiresAt: Double?

    public init(
        providerId: String,
        accountId: String? = nil,
        kind: String,
        message: String,
        url: String? = nil,
        userCode: String? = nil,
        expiresAt: Double? = nil
    ) {
        self.providerId = providerId
        self.accountId = accountId
        self.kind = kind
        self.message = message
        self.url = url
        self.userCode = userCode
        self.expiresAt = expiresAt
    }
}

public struct CustomApiModelCheck: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let failure: String?
    public let state: String?
    public let reason: String?

    public init(id: String, failure: String? = nil, state: String? = nil, reason: String? = nil) {
        self.id = id
        self.failure = failure
        self.state = state
        self.reason = reason
    }
}

public struct CustomApiCheckView: Codable, Equatable, Sendable {
    public let accountId: String?
    public let draftId: String?
    public let label: String
    public let models: [CustomApiModelCheck]

    public init(
        accountId: String? = nil,
        draftId: String? = nil,
        label: String,
        models: [CustomApiModelCheck]
    ) {
        self.accountId = accountId
        self.draftId = draftId
        self.label = label
        self.models = models
    }
}

public struct NearbyMacEntry: Codable, Equatable, Sendable, Identifiable {
    public let name: String
    public let at: String
    public var id: String { at }

    public init(name: String, at: String) {
        self.name = name
        self.at = at
    }

    public func address(forUser user: String?) -> String {
        if let user, !user.isEmpty {
            return "\(user)@\(at)"
        }
        return at
    }
}

public enum NearbyMacsState: String, Codable, Equatable, Sendable {
    case off
    case looking
    case notAllowed = "not-allowed"
    case failed
}

public struct NearbyMacsView: Codable, Equatable, Sendable {
    public let state: NearbyMacsState
    public let user: String?
    public let macs: [NearbyMacEntry]

    public init(state: NearbyMacsState, user: String? = nil, macs: [NearbyMacEntry] = []) {
        self.state = state
        self.user = user
        self.macs = macs
    }
}

public struct HomeAtReach: Codable, Equatable, Sendable {
    public let step: String
    public let port: Int?
    public let answered: Bool?

    public init(step: String, port: Int? = nil, answered: Bool? = nil) {
        self.step = step
        self.port = port
        self.answered = answered
    }
}

public enum HomeAtAnswer: Codable, Equatable, Sendable {
    case confirm(address: String, line: String)
    case password(address: String, user: String?, wrong: Bool)
    case account(address: String, name: String)
    case runs(address: String, name: String)
    case refused(reason: String, step: String, name: String?, missing: [String]?, changed: Bool, reach: HomeAtReach?)
    case started(address: String, name: String, user: String?, lingerOff: Bool, waitsForLogin: Bool, isPrivate: Bool)

    public var addressValue: String? {
        switch self {
        case .confirm(let address, _),
             .password(let address, _, _),
             .account(let address, _),
             .runs(let address, _),
             .started(let address, _, _, _, _, _):
            address
        case .refused:
            nil
        }
    }

    private enum CodingKeys: String, CodingKey {
        case asks, address, line, user, wrong, name, refused, step, missing, changed, reach, started, lingerOff, waitsForLogin
        case isPrivate = "private"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let asks = try c.decodeIfPresent(String.self, forKey: .asks) {
            let address = try c.decode(String.self, forKey: .address)
            switch asks {
            case "confirm":
                let line = try c.decode(String.self, forKey: .line)
                self = .confirm(address: address, line: line)
            case "password":
                let user = try c.decodeIfPresent(String.self, forKey: .user)
                let wrong = try c.decodeIfPresent(Bool.self, forKey: .wrong) ?? false
                self = .password(address: address, user: user, wrong: wrong)
            case "account":
                let name = try c.decode(String.self, forKey: .name)
                self = .account(address: address, name: name)
            case "runs":
                let name = try c.decode(String.self, forKey: .name)
                self = .runs(address: address, name: name)
            default:
                throw DecodingError.dataCorruptedError(forKey: .asks, in: c, debugDescription: "Unknown asks value: \(asks)")
            }
            return
        }
        if let refused = try c.decodeIfPresent(String.self, forKey: .refused) {
            let step = try c.decode(String.self, forKey: .step)
            let name = try c.decodeIfPresent(String.self, forKey: .name)
            let missing = try c.decodeIfPresent([String].self, forKey: .missing)
            let changed = try c.decodeIfPresent(Bool.self, forKey: .changed) ?? false
            let reach = try c.decodeIfPresent(HomeAtReach.self, forKey: .reach)
            self = .refused(reason: refused, step: step, name: name, missing: missing, changed: changed, reach: reach)
            return
        }
        if try c.decodeIfPresent(Bool.self, forKey: .started) == true {
            let address = try c.decode(String.self, forKey: .address)
            let name = try c.decode(String.self, forKey: .name)
            let user = try c.decodeIfPresent(String.self, forKey: .user)
            let lingerOff = try c.decodeIfPresent(Bool.self, forKey: .lingerOff) ?? false
            let waitsForLogin = try c.decodeIfPresent(Bool.self, forKey: .waitsForLogin) ?? false
            let isPrivate = try c.decodeIfPresent(Bool.self, forKey: .isPrivate) ?? false
            self = .started(
                address: address,
                name: name,
                user: user,
                lingerOff: lingerOff,
                waitsForLogin: waitsForLogin,
                isPrivate: isPrivate
            )
            return
        }
        throw DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unrecognized HomeAtAnswer shape")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .confirm(let address, let line):
            try c.encode("confirm", forKey: .asks)
            try c.encode(address, forKey: .address)
            try c.encode(line, forKey: .line)
        case .password(let address, let user, let wrong):
            try c.encode("password", forKey: .asks)
            try c.encode(address, forKey: .address)
            try c.encodeIfPresent(user, forKey: .user)
            if wrong { try c.encode(true, forKey: .wrong) }
        case .account(let address, let name):
            try c.encode("account", forKey: .asks)
            try c.encode(address, forKey: .address)
            try c.encode(name, forKey: .name)
        case .runs(let address, let name):
            try c.encode("runs", forKey: .asks)
            try c.encode(address, forKey: .address)
            try c.encode(name, forKey: .name)
        case .refused(let reason, let step, let name, let missing, let changed, let reach):
            try c.encode(reason, forKey: .refused)
            try c.encode(step, forKey: .step)
            try c.encodeIfPresent(name, forKey: .name)
            try c.encodeIfPresent(missing, forKey: .missing)
            if changed { try c.encode(true, forKey: .changed) }
            try c.encodeIfPresent(reach, forKey: .reach)
        case .started(let address, let name, let user, let lingerOff, let waitsForLogin, let isPrivate):
            try c.encode(true, forKey: .started)
            try c.encode(address, forKey: .address)
            try c.encode(name, forKey: .name)
            try c.encodeIfPresent(user, forKey: .user)
            try c.encode(lingerOff, forKey: .lingerOff)
            try c.encode(waitsForLogin, forKey: .waitsForLogin)
            try c.encode(isPrivate, forKey: .isPrivate)
        }
    }
}

public enum LinkAtAnswer: Codable, Equatable, Sendable {
    case confirm(address: String, line: String)
    case password(address: String, user: String?, wrong: Bool)
    case link(link: String, host: String?)
    case refused(reason: String, reach: HomeAtReach?)

    private enum CodingKeys: String, CodingKey {
        case asks, address, line, user, wrong, link, host, refused, reach
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let asks = try c.decodeIfPresent(String.self, forKey: .asks) {
            let address = try c.decode(String.self, forKey: .address)
            switch asks {
            case "confirm":
                let line = try c.decode(String.self, forKey: .line)
                self = .confirm(address: address, line: line)
            case "password":
                let user = try c.decodeIfPresent(String.self, forKey: .user)
                let wrong = try c.decodeIfPresent(Bool.self, forKey: .wrong) ?? false
                self = .password(address: address, user: user, wrong: wrong)
            default:
                throw DecodingError.dataCorruptedError(forKey: .asks, in: c, debugDescription: "Unknown link-at asks: \(asks)")
            }
            return
        }
        if let link = try c.decodeIfPresent(String.self, forKey: .link) {
            let host = try c.decodeIfPresent(String.self, forKey: .host)
            self = .link(link: link, host: host)
            return
        }
        if let refused = try c.decodeIfPresent(String.self, forKey: .refused) {
            let reach = try c.decodeIfPresent(HomeAtReach.self, forKey: .reach)
            self = .refused(reason: refused, reach: reach)
            return
        }
        throw DecodingError.dataCorrupted(
            DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Unrecognized LinkAtAnswer shape")
        )
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .confirm(let address, let line):
            try c.encode("confirm", forKey: .asks)
            try c.encode(address, forKey: .address)
            try c.encode(line, forKey: .line)
        case .password(let address, let user, let wrong):
            try c.encode("password", forKey: .asks)
            try c.encode(address, forKey: .address)
            try c.encodeIfPresent(user, forKey: .user)
            if wrong { try c.encode(true, forKey: .wrong) }
        case .link(let link, let host):
            try c.encode(link, forKey: .link)
            try c.encode(host, forKey: .host)
        case .refused(let reason, let reach):
            try c.encode(reason, forKey: .refused)
            try c.encodeIfPresent(reach, forKey: .reach)
        }
    }
}
