import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Native SwiftUI `FirstRunGate` (`src/renderer/src/app/FirstRunGate.tsx`).
public struct FirstRunGateView: View {
    public let store: FirstRunGateStore
    @State private var remoteAddressInput = ""
    @State private var remotePasswordInput = ""
    @State private var remoteLinkInput = ""
    @State private var joinAddressInput = ""
    @State private var joinPasswordInput = ""
    @State private var copiedCommand: String?
    @FocusState private var focusedChoice: GateChoice?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(store: FirstRunGateStore) {
        self.store = store
    }

    public var body: some View {
        if store.shown {
            VStack(spacing: DesignTokens.space4) {
                if store.picked != .another {
                    Text(headingText)
                        .font(DesignTokens.displayGreeting)
                        .foregroundStyle(PhoneTheme.text)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("first-run-gate-title")
                }

                if let fresh = store.firstRun.freshCheck, !store.isConnecting {
                    freshCheckSection(fresh)
                } else if !store.isConnecting {
                    if store.picked == nil {
                        askWhereSection
                    } else {
                        backButton
                        switch store.picked {
                        case .here:
                            providerChipsSection
                        case .another:
                            anotherComputerSection
                        case .running:
                            runningComputerSection
                        case nil:
                            EmptyView()
                        }
                    }
                }

                if let error = store.error {
                    Text(error)
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.danger)
                        .multilineTextAlignment(.center)
                }

                if let methodProvider = store.methodChoiceProvider {
                    methodChoiceSection(methodProvider)
                }

                if store.notice != nil || store.prompt != nil {
                    authAsideSection
                } else if store.isConnecting, let busyId = store.busyProviderId {
                    let name = store.providers.first(where: { $0.id == busyId })?.name ?? busyId
                    Text(PhoneMessages.shellGateConnecting(name: name))
                        .font(DesignTokens.subheadline)
                        .foregroundStyle(PhoneTheme.secondary)
                }
            }
            .padding(.horizontal, DesignTokens.space5)
            .frame(maxWidth: DesignTokens.promptColumnWidth)
            .opacity(store.isOpen ? 1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: DesignTokens.durSlow), value: store.isOpen)
            .accessibilityIdentifier("first-run-gate")
        }
    }

    private var headingText: String {
        if let fresh = store.firstRun.freshCheck {
            return PhoneMessages.shellGateFreshCheckTitle(label: fresh.label)
        }
        if !store.storeHasAccounts {
            return PhoneMessages.shellGateHomeTitle()
        }
        return PhoneMessages.shellGateRecoveryTitle()
    }

    private var askWhereSection: some View {
        VStack(spacing: DesignTokens.space3) {
            if store.storeHasAccounts {
                Text("\(PhoneMessages.shellGateStillNeeds())\n\(PhoneMessages.shellGateStaysOn())")
                    .font(DesignTokens.subheadline)
                    .foregroundStyle(PhoneTheme.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Text(PhoneMessages.shellGateIntro())
                    .font(DesignTokens.subheadline)
                    .foregroundStyle(PhoneTheme.secondary)
                    .multilineTextAlignment(.center)
            }

            Text(PhoneMessages.shellGateWhere())
                .font(DesignTokens.subheadline)
                .foregroundStyle(PhoneTheme.secondary)

            HStack(alignment: .top, spacing: DesignTokens.space3) {
                ForEach(GateChoice.allCases) { choice in
                    choiceCard(choice)
                }
            }
            .onKeyPress(.rightArrow) { moveChoice(by: 1); return .handled }
            .onKeyPress(.leftArrow) { moveChoice(by: -1); return .handled }
            .onKeyPress(.downArrow) { moveChoice(by: 1); return .handled }
            .onKeyPress(.upArrow) { moveChoice(by: -1); return .handled }

            Text(PhoneMessages.shellGateMoveLater())
                .font(DesignTokens.caption)
                .foregroundStyle(PhoneTheme.muted)
        }
    }

    private func choiceCard(_ choice: GateChoice) -> some View {
        let title: String
        let sub: String
        switch choice {
        case .here:
            title = PhoneMessages.shellGateChoiceHere()
            sub = PhoneMessages.shellGateChoiceHereSub()
        case .another:
            title = PhoneMessages.shellGateChoiceAnother()
            sub = PhoneMessages.shellGateChoiceAnotherSub()
        case .running:
            title = PhoneMessages.shellGateChoiceRunning()
            sub = PhoneMessages.shellGateChoiceRunningSub()
        }

        return Button {
            store.pick(choice)
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.space1) {
                Text(title)
                    .font(DesignTokens.headline)
                    .foregroundStyle(PhoneTheme.text)
                Text(sub)
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DesignTokens.space3)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)
            .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                    .strokeBorder(PhoneTheme.line)
            }
        }
        .buttonStyle(.plain)
        .focused($focusedChoice, equals: choice)
        .infinitaryFocusRing(focused: focusedChoice == choice, cornerRadius: DesignTokens.controlRadius)
        .accessibilityIdentifier("gate-choice-\(choice.rawValue)")
    }

    private var backButton: some View {
        HStack {
            Button {
                store.pick(nil)
            } label: {
                Text("‹ \(PhoneMessages.shellGateBack())")
                    .font(DesignTokens.subheadline)
                    .foregroundStyle(PhoneTheme.secondary)
            }
            .buttonStyle(.plain)
            .focusEffectDisabled()
            .accessibilityIdentifier("gate-back")
            Spacer()
        }
    }

    private var providerChipsSection: some View {
        VStack(spacing: DesignTokens.space3) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: DesignTokens.space2)], spacing: DesignTokens.space2) {
                ForEach(store.providers) { provider in
                    Button {
                        store.connect(provider: provider)
                    } label: {
                        HStack(spacing: 6) {
                            Text(provider.name)
                                .font(DesignTokens.callout)
                                .foregroundStyle(provider.unavailable == nil ? PhoneTheme.text : PhoneTheme.muted)
                            if provider.connected {
                                Circle()
                                    .fill(PhoneTheme.ok)
                                    .frame(width: 6, height: 6)
                            }
                        }
                        .padding(.horizontal, DesignTokens.space3)
                        .padding(.vertical, DesignTokens.space2)
                        .frame(maxWidth: .infinity)
                        .background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                                .strokeBorder(PhoneTheme.line)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(provider.unavailable != nil || store.busyProviderId != nil)
                    .focusEffectDisabled()
                    .accessibilityIdentifier("provider-chip-\(provider.id)")
                }
            }
        }
    }

    private func freshCheckSection(_ fresh: FreshCheck) -> some View {
        VStack(spacing: DesignTokens.space3) {
            if let checkError = store.freshCheckError {
                Text(checkError)
                    .font(DesignTokens.subheadline)
                    .foregroundStyle(PhoneTheme.danger)
            } else {
                Text(PhoneMessages.shellGateFreshCheckLine(count: fresh.models.count, label: fresh.label))
                    .font(DesignTokens.subheadline)
                    .foregroundStyle(PhoneTheme.secondary)
            }
            Button {
                Task { await store.recheckFresh(fresh) }
            } label: {
                Text(store.checkingFresh ? PhoneMessages.shellGateFreshCheckPending() : PhoneMessages.shellGateFreshCheckAction())
            }
            .buttonStyle(PhoneChoiceStyle(.primary))
            .disabled(store.checkingFresh)
        }
    }

    private var anotherComputerSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space3) {
            if store.byCommands {
                Text(PhoneMessages.shellGateCommandsHead())
                    .font(DesignTokens.headline)
                    .foregroundStyle(PhoneTheme.text)
                commandRow(label: PhoneMessages.shellGateCommandsStart(), command: "infinitary start")
                commandRow(label: PhoneMessages.shellGateCommandsLink(), command: "infinitary link")
                HStack {
                    Button(PhoneMessages.devicesJoinPasteChip()) {
                        store.pick(.running)
                        store.joinPasteMode = true
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))
                    Button(PhoneMessages.devicesJoinCancel()) {
                        store.byCommands = false
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }
            } else {
                TextField("user@mac-hostname.local", text: $remoteAddressInput) // i18n-exempt: address placeholder
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button(PhoneMessages.devicesJoinContinue()) {
                        let addr = remoteAddressInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !addr.isEmpty else { return }
                        Task { await store.setupHomeAt(address: addr) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))
                    .disabled(store.homeAtBusy)

                    Button(PhoneMessages.shellGateCommandsHead()) {
                        store.byCommands = true
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }

                if let answer = store.homeAtAnswer {
                    homeAtAnswerSection(answer)
                }
            }
        }
        .padding(DesignTokens.space4)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                .strokeBorder(PhoneTheme.line)
        }
    }

    @ViewBuilder
    private func homeAtAnswerSection(_ answer: HomeAtAnswer) -> some View {
        switch answer {
        case .confirm(let address, let line):
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("Verify SSH key for \(address):") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                Text(line)
                    .font(DesignTokens.mono)
                    .foregroundStyle(PhoneTheme.text)
                    .textSelection(.enabled)
                HStack {
                    Button(PhoneMessages.devicesJoinContinue()) {
                        Task { await store.setupHomeAt(address: address, confirm: line) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))
                    .disabled(store.homeAtBusy)
                    Button(PhoneMessages.devicesJoinCancel()) {
                        Task { await store.cancelHomeAt(address: address) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }
            }
        case .password(let address, let user, let wrong):
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(wrong
                     ? "Incorrect password for \(user ?? address). Try again:" // i18n-exempt: pending M4B catalog
                     : "Password for \(user ?? address):") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(wrong ? PhoneTheme.danger : PhoneTheme.secondary)
                SecureField("Password", text: $remotePasswordInput) // i18n-exempt: password placeholder
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button(PhoneMessages.devicesJoinContinue()) {
                        let pw = remotePasswordInput
                        remotePasswordInput = ""
                        Task { await store.setupHomeAt(address: address, password: pw) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))
                    .disabled(store.homeAtBusy || remotePasswordInput.isEmpty)
                    Button(PhoneMessages.devicesJoinCancel()) {
                        remotePasswordInput = ""
                        Task { await store.cancelHomeAt(address: address) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }
            }
        case .account(let address, let name):
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("Create an ordinary infinitary account on \(name)?") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                HStack {
                    Button(PhoneMessages.devicesJoinContinue()) {
                        Task { await store.setupHomeAt(address: address, account: true) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))
                    .disabled(store.homeAtBusy)
                    Button(PhoneMessages.devicesJoinCancel()) {
                        Task { await store.cancelHomeAt(address: address) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }
            }
        case .runs(let address, let name):
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("Infinitary is already running on \(name) (\(address)).") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                Button("Connect instead") { // i18n-exempt: pending M4B catalog
                    joinAddressInput = address
                    store.pick(.running)
                    Task { await store.linkAt(address: address) }
                }
                .buttonStyle(PhoneChoiceStyle(.primary))
            }
        case .refused(let reason, let step, let name, let missing, _, _):
            VStack(alignment: .leading, spacing: DesignTokens.space1) {
                Text("Stopped at \(step)\(name.map { " on \($0)" } ?? ""): \(reason)") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.danger)
                if let missing, !missing.isEmpty {
                    Text("Missing: \(missing.joined(separator: ", "))") // i18n-exempt: pending M4B catalog
                        .font(DesignTokens.micro)
                        .foregroundStyle(PhoneTheme.secondary)
                }
            }
        case .started(let address, let name, _, let lingerOff, let waitsForLogin, _):
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("Started Infinitary on \(name) (\(address)).") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.ok)
                if lingerOff || waitsForLogin {
                    Text(waitsForLogin ? "Starts on next login." : "Linger is off; stays active while logged in.") // i18n-exempt: pending M4B catalog
                        .font(DesignTokens.micro)
                        .foregroundStyle(PhoneTheme.secondary)
                }
                Button("Connect now") { // i18n-exempt: pending M4B catalog
                    joinAddressInput = address
                    store.pick(.running)
                    Task { await store.linkAt(address: address) }
                }
                .buttonStyle(PhoneChoiceStyle(.primary))
            }
        }
    }

    private var runningComputerSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space3) {
            Text(PhoneMessages.devicesJoinPasteAnother())
                .font(DesignTokens.subheadline)
                .foregroundStyle(PhoneTheme.secondary)
            TextField("infinitary://join?...", text: $remoteLinkInput) // i18n-exempt: URL scheme placeholder
                .textFieldStyle(.roundedBorder)

            Divider()

            HStack(spacing: DesignTokens.space2) {
                TextField("user@mac-hostname.local", text: $joinAddressInput) // i18n-exempt: address placeholder
                    .textFieldStyle(.roundedBorder)
                Button(PhoneMessages.devicesJoinContinue()) {
                    let addr = joinAddressInput.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !addr.isEmpty else { return }
                    Task { await store.linkAt(address: addr) }
                }
                .buttonStyle(PhoneChoiceStyle(.primary))
                .disabled(store.linkAtBusy || joinAddressInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("gate-join-address")
            }

            if !store.nearbyMacs.isEmpty {
                ForEach(store.nearbyMacs) { mac in
                    let resolved = mac.address(forUser: store.nearbyUser)
                    Button {
                        joinAddressInput = resolved
                    } label: {
                        Text("\(mac.name) (\(resolved))")
                            .font(DesignTokens.caption)
                            .foregroundStyle(PhoneTheme.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            if let linkAnswer = store.linkAtAnswer {
                linkAtAnswerSection(linkAnswer)
            }
        }
        .padding(DesignTokens.space4)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                .strokeBorder(PhoneTheme.line)
        }
        .onAppear {
            Task { await store.refreshNearby(true) }
        }
        .onDisappear {
            Task { await store.refreshNearby(false) }
        }
    }

    @ViewBuilder
    private func linkAtAnswerSection(_ answer: LinkAtAnswer) -> some View {
        switch answer {
        case .confirm(let address, let line):
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text("Verify SSH key for \(address):") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                Text(line)
                    .font(DesignTokens.mono)
                    .foregroundStyle(PhoneTheme.text)
                HStack {
                    Button(PhoneMessages.devicesJoinContinue()) {
                        Task { await store.linkAt(address: address, confirm: line) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))
                    Button(PhoneMessages.devicesJoinCancel()) {
                        store.clearLinkAt()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }
            }
        case .password(let address, let user, let wrong):
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                Text(wrong
                     ? "Incorrect password for \(user ?? address)." // i18n-exempt: pending M4B catalog
                     : "Password for \(user ?? address):") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(wrong ? PhoneTheme.danger : PhoneTheme.secondary)
                SecureField("Password", text: $joinPasswordInput) // i18n-exempt: password placeholder
                    .textFieldStyle(.roundedBorder)
                HStack {
                    Button(PhoneMessages.devicesJoinContinue()) {
                        let pw = joinPasswordInput
                        joinPasswordInput = ""
                        Task { await store.linkAt(address: address, password: pw) }
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))
                    .disabled(joinPasswordInput.isEmpty)
                    Button(PhoneMessages.devicesJoinCancel()) {
                        joinPasswordInput = ""
                        store.clearLinkAt()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }
            }
        case .link(let link, let host):
            VStack(alignment: .leading, spacing: DesignTokens.space1) {
                Text("Link ready\(host.map { " for \($0)" } ?? "").") // i18n-exempt: pending M4B catalog
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.ok)
                Text(link)
                    .font(DesignTokens.mono)
                    .foregroundStyle(PhoneTheme.text)
                    .lineLimit(2)
                    .onAppear {
                        remoteLinkInput = link
                    }
            }
        case .refused(let reason, _):
            Text("Could not join: \(reason)") // i18n-exempt: pending M4B catalog
                .font(DesignTokens.caption)
                .foregroundStyle(PhoneTheme.danger)
        }
    }

    private func methodChoiceSection(_ provider: ProviderView) -> some View {
        VStack(spacing: DesignTokens.space3) {
            Text(PhoneMessages.accountsConnectHow(provider: provider.name))
                .font(DesignTokens.headline)
                .foregroundStyle(PhoneTheme.text)
            HStack(spacing: DesignTokens.space2) {
                Button(PhoneMessages.accountsConnectBrowser()) {
                    store.startSignIn(provider: provider, authType: "oauth")
                }
                .buttonStyle(PhoneChoiceStyle(.primary))
                Button("API key") { // i18n-exempt: auth choice
                    store.startSignIn(provider: provider, authType: "api_key")
                }
                .buttonStyle(PhoneChoiceStyle(.secondary))
                Button(PhoneMessages.accountsConnectCancel()) {
                    store.methodChoiceProvider = nil
                }
                .buttonStyle(PhoneChoiceStyle(.secondary))
            }
        }
        .padding(DesignTokens.space4)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
    }

    private var authAsideSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space3) {
            if let notice = store.notice {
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
                    VStack(alignment: .leading, spacing: DesignTokens.space2) {
                        Text(url)
                            .font(DesignTokens.mono)
                            .foregroundStyle(PhoneTheme.secondary)
                            .lineLimit(2)
                            .textSelection(.enabled)
                        Button(PhoneMessages.accountsConnectBrowser()) {
                            _ = store.openAuthURL(url)
                        }
                        .buttonStyle(PhoneChoiceStyle(.secondary))
                        .accessibilityIdentifier("auth-notice-open-url")
                    }
                }
            }
            if let prompt = store.prompt {
                Text(prompt.message)
                    .font(DesignTokens.subheadline)
                    .foregroundStyle(PhoneTheme.text)
                if prompt.kind == "select", let options = prompt.options, !options.isEmpty {
                    VStack(alignment: .leading, spacing: DesignTokens.space2) {
                        ForEach(options) { option in
                            Button {
                                Task { await store.answerPrompt(option.id) }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.label)
                                        .font(DesignTokens.callout)
                                        .foregroundStyle(PhoneTheme.text)
                                    if let desc = option.description, !desc.isEmpty {
                                        Text(desc)
                                            .font(DesignTokens.caption)
                                            .foregroundStyle(PhoneTheme.secondary)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(PhoneChoiceStyle(.secondary))
                            .accessibilityIdentifier("auth-prompt-option-\(option.id)")
                        }
                        Button(PhoneMessages.accountsConnectCancel()) {
                            Task { await store.answerPrompt(nil) }
                        }
                        .buttonStyle(PhoneChoiceStyle(.secondary))
                    }
                } else {
                    if prompt.kind == "secret" {
                        SecureField(prompt.placeholder ?? "", text: Binding(
                            get: { store.promptValue },
                            set: { store.promptValue = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let val = store.promptValue
                            Task { await store.answerPrompt(val) }
                        }
                    } else {
                        TextField(prompt.placeholder ?? "", text: Binding(
                            get: { store.promptValue },
                            set: { store.promptValue = $0 }
                        ))
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let val = store.promptValue
                            Task { await store.answerPrompt(val) }
                        }
                    }
                    HStack {
                        Button(PhoneMessages.accountsConnectSubmit()) {
                            let val = store.promptValue
                            Task { await store.answerPrompt(val) }
                        }
                        .buttonStyle(PhoneChoiceStyle(.primary))
                        Button(PhoneMessages.accountsConnectCancel()) {
                            Task { await store.answerPrompt(nil) }
                        }
                        .buttonStyle(PhoneChoiceStyle(.secondary))
                    }
                }
            } else {
                Button(PhoneMessages.accountsConnectCancel()) {
                    Task { await store.cancelSignIn() }
                }
                .buttonStyle(PhoneChoiceStyle(.secondary))
            }
        }
        .padding(DesignTokens.space4)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DesignTokens.cardRadius, style: .continuous)
                .strokeBorder(PhoneTheme.line)
        }
    }

    private func commandRow(label: String, command: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(DesignTokens.caption)
                .foregroundStyle(PhoneTheme.secondary)
            HStack {
                Text(command)
                    .font(DesignTokens.mono)
                    .foregroundStyle(PhoneTheme.text)
                Spacer()
                Button(copiedCommand == command ? PhoneMessages.settingsDevicesCopied() : "Copy") { // i18n-exempt: pending M4B catalog
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copiedCommand = command
                }
                .buttonStyle(PhoneChoiceStyle(.secondary))
            }
        }
    }

    private func moveChoice(by step: Int) {
        let all = GateChoice.allCases
        let currentIndex = focusedChoice.flatMap { all.firstIndex(of: $0) } ?? 0
        let nextIndex = (currentIndex + step + all.count) % all.count
        focusedChoice = all[nextIndex]
    }
}

private extension FirstRunGateStore {
    var storeHasAccounts: Bool { !accounts.isEmpty }
}
