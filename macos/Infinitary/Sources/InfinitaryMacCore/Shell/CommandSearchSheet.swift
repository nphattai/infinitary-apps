import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Keyboard-accessible `⌘K` Command Search sheet (`docs/keyboard.md`).
public struct CommandSearchSheet: View {
    @Binding public var isPresented: Bool
    public let dispatcher: CommandDispatcher
    public let focusRouter: FocusRouter

    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var searchFocused: Bool

    public init(isPresented: Binding<Bool>, dispatcher: CommandDispatcher, focusRouter: FocusRouter) {
        self._isPresented = isPresented
        self.dispatcher = dispatcher
        self.focusRouter = focusRouter
    }

    private var results: [KeyboardCommandSpec] {
        KeyboardCommandCatalog.search(query)
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DesignTokens.space2) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(PhoneTheme.secondary)
                TextField(PhoneMessages.commandCommandsSearch(), text: $query)
                    .textFieldStyle(.plain)
                    .font(DesignTokens.body)
                    .foregroundStyle(PhoneTheme.text)
                    .focused($searchFocused)
                    .onSubmit { runSelected() }
                Button(action: { isPresented = false }) {
                    Text("Esc") // i18n-exempt: keycap label
                        .font(DesignTokens.micro)
                        .foregroundStyle(PhoneTheme.muted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .overlay {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(PhoneTheme.line)
                        }
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
            }
            .padding(DesignTokens.space3)

            Divider().overlay(PhoneTheme.line)

            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(Array(results.enumerated()), id: \.element.id) { index, spec in
                        let refusal = KeyboardCommandCatalog.refusalReason(
                            for: spec,
                            hasActiveCard: focusRouter.activeCardPresent,
                            gateOpen: focusRouter.gateOpen,
                            viewerOpen: focusRouter.isViewerOpen
                        )
                        Button {
                            selectedIndex = index
                            run(spec)
                        } label: {
                            HStack(spacing: DesignTokens.space3) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(spec.title)
                                        .font(DesignTokens.callout)
                                        .foregroundStyle(refusal == nil ? PhoneTheme.text : PhoneTheme.muted)
                                    Text(refusal ?? spec.description)
                                        .font(DesignTokens.caption)
                                        .foregroundStyle(refusal == nil ? PhoneTheme.secondary : PhoneTheme.warning)
                                }
                                Spacer()
                                if let chord = spec.defaultChords.first {
                                    Text(chord.label)
                                        .font(DesignTokens.micro)
                                        .foregroundStyle(PhoneTheme.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(PhoneTheme.raised, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                }
                            }
                            .padding(.horizontal, DesignTokens.space3)
                            .padding(.vertical, DesignTokens.space2)
                            .background(
                                index == selectedIndex ? PhoneTheme.accentDim : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .infinitaryFocusRing(focused: index == selectedIndex, cornerRadius: 8)
                    }
                }
                .padding(DesignTokens.space2)
            }
            .frame(maxHeight: 320)
        }
        .frame(width: 500)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                .strokeBorder(PhoneTheme.lineStrong)
        }
        .shadow(color: Color.black.opacity(0.45), radius: 24, y: 12)
        .onAppear {
            selectedIndex = 0
            searchFocused = true
            focusRouter.isCommandSearchOpen = true
        }
        .onDisappear {
            focusRouter.isCommandSearchOpen = false
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onKeyPress(.upArrow) {
            if !results.isEmpty {
                selectedIndex = (selectedIndex - 1 + results.count) % results.count
            }
            return .handled
        }
        .onKeyPress(.downArrow) {
            if !results.isEmpty {
                selectedIndex = (selectedIndex + 1) % results.count
            }
            return .handled
        }
        .onKeyPress(.escape) {
            isPresented = false
            return .handled
        }
        .accessibilityIdentifier("command-search-sheet")
    }

    private func runSelected() {
        guard results.indices.contains(selectedIndex) else { return }
        run(results[selectedIndex])
    }

    private func run(_ spec: KeyboardCommandSpec) {
        isPresented = false
        dispatcher.dispatch(spec.id, focusRouter: focusRouter)
    }
}
