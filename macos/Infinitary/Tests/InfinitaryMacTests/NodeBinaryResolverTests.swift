import Foundation
import Testing
@testable import InfinitaryMacCore

@Suite("F12 Node Binary Resolver")
struct NodeBinaryResolverTests {
    @Test func rejectsNodeUnder24AndAccepts24Plus() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("node-resolver-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let node22 = tmp.appendingPathComponent("node22", isDirectory: false)
        let node24 = tmp.appendingPathComponent("node24", isDirectory: false)
        try Data("#!/bin/sh\necho v22.22.0\n".utf8).write(to: node22)
        try Data("#!/bin/sh\necho v24.23.0\n".utf8).write(to: node24)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node22.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: node24.path)

        #expect(throws: NodeBinaryResolverError.self) {
            try NodeBinaryResolver.resolve(
                environment: ["INFINITARY_NODE_BINARY": node22.path, "PATH": ""],
                realHomeOverride: tmp
            )
        }

        let resolved = try NodeBinaryResolver.resolve(
            environment: ["INFINITARY_NODE_BINARY": node24.path, "PATH": ""],
            realHomeOverride: tmp
        )
        #expect(resolved.url == node24.standardizedFileURL)
        #expect(resolved.version == NodeSemver(major: 24, minor: 23, patch: 0))
    }

    @Test func findsRealHomeNvmNodeEvenWhenHomeIsIsolated() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("node-nvm-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let fakeRealHome = tmp.appendingPathComponent("real-home", isDirectory: true)
        let isolatedHome = tmp.appendingPathComponent("isolated-home", isDirectory: true)
        let nvmBin = fakeRealHome
            .appendingPathComponent(".nvm/versions/node/v24.23.0/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: nvmBin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: isolatedHome, withIntermediateDirectories: true)

        let nodeBin = nvmBin.appendingPathComponent("node", isDirectory: false)
        try Data("#!/bin/sh\necho v24.23.0\n".utf8).write(to: nodeBin)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nodeBin.path)

        let resolved = try NodeBinaryResolver.resolve(
            environment: ["HOME": isolatedHome.path, "PATH": "/usr/bin:/bin"],
            realHomeOverride: fakeRealHome
        )
        #expect(resolved.url == nodeBin.standardizedFileURL)
        #expect(resolved.version.major == 24)
    }

    @Test func explicitNodeBinaryOverrideIsStrictAndNeverFallsBackToHigherVersion() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("node-strict-override-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let pathDir = tmp.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: pathDir, withIntermediateDirectories: true)

        let explicit24 = tmp.appendingPathComponent("explicit-node", isDirectory: false)
        let path25 = pathDir.appendingPathComponent("node", isDirectory: false)
        let under24 = tmp.appendingPathComponent("old-node", isDirectory: false)
        try Data("#!/bin/sh\necho v24.1.0\n".utf8).write(to: explicit24)
        try Data("#!/bin/sh\necho v25.0.0\n".utf8).write(to: path25)
        try Data("#!/bin/sh\necho v22.5.0\n".utf8).write(to: under24)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: explicit24.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path25.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: under24.path)

        let chosen = try NodeBinaryResolver.resolve(
            environment: ["INFINITARY_NODE_BINARY": explicit24.path, "PATH": pathDir.path],
            realHomeOverride: tmp
        )
        #expect(chosen.url == explicit24.standardizedFileURL)
        #expect(chosen.version == NodeSemver(major: 24, minor: 1, patch: 0))

        #expect(throws: NodeBinaryResolverError.self) {
            try NodeBinaryResolver.resolve(
                environment: ["INFINITARY_NODE_BINARY": tmp.appendingPathComponent("missing-node").path, "PATH": pathDir.path],
                realHomeOverride: tmp
            )
        }

        #expect(throws: NodeBinaryResolverError.self) {
            try NodeBinaryResolver.resolve(
                environment: ["INFINITARY_NODE_BINARY": under24.path, "PATH": pathDir.path],
                realHomeOverride: tmp
            )
        }
    }

    @Test func versionProbeTimesOutOnHungShimAndDrainsLargeStderr() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("node-probe-bounds-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)

        let hungShim = tmp.appendingPathComponent("hung-node", isDirectory: false)
        try Data("#!/bin/sh\nsleep 30\n".utf8).write(to: hungShim)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hungShim.path)

        let clock = ContinuousClock()
        let start = clock.now
        let hungResult = NodeBinaryResolver.runVersionProbe(url: hungShim, timeout: 0.15)
        let elapsed = clock.now - start
        #expect(hungResult == nil)
        #expect(elapsed < .seconds(2))

        let noisyShim = tmp.appendingPathComponent("noisy-node", isDirectory: false)
        try Data("""
        #!/bin/sh
        awk 'BEGIN{for(i=0;i<3000;i++) print "warning line " i}' >&2
        echo v24.23.0
        """.utf8).write(to: noisyShim)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: noisyShim.path)

        let noisyResult = NodeBinaryResolver.runVersionProbe(url: noisyShim, timeout: 2.0)
        #expect(noisyResult?.trimmingCharacters(in: .whitespacesAndNewlines) == "v24.23.0")
    }

    @MainActor
    @Test func sidecarSupervisorPassesExtraEnvironmentToResolverAndPreservesLastExtraEnvironment() async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("node-supervisor-env-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let userData = tmp.appendingPathComponent("userData", isDirectory: true)
        let repoRoot = tmp.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: userData, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repoRoot.appendingPathComponent("out/headless", isDirectory: true), withIntermediateDirectories: true)
        try Data("console.log('stub');\n".utf8).write(to: repoRoot.appendingPathComponent("out/headless/daemonMain.mjs"))

        let supervisor = SidecarSupervisor()
        let config = AppLaunchConfig(userDataDirectory: userData, repoRoot: repoRoot, isolated: true)
        let missingNode = tmp.appendingPathComponent("does-not-exist-node").path

        await #expect(throws: NodeBinaryResolverError.self) {
            try await supervisor.start(
                config: config,
                extraEnvironment: ["INFINITARY_NODE_BINARY": missingNode, "PI_OFFLINE": "1"]
            )
        }
        #expect(supervisor.lastExtraEnvironment["INFINITARY_NODE_BINARY"] == missingNode)
        #expect(supervisor.lastExtraEnvironment["PI_OFFLINE"] == "1")
    }
}
