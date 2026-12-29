import AVFoundation
import Foundation

public struct AudioLevelSmoother: Sendable {
    public let barCount: Int
    public private(set) var bars: [CGFloat]
    private var smoothedLevel: CGFloat = 0

    public init(barCount: Int = 28) {
        self.barCount = max(4, barCount)
        self.bars = Array(repeating: 0.08, count: max(4, barCount))
    }

    public mutating func push(normalizedLevel: CGFloat) -> [CGFloat] {
        let clamped = min(max(normalizedLevel, 0), 1)
        let alpha: CGFloat = clamped > smoothedLevel ? 0.55 : 0.22
        smoothedLevel = smoothedLevel + alpha * (clamped - smoothedLevel)

        // Shift bars symmetrically from center outward for an Enconvo-style centered waveform
        var next = Array(repeating: CGFloat(0.08), count: barCount)
        let center = barCount / 2
        for i in 0..<barCount {
            let dist = abs(i - center)
            let edgeAttenuation = max(0.25, 1.0 - CGFloat(dist) / CGFloat(center + 2) * 0.72)
            let prevIndex = i < center ? min(i + 1, center) : max(i - 1, center)
            if dist == 0 || (barCount % 2 == 0 && i == center - 1) {
                next[i] = max(0.10, min(1.0, 0.10 + smoothedLevel * 0.90))
            } else {
                let propagated = bars[prevIndex] * 0.88 + smoothedLevel * 0.12
                next[i] = max(0.08, min(1.0, propagated * edgeAttenuation + 0.04))
            }
        }
        bars = next
        return bars
    }

    public mutating func reset() {
        smoothedLevel = 0
        bars = Array(repeating: 0.08, count: barCount)
    }

    public static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> CGFloat {
        guard let channelData = buffer.floatChannelData else { return 0 }
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }

        let samples = channelData[0]
        var sumSquares: Float = 0
        for i in 0..<frameLength {
            let s = samples[i]
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Float(frameLength))
        let db = 20.0 * log10(max(rms, 1e-6))
        // Map -52 dB .. -8 dB to 0 .. 1
        let minDb: Float = -52
        let maxDb: Float = -8
        let normalized = (db - minDb) / (maxDb - minDb)
        return CGFloat(min(max(normalized, 0), 1))
    }
}
