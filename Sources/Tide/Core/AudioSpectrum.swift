import AVFoundation
import Foundation

/// Relative and absolute energy in three speech bands, derived only from buffers that
/// are already being recorded for dictation.
public struct AudioSpectrum: Equatable, Sendable {
    public var low: Float
    public var mid: Float
    public var high: Float

    public init(low: Float = 0, mid: Float = 0, high: Float = 0) {
        self.low = low
        self.mid = mid
        self.high = high
    }

    public static func demo(at t: TimeInterval, level: Float) -> AudioSpectrum {
        let a = Float(0.5 + 0.5 * sin(t * 3.1))
        let b = Float(0.5 + 0.5 * sin(t * 4.7 + 1.4))
        let c = Float(0.5 + 0.5 * sin(t * 6.3 + 2.6))
        return AudioSpectrum(
            low: level * (0.35 + 0.65 * a),
            mid: level * (0.35 + 0.65 * b),
            high: level * (0.2 + 0.8 * c)
        )
    }
}

/// Two-crossover filter bank. Each recording tap owns one analyzer.
final class AudioSpectrumAnalyzer: @unchecked Sendable {
    private var lowPass: Float = 0
    private var highPassLow: Float = 0

    func analyze(_ buffer: AVAudioPCMBuffer) -> AudioSpectrum {
        let count = Int(buffer.frameLength)
        let rate = Float(buffer.format.sampleRate)
        guard count > 0, rate > 0 else { return AudioSpectrum() }
        let floats = buffer.floatChannelData
        let ints = buffer.int16ChannelData
        guard floats != nil || ints != nil else { return AudioSpectrum() }

        let a1 = 1 - exp(-2 * Float.pi * 450 / rate)
        let a2 = 1 - exp(-2 * Float.pi * 2200 / rate)
        let stride = max(1, buffer.stride)
        var eLow: Float = 0
        var eMid: Float = 0
        var eHigh: Float = 0

        for i in 0..<count {
            let sample: Float
            if let floats {
                sample = floats[0][i * stride]
            } else if let ints {
                sample = Float(ints[0][i * stride]) / 32768
            } else {
                sample = 0
            }
            lowPass += a1 * (sample - lowPass)
            highPassLow += a2 * (sample - highPassLow)
            let mid = highPassLow - lowPass
            let high = sample - highPassLow
            eLow += lowPass * lowPass
            eMid += mid * mid
            eHigh += high * high
        }
        let n = Float(count)
        func normalized(_ energy: Float, gain: Float) -> Float {
            let value = AudioLevelSmoother.normalizedLevel(rms: sqrt(max(0, energy / n)) * gain)
            return value.isFinite ? value : 0
        }
        // Compensate for the natural rolloff of speech toward higher frequencies.
        return AudioSpectrum(
            low: normalized(eLow, gain: 1.0),
            mid: normalized(eMid, gain: 1.25),
            high: normalized(eHigh, gain: 2.5)
        )
    }
}

public final class AudioSpectrumRelay: @unchecked Sendable {
    private let lock = NSLock()
    private weak var mailbox: AudioLevelMailbox?

    func connect(_ mailbox: AudioLevelMailbox) {
        lock.lock()
        self.mailbox = mailbox
        lock.unlock()
    }

    func send(_ spectrum: AudioSpectrum) {
        lock.lock()
        let target = mailbox
        lock.unlock()
        target?.submitSpectrum(spectrum)
    }
}
