import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// INF-3887: the phone's log reader, the twin of the desktop's. A merge card names each proof log by one line, its name
/// and size; a tap on it opens the log's text here, read from the Mac by its kept name, never written into the card.
struct CardLogView: View {
    let presentation: PhoneJSON
    let session: ReadOnlySession
    @State private var text: String?
    @State private var blocks: [String] = []
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    private var name: String { presentation["name"].text ?? "" }
    var body: some View {
        NavigationStack {
            Group {
                if let text {
                    // One Text holding a whole log draws nothing past the size a drawn layer may reach, so the log is
                    // drawn in short blocks, each laid out only as it scrolls into view.
                    ScrollView([.vertical]) {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(blocks.indices, id: \.self) { index in
                                Text(blocks[index])
                                    .font(PhoneFont.mono)
                                    .foregroundStyle(PhoneTheme.text)
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .accessibilityIdentifier("card-log-block")
                            }
                        }
                        .padding(PhoneTheme.space4)
                    }
                    .background(PhoneTheme.surface)
                    .accessibilityIdentifier("card-log-text")
                } else if let failure {
                    VStack(spacing: PhoneTheme.space3) {
                        Text(failure).font(PhoneFont.callout).foregroundStyle(PhoneTheme.warning).multilineTextAlignment(.center)
                        Button(PhoneMessages.uiLogReaderRetry()) { Task { await load() } }
                    }.padding(PhoneTheme.space4)
                } else { ProgressView(PhoneMessages.uiLogReaderReading()) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // The size sits in its own bar under the text, so it never covers a line of the log.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                Text(PhoneLogSize.words(text.map { $0.utf8.count } ?? Int(presentation["bytes"].numeric ?? 0)))
                    .font(PhoneFont.micro).foregroundStyle(PhoneTheme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, PhoneTheme.space2)
                    .background(PhoneTheme.surface)
                    .overlay(alignment: .top) { Rectangle().fill(PhoneTheme.line).frame(height: 1) }
                    .accessibilityIdentifier("card-log-size")
            }
            .background(PhoneTheme.background)
            .phoneTitle(name.isEmpty ? PhoneMessages.uiLogReaderUntitled() : name)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button(PhoneMessages.uiLogReaderDone()) { dismiss() } }
            }
        }
        .task { await load() }
    }
    private func load() async {
        guard let source = presentation["src"].text, let url = URL(string: source) else { return }
        failure = nil
        do {
            let (bytes, _) = try await CardAssets(session: session).load(url)
            try Task.checkCancellation()
            guard let read = String(data: bytes, encoding: .utf8) else { throw PhoneError.invalidReply }
            blocks = PhoneLogBlocks.split(read)
            text = read
        } catch { if !Task.isCancelled { failure = PhoneMessages.uiLogReaderUnreachable() } }
    }
}
