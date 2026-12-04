import Foundation
import SwiftUI
import Testing
import InfinitaryUI
@testable import InfinitaryKit

@MainActor
struct PhoneThemeUITests {
    private static let sampleOwnTheme = PhoneOwnTheme(
        id: "own-terminal",
        name: "Terminal",
        base: "dark",
        tokens: [
            "--bg-0": "#020a03",
            "--bg-1": "#031305",
            "--bg-2": "#001c05",
            "--bg-3": "#04250c",
            "--fg-1": "#3ddc5a",
            "--fg-2": "#209a39",
            "--fg-3": "#1c7a2d",
            "--accent": "#8dff9c",
            "--on-accent": "#020a03",
        ]
    )

    private func scratchDefaults() -> (UserDefaults, String) {
        let suite = "phone-theme-ui-tests-\(UUID().uuidString)"
        return (UserDefaults(suiteName: suite)!, suite)
    }

    @Test func exposesTokensMetricsMotionAndShadows() {
        #expect(PhoneTheme.space2 > 0)
        #expect(PhoneTheme.space3 > PhoneTheme.space2)
        #expect(PhoneTheme.space4 > PhoneTheme.space3)
        #expect(PhoneTheme.space5 > PhoneTheme.space4)
        #expect(PhoneTheme.controlRadius > 0)
        #expect(PhoneTheme.cardRadius > PhoneTheme.controlRadius)
        #expect(PhoneTheme.surfaceSeconds > 0)
        #expect(PhoneTheme.pageSeconds > 0)
        #expect(PhoneTheme.fadeSeconds > 0)
        #expect(PhoneTheme.wireBoost(.light) > PhoneTheme.wireBoost(.dark))
        #expect(PhoneTheme.wireBoost(.light) == 1.4)
        #expect(PhoneTheme.wireBoost(.dark) == 1)
        #expect(PhoneTheme.haloBoost(.light) == 1.2)
        #expect(PhoneTheme.haloBoost(.dark) == 1.2)
        #expect(PhoneTheme.cardEdgeHeight(.dark) > 0)
        #expect(!PhoneTheme.cardShadows(.dark).isEmpty)
        #expect(!PhoneTheme.cardShadows(.light).isEmpty)
    }

    @Test func resolvesBuiltInAndDynamicColorsFromEnvironment() {
        var darkEnv = EnvironmentValues()
        darkEnv.colorScheme = .dark
        darkEnv.phoneColorTheme = PhoneColorTheme.dracula.rawValue

        let draculaBg = PhoneTheme.background.resolve(in: darkEnv)
        #expect(abs(Double(draculaBg.red) * 255 - 40) < 1)
        #expect(abs(Double(draculaBg.green) * 255 - 42) < 1)
        #expect(abs(Double(draculaBg.blue) * 255 - 54) < 1)

        let draculaAccent = PhoneTheme.accent.resolve(in: darkEnv)
        #expect(abs(Double(draculaAccent.red) * 255 - 189) < 1)
        #expect(abs(Double(draculaAccent.green) * 255 - 147) < 1)
        #expect(abs(Double(draculaAccent.blue) * 255 - 249) < 1)

        // Switching to a dark theme while colorScheme is .light falls back to Light palette.
        var lightEnv = EnvironmentValues()
        lightEnv.colorScheme = .light
        lightEnv.phoneColorTheme = PhoneColorTheme.dracula.rawValue

        var plainLight = EnvironmentValues()
        plainLight.colorScheme = .light
        #expect(PhoneTheme.background.resolve(in: lightEnv) == PhoneTheme.background.resolve(in: plainLight))

        // Unknown theme id falls back to base palette.
        #expect(PhoneTheme.palette(theme: "nonexistent", dark: true).background == PhonePalette.dark.background)
        #expect(PhoneTheme.palette(theme: "nonexistent", dark: false).background == PhonePalette.light.background)
    }

    @Test func keepsOwnPalettesRotatesKeysOnChangeAndFallsBackMissingTokens() {
        PhoneOwnPalettes.keep([Self.sampleOwnTheme])
        defer { PhoneOwnPalettes.keep([]) }

        let firstEntry = PhoneOwnPalettes.entry(id: "own-terminal")
        #expect(firstEntry != nil)
        #expect(PhoneLook.own("own-terminal").traitValue == firstEntry?.key)

        var edited = Self.sampleOwnTheme.tokens
        edited["--accent"] = "#7fd6ff"
        PhoneOwnPalettes.keep([PhoneOwnTheme(id: "own-terminal", name: "Terminal", base: "dark", tokens: edited)])
        let secondEntry = PhoneOwnPalettes.entry(id: "own-terminal")
        #expect(secondEntry != nil)
        #expect(secondEntry?.key != firstEntry?.key)

        // Missing token falls back to base palette color.
        var partial = Self.sampleOwnTheme.tokens
        partial.removeValue(forKey: "--accent")
        let palette = PhonePalette(tokens: partial, base: .dark)
        #expect(palette.accent == PhonePalette.dark.accent)
        #expect(palette.background != PhonePalette.dark.background)
    }

    @Test func mapsThemeStyleAndManagesIsolatedAppearance() {
        #expect(PhoneThemeStyle.unspecified != .light)
        #expect(PhoneThemeStyle.light != .dark)
        #if canImport(AppKit)
        #expect(PhoneThemeStyle.unspecified.nsAppearanceName == nil)
        #expect(PhoneThemeStyle.light.nsAppearanceName == .aqua)
        #expect(PhoneThemeStyle.dark.nsAppearanceName == .darkAqua)
        #expect(PhoneThemeStyle.dark.nsAppearance != nil)
        #elseif canImport(UIKit)
        #expect(PhoneThemeStyle.unspecified.uiUserInterfaceStyle == .unspecified)
        #expect(PhoneThemeStyle.light.uiUserInterfaceStyle == .light)
        #expect(PhoneThemeStyle.dark.uiUserInterfaceStyle == .dark)
        #endif

        let (defaults, suite) = scratchDefaults()
        defer { defaults.removePersistentDomain(forName: suite); PhoneOwnPalettes.keep([]) }

        let appearance = PhoneAppearance(defaults: defaults)
        #expect(appearance.look == .device)
        appearance.step(by: 1)
        #expect(appearance.look == .dark)
        appearance.step(by: -1)
        #expect(appearance.look == .device)
        appearance.step(by: -1)
        #expect(appearance.look == .device)

        appearance.heard([Self.sampleOwnTheme], from: "home-a")
        appearance.look = .own("own-terminal")
        #expect(appearance.ownThemes.map(\.id) == ["own-terminal"])
        appearance.kept([])
        #expect(appearance.look == .dark)
        #expect(appearance.ownThemes.isEmpty)
    }
}
