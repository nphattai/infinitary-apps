import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI
import UniformTypeIdentifiers

/// Desktop Composer pill (`VoiceInput.tsx` / `HomePrompt.tsx`) with chips, waveform, foot hints, and drop target.
public struct ComposerView: View {
    public let store: ComposerStore
    public let voiceController: VoiceController
    public let focusRouter: FocusRouter
    public let dictationKeyLabel: String
    public let onScrollCard: @MainActor (Int) -> Void

    @State private var isDropTargeted = false
    @State private var isComposerFocused = false
    @State private var textHeight: CGFloat = 34
    @State private var focusRequester: (@MainActor () -> Void)?

    public init(
        store: ComposerStore,
        voiceController: VoiceController,
        focusRouter: FocusRouter,
        dictationKeyLabel: String = "right ⌥",
        onScrollCard: @escaping @MainActor (Int) -> Void = { _ in }
    ) {
        self.store = store
        self.voiceController = voiceController
        self.focusRouter = focusRouter
        self.dictationKeyLabel = dictationKeyLabel
        self.onScrollCard = onScrollCard
    }

    private var showFootRow: Bool {
        store.isMultiLine || voiceController.isRecording || store.isSlashCommand || store.replacingAskId != nil || store.isOverLimit
    }

    private var showTextRow: Bool {
        !(voiceController.isRecording && store.draft.isEmpty)
    }

    private var maxEditorHeight: CGFloat {
        CGFloat(ComposerConstants.lineCap) * 22
    }

    public var body: some View {
        VStack(spacing: DesignTokens.space2) {
            VStack(alignment: .leading, spacing: DesignTokens.space2) {
                if store.replacingAskId != nil && !voiceController.isRecording {
                    HStack(spacing: DesignTokens.space2) {
                        Text(PhoneMessages.composerReplacesLast())
                            .font(DesignTokens.caption)
                            .foregroundStyle(PhoneTheme.accent)
                        Spacer()
                        Button {
                            store.dropReplacing()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(PhoneTheme.secondary)
                                .frame(width: 20, height: 20)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .focusEffectDisabled()
                        .accessibilityLabel(PhoneMessages.phoneCommonClose())
                        .accessibilityIdentifier("composer-replaces-dismiss") // i18n-exempt: accessibility identifier
                    }
                    .padding(.horizontal, DesignTokens.space3)
                }

                if store.hasChips {
                    chipRow
                }

                if showTextRow {
                    textRow
                }

                if showFootRow {
                    footRow
                }
            }
            .padding(.horizontal, DesignTokens.space3)
            .padding(.vertical, DesignTokens.space2)
            .frame(minHeight: DesignTokens.promptHeight)
            .frame(maxWidth: DesignTokens.promptColumnWidth)
            .background(Color.clear)
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.promptRadius, style: .continuous)
                    .strokeBorder(borderColor, lineWidth: 1)
            }
            .infinitaryFocusRing(
                focused: !store.isFirstRunGateOpen && (isComposerFocused || focusRouter.activeRegion == .composer),
                cornerRadius: DesignTokens.promptRadius
            )
            .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
                handleDrop(providers: providers)
            }
            .accessibilityIdentifier("composer-pill")

            if let notice = store.notice {
                HStack(spacing: DesignTokens.space2) {
                    Text(notice.message)
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.warning)
                    Button(PhoneMessages.shellComposerNoticeDismiss()) {
                        store.dismissNotice()
                    }
                    .buttonStyle(.plain)
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                }
                .accessibilityIdentifier("composer-notice")
            }

            VoiceNoticeView(voiceController: voiceController)
        }
        .onAppear {
            let mainTarget = MainComposerDictationTarget(store: store)
            voiceController.fieldRegistry.register(mainTarget)
            focusRouter.requestMainComposerFocus = {
                focusRequester?()
            }
        }
    }

    private var borderColor: Color {
        if isDropTargeted { return PhoneTheme.accent }
        if voiceController.isRecording || isComposerFocused { return PhoneTheme.lineStrong }
        return PhoneTheme.line
    }

    private var chipRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.space2) {
                ForEach(store.images) { img in
                    HStack(spacing: 6) {
                        if let nsImage = NSImage(data: img.data) {
                            Image(nsImage: nsImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 24, height: 24)
                                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        Text(img.name ?? PhoneMessages.uiVoiceImage())
                            .font(DesignTokens.caption)
                            .foregroundStyle(PhoneTheme.text)
                            .lineLimit(1)
                        Button {
                            store.removeImage(id: img.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PhoneTheme.line)
                    }
                }

                ForEach(store.pastes) { paste in
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text")
                            .foregroundStyle(PhoneTheme.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(paste.title)
                                .font(DesignTokens.caption)
                                .foregroundStyle(PhoneTheme.text)
                                .lineLimit(1)
                            Text(paste.subtitle)
                                .font(DesignTokens.micro)
                                .foregroundStyle(PhoneTheme.muted)
                        }
                        Button {
                            store.removePaste(id: paste.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PhoneTheme.line)
                    }
                }

                ForEach(store.pendingFiles) { pending in
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("\(pending.name) · \(PhoneMessages.filePreparing())")
                            .font(DesignTokens.caption)
                            .foregroundStyle(PhoneTheme.secondary)
                        Button {
                            store.cancelPendingFile(id: pending.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(PhoneTheme.surface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    private var textRow: some View {
        HStack(alignment: .bottom, spacing: ComposerConstants.rowGap) {
            if !voiceController.isRecording && !store.isFirstRunGateOpen {
                Button {
                    Task { await store.pickAndAttachFiles() }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(PhoneTheme.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(PhoneMessages.fileAdd())
                .accessibilityIdentifier("composer-add-files")
            }

            ComposerTextView(
                store: store,
                isRecording: voiceController.isRecording,
                isDisabled: store.isFirstRunGateOpen,
                placeholder: store.placeholder(
                    transcribing: voiceController.isTranscribing,
                    dictationEnabled: voiceController.dictationEnabled,
                    dictationKeyLabel: dictationKeyLabel,
                    composerFocused: isComposerFocused
                ),
                onSubmit: {
                    Task { @MainActor in _ = await store.submit() }
                },
                onScrollCard: onScrollCard,
                onDropTargeted: { targeted in
                    isDropTargeted = targeted && !store.isFirstRunGateOpen
                },
                onFocusChanged: { focused in
                    isComposerFocused = focused
                    if focused && !store.isFirstRunGateOpen {
                        focusRouter.activeRegion = .composer
                        voiceController.fieldRegistry.focusedField = .main
                    }
                },
                onHeightChanged: { h in
                    textHeight = min(maxEditorHeight, max(32, h))
                },
                onRegisterFocusRequester: { requester in
                    focusRequester = requester
                }
            )
            .frame(height: min(maxEditorHeight, textHeight))

            if !showFootRow && store.sendable {
                sendButton
            }
        }
    }

    private var footRow: some View {
        HStack(spacing: DesignTokens.space2) {
            if voiceController.isRecording {
                Button {
                    voiceController.abandonRecording()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PhoneTheme.danger)
                        .frame(width: 28, height: 28)
                        .background(PhoneTheme.surface, in: Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(PhoneMessages.uiVoiceAbandon())
                .accessibilityIdentifier("voice-abandon")

                WaveformView(levelSource: voiceController.liveLevel, barAreaHeight: 28)

                Button {
                    Task { @MainActor in _ = await voiceController.acceptRecording(held: false) }
                } label: {
                    Image(systemName: "checkmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PhoneTheme.ok)
                        .frame(width: 28, height: 28)
                        .background(PhoneTheme.surface, in: Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(PhoneMessages.uiVoiceAccept())
                .accessibilityIdentifier("voice-accept")

                Button {
                    Task { @MainActor in await voiceController.submitRecording() }
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PhoneTheme.onAccent)
                        .frame(width: ComposerConstants.sendSize, height: ComposerConstants.sendSize)
                        .background(PhoneTheme.accent, in: Circle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .accessibilityLabel(PhoneMessages.uiVoiceSubmit())
                .accessibilityIdentifier("voice-submit")
            } else {
                Text(footHintText)
                    .font(DesignTokens.caption)
                    .foregroundStyle(store.isOverLimit ? PhoneTheme.warning : PhoneTheme.muted)
                    .lineLimit(1)

                Spacer()

                switch store.limitBand {
                case .none:
                    EmptyView()
                case .near(let count, let max):
                    Text("\(count.formatted()) / \(max.formatted())")
                        .font(DesignTokens.micro)
                        .foregroundStyle(PhoneTheme.muted)
                case .over(let count, let max):
                    Text("\(count.formatted()) / \(max.formatted())")
                        .font(DesignTokens.micro)
                        .foregroundStyle(PhoneTheme.warning)
                }

                if store.sendable {
                    sendButton
                }
            }
        }
    }

    private var sendButton: some View {
        Button {
            Task { @MainActor in _ = await store.submit() }
        } label: {
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(PhoneTheme.onAccent)
                .frame(width: ComposerConstants.sendSize, height: ComposerConstants.sendSize)
                .background(PhoneTheme.accent, in: Circle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityLabel(PhoneMessages.uiVoiceSubmit())
        .accessibilityIdentifier("composer-send")
    }

    private var footHintText: String {
        if store.isOverLimit {
            return PhoneMessages.composerTooLongShorten()
        }
        if store.replacingAskId != nil {
            return "\(PhoneMessages.composerHintReplaces()) · \(PhoneMessages.composerHintSendsAsNew())"
        }
        if store.isSlashCommand {
            return PhoneMessages.composerHintFeedback(command: "/feedback")
        }
        return PhoneMessages.uiVoiceHint()
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard !store.isFirstRunGateOpen else { return false }
        let urlProviders = providers.filter { $0.canLoadObject(ofClass: URL.self) }
        guard !urlProviders.isEmpty else { return false }

        final class DropCollector: @unchecked Sendable {
            private let lock = NSLock()
            private var urls: [URL?]
            private var remaining: Int
            private let onComplete: @MainActor ([URL]) -> Void

            init(count: Int, onComplete: @escaping @MainActor ([URL]) -> Void) {
                self.urls = Array(repeating: nil, count: count)
                self.remaining = count
                self.onComplete = onComplete
            }

            func record(index: Int, url: URL?) {
                var completed: [URL]?
                lock.lock()
                urls[index] = url
                remaining -= 1
                if remaining == 0 {
                    completed = urls.compactMap { $0 }
                }
                lock.unlock()
                if let completed, !completed.isEmpty {
                    let callback = onComplete
                    Task { @MainActor in callback(completed) }
                }
            }
        }

        let storeRef = store
        let collector = DropCollector(count: urlProviders.count) { urls in
            Task { @MainActor in
                await storeRef.ingestFiles(urls, allowFolderOffer: true)
            }
        }
        for (idx, provider) in urlProviders.enumerated() {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                collector.record(index: idx, url: url)
            }
        }
        return true
    }
}

@MainActor
private final class MainComposerDictationTarget: DictationFieldTarget {
    let fieldID: DictationFieldID = .main
    private let store: ComposerStore

    init(store: ComposerStore) {
        self.store = store
    }

    func insertDictatedTranscript(_ text: String) {
        store.applyDictatedTranscript(text)
    }

    func submitDictatedTurn() async {
        _ = await store.submit()
    }
}
