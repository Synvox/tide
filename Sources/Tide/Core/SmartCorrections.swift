import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum SmartCorrectionAvailability: Equatable, Sendable {
    case available
    case unavailable(String)

    public var isAvailable: Bool {
        if case .available = self { return true }
        return false
    }

    public var reason: String? {
        if case .unavailable(let reason) = self { return reason }
        return nil
    }
}

/// Anything that can rewrite a dictated transcript by applying spoken self-corrections.
public protocol TranscriptCorrecting: Sendable {
    func availability() -> SmartCorrectionAvailability
    /// Returns the corrected text. Throws on model errors.
    func correct(_ text: String) async throws -> String
}

public enum SmartCorrectionOutcome: Equatable, Sendable {
    /// Smart corrections were not needed or not enabled; deterministic text kept.
    case skipped
    case corrected(String)
    /// Model could not be used; deterministic text kept.
    case fellBack(String)

    public var text: String? {
        if case .corrected(let t) = self { return t }
        return nil
    }
}

/// Decides when to ask the on-device model, enforces a timeout, and rejects suspicious output.
public struct SmartCorrectionPipeline: Sendable {
    public var timeout: TimeInterval
    public var corrector: any TranscriptCorrecting

    public init(corrector: any TranscriptCorrecting, timeout: TimeInterval = 1.5) {
        self.corrector = corrector
        self.timeout = timeout
    }

    static let triggerPhrases: [String] = [
        "actually", "i mean", "no wait", "wait no", "no, wait", "make that", "change ",
        "scratch", "delete", "remove", "fix that", "fix it", "correction", "correct that", "strike that",
        "i made a mistake", "mistake", "rather", "instead", "or not", "sorry",
    ]

    /// True when the transcript plausibly contains a spoken self-correction.
    public static func needsSmartCorrection(_ text: String) -> Bool {
        let lower = " " + text.lowercased() + " "
        for phrase in triggerPhrases {
            if phrase.hasSuffix(" ") {
                if lower.contains(" " + phrase) { return true }
            } else if lower.contains(" " + phrase + " ") || lower.contains(" " + phrase + ",") || lower.contains(" " + phrase + ".") {
                return true
            }
        }
        // "change X to Y"
        if lower.contains(" change "), lower.contains(" to ") { return true }
        return false
    }

    /// Rejects model output that is empty, far longer than the input, or looks like chatter.
    public static func isSuspicious(output: String, input: String) -> Bool {
        let out = output.trimmingCharacters(in: .whitespacesAndNewlines)
        let inp = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.isEmpty { return true }
        if out.count > inp.count + max(20, inp.count / 2) { return true }
        let lower = out.lowercased()
        let chatter = ["here is", "here's", "sure,", "corrected text", "the corrected", "as an ai", "i cannot", "i can't"]
        for prefix in chatter where lower.hasPrefix(prefix) && !inp.lowercased().hasPrefix(prefix) {
            return true
        }
        // The model must not leave correction instructions in the output.
        if needsSmartCorrection(out) && !needsSmartCorrection(inp) { return true }
        return false
    }

    static func clean(_ output: String) -> String {
        var out = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if out.count >= 2, let f = out.first, let l = out.last,
           (f == "\"" && l == "\"") || (f == "“" && l == "”") {
            out = String(out.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return out
    }

    public func run(_ text: String, enabled: Bool) async -> SmartCorrectionOutcome {
        guard enabled, Self.needsSmartCorrection(text) else { return .skipped }
        guard corrector.availability().isAvailable else { return .fellBack("unavailable") }

        let corrector = self.corrector
        let timeout = self.timeout
        let result: String? = await withCheckedContinuation { continuation in
            let box = ResumeOnce(continuation)
            let work = Task {
                let value = try? await corrector.correct(text)
                box.resume(value)
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if box.resume(nil) {
                    work.cancel()
                }
            }
        }

        guard let raw = result else { return .fellBack("timeout or error") }
        let cleaned = Self.clean(raw)
        guard !Self.isSuspicious(output: cleaned, input: text) else { return .fellBack("suspicious output") }
        if cleaned == text.trimmingCharacters(in: .whitespacesAndNewlines) { return .skipped }
        return .corrected(cleaned)
    }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<String?, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) {
        self.continuation = continuation
    }

    /// Returns true if this call resumed the continuation.
    @discardableResult
    func resume(_ value: String?) -> Bool {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        guard let c else { return false }
        c.resume(returning: value)
        return true
    }
}

/// Uses Apple's on-device Foundation Models language model (macOS 26+). Never uses the network.
public struct FoundationModelCorrector: TranscriptCorrecting {
    public init() {}

    public func availability() -> SmartCorrectionAvailability {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                return .available
            case .unavailable(let reason):
                switch reason {
                case .deviceNotEligible:
                    return .unavailable("this Mac doesn't support Apple Intelligence")
                case .appleIntelligenceNotEnabled:
                    return .unavailable("Apple Intelligence is off")
                case .modelNotReady:
                    return .unavailable("the on-device model isn't ready yet")
                @unknown default:
                    return .unavailable("the on-device model is unavailable")
                }
            }
        }
        #endif
        return .unavailable("requires macOS 26 or later")
    }

    public func correct(_ text: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(macOS 26.0, *) {
            let session = LanguageModelSession(instructions: Self.instructions)
            let options = GenerationOptions(samplingMode: .greedy)
            let response = try await session.respond(to: "Dictated text:\n\(text)", generating: CorrectedDictation.self, options: options)
            return response.content.text
        }
        #endif
        throw SmartCorrectionError.unavailable
    }

    static let instructions = """
    You clean up dictated text in which the speaker corrected themselves out loud.
    Apply the speaker's spoken corrections, such as "actually", "I mean", "no wait", "make that", \
    "change X to Y", "scratch that", "delete the last word", or "remove the last period".
    Remove the correction instructions themselves and the words they retract.
    Never add new words, never answer or comment, and never rephrase text that was not corrected.
    Keep the speaker's wording, capitalization, and punctuation otherwise unchanged.
    If there is no spoken correction, return the dictated text exactly as given.
    Return only the final corrected text.
    """
}

public enum SmartCorrectionError: Error {
    case unavailable
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
@Generable
struct CorrectedDictation {
    @Guide(description: "The final corrected dictation text only, with spoken corrections applied and correction phrases removed.")
    var text: String
}
#endif
