import Foundation

/// Assembles speech results and applies standalone voice commands as the transcript grows.
///
/// Finalized text is kept as the recognizer produced it (commands included) so commands are
/// always re-evaluated against the whole transcript; `finalizedText` is the processed result.
public struct TranscriptAssembler: Equatable, Sendable {
    public private(set) var rawFinalizedText: String = ""
    public private(set) var volatileText: String = ""
    /// Number of voice commands that have fired on finalized text so far.
    public private(set) var commandCount: Int = 0
    public private(set) var lastCommand: VoiceCommand?
    public private(set) var lastRemovedText: String = ""

    public init() {}

    public var finalizedText: String {
        VoiceCommandParser.process(rawFinalizedText).text
    }

    public mutating func apply(segment: String, isFinal: Bool) {
        let cleaned = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !cleaned.isEmpty {
                rawFinalizedText = Self.join(rawFinalizedText, cleaned)
                noteCommands()
            }
            volatileText = ""
        } else {
            volatileText = cleaned
        }
    }

    public mutating func setFullTranscript(_ text: String, isFinal: Bool) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            rawFinalizedText = cleaned
            volatileText = ""
            noteCommands()
        } else {
            rawFinalizedText = ""
            volatileText = cleaned
        }
    }

    /// Processed finalized + volatile text, with commands in the volatile part previewed too.
    public var combinedText: String {
        VoiceCommandParser.process(Self.join(rawFinalizedText, volatileText)).text
    }

    /// Processed volatile text for display (commands hidden once recognized).
    public var displayVolatileText: String {
        let combined = combinedText
        let finalized = finalizedText
        if combined == finalized { return "" }
        if !finalized.isEmpty, combined.hasPrefix(finalized) {
            return String(combined.dropFirst(finalized.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return combined
    }

    public var displayFinalizedText: String {
        let combined = combinedText
        let finalized = finalizedText
        if combined == finalized { return finalized }
        if !finalized.isEmpty, combined.hasPrefix(finalized) { return finalized }
        // A volatile command changed earlier text; show the preview as finalized-looking text.
        return ""
    }

    public mutating func reset() {
        rawFinalizedText = ""
        volatileText = ""
        commandCount = 0
        lastCommand = nil
        lastRemovedText = ""
    }

    private mutating func noteCommands() {
        let result = VoiceCommandParser.process(rawFinalizedText)
        if result.commands.count > commandCount {
            lastCommand = result.commands.last
            lastRemovedText = result.lastRemovedText
        }
        commandCount = result.commands.count
    }

    static func join(_ lhs: String, _ rhs: String) -> String {
        let a = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let b = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if a.isEmpty { return b }
        if b.isEmpty { return a }
        if let first = b.first, ",.;:!?)]}".contains(first) {
            return a + b
        }
        return a + " " + b
    }
}
