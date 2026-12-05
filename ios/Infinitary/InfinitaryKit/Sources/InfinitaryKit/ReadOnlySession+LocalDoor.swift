import Foundation

extension ReadOnlySession {
    /// Connects to a local node core daemon via `<localDoorDirectory>/{address,pin,key,run}`.
    public convenience init(localDoorDirectory: URL) {
        self.init(
            mac: JoinedMac(addresses: [], pin: "", deviceID: LocalDoorContract.system, name: LocalDoorContract.system),
            phone: nil,
            sampleHome: nil,
            localDoorDirectory: localDoorDirectory
        )
    }

    /// Connects to a local node core daemon using `<userDataDirectory>/local-door`.
    public convenience init(userDataDirectory: URL) {
        self.init(localDoorDirectory: LocalDoorConfig.doorDirectory(in: userDataDirectory))
    }

    public func request<T: Decodable & Sendable>(
        _ channel: LocalDoorRequest,
        args: [Any] = [],
        as: T.Type = T.self,
        waits: Bool = true
    ) async throws -> T {
        if channel.reach == .home {
            guard isLocalDoor else { throw PhoneError.refused(PhoneMessages.phoneSessionRequestRefused()) }
        }
        let answer = try await invoke(channel.rawValue, changes: channel.changes, args: args, waits: waits)
        try Task.checkCancellation()
        do { return try PhoneWords.decoder(home: mac.name).decode(T.self, from: answer) }
        catch {
            if channel.changes { throw PhoneError.unconfirmed }
            throw PhoneError.invalidReply
        }
    }

    public func request(_ channel: LocalDoorRequest, args: [Any] = [], waits: Bool = true) async throws -> PhoneJSON {
        try await request(channel, args: args, as: PhoneJSON.self, waits: waits)
    }

    public func homeRequest<T: Decodable & Sendable>(
        _ channel: LocalDoorHomeRequest,
        args: [Any] = [],
        as: T.Type = T.self,
        waits: Bool = true
    ) async throws -> T {
        try await request(channel.request, args: args, as: T.self, waits: waits)
    }

    public func homeRequest(_ channel: LocalDoorHomeRequest, args: [Any] = [], waits: Bool = true) async throws -> PhoneJSON {
        try await request(channel.request, args: args, as: PhoneJSON.self, waits: waits)
    }

    func dialLocalDoor(in directory: URL, generation current: Int) async -> Dialed? {
        guard let door = LocalDoorConfig.read(from: directory) else { return nil }
        setLocalDoorDial(address: door.address, pin: door.pin, run: door.run)
        let transport = PinnedTransport(pin: door.pin, phone: nil, purpose: .connection)
        guard let socket = try? transport.socket(
            at: door.address,
            path: LocalDoorContract.connectionPath,
            maxFrameBytes: LocalDoorContract.maxFrameBytes,
            headers: [LocalDoorContract.keyHeader: door.key]
        ) else {
            transport.close()
            return nil
        }
        let opened = await withTaskGroup(of: Bool.self) { group in
            group.addTask { (try? await transport.opened()) != nil }
            group.addTask { try? await Task.sleep(for: Self.dialLimit); return false }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        guard opened, alive(current) else {
            transport.close()
            return nil
        }
        return Dialed(address: door.address, transport: transport, socket: socket)
    }
}
