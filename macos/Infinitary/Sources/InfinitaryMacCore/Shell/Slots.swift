import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// M4A <-> M4B pluggable slot protocol for the center 4D/3D Metal Crew Orbit (`PhoneCrewScene` in M4B).
@MainActor
public protocol CrewOrbitSlotProviding {
    associatedtype Body: View
    @ViewBuilder func makeCrewOrbitView(
        session: ReadOnlySession,
        cardsVisible: Bool,
        onSelectTask: @escaping @MainActor (String) -> Void
    ) -> Body
}

/// M4A <-> M4B pluggable slot protocol for the Card Stack (`CardWebView` + `PhoneCards` in M4B).
@MainActor
public protocol CardStackSlotProviding {
    associatedtype Body: View
    @ViewBuilder func makeCardStackView(
        session: ReadOnlySession,
        dispatcher: CommandDispatcher,
        onActiveCardChanged: @escaping @MainActor (PhoneCard?) -> Void
    ) -> Body
}

/// Default M4A placeholder for `CrewOrbitSlotProviding` until M4B plugs in M3B's Metal renderer.
public struct M4ACrewOrbitPlaceholder: CrewOrbitSlotProviding {
    public init() {}

    public func makeCrewOrbitView(
        session: ReadOnlySession,
        cardsVisible: Bool,
        onSelectTask: @escaping @MainActor (String) -> Void
    ) -> some View {
        M4ACrewOrbitStageView(session: session, cardsVisible: cardsVisible)
    }
}

private struct M4ACrewOrbitStageView: View {
    let session: ReadOnlySession
    let cardsVisible: Bool

    var body: some View {
        ZStack {
            Circle()
                .strokeBorder(PhoneTheme.wireDim.opacity(0.45), lineWidth: 1)
                .frame(width: 220, height: 220)
            Circle()
                .fill(PhoneTheme.accentDim)
                .frame(width: 68, height: 68)
                .overlay {
                    Circle().strokeBorder(PhoneTheme.wire, lineWidth: 1.5)
                }
            if session.firstmateBusy {
                Circle()
                    .strokeBorder(PhoneTheme.hot, lineWidth: 2)
                    .frame(width: 96, height: 96)
            }
        }
        .frame(width: DesignTokens.mateFrame, height: DesignTokens.mateFrame)
        .accessibilityIdentifier("crew-orbit-slot")
        .accessibilityLabel(cardsVisible ? "Working" : "Null state") // i18n-exempt: matches HomeScreen screenLabel
    }
}

/// Default M4A placeholder for `CardStackSlotProviding` until M4B plugs in M3C's `CardWebView`.
public struct M4ACardStackPlaceholder: CardStackSlotProviding {
    public init() {}

    public func makeCardStackView(
        session: ReadOnlySession,
        dispatcher: CommandDispatcher,
        onActiveCardChanged: @escaping @MainActor (PhoneCard?) -> Void
    ) -> some View {
        M4ACardStackStageView(session: session, onActiveCardChanged: onActiveCardChanged)
    }
}

private struct M4ACardStackStageView: View {
    let session: ReadOnlySession
    let onActiveCardChanged: @MainActor (PhoneCard?) -> Void

    var body: some View {
        let stack = session.stack
        Group {
            if let top = stack.first {
                VStack(alignment: .leading, spacing: DesignTokens.space3) {
                    Text(top.title)
                        .font(DesignTokens.headline)
                        .foregroundStyle(PhoneTheme.text)
                    Text("\(stack.count)")
                        .font(DesignTokens.micro)
                        .foregroundStyle(PhoneTheme.muted)
                }
                .padding(DesignTokens.space4)
                .frame(maxWidth: DesignTokens.promptColumnWidth, alignment: .leading)
                .background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                        .strokeBorder(PhoneTheme.line)
                }
                .onAppear { onActiveCardChanged(top) }
                .onChange(of: top.id) { _, _ in onActiveCardChanged(top) }
            } else {
                Color.clear
                    .frame(height: 0)
                    .onAppear { onActiveCardChanged(nil) }
            }
        }
        .onChange(of: stack.first?.id) { _, _ in
            onActiveCardChanged(stack.first)
        }
        .accessibilityIdentifier("card-stack-slot")
    }
}
