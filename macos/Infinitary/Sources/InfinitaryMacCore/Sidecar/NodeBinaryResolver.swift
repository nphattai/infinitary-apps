import Darwin
import Foundation

public struct NodeSemver: Comparable, Sendable, Equatable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public static func < (lhs: NodeSemver, rhs: NodeSemver) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }

    public static func parse(_ output: String) -> NodeSemver? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = trimmed.hasPrefix("v") ? String(trimmed.dropFirst()) : trimmed
        let core = raw.split(separator: "-", maxSplits: 1).first.map(String.init) ?? raw
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard parts.count >= 1 else { return nil }
        return NodeSemver(
            major: parts[0],
            minor: parts.count > 1 ? parts[1] : 0,
            patch: parts.count > 2 ? parts[2] : 0
        )
    }
}

public struct ResolvedNodeBinary: Sendable, Equatable {
    public let url: URL
    public let version: NodeSemver

    public init(url: URL, version: NodeSemver) {
        self.url = url
        self.version = version
    }
}

public enum NodeBinaryResolverError: Error, LocalizedError, Sendable {
    case notFound(minimumMajor: Int)

    public var errorDescription: String? {
        switch self {
        case .notFound(let minimumMajor):
            "No Node.js >= \(minimumMajor) executable found." // i18n-exempt: internal diagnostic
        }
    }
}

/// Resolves a Node.js >= 24 binary even under sanitized GUI `PATH` or test-isolated `HOME`.
public enum NodeBinaryResolver {
    public typealias VersionProbe = @Sendable (URL) -> String?

    public static let minimumMajor = 24

    public static func resolve(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        realHomeOverride: URL? = nil,
        fileManager: FileManager = .default,
        probeVersion: VersionProbe = defaultVersionProbe
    ) throws -> ResolvedNodeBinary {
        if let explicit = environment["INFINITARY_NODE_BINARY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            let explicitURL = URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath).standardizedFileURL
            guard fileManager.isExecutableFile(atPath: explicitURL.path),
                  let versionOutput = probeVersion(explicitURL),
                  let semver = NodeSemver.parse(versionOutput),
                  semver.major >= minimumMajor
            else {
                throw NodeBinaryResolverError.notFound(minimumMajor: minimumMajor)
            }
            return ResolvedNodeBinary(url: explicitURL, version: semver)
        }

        let candidates = candidateURLs(
            environment: environment,
            realHomeOverride: realHomeOverride,
            fileManager: fileManager
        )

        var best: ResolvedNodeBinary?
        for candidate in candidates {
            guard fileManager.isExecutableFile(atPath: candidate.path) else { continue }
            guard let versionOutput = probeVersion(candidate),
                  let semver = NodeSemver.parse(versionOutput),
                  semver.major >= minimumMajor
            else {
                continue
            }
            let resolved = ResolvedNodeBinary(url: candidate, version: semver)
            if let currentBest = best {
                if resolved.version > currentBest.version {
                    best = resolved
                }
            } else {
                best = resolved
            }
        }

        if let best { return best }
        throw NodeBinaryResolverError.notFound(minimumMajor: minimumMajor)
    }

    public static func candidateURLs(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        realHomeOverride: URL? = nil,
        fileManager: FileManager = .default
    ) -> [URL] {
        var urls: [URL] = []
        var seen = Set<String>()

        func append(_ url: URL) {
            let standardized = url.standardizedFileURL
            if seen.insert(standardized.path).inserted {
                urls.append(standardized)
            }
        }

        if let explicit = environment["INFINITARY_NODE_BINARY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty {
            append(URL(fileURLWithPath: (explicit as NSString).expandingTildeInPath))
        }

        if let pathEnv = environment["PATH"] {
            for entry in pathEnv.split(separator: ":") {
                let dir = URL(fileURLWithPath: String(entry), isDirectory: true)
                append(dir.appendingPathComponent("node", isDirectory: false))
            }
        }

        append(URL(fileURLWithPath: "/opt/homebrew/bin/node", isDirectory: false))
        append(URL(fileURLWithPath: "/usr/local/bin/node", isDirectory: false))

        var homes: [URL] = []
        if let realHome = realHomeOverride ?? realUserHomeDirectory() {
            homes.append(realHome)
        }
        if let envHome = environment["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines), !envHome.isEmpty {
            let url = URL(fileURLWithPath: envHome, isDirectory: true)
            if !homes.contains(url) { homes.append(url) }
        }

        for home in homes {
            let nvmVersions = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
            for nodeBin in versionedNodeBinaries(in: nvmVersions, subpath: "bin/node", fileManager: fileManager) {
                append(nodeBin)
            }

            let fnmVersions = home.appendingPathComponent(".fnm/node-versions", isDirectory: true)
            for nodeBin in versionedNodeBinaries(in: fnmVersions, subpath: "installation/bin/node", fileManager: fileManager) {
                append(nodeBin)
            }

            append(home.appendingPathComponent(".volta/bin/node", isDirectory: false))
        }

        return urls
    }

    private static func versionedNodeBinaries(in baseDir: URL, subpath: String, fileManager: FileManager) -> [URL] {
        guard let entries = try? fileManager.contentsOfDirectory(
            at: baseDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        let sorted = entries.sorted { a, b in
            let va = NodeSemver.parse(a.lastPathComponent) ?? NodeSemver(major: 0, minor: 0, patch: 0)
            let vb = NodeSemver.parse(b.lastPathComponent) ?? NodeSemver(major: 0, minor: 0, patch: 0)
            return va > vb
        }
        return sorted.map { $0.appendingPathComponent(subpath, isDirectory: false) }
    }

    public static func realUserHomeDirectory() -> URL? {
        if let pw = getpwuid(getuid()), let dirPtr = pw.pointee.pw_dir {
            let path = String(cString: dirPtr)
            if !path.isEmpty {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        return nil
    }

    private struct SendableFileHandleBox: @unchecked Sendable {
        let handle: FileHandle
    }

    public static func runVersionProbe(url: URL, timeout: TimeInterval = 2.0) -> String? {
        let process = Process()
        process.executableURL = url
        process.arguments = ["--version"]
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let stdoutRead = stdoutPipe.fileHandleForReading
        let stderrRead = stderrPipe.fileHandleForReading
        let exitSem = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in
            exitSem.signal()
        }

        do {
            try process.run()
        } catch {
            try? stdoutRead.close()
            try? stderrRead.close()
            return nil
        }

        let readGroup = DispatchGroup()
        let stdoutDataLock = NSLock()
        let stdoutBox = SendableFileHandleBox(handle: stdoutRead)
        let stderrBox = SendableFileHandleBox(handle: stderrRead)
        nonisolated(unsafe) var stdoutData = Data()
        let maxCaptureBytes = 64 * 1024

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { readGroup.leave() }
            while let chunk = try? stdoutBox.handle.read(upToCount: 4096), !chunk.isEmpty {
                stdoutDataLock.lock()
                if stdoutData.count < maxCaptureBytes {
                    let remaining = maxCaptureBytes - stdoutData.count
                    stdoutData.append(chunk.prefix(remaining))
                }
                stdoutDataLock.unlock()
            }
        }

        readGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            defer { readGroup.leave() }
            while let chunk = try? stderrBox.handle.read(upToCount: 4096), !chunk.isEmpty {}
        }

        let boundedTimeout = max(0.05, timeout)
        let timedOut = exitSem.wait(timeout: .now() + boundedTimeout) == .timedOut
        if timedOut {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            _ = exitSem.wait(timeout: .now() + .milliseconds(250))
        }
        _ = readGroup.wait(timeout: .now() + .milliseconds(250))

        try? stdoutRead.close()
        try? stderrRead.close()

        guard !timedOut, process.terminationStatus == 0 else { return nil }
        stdoutDataLock.lock()
        let captured = stdoutData
        stdoutDataLock.unlock()
        return String(data: captured, encoding: .utf8)
    }

    public static let defaultVersionProbe: VersionProbe = { url in
        runVersionProbe(url: url, timeout: 2.0)
    }
}
