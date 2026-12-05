import AppKit
import AVFoundation
import Foundation

public enum MicAccess: String, Equatable, Sendable {
    case notDetermined = "not-determined"
    case granted
    case denied
    case restricted
    case unknown
}

public protocol MicAccessProviding: Sendable {
    func authorizationStatus() -> MicAccess
    func requestAccess() async -> Bool
    @MainActor func openSystemSettings()
}

public struct SystemMicAccessProvider: MicAccessProviding {
    public init() {}

    public func authorizationStatus() -> MicAccess {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .notDetermined: .notDetermined
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        @unknown default: .unknown
        }
    }

    public func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    @MainActor
    public func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Deterministic test override reading `INFINITARY_MIC_ACCESS`.
public final class EnvMicAccessProvider: MicAccessProviding, @unchecked Sendable {
    private let environment: [String: String]
    private let fallback: any MicAccessProviding
    public private(set) var didOpenSystemSettings = false

    public init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fallback: any MicAccessProviding = SystemMicAccessProvider()
    ) {
        self.environment = environment
        self.fallback = fallback
    }

    public static func overrideValue(from environment: [String: String]) -> MicAccess? {
        let raw = environment["INFINITARY_MIC_ACCESS"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard let raw, !raw.isEmpty else { return nil }
        return MicAccess(rawValue: raw) ?? .unknown
    }

    public func authorizationStatus() -> MicAccess {
        Self.overrideValue(from: environment) ?? fallback.authorizationStatus()
    }

    public func requestAccess() async -> Bool {
        if let forced = Self.overrideValue(from: environment) {
            return forced == .granted
        }
        return await fallback.requestAccess()
    }

    @MainActor
    public func openSystemSettings() {
        didOpenSystemSettings = true
        if Self.overrideValue(from: environment) == nil {
            fallback.openSystemSettings()
        }
    }
}
