import Foundation
import InfinitaryKit
@testable import InfinitaryUI
import PhoneTestIdentity
import Testing
import WebKit

struct CardAssetsAndRuntimeTests {
    @Test @MainActor func mirroredRuntimeAndFontsResolveFromResourceBundle() throws {
        let hostJS = try #require(CardAssets.resourceURL(for: "CardHost.generated", withExtension: "js"))
        let contents = try String(contentsOf: hostJS, encoding: .utf8)
        #expect(contents.utf8.count > 100_000)
        #expect(contents.contains("window.phoneCard"))
        #expect(contents.contains("data-inf-inset"))
        #expect(contents.contains("data-inf-write-in-field"))
        #expect(contents.contains("pressQuestionKey"))

        let fontNames = [
            "jetbrainsmono-italic-cyrillic-ext",
            "jetbrainsmono-italic-cyrillic",
            "jetbrainsmono-italic-greek",
            "jetbrainsmono-italic-latin-ext",
            "jetbrainsmono-italic-latin",
            "jetbrainsmono-italic-vietnamese",
            "jetbrainsmono-normal-cyrillic-ext",
            "jetbrainsmono-normal-cyrillic",
            "jetbrainsmono-normal-greek",
            "jetbrainsmono-normal-latin-ext",
            "jetbrainsmono-normal-latin",
            "jetbrainsmono-normal-vietnamese",
            "spacegrotesk-latin-ext",
            "spacegrotesk-latin",
            "spacegrotesk-vietnamese",
        ]
        for font in fontNames {
            let url = try #require(CardAssets.resourceURL(for: font, withExtension: "woff2"))
            let data = try Data(contentsOf: url)
            #expect(data.starts(with: Data("wOF2".utf8)), "Expected valid wOFF2 header for \(font)")
        }
    }

    @Test @MainActor func assetsLoadBundledRuntimeAndFontsAndRejectInvalidURLs() async throws {
        let mac = JoinedMac(
            addresses: ["127.0.0.1:47321"],
            pin: String(repeating: "a", count: 64),
            deviceID: "6F1D2C3B-4A59-4E8F-9B7A-1C2D3E4F5A6B",
            name: "Studio Mac"
        )
        let session = ReadOnlySession(mac: mac, phone: try ScratchPhone.identity())
        let assets = CardAssets(session: session)

        let (jsData, jsType) = try await assets.load(try #require(URL(string: "app-frame://runtime/CardHost.generated.js")))
        #expect(jsType == "text/javascript")
        #expect(jsData.count > 100_000)

        let (fontData, fontType) = try await assets.load(try #require(URL(string: "app-frame://fonts/jetbrainsmono-normal-latin.woff2")))
        #expect(fontType == "font/woff2")
        #expect(fontData.starts(with: Data("wOF2".utf8)))

        let invalidURLs = [
            "https://example.com/CardHost.generated.js",
            "file:///etc/passwd",
            "javascript:alert(1)",
            "app-frame://user@runtime/CardHost.generated.js",
            "app-frame://runtime:443/CardHost.generated.js",
            "app-frame://runtime/CardHost.generated.js?x=1",
            "app-frame://runtime/CardHost.generated.js#frag",
            "app-frame://runtime/PanelHost.generated.js",
            "app-frame://images/../../etc/passwd",
            "app-frame://images/%2e%2e/secret.png",
            "app-frame://fonts/JetBrainsMono.woff2",
            "app-frame://images/pic-0123456789abcdef.png",
            "app-frame://logs/build-\(String(repeating: "a", count: 32)).log",
            "app-frame://unknown/anything.txt",
        ]
        for raw in invalidURLs {
            let url = try #require(URL(string: raw))
            await #expect(throws: PhoneError.self) {
                _ = try await assets.load(url)
            }
        }
    }

    @Test func cardCopyFormatsAnswersRevisionsAndRiskDimensions() {
        #expect(PhoneCardCopy.riskDimensions.map(\.id) == ["blast", "behavior", "undo", "evidence", "sensitivity", "novelty", "deps"])
        #expect(PhoneCardCopy.riskTone == ["low": "ok", "medium": "warn", "high": "danger"])
        let answers = PhoneCardCopy.answersLine(answered: 2, of: 3, changed: 0, toAnswer: 1, defaults: 0, preview: false)
        #expect(answers.contains("1"))
        let preview = PhoneCardCopy.answersLine(answered: 3, of: 3, changed: 1, toAnswer: 0, defaults: 1, preview: true)
        #expect(preview.contains("3") && preview.contains("1"))
        let revised = PhoneCardCopy.revisedLine(time: "10:30", added: 1, removed: 2, rewritten: false)
        #expect(revised.contains("10:30") && revised.contains("1") && revised.contains("2"))
        let rewritten = PhoneCardCopy.revisedLine(time: "10:30", added: 0, removed: 0, rewritten: true)
        #expect(rewritten.contains("10:30"))
        #expect(PhoneCardCopy.threadJump(0) == "↓")
        #expect(PhoneCardCopy.threadJump(2).hasPrefix("↓ 2"))
    }
}
