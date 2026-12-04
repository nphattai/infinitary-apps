import Foundation
@testable import InfinitaryKit

/// A phone identity for checks that run on the Mac: the one thing a Mac cannot keep as a phone does. It is a throwaway
/// P-256 key and its certificate, made once for the process and read with `kSecImportToMemoryOnly`, so it is kept in
/// memory and never in the Mac's keychain.
@MainActor public enum ScratchPhone {
    private static var made: PhoneIdentity?

    public static func identity() throws -> PhoneIdentity {
        if let made { return made }
        let phone = try PhoneIdentity.inMemory()
        made = phone
        return phone
    }
}
