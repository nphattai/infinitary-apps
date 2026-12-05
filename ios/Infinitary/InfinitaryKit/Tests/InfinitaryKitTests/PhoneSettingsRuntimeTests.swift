import Foundation
import Testing
@testable import InfinitaryKit

@MainActor
struct PhoneSettingsRuntimeTests {
    @Test func loadsBundledScriptFromPackageModule() throws {
        let script = try #require(PhoneSettingsWords.bundledScript)
        #expect(!script.isEmpty)
        #expect(script.contains("PhoneSettingsWords"))
    }

    @Test func evaluatesPagesViaJavaScriptCoreAndRejectsInvalidInput() throws {
        let script = try #require(PhoneSettingsWords.bundledScript)
        let words = try #require(PhoneSettingsWords(script: script))

        let runbooksInput: [String: PhoneJSON] = [
            "books": .array([
                .object([
                    "id": .string("rb-1"),
                    "name": .string("Lint"),
                    "source": .string("builtin"),
                    "enabled": .bool(true),
                    "description": .string("Run lint"),
                ]),
            ]),
            "home": .string("Test Mac"),
        ]
        let runbooks = try words.page("runbooks", runbooksInput, as: PhoneRunbooksPage.self)
        #expect(runbooks.groups.flatMap(\.books).map(\.id) == ["rb-1"])

        let automationInput: [String: PhoneJSON] = [
            "list": .object([
                "state": .string("ready"),
                "rules": .array([]),
            ]),
            "home": .string("Test Mac"),
        ]
        let automation = try words.page("automation", automationInput, as: PhoneAutomationPage.self)
        #expect(automation.rules.isEmpty)

        #expect(throws: PhoneError.self) {
            _ = try words.page("unknown-page", [:], as: PhoneRunbooksPage.self)
        }
        #expect(PhoneSettingsWords(script: "not valid javascript {{{") == nil)
    }

    @Test func settingsDefaultsToBundledScript() {
        let session = ReadOnlySession.sample()
        let settings = PhoneSettings(session: session)
        #expect(!settings.read)
    }
}
