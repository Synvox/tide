import Foundation

public struct TranscriptAssembler: Equatable, Sendable {
    public private(set) var finalizedText: String = ""
    public private(set) var volatileText: String = ""

    public init() {}

    public mutating func apply(segment: String, isFinal: Bool) {
        let cleaned = segment.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !cleaned.isEmpty {
                if finalizedText.isEmpty {
                    finalizedText = cleaned
                } else {
                    finalizedText = Self.join(finalizedText, cleaned)
                }
            }
            volatileText = ""
        } else {
            volatileText = cleaned
        }
    }

    public mutating func setFullTranscript(_ text: String, isFinal: Bool) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            finalizedText = cleaned
            volatileText = ""
        } else {
            finalizedText = ""
            volatileText = cleaned
        }
    }

    public var combinedText: String {
        Self.join(finalizedText, volatileText)
    }

    public mutating func reset() {
        finalizedText = ""
        volatileText = ""
    }

    private static func join(_ lhs: String, _ rhs: String) -> String {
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
