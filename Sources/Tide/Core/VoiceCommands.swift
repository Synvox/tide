import Foundation

/// A spoken editing command that Tide recognizes when it is dictated as its own
/// sentence or segment (for example "Scratch that.").
public enum VoiceCommand: Equatable, Sendable {
    /// Remove the most recent sentence/segment ("scratch that", "delete that", "undo that").
    case scratchLast
    case deleteLastWord
    case deleteLastSentence
    /// Remove a trailing period.
    case removeLastPeriod
    case newLine
    case newParagraph
    /// Insert a punctuation mark (".", ",", "?", "!").
    case punctuation(String)
    case clearAll

    /// Short label shown in the notch when the command fires.
    public var cueLabel: String {
        switch self {
        case .scratchLast: return "Scratched"
        case .deleteLastWord: return "Deleted last word"
        case .deleteLastSentence: return "Deleted last sentence"
        case .removeLastPeriod: return "Removed period"
        case .newLine: return "New line"
        case .newParagraph: return "New paragraph"
        case .punctuation(let mark): return "Added “\(mark)”"
        case .clearAll: return "Cleared"
        }
    }

    /// Commands that remove text the user already saw (used for the fade-out cue).
    public var removesText: Bool {
        switch self {
        case .scratchLast, .deleteLastWord, .deleteLastSentence, .removeLastPeriod, .clearAll:
            return true
        case .newLine, .newParagraph, .punctuation:
            return false
        }
    }
}

/// Deterministic, instant voice-command layer.
///
/// Rule: a command only fires when the whole clause is the command phrase. Clauses are
/// separated by sentence punctuation (`.`, `!`, `?`), commas, semicolons, colons, or line
/// breaks, which is how the recognizer marks a pause or a separate utterance. So
/// "Meet at noon. Scratch that." and "Meet at noon, scratch that" fire, while
/// "I need to scratch that itch" and "I need to scratch that" are kept as prose.
public enum VoiceCommandParser {
    static let phrases: [(String, VoiceCommand)] = [
        ("scratch that", .scratchLast),
        ("delete that", .scratchLast),
        ("undo that", .scratchLast),
        ("scratch this", .scratchLast),
        ("delete this", .scratchLast),
        ("strike that", .scratchLast),
        ("delete the last word", .deleteLastWord),
        ("delete last word", .deleteLastWord),
        ("remove the last word", .deleteLastWord),
        ("delete the last sentence", .deleteLastSentence),
        ("delete last sentence", .deleteLastSentence),
        ("remove the last sentence", .deleteLastSentence),
        ("remove the last period", .removeLastPeriod),
        ("remove last period", .removeLastPeriod),
        ("delete the last period", .removeLastPeriod),
        ("delete last period", .removeLastPeriod),
        ("no period", .removeLastPeriod),
        ("new line", .newLine),
        ("newline", .newLine),
        ("next line", .newLine),
        ("new paragraph", .newParagraph),
        ("next paragraph", .newParagraph),
        ("period", .punctuation(".")),
        ("full stop", .punctuation(".")),
        ("comma", .punctuation(",")),
        ("question mark", .punctuation("?")),
        ("exclamation mark", .punctuation("!")),
        ("exclamation point", .punctuation("!")),
        ("clear all", .clearAll),
        ("clear everything", .clearAll),
        ("start over", .clearAll),
    ]

    private static let edgeCharacters = CharacterSet(charactersIn: " \t\n\r.,!?;:\"'“”‘’()[]…-")

    /// Lowercased phrase with surrounding whitespace and recognizer punctuation removed.
    public static func normalize(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: edgeCharacters).lowercased()
        let words = trimmed.split(whereSeparator: { $0.isWhitespace })
        return words.joined(separator: " ")
    }

    /// Returns the command if `clause` is exactly a command phrase, otherwise nil.
    public static func command(for clause: String) -> VoiceCommand? {
        let normalized = normalize(clause)
        guard !normalized.isEmpty else { return nil }
        for (phrase, command) in phrases where phrase == normalized {
            return command
        }
        return nil
    }

    public struct Result: Equatable, Sendable {
        public var text: String
        /// Commands that fired, in order.
        public var commands: [VoiceCommand]
        /// Text removed by the most recent removing command (for the visual cue).
        public var lastRemovedText: String
    }

    private static let clauseTerminators: Set<Character> = [".", "!", "?", ",", ";", ":", "\n"]

    /// Splits text into clauses, keeping each clause's trailing delimiter and spacing.
    static func clauses(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            current.append(c)
            if clauseTerminators.contains(c) {
                // Keep runs like "..." or "?!" together, and don't split decimals like "3.5".
                var j = i + 1
                if c == ".", i > 0, chars[i - 1].isNumber, j < chars.count, chars[j].isNumber {
                    i += 1
                    continue
                }
                while j < chars.count, clauseTerminators.contains(chars[j]), chars[j] != "\n" || c == "\n" {
                    current.append(chars[j])
                    j += 1
                }
                while j < chars.count, chars[j] == " " || chars[j] == "\t" {
                    current.append(chars[j])
                    j += 1
                }
                result.append(current)
                current = ""
                i = j
                continue
            }
            i += 1
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    /// Applies every standalone voice command found in `text`.
    public static func process(_ text: String) -> Result {
        var kept: [String] = []
        var commands: [VoiceCommand] = []
        var lastRemoved = ""

        for clause in clauses(in: text) {
            guard let command = command(for: clause) else {
                kept.append(clause)
                continue
            }
            commands.append(command)
            let before = render(kept)
            kept = apply(command, to: kept)
            let after = render(kept)
            if command.removesText {
                lastRemoved = removedPortion(before: before, after: after)
            }
        }
        return Result(text: render(kept), commands: commands, lastRemovedText: lastRemoved)
    }

    static func apply(_ command: VoiceCommand, to kept: [String]) -> [String] {
        var kept = kept
        switch command {
        case .scratchLast, .deleteLastSentence:
            removeLastSentence(&kept)
        case .deleteLastWord:
            removeLastWord(&kept)
        case .removeLastPeriod:
            removeTrailingPeriod(&kept)
        case .newLine:
            appendBreak("\n", to: &kept)
        case .newParagraph:
            appendBreak("\n\n", to: &kept)
        case .punctuation(let mark):
            appendPunctuation(mark, to: &kept)
        case .clearAll:
            kept.removeAll()
        }
        return kept
    }

    static func render(_ kept: [String]) -> String {
        var out = kept.joined()
        // Tidy spacing left behind by removed clauses.
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        out = out.replacingOccurrences(of: " \n", with: "\n")
        out = out.replacingOccurrences(of: "\n ", with: "\n")
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func removedPortion(before: String, after: String) -> String {
        if after.isEmpty { return before }
        if before.hasPrefix(after) {
            return String(before.dropFirst(after.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    /// Drops trailing whitespace/closing delimiters on the last kept clause.
    private static func trimEnd(_ s: String) -> String {
        var s = s
        while let last = s.last, last.isWhitespace { s.removeLast() }
        return s
    }

    private static func removeLastSentence(_ kept: inout [String]) {
        // Drop empty trailing clauses first.
        while let last = kept.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            kept.removeLast()
        }
        guard !kept.isEmpty else { return }
        kept.removeLast()
        // If the removed sentence followed a line break, keep the break tidy.
        while let last = kept.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            kept.removeLast()
        }
    }

    private static func removeLastWord(_ kept: inout [String]) {
        while let last = kept.last, last.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            kept.removeLast()
        }
        guard var last = kept.last else { return }
        var s = trimEnd(last)
        // Remove trailing sentence punctuation attached to the last word, then the word.
        let trailingPunct = CharacterSet(charactersIn: ".,!?;:\"'“”‘’)")
        while let scalar = s.unicodeScalars.last, trailingPunct.contains(scalar) {
            s.unicodeScalars.removeLast()
        }
        while let c = s.last, !c.isWhitespace { s.removeLast() }
        s = trimEnd(s)
        // Drop a dangling comma left before the removed word ("Hello, world" -> "Hello").
        while let c = s.last, c == "," || c == ";" || c == ":" { s.removeLast() }
        last = s
        if s.isEmpty {
            kept.removeLast()
        } else {
            kept[kept.count - 1] = last
        }
    }

    private static func removeTrailingPeriod(_ kept: inout [String]) {
        var joined = kept.joined()
        var trailing = ""
        while let last = joined.last, last.isWhitespace {
            trailing.insert(last, at: trailing.startIndex)
            joined.removeLast()
        }
        if joined.hasSuffix("."), !joined.hasSuffix("..") {
            joined.removeLast()
        }
        kept = [joined + (trailing.contains("\n") ? trailing : "")]
    }

    private static func appendBreak(_ brk: String, to kept: inout [String]) {
        guard !kept.isEmpty else { return }
        var last = trimEnd(kept[kept.count - 1])
        // A line break replaces a trailing comma left by the pause.
        while let c = last.last, c == "," { last.removeLast() }
        kept[kept.count - 1] = last + brk
    }

    private static func appendPunctuation(_ mark: String, to kept: inout [String]) {
        guard !kept.isEmpty else { return }
        var last = trimEnd(kept[kept.count - 1])
        // Replace an existing trailing sentence mark/comma rather than stacking.
        while let c = last.last, ",.!?;:".contains(c) { last.removeLast() }
        kept[kept.count - 1] = last + mark + " "
    }
}
