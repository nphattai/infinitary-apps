import AppKit
import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Segmented tab when the window/panel is narrower than `~720pt` and the thread falls back to `in-place`.
public enum DesktopCardThreadTab: String, CaseIterable, Sendable {
    case card
    case thread
}

/// Registers a card reply or note comment field with `VoiceController.fieldRegistry`.
@MainActor
public final class DesktopCardDictationTarget: DictationFieldTarget {
    public let fieldID: DictationFieldID
    private let onInsert: @MainActor (String) -> Void
    private let onSubmit: @MainActor () async -> Void

    public init(
        fieldID: DictationFieldID,
        onInsert: @escaping @MainActor (String) -> Void,
        onSubmit: @escaping @MainActor () async -> Void
    ) {
        self.fieldID = fieldID
        self.onInsert = onInsert
        self.onSubmit = onSubmit
    }

    public func insertDictatedTranscript(_ text: String) {
        onInsert(text)
    }

    public func submitDictatedTurn() async {
        await onSubmit()
    }
}

/// Segmented `Card` / `Thread` toggle placed in the card head when `placement == .inPlace`.
public struct DesktopInPlaceThreadToggle: View {
    @Binding public var tab: DesktopCardThreadTab
    public let messageCount: Int

    public init(tab: Binding<DesktopCardThreadTab>, messageCount: Int) {
        self._tab = tab
        self.messageCount = messageCount
    }

    public var body: some View {
        HStack(spacing: 2) {
            pill(.card, label: PhoneCardCopy.threadCard, id: "thread-tab-card")
            pill(.thread, label: PhoneCardCopy.threadCount(messageCount), id: "thread-tab-thread")
        }
        .padding(2)
        .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(PhoneTheme.line)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("thread-in-place-toggle")
    }

    private func pill(_ target: DesktopCardThreadTab, label: String, id: String) -> some View {
        let selected = tab == target
        return Button {
            tab = target
        } label: {
            Text(label)
                .font(DesignTokens.micro)
                .foregroundStyle(selected ? PhoneTheme.text : PhoneTheme.secondary)
                .padding(.horizontal, DesignTokens.space2)
                .padding(.vertical, 4)
                .background(
                    selected ? PhoneTheme.surface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier(id)
    }
}

/// Side-by-side (or in-place) desktop card thread column (`EntrySurface.tsx` / `CardThread.tsx`).
/// Shares the card's unified container with a `1pt PhoneTheme.lineStrong` divider when `beside`,
/// and shares `ReplyRow` + footer actions below when live & `!secretAsk`.
public struct DesktopCardThreadView<FooterActions: View>: View {
    public let card: PhoneCard
    public let session: ReadOnlySession
    public let messages: [PhoneJSON]
    public let working: Bool
    public let isPast: Bool
    public let placement: DesktopThreadPlacement.Home
    public let takesReply: Bool
    public let takesNotes: Bool
    public let isSecretAsk: Bool
    @Binding public var reply: String
    @Binding public var notes: [PhoneJSON]
    @Binding public var photos: [PhonePhoto]
    @Binding public var files: [PastedTextItem]
    @Binding public var pointAt: Bool
    public let noteFailures: [String: String]
    public let canSendReply: Bool
    public let changing: Bool
    public let hostDrawn: Bool
    public let problem: String?
    public let voiceController: VoiceController?
    public let focusRouter: FocusRouter?
    public let replyFocusRequestSeq: Int
    public let onCollapse: @MainActor () -> Void
    public let onRevealNote: ((PhoneJSON) async -> CardWebHost.NoteReveal)?
    public let onEditNote: @MainActor (PhoneJSON) -> Void
    public let onRemoveNote: @MainActor (PhoneJSON) -> Void
    public let onSendReply: @MainActor () -> Void
    @ViewBuilder public let footerActions: () -> FooterActions

    @FocusState private var isReplyFocused: Bool
    @State private var dictationTarget: DesktopCardDictationTarget?
    @State private var intakeNotice: String?

    private let filePicker = SystemFilePicker()
    private let fileInspector = LocalFileInspector()

    public init(
        card: PhoneCard,
        session: ReadOnlySession,
        messages: [PhoneJSON],
        working: Bool,
        isPast: Bool,
        placement: DesktopThreadPlacement.Home,
        takesReply: Bool,
        takesNotes: Bool,
        isSecretAsk: Bool,
        reply: Binding<String>,
        notes: Binding<[PhoneJSON]>,
        photos: Binding<[PhonePhoto]>,
        files: Binding<[PastedTextItem]>,
        pointAt: Binding<Bool>,
        noteFailures: [String: String],
        canSendReply: Bool,
        changing: Bool,
        hostDrawn: Bool,
        problem: String?,
        voiceController: VoiceController?,
        focusRouter: FocusRouter?,
        replyFocusRequestSeq: Int,
        onCollapse: @escaping @MainActor () -> Void,
        onRevealNote: ((PhoneJSON) async -> CardWebHost.NoteReveal)?,
        onEditNote: @escaping @MainActor (PhoneJSON) -> Void,
        onRemoveNote: @escaping @MainActor (PhoneJSON) -> Void,
        onSendReply: @escaping @MainActor () -> Void,
        @ViewBuilder footerActions: @escaping () -> FooterActions
    ) {
        self.card = card
        self.session = session
        self.messages = messages
        self.working = working
        self.isPast = isPast
        self.placement = placement
        self.takesReply = takesReply
        self.takesNotes = takesNotes
        self.isSecretAsk = isSecretAsk
        self._reply = reply
        self._notes = notes
        self._photos = photos
        self._files = files
        self._pointAt = pointAt
        self.noteFailures = noteFailures
        self.canSendReply = canSendReply
        self.changing = changing
        self.hostDrawn = hostDrawn
        self.problem = problem
        self.voiceController = voiceController
        self.focusRouter = focusRouter
        self.replyFocusRequestSeq = replyFocusRequestSeq
        self.onCollapse = onCollapse
        self.onRevealNote = onRevealNote
        self.onEditNote = onEditNote
        self.onRemoveNote = onRemoveNote
        self.onSendReply = onSendReply
        self.footerActions = footerActions
    }

    public var body: some View {
        HStack(spacing: 0) {
            if placement == .beside {
                Rectangle()
                    .fill(PhoneTheme.lineStrong)
                    .frame(width: 1)
            }

            VStack(alignment: .leading, spacing: 0) {
                if placement == .beside {
                    header
                }

                PhoneThreadScroller(
                    messages: messages,
                    working: working,
                    bounce: .basedOnSize,
                    onHeight: { _ in },
                    onPhase: { _ in },
                    onNote: isPast ? nil : onRevealNote
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !isPast && (takesReply || !isSecretAsk) {
                    foot
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .onAppear { registerDictationTarget() }
        .onDisappear { unregisterDictationTarget() }
        .onChange(of: card.id) { oldID, newID in
            if !isPast {
                session.cardDrafts.typing(oldID, false)
            }
            if let existing = dictationTarget {
                voiceController?.fieldRegistry.unregister(.cardReply(oldID), target: existing)
                dictationTarget = nil
            }
            registerDictationTarget()
            if !isPast && isReplyFocused {
                session.cardDrafts.typing(newID, true)
                voiceController?.fieldRegistry.focusedField = .cardReply(newID)
            }
        }
        .onChange(of: isReplyFocused) { _, focused in
            if !isPast {
                session.cardDrafts.typing(card.id, focused)
                if focused {
                    voiceController?.fieldRegistry.focusedField = .cardReply(card.id)
                } else if let target = dictationTarget,
                          voiceController?.fieldRegistry.isTopTarget(target, for: .cardReply(card.id)) == true,
                          voiceController?.fieldRegistry.focusedField == .cardReply(card.id) {
                    voiceController?.fieldRegistry.focusedField = .main
                }
            }
        }
        .onChange(of: replyFocusRequestSeq) { _, _ in
            if takesReply && !isPast {
                isReplyFocused = true
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(isPast ? "past-card-thread" : "desktop-card-thread")
    }

    private var header: some View {
        HStack(spacing: DesignTokens.space2) {
            Text(PhoneMessages.cardThreadLabel().uppercased())
                .font(PhoneFont.micro)
                .tracking(PhoneFont.labelTracking)
                .foregroundStyle(PhoneTheme.secondary)
                .accessibilityIdentifier("thread-header-label")

            Spacer(minLength: 0)

            if !isPast {
                Button(action: onCollapse) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(PhoneTheme.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(PhoneMessages.cardThreadCollapse())
                .accessibilityLabel(PhoneMessages.cardThreadCollapse())
                .accessibilityIdentifier("thread-collapse")
            }
        }
        .padding(.leading, DesignTokens.space4)
        .padding(.trailing, DesignTokens.space2)
        .padding(.top, 10)
        .padding(.bottom, DesignTokens.space2)
    }

    private var foot: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            if let errorLine = problem ?? intakeNotice {
                Text(errorLine)
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.warning)
                    .accessibilityIdentifier("thread-reply-error")
            }

            if takesReply {
                replyRow
            }

            if placement == .beside && !isSecretAsk {
                footerActions()
            }
        }
        .padding(.horizontal, DesignTokens.space4)
        .padding(.top, DesignTokens.space2)
        .padding(.bottom, DesignTokens.space3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) {
            Rectangle().fill(PhoneTheme.line).frame(height: 1)
        }
    }

    private var replyRow: some View {
        VStack(alignment: .leading, spacing: DesignTokens.space2) {
            if !notes.isEmpty {
                PhoneQueuedNotes(
                    notes: notes,
                    disabled: changing,
                    onEdit: onEditNote,
                    onRemove: onRemoveNote,
                    failures: noteFailures
                )
            }

            if !photos.isEmpty {
                PhonePhotoChips(photos: $photos, identifier: "thread-reply-photo-chip")
            }

            if !files.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: DesignTokens.space2) {
                        ForEach(files) { item in
                            HStack(spacing: DesignTokens.space1) {
                                Image(systemName: "doc.text")
                                    .font(.system(size: 11))
                                    .foregroundStyle(PhoneTheme.secondary)
                                Text(item.title)
                                    .font(DesignTokens.caption)
                                    .foregroundStyle(PhoneTheme.text)
                                    .lineLimit(1)
                                Button {
                                    files.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(PhoneTheme.muted)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(PhoneMessages.phoneCommonCancel())
                            }
                            .padding(.horizontal, DesignTokens.space2)
                            .padding(.vertical, 4)
                            .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(PhoneTheme.line)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("thread-reply-file-chips")
            }

            HStack(alignment: .bottom, spacing: DesignTokens.space1) {
                if takesNotes {
                    Button {
                        pointAt.toggle()
                        if pointAt { isReplyFocused = false }
                    } label: {
                        PhoneSymbol.pointer.image
                            .resizable()
                            .frame(width: 16, height: 16)
                            .foregroundStyle(pointAt ? PhoneTheme.accent : PhoneTheme.secondary)
                            .frame(width: 28, height: 28)
                            .background {
                                if pointAt { Circle().fill(PhoneTheme.accentDim) }
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(PhoneCardCopy.pointAt)
                    .accessibilityLabel(PhoneCardCopy.pointAt)
                    .accessibilityAddTraits(pointAt ? .isSelected : [])
                    .accessibilityIdentifier("thread-point-at")
                    .disabled(changing || !hostDrawn)
                }

                Button {
                    Task { @MainActor in
                        await pickAttachments()
                    }
                } label: {
                    Image(systemName: "paperclip")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PhoneTheme.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(PhoneMessages.cardThreadAddFiles())
                .accessibilityLabel(PhoneMessages.cardThreadAddFiles())
                .accessibilityIdentifier("thread-add-files")
                .disabled(changing)

                TextField(PhoneCardCopy.replyHint, text: $reply, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(DesignTokens.body)
                    .foregroundStyle(PhoneTheme.text)
                    .lineLimit(1...5)
                    .padding(.vertical, 6)
                    .focused($isReplyFocused)
                    .accessibilityLabel(PhoneMessages.cardThreadReplyField())
                    .accessibilityIdentifier("thread-reply-field")
                    .onKeyPress(keys: [.return]) { press in
                        if press.modifiers.contains(.shift) {
                            return .ignored
                        }
                        if canSendReply {
                            onSendReply()
                        }
                        return .handled
                    }

                Button(action: onSendReply) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PhoneTheme.onAccent)
                        .frame(width: 28, height: 28)
                        .background(canSendReply ? PhoneTheme.accent : PhoneTheme.muted, in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canSendReply)
                .help(PhoneMessages.phoneCardsSendReply())
                .accessibilityLabel(PhoneMessages.phoneCardsSendReply())
                .accessibilityIdentifier("thread-send-reply")
            }
            .padding(.horizontal, DesignTokens.space2)
            .padding(.vertical, 2)
            .phoneInput()
            .infinitaryFocusRing(focused: isReplyFocused, cornerRadius: 22)
            .opacity(session.canChange ? 1 : 0.5)

            if reply.utf16.count > PhoneLimits.reply {
                Text(PhoneMessages.phoneCardsReplyTooLong(count: PhoneLimits.reply))
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.warning)
            }
        }
    }

    private func registerDictationTarget() {
        guard !isPast, takesReply, let voiceController else { return }
        if let existing = dictationTarget {
            voiceController.fieldRegistry.unregister(existing.fieldID, target: existing)
            dictationTarget = nil
        }
        let target = DesktopCardDictationTarget(
            fieldID: .cardReply(card.id),
            onInsert: { [self] transcript in
                let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                if reply.isEmpty {
                    reply = trimmed
                } else {
                    let separator = reply.last?.isWhitespace == true ? "" : " "
                    reply += separator + trimmed
                }
            },
            onSubmit: { [self] in
                if canSendReply {
                    onSendReply()
                }
            }
        )
        dictationTarget = target
        voiceController.fieldRegistry.register(target)
        if isReplyFocused {
            session.cardDrafts.typing(card.id, true)
            voiceController.fieldRegistry.focusedField = .cardReply(card.id)
        }
    }

    private func unregisterDictationTarget() {
        if !isPast {
            session.cardDrafts.typing(card.id, false)
        }
        if let target = dictationTarget {
            voiceController?.fieldRegistry.unregister(.cardReply(card.id), target: target)
            dictationTarget = nil
        }
    }

    private func pickAttachments() async {
        intakeNotice = nil
        let urls = await filePicker.pickFiles()
        for url in urls {
            let result = await fileInspector.inspect(url: url, allowFolderOffer: false)
            switch result {
            case .image(let item):
                do {
                    let photo = try PhonePhoto(bytes: item.data)
                    let sets = session.homeTakesPictureSets
                    guard PhonePictureBudget.takes(photo.data.count, held: photos.map(\.data.count), sets: sets) else {
                        intakeNotice = phonePicturesBudgetWords(sets: sets, failed: PhoneMessages.phoneCardsPhotoNotAdded())
                        continue
                    }
                    photos.append(photo)
                } catch {
                    intakeNotice = error.localizedDescription
                }
            case .pastedText(let item):
                if files.count < ComposerConstants.pasteFilesMax {
                    files.append(item)
                } else {
                    intakeNotice = ComposerNoticeKind.filesMax.message
                }
            case .refused(let kind):
                intakeNotice = kind.message
            case .pathInsertion(let path):
                reply = reply.isEmpty ? path : "\(reply) \(path)"
            case .folder:
                intakeNotice = ComposerNoticeKind.fileFolder.message
            }
        }
    }
}
