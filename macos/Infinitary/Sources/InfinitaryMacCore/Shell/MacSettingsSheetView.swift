import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Native macOS Settings sheet opened from `⌘,`, the app menu (`Infinitary → Settings…`), and the top bar button.
@MainActor
public struct MacSettingsSheetView: View {
    public enum Section: String, CaseIterable, Identifiable {
        case appearance
        case accounts
        case voice
        case computer

        public var id: String { rawValue }
    }

    public let appearance: PhoneAppearance
    public let localDoor: LocalDoorController
    public let gateStore: FirstRunGateStore
    public let voiceController: VoiceController
    public let dispatcher: CommandDispatcher
    public let focusRouter: FocusRouter
    public let launchConfig: AppLaunchConfig
    public let onClose: @MainActor () -> Void

    @State private var selectedSection: Section = .appearance
    @State private var phoneSettings: PhoneSettings?
    @State private var saveError: String?

    public init(
        appearance: PhoneAppearance,
        localDoor: LocalDoorController,
        gateStore: FirstRunGateStore,
        voiceController: VoiceController,
        dispatcher: CommandDispatcher,
        focusRouter: FocusRouter,
        launchConfig: AppLaunchConfig,
        onClose: @escaping @MainActor () -> Void
    ) {
        self.appearance = appearance
        self.localDoor = localDoor
        self.gateStore = gateStore
        self.voiceController = voiceController
        self.dispatcher = dispatcher
        self.focusRouter = focusRouter
        self.launchConfig = launchConfig
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sidebar
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: DesignTokens.space4) {
                        switch selectedSection {
                        case .appearance:
                            appearanceSection
                        case .accounts:
                            accountsSection
                        case .voice:
                            voiceSection
                        case .computer:
                            computerSection
                        }
                    }
                    .padding(DesignTokens.space5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(minWidth: 680, minHeight: 500)
        .background(PhoneTheme.background)
        .onExitCommand(perform: onClose)
        .task {
            let settings = PhoneSettings(session: localDoor.session)
            phoneSettings = settings
            await settings.refresh()
        }
        .accessibilityIdentifier("mac-settings-sheet") // i18n-exempt: accessibility identifier
    }

    private var header: some View {
        HStack {
            Text(PhoneMessages.commandSettingsOpen())
                .font(DesignTokens.headline)
                .foregroundStyle(PhoneTheme.text)
            Spacer()
            Button(PhoneMessages.settingsAddProjectClose(), action: onClose)
                .buttonStyle(PhoneChoiceStyle(.secondary))
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("mac-settings-close") // i18n-exempt: accessibility identifier
        }
        .padding(.horizontal, DesignTokens.space5)
        .padding(.vertical, DesignTokens.space3)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space1) {
            ForEach(Section.allCases) { section in
                let selected = selectedSection == section
                Button {
                    selectedSection = section
                } label: {
                    HStack(spacing: DesignTokens.space2) {
                        Image(systemName: iconName(for: section))
                            .frame(width: 16)
                        Text(label(for: section))
                            .font(DesignTokens.callout)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DesignTokens.space3)
                    .padding(.vertical, DesignTokens.space2)
                    .background(
                        selected ? PhoneTheme.accent.opacity(0.14) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .foregroundStyle(selected ? PhoneTheme.accent : PhoneTheme.text)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("settings-nav-\(section.rawValue)") // i18n-exempt: accessibility identifier
            }
            Spacer()
        }
        .padding(DesignTokens.space3)
        .frame(width: 196)
    }

    private var appearanceSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            Text(PhoneMessages.phoneSettingsTheme())
                .font(DesignTokens.headline)
                .foregroundStyle(PhoneTheme.text)

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: DesignTokens.space2)], spacing: DesignTokens.space2) {
                ForEach(appearance.looks, id: \.rawValue) { look in
                    let isSelected = appearance.look == look
                    Button {
                        appearance.look = look
                    } label: {
                        HStack {
                            Text(look.words)
                                .font(DesignTokens.callout)
                                .foregroundStyle(isSelected ? PhoneTheme.accent : PhoneTheme.text)
                            Spacer(minLength: 0)
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(DesignTokens.caption)
                                    .foregroundStyle(PhoneTheme.accent)
                            }
                        }
                        .padding(.horizontal, DesignTokens.space3)
                        .padding(.vertical, DesignTokens.space2)
                        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? PhoneTheme.accent : PhoneTheme.line)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(PhoneMessages.phoneSettingsTextSize())
                    .font(DesignTokens.headline)
                    .foregroundStyle(PhoneTheme.text)
                HStack(spacing: DesignTokens.space2) {
                    Button("-") { // i18n-exempt: zoom control symbol
                        dispatcher.dispatch(.sizeSmaller, focusRouter: focusRouter)
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                    Button("Reset") { // i18n-exempt: pending M4B catalog
                        dispatcher.dispatch(.sizeReset, focusRouter: focusRouter)
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                    Button("+") { // i18n-exempt: zoom control symbol
                        dispatcher.dispatch(.sizeLarger, focusRouter: focusRouter)
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                    Text("\(Int(dispatcher.textZoomDelta >= 0 ? dispatcher.textZoomDelta : dispatcher.textZoomDelta))") // i18n-exempt: numeric offset
                        .font(DesignTokens.mono)
                        .foregroundStyle(PhoneTheme.secondary)
                }
            }
        }
    }

    private var accountsSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            HStack {
                Text(PhoneMessages.settingsAccountsCount(count: gateStore.accounts.count))
                    .font(DesignTokens.headline)
                    .foregroundStyle(PhoneTheme.text)
                Spacer()
                Button("Refresh") { // i18n-exempt: pending M4B catalog
                    Task { await gateStore.refresh() }
                }
                .buttonStyle(PhoneChoiceStyle(.secondary))
            }

            if !gateStore.accounts.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                    ForEach(gateStore.accounts) { account in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(account.label)
                                    .font(DesignTokens.callout)
                                    .foregroundStyle(PhoneTheme.text)
                                Text(account.providerId)
                                    .font(DesignTokens.caption)
                                    .foregroundStyle(PhoneTheme.secondary)
                            }
                            Spacer()
                            Text(account.needsReauth == true
                                 ? PhoneMessages.accountsConnectNotSignedIn()
                                 : PhoneMessages.accountsConnectConnected(provider: account.providerId))
                                .font(DesignTokens.caption)
                                .foregroundStyle(account.needsReauth == true ? PhoneTheme.danger : PhoneTheme.ok)
                        }
                        .padding(DesignTokens.space3)
                        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                ForEach(gateStore.providers) { provider in
                    HStack {
                        Text(provider.name)
                            .font(DesignTokens.callout)
                            .foregroundStyle(PhoneTheme.text)
                        Spacer()
                        Button(provider.connected
                               ? PhoneMessages.accountsConnectAddAnother(provider: provider.name)
                               : PhoneMessages.accountsConnectOpenSignIn()) {
                            let authType = provider.authTypes.first ?? "oauth"
                            gateStore.startSignIn(provider: provider, authType: authType)
                        }
                        .buttonStyle(PhoneChoiceStyle(.secondary))
                        .disabled(gateStore.busyProviderId != nil)
                    }
                    .padding(DesignTokens.space3)
                    .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }

            if let notice = gateStore.notice {
                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                    Text(notice.message)
                        .font(DesignTokens.subheadline)
                        .foregroundStyle(PhoneTheme.text)
                    if let code = notice.userCode {
                        Text(code)
                            .font(DesignTokens.mono)
                            .foregroundStyle(PhoneTheme.accent)
                            .textSelection(.enabled)
                    }
                    if let url = notice.url, !url.isEmpty {
                        Button(PhoneMessages.accountsConnectBrowser()) {
                            _ = gateStore.openAuthURL(url)
                        }
                        .buttonStyle(PhoneChoiceStyle(.primary))
                    }
                }
                .padding(DesignTokens.space3)
                .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let prompt = gateStore.prompt {
                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                    Text(prompt.message)
                        .font(DesignTokens.subheadline)
                        .foregroundStyle(PhoneTheme.text)
                    if prompt.kind == "select", let options = prompt.options, !options.isEmpty {
                        ForEach(options) { option in
                            Button(option.label) {
                                Task { await gateStore.answerPrompt(option.id) }
                            }
                            .buttonStyle(PhoneChoiceStyle(.secondary))
                        }
                    }
                    Button(PhoneMessages.accountsConnectCancel()) {
                        Task { await gateStore.cancelSignIn() }
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }
                .padding(DesignTokens.space3)
                .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private var voiceSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space4) {
            Text("Voice & Dictation") // i18n-exempt: pending M4B catalog
                .font(DesignTokens.headline)
                .foregroundStyle(PhoneTheme.text)

            Toggle(isOn: Binding(
                get: { voiceController.dictationEnabled },
                set: { enabled in
                    voiceController.dictationEnabled = enabled
                    Task { await saveDictationSettings(enabled: enabled, key: voiceController.keyStateMachine.targetKey) }
                }
            )) {
                Text("Push-to-talk dictation") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.callout)
                    .foregroundStyle(PhoneTheme.text)
            }

            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("Hold key") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                HStack(spacing: DesignTokens.space2) {
                    ForEach(DictationKey.allCases, id: \.rawValue) { key in
                        let isSelected = voiceController.keyStateMachine.targetKey == key
                        Button(key.displayLabel) {
                            voiceController.keyStateMachine.targetKey = key
                            Task { await saveDictationSettings(enabled: voiceController.dictationEnabled, key: key) }
                        }
                        .buttonStyle(PhoneChoiceStyle(isSelected ? .primary : .secondary))
                    }
                }
            }

            HStack {
                Text(voiceController.voiceModelReady ? "WhisperKit model ready" : "WhisperKit model preparing") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(voiceController.voiceModelReady ? PhoneTheme.ok : PhoneTheme.secondary)
                Spacer()
                Button(PhoneMessages.shellVoiceOpenSettings()) {
                    voiceController.openMicSystemSettings()
                }
                .buttonStyle(PhoneChoiceStyle(.secondary))
            }

            if let saveError {
                Text(saveError)
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.danger)
            }
        }
    }

    private var computerSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space3) {
            Text(PhoneMessages.phoneSettingsComputerSummary(
                computer: localDoor.session.mac.name,
                reach: localDoor.session.reach
            ))
            .font(DesignTokens.headline)
            .foregroundStyle(PhoneTheme.text)

            Text(launchConfig.userDataDirectory.path)
                .font(DesignTokens.mono)
                .foregroundStyle(PhoneTheme.secondary)
                .textSelection(.enabled)

            if let phoneSettings, phoneSettings.read {
                VStack(alignment: .leading, spacing: DesignTokens.space2) {
                    summaryRow(PhoneMessages.panelSettingsIntelligence(), phoneSettings.intelligence?.summary)
                    summaryRow(PhoneMessages.commandSettingsAutomation(), phoneSettings.automation?.summary)
                    summaryRow(PhoneMessages.commandSettingsUsage(), phoneSettings.usage?.summary)
                    summaryRow("Projects", phoneSettings.projects?.summary) // i18n-exempt: pending M4B catalog
                    summaryRow(PhoneMessages.commandSettingsRunbooks(), phoneSettings.runbooks?.summary)
                }
            }
        }
    }

    @ViewBuilder
    private func summaryRow(_ title: String, _ summary: String?) -> some View {
        if let summary, !summary.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DesignTokens.callout)
                    .foregroundStyle(PhoneTheme.text)
                Text(summary)
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DesignTokens.space3)
            .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func iconName(for section: Section) -> String {
        switch section {
        case .appearance: "paintbrush"
        case .accounts: "person.2"
        case .voice: "mic"
        case .computer: "desktopcomputer"
        }
    }

    private func label(for section: Section) -> String {
        switch section {
        case .appearance: PhoneMessages.phoneSettingsAppearance()
        case .accounts: PhoneMessages.panelSettingsIntelligence()
        case .voice: "Voice" // i18n-exempt: pending M4B catalog
        case .computer: localDoor.session.mac.name
        }
    }

    private func saveDictationSettings(enabled: Bool, key: DictationKey) async {
        do {
            let payload: [String: Any] = ["enabled": enabled, "key": key.rawValue]
            _ = try await localDoor.session.homeRequest(.settingsDictationSet, args: [payload])
            saveError = nil
        } catch {
            saveError = error.localizedDescription
        }
    }
}
