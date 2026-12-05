import InfinitaryKit
import InfinitaryUI
import SwiftUI

/// Renders first-use WhisperKit model consent (`1.6 GB`), download progress, and microphone permission notices.
public struct VoiceNoticeView: View {
    public let voiceController: VoiceController

    public init(voiceController: VoiceController) {
        self.voiceController = voiceController
    }

    public var body: some View {
        if let notice = voiceController.voiceNotice {
            HStack(spacing: DesignTokens.space3) {
                switch notice {
                case .consent(let sizeLabel):
                    Text(PhoneMessages.shellVoiceConsent(size: sizeLabel))
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.text)
                    Spacer()
                    Button(PhoneMessages.shellVoiceNotNow()) {
                        voiceController.declineModelDownload()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                    .accessibilityIdentifier("voice-consent-not-now")

                    Button(PhoneMessages.shellVoiceDownload()) {
                        voiceController.confirmModelDownload()
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))
                    .accessibilityIdentifier("voice-consent-download")

                case .downloading(let fraction):
                    VStack(alignment: .leading, spacing: 4) {
                        Text(PhoneMessages.shellVoiceDownloading())
                            .font(DesignTokens.caption)
                            .foregroundStyle(PhoneTheme.text)
                        ProgressView(value: min(1.0, max(0.0, fraction)))
                            .progressViewStyle(.linear)
                            .tint(PhoneTheme.accent)
                    }

                case .downloadFailed:
                    Text(PhoneMessages.shellVoiceDownloadFailed())
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.danger)
                    Spacer()
                    Button(PhoneMessages.shellVoiceClose()) {
                        voiceController.dismissNotice()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))

                case .micAsking:
                    Text(PhoneMessages.shellVoiceAskingMac())
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.secondary)
                    Spacer()

                case .micOff:
                    Text(PhoneMessages.shellVoiceMicOffMac())
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.warning)
                    Spacer()
                    Button(PhoneMessages.shellVoiceClose()) {
                        voiceController.dismissNotice()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                    Button(PhoneMessages.shellVoiceOpenSettings()) {
                        voiceController.openMicSystemSettings()
                    }
                    .buttonStyle(PhoneChoiceStyle(.primary))

                case .micManaged:
                    Text(PhoneMessages.shellVoiceManaged())
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.warning)
                    Spacer()
                    Button(PhoneMessages.shellVoiceClose()) {
                        voiceController.dismissNotice()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))

                case .micUnavailable:
                    Text(PhoneMessages.shellVoiceMicUnavailable())
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.danger)
                    Spacer()
                    Button(PhoneMessages.shellVoiceClose()) {
                        voiceController.dismissNotice()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))

                case .transcribeFailed:
                    Text(PhoneMessages.shellTranscribeFailed())
                        .font(DesignTokens.caption)
                        .foregroundStyle(PhoneTheme.danger)
                    Spacer()
                    Button(PhoneMessages.shellVoiceClose()) {
                        voiceController.dismissNotice()
                    }
                    .buttonStyle(PhoneChoiceStyle(.secondary))
                }
            }
            .padding(.horizontal, DesignTokens.space3)
            .padding(.vertical, DesignTokens.space2)
            .frame(maxWidth: DesignTokens.promptColumnWidth)
            .background(PhoneTheme.panel, in: RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.controlRadius, style: .continuous)
                    .strokeBorder(PhoneTheme.line)
            }
            .accessibilityIdentifier("voice-notice-banner")
        }
    }
}
