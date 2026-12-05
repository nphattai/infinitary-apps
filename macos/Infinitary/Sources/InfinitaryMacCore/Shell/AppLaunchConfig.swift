import AppKit
import CoreText
import Foundation

/// Parsed launch configuration and test-isolation settings for the native macOS shell.
public struct AppLaunchConfig: Sendable, Equatable {
    public let userDataDirectory: URL
    public let localDoorDirectory: URL
    public let repoRoot: URL?
    public let besideDoor: Bool
    public let noSidecar: Bool
    public let isolated: Bool
    public let startInOverlay: Bool
    public let defaultsSuiteName: String?

    public init(
        userDataDirectory: URL,
        repoRoot: URL?,
        besideDoor: Bool = false,
        noSidecar: Bool = false,
        isolated: Bool = false,
        startInOverlay: Bool = false,
        defaultsSuiteName: String? = nil
    ) {
        self.userDataDirectory = userDataDirectory
        self.localDoorDirectory = userDataDirectory.appendingPathComponent("local-door", isDirectory: true)
        self.repoRoot = repoRoot
        self.besideDoor = besideDoor
        self.noSidecar = noSidecar
        self.isolated = isolated
        self.startInOverlay = startInOverlay
        self.defaultsSuiteName = defaultsSuiteName
    }

    public static func fromEnvironment(
        arguments: [String] = CommandLine.arguments,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        currentDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true),
        bundleURL: URL = Bundle.main.bundleURL
    ) -> AppLaunchConfig {
        var userDataArg: String?
        var repoRootArg: String?
        var besideDoor = false
        var noSidecar = false
        var isolated = false
        var startInOverlay = false

        var i = 1
        while i < arguments.count {
            let arg = arguments[i]
            if arg == "--user-data-dir", i + 1 < arguments.count {
                userDataArg = arguments[i + 1]
                i += 2
                continue
            }
            if arg.hasPrefix("--user-data-dir=") {
                userDataArg = String(arg.dropFirst("--user-data-dir=".count))
            } else if arg == "--repo-root", i + 1 < arguments.count {
                repoRootArg = arguments[i + 1]
                i += 2
                continue
            } else if arg.hasPrefix("--repo-root=") {
                repoRootArg = String(arg.dropFirst("--repo-root=".count))
            } else if arg == "--beside-door" {
                besideDoor = true
            } else if arg == "--no-sidecar" {
                noSidecar = true
            } else if arg == "--isolated" {
                isolated = true
            } else if arg == "--overlay" {
                startInOverlay = true
            }
            i += 1
        }

        let envUserData = nonEmpty(environment["INFINITARY_USER_DATA_DIR"])
        let rawUserData = nonEmpty(userDataArg) ?? envUserData

        let homeURL = resolvedHomeURL(environment: environment)
        let defaultUserData = homeURL
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("Infinitary", isDirectory: true)

        let userDataURL: URL = if let rawUserData {
            URL(fileURLWithPath: (rawUserData as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
        } else {
            defaultUserData.standardizedFileURL
        }

        let isCustomDataDir = rawUserData != nil
        let hasIsolatedHome = nonEmpty(environment["CFFIXED_USER_HOME"]) != nil
            || nonEmpty(environment["INFINITARY_USER_DATA_DIR"]) != nil
        let effectiveIsolated = isolated || isCustomDataDir || hasIsolatedHome

        let envRepoRoot = nonEmpty(environment["INFINITARY_REPO_ROOT"])
        let resolvedRepo = (nonEmpty(repoRootArg) ?? envRepoRoot)
            .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL }
            ?? discoverRepoRoot(startingAt: [currentDirectory, bundleURL, URL(fileURLWithPath: #filePath)])

        let suiteName: String? = effectiveIsolated
            ? "com.getinfinitary.mac.isolated.\(abs(userDataURL.path.hashValue))"
            : nil

        return AppLaunchConfig(
            userDataDirectory: userDataURL,
            repoRoot: resolvedRepo,
            besideDoor: besideDoor,
            noSidecar: noSidecar,
            isolated: effectiveIsolated,
            startInOverlay: startInOverlay,
            defaultsSuiteName: suiteName
        )
    }

    public func makeUserDefaults() -> UserDefaults {
        if let defaultsSuiteName, let suite = UserDefaults(suiteName: defaultsSuiteName) {
            return suite
        }
        return .standard
    }

    public var voiceModelCacheDirectory: URL {
        userDataDirectory
            .appendingPathComponent("models", isDirectory: true)
            .appendingPathComponent("whisperkit", isDirectory: true)
    }

    private static func resolvedHomeURL(environment: [String: String]) -> URL {
        if let cffixed = nonEmpty(environment["CFFIXED_USER_HOME"]) {
            return URL(fileURLWithPath: cffixed, isDirectory: true)
        }
        if let home = nonEmpty(environment["HOME"]) {
            return URL(fileURLWithPath: home, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    public static func discoverRepoRoot(startingAt candidates: [URL]) -> URL? {
        let fm = FileManager.default
        for start in candidates {
            var cursor = start.hasDirectoryPath ? start : start.deletingLastPathComponent()
            for _ in 0..<10 {
                let packageJSON = cursor.appendingPathComponent("package.json", isDirectory: false)
                let compiledDaemon = cursor.appendingPathComponent("out/headless/daemonMain.mjs", isDirectory: false)
                let sourceDaemon = cursor.appendingPathComponent("src/headless/daemon.ts", isDirectory: false)
                if fm.fileExists(atPath: packageJSON.path),
                   fm.fileExists(atPath: compiledDaemon.path) || fm.fileExists(atPath: sourceDaemon.path) {
                    return cursor.standardizedFileURL
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path { break }
                cursor = parent
            }
        }
        return nil
    }
}

/// Registers bundled SpaceGrotesk and JetBrainsMono fonts with CoreText once per process.
public enum FontRegistrar {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var didRegister = false

    @discardableResult
    public static func registerBundledFonts() -> [URL] {
        lock.lock()
        defer { lock.unlock() }
        if didRegister { return [] }
        didRegister = true

        let names = ["SpaceGrotesk", "JetBrainsMono"]
        var registered: [URL] = []
        for name in names {
            let url = Bundle.module.url(forResource: name, withExtension: "ttf", subdirectory: "Fonts")
                ?? Bundle.module.url(forResource: name, withExtension: "ttf")
            guard let url else { continue }
            var error: Unmanaged<CFError>?
            _ = CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
            registered.append(url)
        }
        return registered
    }
}
