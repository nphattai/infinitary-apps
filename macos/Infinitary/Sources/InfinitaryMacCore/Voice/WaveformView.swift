import InfinitaryKit
import InfinitaryUI
import os
import SwiftUI

/// Lock-protected RMS level carrier so audio callback ticks never re-render parent SwiftUI views.
public final class LiveVoiceLevel: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<Float?>(initialState: nil)

    public init() {}

    public func set(_ level: Float?) {
        lock.withLock { $0 = level }
    }

    public func read() -> Float? {
        lock.withLock { $0 }
    }
}

/// Live audio RMS waveform matching `VoiceInput.tsx` (`2.5pt` bars every `5pt`, Gaussian envelope, Reduce Motion hold).
public struct WaveformView: View {
    public let levelSource: LiveVoiceLevel
    public let barAreaHeight: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(levelSource: LiveVoiceLevel, barAreaHeight: CGFloat = 28) {
        self.levelSource = levelSource
        self.barAreaHeight = barAreaHeight
    }

    public var body: some View {
        Group {
            if reduceMotion {
                Text(PhoneMessages.shellReducedMotionWaveformText())
                    .font(DesignTokens.caption)
                    .foregroundStyle(PhoneTheme.secondary)
                    .frame(maxWidth: .infinity, minHeight: barAreaHeight, alignment: .center)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0)) { context in
                    Canvas { graphics, size in
                        let barWidth: CGFloat = 2.5
                        let step: CGFloat = 5.0
                        let count = max(1, Int(floor(size.width / step)))
                        let level = CGFloat(min(1.0, max(0.0, levelSource.read() ?? 0)))
                        let now = context.date.timeIntervalSinceReferenceDate

                        for i in 0..<count {
                            let center = Double(count) / 2.0
                            let denom = max(1.0, Double(count) / 2.6)
                            let env = exp(-pow((Double(i) - center) / denom, 2))
                            let phase = now * (1000.0 / 180.0) + Double(i) * 0.9
                            let wave = (sin(phase) * 0.5 + 0.5) * (0.3 + 0.7 * Double(level))
                            let h = max(2.0, wave * Double(size.height) * env)
                            let x = CGFloat(i) * step + (step - barWidth) * 0.5
                            let y = (size.height - CGFloat(h)) * 0.5
                            let rect = CGRect(x: x, y: y, width: barWidth, height: CGFloat(h))
                            let path = Path(roundedRect: rect, cornerRadius: barWidth * 0.5)
                            graphics.fill(path, with: .color(PhoneTheme.accent.opacity(0.4 + 0.6 * env)))
                        }
                    }
                }
                .frame(height: barAreaHeight)
            }
        }
        .accessibilityLabel(PhoneMessages.uiVoiceLevel())
        .accessibilityIdentifier("voice-waveform")
    }
}
