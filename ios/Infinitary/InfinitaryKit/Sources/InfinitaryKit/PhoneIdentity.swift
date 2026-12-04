import CryptoKit
import Foundation
import Security
import X509

/// Device-only identity. Never uses a shared access group or iCloud.
public struct PhoneIdentity: @unchecked Sendable {
    public let identity: SecIdentity
    public let certificate: SecCertificate
    static let label = "com.getinfinitary.infinitary.phone-identity"

    public init(identity: SecIdentity, certificate: SecCertificate) {
        self.identity = identity
        self.certificate = certificate
    }

    public static func loadOrCreate() throws -> PhoneIdentity {
        #if os(iOS)
        let query: [String: Any] = [kSecClass as String: kSecClassIdentity,
                                   kSecAttrLabel as String: label, kSecReturnRef as String: true]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let item {
            let identity = item as! SecIdentity
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate
            else { throw PhoneError.refused(PhoneMessages.phoneIdentityUnreadable()) }
            return PhoneIdentity(identity: identity, certificate: certificate)
        }
        guard status == errSecItemNotFound else { throw storageError(status) }
        // A crash between the two writes must not replace a key the Mac may already trust.
        var old: CFTypeRef?
        let keyStatus = SecItemCopyMatching([kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(label.utf8), kSecReturnRef as String: true] as CFDictionary, &old)
        let key: P256.Signing.PrivateKey
        if keyStatus == errSecSuccess, let old {
            guard let bytes = SecKeyCopyExternalRepresentation(old as! SecKey, nil) as Data?
            else { throw storageError() }
            key = try P256.Signing.PrivateKey(x963Representation: bytes)
        } else if keyStatus == errSecItemNotFound {
            key = P256.Signing.PrivateKey()
            var error: Unmanaged<CFError>?
            guard let secKey = SecKeyCreateWithData(key.x963Representation as CFData,
                [kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                 kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                 kSecAttrKeySizeInBits as String: 256] as CFDictionary, &error) else { throw storageError() }
            let stored = SecItemAdd([kSecClass as String: kSecClassKey,
                kSecValueRef as String: secKey, kSecAttrLabel as String: label,
                kSecAttrApplicationTag as String: Data(label.utf8),
                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecAttrSynchronizable as String: false] as CFDictionary, nil)
            guard stored == errSecSuccess else { throw storageError(stored) }
        } else { throw storageError(keyStatus) }
        let cert = try certificate(key: key)
        let certStatus = SecItemAdd([kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: cert, kSecAttrLabel as String: label,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecAttrSynchronizable as String: false] as CFDictionary, nil)
        // Keep the key on a failed certificate write so the next unlocked attempt can recover it.
        guard certStatus == errSecSuccess else { throw storageError(certStatus) }
        var restored: CFTypeRef?
        let restoredStatus = SecItemCopyMatching(query as CFDictionary, &restored)
        guard restoredStatus == errSecSuccess, let restored else { throw storageError(restoredStatus) }
        let identity = restored as! SecIdentity
        var storedCertificate: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &storedCertificate) == errSecSuccess, let storedCertificate
        else { throw storageError() }
        return PhoneIdentity(identity: identity, certificate: storedCertificate)
        #elseif os(macOS)
        let query: [String: Any] = [
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: label,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnRef as String: true,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let item {
            let identity = item as! SecIdentity
            var certificate: SecCertificate?
            guard SecIdentityCopyCertificate(identity, &certificate) == errSecSuccess, let certificate
            else { throw PhoneError.refused(PhoneMessages.phoneIdentityUnreadable()) }
            return PhoneIdentity(identity: identity, certificate: certificate)
        }
        guard status == errSecItemNotFound else { throw storageError(status) }
        var old: CFTypeRef?
        let keyStatus = SecItemCopyMatching([
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: Data(label.utf8),
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnRef as String: true,
        ] as CFDictionary, &old)
        let key: P256.Signing.PrivateKey
        if keyStatus == errSecSuccess, let old {
            guard let bytes = SecKeyCopyExternalRepresentation(old as! SecKey, nil) as Data?
            else { throw storageError() }
            key = try P256.Signing.PrivateKey(x963Representation: bytes)
        } else if keyStatus == errSecItemNotFound {
            key = P256.Signing.PrivateKey()
            var error: Unmanaged<CFError>?
            guard let secKey = SecKeyCreateWithData(key.x963Representation as CFData, [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
                kSecAttrKeySizeInBits as String: 256,
            ] as CFDictionary, &error) else { throw storageError() }
            let stored = SecItemAdd([
                kSecClass as String: kSecClassKey,
                kSecValueRef as String: secKey,
                kSecAttrLabel as String: label,
                kSecAttrApplicationTag as String: Data(label.utf8),
                kSecAttrSynchronizable as String: false,
            ] as CFDictionary, nil)
            guard stored == errSecSuccess else { throw storageError(stored) }
        } else { throw storageError(keyStatus) }
        let cert = try certificate(key: key)
        let certStatus = SecItemAdd([
            kSecClass as String: kSecClassCertificate,
            kSecValueRef as String: cert,
            kSecAttrLabel as String: label,
            kSecAttrSynchronizable as String: false,
        ] as CFDictionary, nil)
        guard certStatus == errSecSuccess || certStatus == errSecDuplicateItem else { throw storageError(certStatus) }
        var identity: SecIdentity?
        let identityStatus = SecIdentityCreateWithCertificate(nil, cert, &identity)
        if identityStatus == errSecSuccess, let identity {
            return PhoneIdentity(identity: identity, certificate: cert)
        }
        var restored: CFTypeRef?
        let restoredStatus = SecItemCopyMatching(query as CFDictionary, &restored)
        guard restoredStatus == errSecSuccess, let restored else { throw storageError(restoredStatus) }
        let found = restored as! SecIdentity
        var storedCertificate: SecCertificate?
        guard SecIdentityCopyCertificate(found, &storedCertificate) == errSecSuccess, let storedCertificate
        else { throw storageError() }
        return PhoneIdentity(identity: found, certificate: storedCertificate)
        #else
        // i18n-exempt: unsupported platform fallback, never shown
        throw PhoneError.refused("Phone identities are unavailable on this platform.")
        #endif
    }

    #if os(macOS)
    /// Ephemeral P-256 identity imported via `kSecImportToMemoryOnly: true` without touching the macOS Keychain.
    public static func inMemory() throws -> PhoneIdentity {
        // LibreSSL strips leading zero bytes when exporting EC private keys into PKCS #12, and SecPKCS12Import drops
        // a P-256 key shorter than 32 bytes yet still returns errSecSuccess with no identity.
        var key = P256.Signing.PrivateKey()
        while key.rawRepresentation.first == 0 { key = P256.Signing.PrivateKey() }
        let certificate = try certificate(key: key)
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("infinitary-in-memory-identity-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let der = SecCertificateCopyData(certificate) as Data
        let pem = "-----BEGIN CERTIFICATE-----\n\(der.base64EncodedString(options: .lineLength64Characters))\n-----END CERTIFICATE-----\n"
        try key.pemRepresentation.write(to: folder.appendingPathComponent("key.pem"), atomically: true, encoding: .utf8)
        try pem.write(to: folder.appendingPathComponent("certificate.pem"), atomically: true, encoding: .utf8)
        let passphrase = UUID().uuidString
        let bundle = Process()
        bundle.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
        bundle.currentDirectoryURL = folder
        bundle.arguments = [
            "pkcs12", "-export", "-inkey", "key.pem", "-in", "certificate.pem", "-out", "phone.p12",
            "-passout", "env:INFINITARY_IDENTITY_PASSPHRASE",
        ]
        bundle.environment = ["INFINITARY_IDENTITY_PASSPHRASE": passphrase]
        try bundle.run()
        bundle.waitUntilExit()
        guard bundle.terminationStatus == 0 else { throw PhoneError.refused(PhoneMessages.phoneIdentityNotKept()) }
        let p12 = try Data(contentsOf: folder.appendingPathComponent("phone.p12"))
        var items: CFArray?
        let status = SecPKCS12Import(p12 as CFData, [
            kSecImportExportPassphrase as String: passphrase,
            kSecImportToMemoryOnly as String: true,
        ] as CFDictionary, &items)
        guard status == errSecSuccess, let item = (items as? [[String: Any]])?.first,
              let found = item[kSecImportItemIdentity as String]
        else { throw PhoneError.refused(PhoneMessages.phoneIdentityUnreadable()) }
        let identity = found as! SecIdentity
        var read: SecCertificate?
        guard SecIdentityCopyCertificate(identity, &read) == errSecSuccess, let read
        else { throw PhoneError.refused(PhoneMessages.phoneIdentityUnreadable()) }
        return PhoneIdentity(identity: identity, certificate: read)
    }
    #endif

    public static func certificate(key: P256.Signing.PrivateKey) throws -> SecCertificate {
        // i18n-exempt: the certificate's subject name, not shown
        let name = try DistinguishedName { CommonName("Infinitary phone") }
        let certificate = try Certificate(version: .v3, serialNumber: .init(),
            publicKey: .init(key.publicKey),
            notValidBefore: Date(timeIntervalSince1970: 1577836800),
            notValidAfter: Date(timeIntervalSince1970: 4733510400),
            issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256,
            extensions: Certificate.Extensions {}, issuerPrivateKey: .init(key))
        return try SecCertificate.makeWithCertificate(certificate)
    }

    /// The Mac pins SHA-256 of DER SubjectPublicKeyInfo, not the certificate or raw EC point.
    public static func pin(of certificate: SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(certificate),
              let attrs = SecKeyCopyAttributes(key) as? [String: Any],
              attrs[kSecAttrKeyType as String] as? String == kSecAttrKeyTypeECSECPrimeRandom as String,
              attrs[kSecAttrKeySizeInBits as String] as? Int == 256,
              let point = SecKeyCopyExternalRepresentation(key, nil) as Data?, point.count == 65
        else { return nil }
        // RFC 5480 id-ecPublicKey + prime256v1, followed by the uncompressed EC point.
        let prefix: [UInt8] = [0x30,0x59,0x30,0x13,0x06,0x07,0x2a,0x86,0x48,0xce,0x3d,0x02,0x01,
                              0x06,0x08,0x2a,0x86,0x48,0xce,0x3d,0x03,0x01,0x07,0x03,0x42,0x00]
        return Data(SHA256.hash(data: Data(prefix) + point)).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func storageError(_ status: OSStatus? = nil) -> PhoneError {
        #if DEBUG
        // i18n-exempt: a debug log line
        FileHandle.standardError.write(Data("Infinitary identity storage status: \(status.map(String.init) ?? "no status")\n".utf8))
        #endif
        return .refused(PhoneMessages.phoneIdentityNotKept())
    }
}
