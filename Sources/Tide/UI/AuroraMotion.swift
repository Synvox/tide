import Foundation
import simd

/// All voice-response tuning for the aurora lives here.
enum AuroraTuning {
    static let speed: Float = 1
    static let attack: Float = 0.08
    static let release: Float = 0.35
    static let paceAttack: Float = 0.18
    static let paceRelease: Float = 0.30
    static let noiseFloor: Float = 0.05
    static let restingShaderLevel: Float = 0.25

    static let quietAmplitude: Float = 0.55
    static let loudAmplitude: Float = 1.25
    static let amplitudeCurve: Float = 0.9

    static let quietWaviness: Float = 0.85
    static let loudWaviness: Float = 1.55
    static let quietSpread: Float = 0.8
    static let loudSpread: Float = 1.3

    static let quietSway: Float = 0.65
    static let loudSway: Float = 1.55
    static let voiceClockBoost: Float = 2.5

    static let twistRate: Float = 2.4
    static let bulgeRate: Float = 1.5
    static let glintRate: Float = 1.1

    static let onsetThreshold: Float = 0.13
    static let onsetMinimumLevel: Float = 0.18
    static let onsetCooldown: Float = 0.11
    static let onsetBaselineTime: Float = 0.20
    static let kickImpulse: Float = 5.0
    static let springStiffness: Float = 85
    static let springDamping: Float = 12
    static let burstDecay: Float = 0.28

    // Color follows volume: silver in silence, the full aurora palette in loud speech.
    static let colorAttack: Float = 0.08
    static let colorRelease: Float = 0.50
    static let colorLevelStart: Float = 0.08
    static let colorLevelEnd: Float = 0.60
    static let quietSaturation: Float = 0
    static let loudSaturation: Float = 1.15
    static let loudIntensity: Float = 1.12
}

/// Integrated motion state: speech advances phases continuously, so ribbons keep
/// flowing after a syllable instead of jumping back to a resting position.
struct AuroraMotion {
    private(set) var activity: Float = 0
    private(set) var pace: Float = 0
    private(set) var clock: Float = 0
    private(set) var bands = AudioSpectrum()
    private(set) var pulse: Float = 0
    private(set) var burst: Float = 0
    private(set) var onsetCount = 0
    private(set) var colorLevel: Float = 0

    private var pulseVelocity: Float = 0
    private var baseline: Float = 0
    private var cooldown: Float = 0
    private var onsetArmed = true
    private var twist: Float = 0
    private var bulge: Float = 0
    private var glint: Float = 0

    private static func mix(_ a: Float, _ b: Float, _ t: Float) -> Float {
        a + (b - a) * t
    }

    private static func approach(_ value: Float, _ target: Float, _ dt: Float, _ time: Float) -> Float {
        value + (target - value) * (1 - exp(-dt / time))
    }

    mutating func advance(level: Float, spectrum: AudioSpectrum?, deltaTime: Float) {
        let dt = min(max(deltaTime, 0), 0.05)
        guard dt > 0 else { return }
        typealias T = AuroraTuning

        let raw = level.isFinite ? min(max(level, 0), 1) : 0
        let voice = min(max((raw - T.noiseFloor) / (1 - T.noiseFloor), 0), 1)

        activity = Self.approach(activity, voice, dt, voice > activity ? T.attack : T.release)
        colorLevel = Self.approach(colorLevel, voice, dt, voice > colorLevel ? T.colorAttack : T.colorRelease)
        pace = Self.approach(pace, activity, dt, activity > pace ? T.paceAttack : T.paceRelease)

        cooldown -= dt
        let rise = voice - baseline
        // Rearm only after this rise has settled or the speaker has paused.
        if !onsetArmed, rise < T.onsetThreshold * 0.35 || voice < T.onsetMinimumLevel {
            onsetArmed = true
        }
        if onsetArmed, cooldown <= 0, voice >= T.onsetMinimumLevel, rise >= T.onsetThreshold {
            onsetArmed = false
            let strength = min(1, 0.45 + rise * 1.4)
            pulseVelocity = min(pulseVelocity + T.kickImpulse * strength, 9)
            burst = min(1, burst + 0.75 * strength)
            onsetCount += 1
            cooldown = T.onsetCooldown
        }
        baseline = Self.approach(baseline, voice, dt, T.onsetBaselineTime)

        // Small substeps keep the spring stable across varying frame times.
        let steps = 3
        let h = dt / Float(steps)
        for _ in 0..<steps {
            let acceleration = -T.springStiffness * pulse - T.springDamping * pulseVelocity
            pulseVelocity += acceleration * h
            pulse += pulseVelocity * h
        }
        pulse = min(max(pulse, -0.6), 1.2)
        burst *= exp(-dt / T.burstDecay)

        let spectral = spectrum ?? AudioSpectrum(low: voice, mid: voice, high: voice)
        func band(_ value: Float) -> Float {
            let v = value.isFinite ? min(max(value, 0), 1) : 0
            // Gate bands by the overall level so silence always settles.
            return voice > 0 ? min(1, v) : 0
        }
        let low = band(spectral.low)
        let mid = band(spectral.mid)
        let high = band(spectral.high)
        bands.low = Self.approach(bands.low, low, dt, low > bands.low ? T.attack : T.release)
        bands.mid = Self.approach(bands.mid, mid, dt, mid > bands.mid ? T.attack : T.release)
        bands.high = Self.approach(bands.high, high, dt, high > bands.high ? T.attack : T.release)

        clock += dt * T.speed * (0.6 + 1.6 * pace + T.voiceClockBoost * activity)

        let positivePulse = max(pulse, 0)
        twist += dt * (0.20 + T.twistRate * (0.45 * activity + 0.55 * bands.mid) + 1.8 * positivePulse)
        bulge += dt * (0.25 + T.bulgeRate * (0.5 * activity + 0.5 * bands.low) + 1.2 * positivePulse)
        glint += dt * (0.30 + T.glintRate * (activity + bands.high))

        let period = 2 * Float.pi * 100
        twist = twist.truncatingRemainder(dividingBy: period)
        bulge = bulge.truncatingRemainder(dividingBy: period)
        glint = glint.truncatingRemainder(dividingBy: period)
    }

    var curve: Float {
        let combined = min(1, 0.72 * activity + 0.28 * bands.low + 0.16 * max(pulse, 0))
        return pow(max(combined, 0), AuroraTuning.amplitudeCurve)
    }

    var amplitude: Float {
        Self.mix(AuroraTuning.quietAmplitude, AuroraTuning.loudAmplitude, curve)
    }

    var waviness: Float {
        let drive = min(1.2, max(0, 0.5 * activity + 0.5 * bands.mid + 0.35 * pulse))
        return Self.mix(AuroraTuning.quietWaviness, AuroraTuning.loudWaviness, drive)
    }

    var spread: Float {
        let drive = min(1.1, max(0, activity + 0.25 * pulse))
        return Self.mix(AuroraTuning.quietSpread, AuroraTuning.loudSpread, drive)
    }

    var shaderLevel: Float {
        let base = AuroraTuning.restingShaderLevel
        return min(1, base + (1 - base) * min(1, activity + 0.18 * max(pulse, 0)))
    }

    var colorAmount: Float {
        typealias T = AuroraTuning
        let t = min(1, max(0, (colorLevel - T.colorLevelStart) / (T.colorLevelEnd - T.colorLevelStart)))
        return t * t * (3 - 2 * t)
    }

    var saturation: Float {
        Self.mix(AuroraTuning.quietSaturation, AuroraTuning.loudSaturation, colorAmount)
    }

    var colorIntensity: Float {
        Self.mix(1, AuroraTuning.loudIntensity, colorAmount)
    }

    var brightness: Float {
        let shimmer = 0.5 + 0.5 * sin(clock * 2.3)
        return 1 + 0.28 * burst + 0.22 * bands.high * (0.45 + 0.55 * shimmer)
    }

    /// x: continuously advancing twist; y: bulge height; z: bulge position.
    var motion: SIMD3<Float> {
        let sway = Self.mix(AuroraTuning.quietSway, AuroraTuning.loudSway, activity)
        let c = clock
        return SIMD3<Float>(
            twist + 0.18 * sin(0.53 * c) * sway + 0.30 * pulse,
            0.88 + 0.20 * bands.low + (0.06 + 0.08 * activity) * sin(0.71 * c) + 0.12 * pulse,
            (0.045 + 0.17 * activity) * sin(bulge) * (0.75 + 0.25 * sway) + 0.06 * pulse
        )
    }

    /// Bounded phase for the bright glint, kept separate so it stays on the ribbon.
    var glintPhase: Float {
        (0.42 + 0.20 * activity) * sin(glint)
    }
}
