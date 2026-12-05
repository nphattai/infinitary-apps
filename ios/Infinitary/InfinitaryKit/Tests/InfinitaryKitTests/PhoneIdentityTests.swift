import Foundation
import Security
import Testing
@testable import InfinitaryKit

struct PhoneIdentityTests {
    #if os(macOS)
    @Test func inMemoryIdentityCreatesValidCertificateAndPinWithoutKeychainWrites() throws {
        let first = try PhoneIdentity.inMemory()
        let second = try PhoneIdentity.inMemory()

        var extracted: SecCertificate?
        #expect(SecIdentityCopyCertificate(first.identity, &extracted) == errSecSuccess)
        let certificate = try #require(extracted)
        #expect(SecCertificateCopyData(certificate) as Data == SecCertificateCopyData(first.certificate) as Data)

        let firstPin = try #require(PhoneIdentity.pin(of: first.certificate))
        let secondPin = try #require(PhoneIdentity.pin(of: second.certificate))
        #expect(firstPin.count == 43)
        #expect(JoinLink.validKey(firstPin))
        #expect(JoinLink.validKey(secondPin))
        #expect(firstPin != secondPin)

        // Verify the in-memory certificate and identity were not persisted into any macOS Keychain.
        let der = SecCertificateCopyData(first.certificate) as Data
        let serial = try #require(SecCertificateCopySerialNumberData(first.certificate, nil) as Data?)

        var serialMatches: CFTypeRef?
        let serialStatus = SecItemCopyMatching([
            kSecClass as String: kSecClassCertificate,
            kSecAttrSerialNumber as String: serial,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnData as String: true,
        ] as CFDictionary, &serialMatches)
        if serialStatus == errSecSuccess {
            let datas = (serialMatches as? [Data]) ?? (serialMatches as? Data).map { [$0] } ?? []
            #expect(!datas.contains(der))
        } else {
            #expect(serialStatus == errSecItemNotFound)
        }

        var labelMatches: CFTypeRef?
        let labelStatus = SecItemCopyMatching([
            kSecClass as String: kSecClassCertificate,
            kSecAttrLabel as String: PhoneIdentity.label,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnData as String: true,
        ] as CFDictionary, &labelMatches)
        if labelStatus == errSecSuccess {
            let datas = (labelMatches as? [Data]) ?? (labelMatches as? Data).map { [$0] } ?? []
            #expect(!datas.contains(der))
        } else {
            #expect(labelStatus == errSecItemNotFound)
        }

        var identityMatches: CFTypeRef?
        let identityStatus = SecItemCopyMatching([
            kSecClass as String: kSecClassIdentity,
            kSecAttrLabel as String: PhoneIdentity.label,
            kSecMatchLimit as String: kSecMatchLimitAll,
            kSecReturnRef as String: true,
        ] as CFDictionary, &identityMatches)
        if identityStatus == errSecSuccess {
            let identities: [SecIdentity]
            if let list = identityMatches as? [SecIdentity] {
                identities = list
            } else if let raw = identityMatches, CFGetTypeID(raw) == SecIdentityGetTypeID() {
                identities = [unsafeDowncast(raw, to: SecIdentity.self)]
            } else {
                identities = []
            }
            for identity in identities {
                var itemCert: SecCertificate?
                if SecIdentityCopyCertificate(identity, &itemCert) == errSecSuccess, let itemCert {
                    #expect((SecCertificateCopyData(itemCert) as Data) != der)
                }
            }
        } else {
            #expect(identityStatus == errSecItemNotFound)
        }
    }
    #endif
}
