import AVFoundation
import Accelerate
import Foundation

/// Thread-safe hand-off of microphone levels from the audio tap thread to the main thread.
///
/// The audio thread stores the loudest level seen since the last display frame (so short
/// syllable peaks are never dropped between frames). The main thread drains it once per
/// display frame, so SwiftUI is updated at most once per frame regardless of buffer rate.
public final class AudioLevelMailbox: @unchecked Sendable {
    private let lock = NSLock()
    private var pendingPeak: Float = 0
    private var hasPending = false
    private var lastLevel: Float = 0
    private var lastSampleTime: TimeInterval = 0
    private var spectrum = AudioSpectrum()

    public var currentSpectrum: AudioSpectrum {
        lock.lock()
        defer { lock.unlock() }
        return spectrum
    }

    public func submitSpectrum(_ value: AudioSpectrum) {
        lock.lock()
        spectrum = value
        lock.unlock()
    }

    public init() {}

    /// Called from the audio tap thread.
    public func submit(_ level: Float, at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let clamped = min(max(level, 0), 1)
        lock.lock()
        pendingPeak = hasPending ? max(pendingPeak, clamped) : clamped
        hasPending = true
        lastSampleTime = time
        lock.unlock()
    }

    /// Called on the main thread once per frame. Returns the peak level since the previous
    /// drain. If no new audio arrived recently the last level is held briefly, then decays
    /// toward silence so the waveform never freezes on a stale value.
    public func drain(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Float {
        lock.lock()
        defer { lock.unlock() }
        if hasPending {
            lastLevel = pendingPeak
            hasPending = false
            pendingPeak = 0
            return lastLevel
        }
        if now - lastSampleTime > 0.08 {
            lastLevel *= 0.8
            if lastLevel < 0.005 { lastLevel = 0 }
        }
        return lastLevel
    }

    public func reset() {
        lock.lock()
        pendingPeak = 0
        hasPending = false
        lastLevel = 0
        lastSampleTime = 0
        spectrum = AudioSpectrum()
        lock.unlock()
    }
}

/// Converts microphone buffers to a perceptual 0...1 level and turns a stream of
/// per-frame levels into a scrolling, voice-reactive bar history.
public struct AudioLevelSmoother: Sendable {
    public static let floorDb: Float = -55
    public static let ceilingDb: Float = -10
    /// Exponent < 1 lifts quiet and normal speech so ordinary talking moves the bars a lot.
    public static let perceptualExponent: Float = 0.65
    public static let attack: CGFloat = 0.6
    public static let release: CGFloat = 0.15

    public let barCount: Int
    public private(set) var bars: [CGFloat]
    public private(set) var envelope: CGFloat = 0
    private var history: [CGFloat]
    private var idlePhase: CGFloat = 0

    public init(barCount: Int = 28) {
        self.barCount = max(4, barCount)
        self.bars = Array(repeating: 0.06, count: max(4, barCount))
        self.history = Array(repeating: 0, count: max(4, barCount))
    }

    /// Advances the envelope by one display frame and scrolls the bar history left,
    /// appending the newest level on the right.
    @discardableResult
    public mutating func advance(level: CGFloat) -> [CGFloat] {
        let target = min(max(level, 0), 1)
        let alpha = target > envelope ? Self.attack : Self.release
        envelope += alpha * (target - envelope)
        if envelope < 0.004 { envelope = 0 }

        history.removeFirst()
        history.append(envelope)

        idlePhase += 0.22
        var next = [CGFloat](repeating: 0, count: barCount)
        for i in 0..<barCount {
            let value = history[i]
            // Gentle idle shimmer that fades out as soon as speech is present.
            let shimmer = 0.07 + 0.05 * (0.5 + 0.5 * sin(idlePhase + CGFloat(i) * 0.7))
            let idleWeight = max(0, 1 - value * 6)
            next[i] = min(1, max(value, shimmer * idleWeight))
        }
        bars = next
        return bars
    }

    /// Backwards-compatible alias.
    @discardableResult
    public mutating func push(normalizedLevel: CGFloat) -> [CGFloat] {
        advance(level: normalizedLevel)
    }

    public mutating func reset() {
        envelope = 0
        idlePhase = 0
        history = Array(repeating: 0, count: barCount)
        bars = Array(repeating: 0.06, count: barCount)
    }

    /// Maps an RMS amplitude (0...1 full scale) to 0...1 using dBFS between floorDb and ceilingDb
    /// with a perceptual curve.
    public static func normalizedLevel(rms: Float) -> Float {
        guard rms > 0, rms.isFinite else { return 0 }
        let db = 20 * log10(rms)
        return normalizedLevel(decibels: db)
    }

    public static func normalizedLevel(decibels db: Float) -> Float {
        guard db.isFinite else { return db > 0 ? 1 : 0 }
        let linear = (db - floorDb) / (ceilingDb - floorDb)
        let clamped = min(max(linear, 0), 1)
        if clamped <= 0 { return 0 }
        return pow(clamped, perceptualExponent)
    }

    public static func rms(of buffer: AVAudioPCMBuffer) -> Float {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0 }
        if let channelData = buffer.floatChannelData {
            var result: Float = 0
            vDSP_rmsqv(channelData[0], 1, &result, vDSP_Length(frameLength))
            return result
        }
        if let int16Data = buffer.int16ChannelData {
            var floats = [Float](repeating: 0, count: frameLength)
            vDSP_vflt16(int16Data[0], 1, &floats, 1, vDSP_Length(frameLength))
            var scaled = [Float](repeating: 0, count: frameLength)
            var divisor: Float = 32768
            vDSP_vsdiv(floats, 1, &divisor, &scaled, 1, vDSP_Length(frameLength))
            var result: Float = 0
            vDSP_rmsqv(scaled, 1, &result, vDSP_Length(frameLength))
            return result
        }
        return 0
    }

    public static func normalizedLevel(from buffer: AVAudioPCMBuffer) -> CGFloat {
        CGFloat(normalizedLevel(rms: rms(of: buffer)))
    }
}
