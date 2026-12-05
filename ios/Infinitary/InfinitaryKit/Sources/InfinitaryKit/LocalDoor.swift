import Foundation

/// The run a local door belongs to, as `<userDataDir>/local-door/run` records it (`pid` and `startedAt`).
public struct LocalDoorRun: Codable, Equatable, Sendable {
    public let pid: Int
    public let startedAt: String

    public init(pid: Int, startedAt: String) {
        self.pid = pid
        self.startedAt = startedAt
    }
}

/// Connection facts read from `<userDataDir>/local-door/{address,pin,key,run}` (`src/core/connection/localDoor.ts`).
public struct LocalDoorConfig: Equatable, Sendable {
    public let address: String
    public let pin: String
    public let key: String
    public let run: LocalDoorRun?

    public init(address: String, pin: String, key: String, run: LocalDoorRun? = nil) {
        self.address = address
        self.pin = pin
        self.key = key
        self.run = run
    }

    public static func doorDirectory(in userDataDirectory: URL) -> URL {
        userDataDirectory.appendingPathComponent("local-door", isDirectory: true)
    }

    /// Reads the door's address, SPKI pin, upgrade key and run from `directory`, or nil when not open or invalid.
    /// The `run` record is read before and after the key and retained only when both readings agree.
    public static func read(from directory: URL) -> LocalDoorConfig? {
        let before = readRun(in: directory)
        guard let key = readTrimmed(LocalDoorContract.DoorFile.key.rawValue, in: directory),
              let address = readTrimmed(LocalDoorContract.DoorFile.address.rawValue, in: directory),
              let pin = readTrimmed(LocalDoorContract.DoorFile.pin.rawValue, in: directory),
              !key.isEmpty,
              JoinLink.validKey(pin),
              address.hasPrefix("127.0.0.1:"),
              (try? JoinLink.url(address, path: LocalDoorContract.connectionPath, websocket: true)) != nil
        else { return nil }
        let after = readRun(in: directory)
        let run = (before != nil && before == after) ? before : nil
        return LocalDoorConfig(address: address, pin: pin, key: key, run: run)
    }

    /// Builds the `hello` frame for a Local Door `system: "macos"` client (`LocalDoorContract`).
    public static func helloFrame(
        epoch: String? = nil,
        sequence: Int = 0,
        info: [String: Any]? = Bundle.main.infoDictionary
    ) -> [String: Any] {
        var frame: [String: Any] = [
            "t": "hello",
            "protocolVersion": LocalDoorContract.version,
            "as": LocalDoorContract.role,
            "viewFloor": LocalDoorContract.viewFloor,
            "system": LocalDoorContract.system,
            "spellings": ["inf"],
            "changes": LocalDoorContract.changes,
            "laterChanges": LocalDoorContract.laterChanges,
        ]
        #if arch(arm64)
        frame["chip"] = "arm64"
        #elseif arch(x86_64)
        frame["chip"] = "x64"
        #endif
        if let epoch, !epoch.isEmpty { frame["cursor"] = ["epoch": epoch, "seq": sequence] }
        if let version = PhoneAppVersion.forHello(info) { frame["appVersion"] = version }
        return frame
    }

    /// Trims trailing `nil`s while preserving interior `nil`s as `NSNull()` (`src/shared/connection.ts`).
    public static func invokeArgs(_ args: [Any?]) -> [Any] {
        var end = args.count
        while end > 0, args[end - 1] == nil { end -= 1 }
        return args[..<end].map { $0 ?? NSNull() }
    }

    private static func readTrimmed(_ file: String, in directory: URL) -> String? {
        let url = directory.appendingPathComponent(file, isDirectory: false)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func readRun(in directory: URL) -> LocalDoorRun? {
        let url = directory.appendingPathComponent(LocalDoorContract.DoorFile.run.rawValue, isDirectory: false)
        guard let data = try? Data(contentsOf: url),
              let run = try? JSONDecoder().decode(LocalDoorRun.self, from: data),
              run.pid > 0
        else { return nil }
        return run
    }
}
