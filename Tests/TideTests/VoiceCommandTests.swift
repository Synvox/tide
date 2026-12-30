import XCTest
@testable import Tide

final class VoiceCommandTests: XCTestCase {
    private func p(_ s: String) -> String { VoiceCommandParser.process(s).text }

    func testScratchThatRemovesLastSentence() {
        XCTAssertEqual(p("Meet me at noon. Scratch that."), "")
        XCTAssertEqual(p("Hello there. Meet me at noon. Scratch that."), "Hello there.")
        XCTAssertEqual(p("Hello there. Meet me at noon, scratch that"), "Hello there.")
        XCTAssertEqual(p("Hello there. Meet me at noon. Delete that."), "Hello there.")
        XCTAssertEqual(p("Hello there. Meet me at noon. Undo that!"), "Hello there.")
        XCTAssertEqual(p("Scratch that."), "")
    }

    func testDeleteLastWordAndSentence() {
        XCTAssertEqual(p("Send the report today. Delete the last word."), "Send the report")
        XCTAssertEqual(p("Send the report today, delete last word"), "Send the report")
        XCTAssertEqual(p("Hi Sam. Send the report. Delete the last sentence."), "Hi Sam.")
    }

    func testRemoveLastPeriod() {
        XCTAssertEqual(p("See you tomorrow. Remove the last period."), "See you tomorrow")
        XCTAssertEqual(p("See you tomorrow. No period."), "See you tomorrow")
        XCTAssertEqual(p("See you tomorrow."), "See you tomorrow.")
    }

    func testLineBreaksAndPunctuation() {
        XCTAssertEqual(p("First item. New line. Second item."), "First item.\nSecond item.")
        XCTAssertEqual(p("First item. New paragraph. Second item."), "First item.\n\nSecond item.")
        XCTAssertEqual(p("Are you coming question mark"), "Are you coming question mark")
        XCTAssertEqual(p("Are you coming. Question mark."), "Are you coming?")
        XCTAssertEqual(p("Hello comma world"), "Hello comma world")
        XCTAssertEqual(p("Hello. Comma. World."), "Hello, World.")
        XCTAssertEqual(p("Hello. Period."), "Hello.")
    }

    func testClearAll() {
        XCTAssertEqual(p("Some text here. More text. Clear all. Fresh start."), "Fresh start.")
        XCTAssertEqual(p("Some text. Start over."), "")
    }

    func testCommandsAreCaseInsensitiveAndIgnoreRecognizerPunctuation() {
        XCTAssertEqual(p("Keep this. Drop this. SCRATCH THAT!"), "Keep this.")
        XCTAssertEqual(VoiceCommandParser.command(for: "  Scratch that…  "), .scratchLast)
    }

    func testProseIsNotEaten() {
        XCTAssertEqual(p("I need to scratch that itch."), "I need to scratch that itch.")
        XCTAssertEqual(p("I need to scratch that"), "I need to scratch that")
        XCTAssertEqual(p("The meeting starts at noon and we should start over from the budget."), "The meeting starts at noon and we should start over from the budget.")
        XCTAssertEqual(p("Add a comma between them"), "Add a comma between them")
        XCTAssertEqual(p("It costs 3.50 today."), "It costs 3.50 today.")
        XCTAssertTrue(VoiceCommandParser.process("I need to scratch that itch.").commands.isEmpty)
    }

    func testRepeatedCommands() {
        XCTAssertEqual(p("One. Two. Three. Scratch that. Scratch that."), "One.")
        let result = VoiceCommandParser.process("One. Two. Scratch that.")
        XCTAssertEqual(result.commands, [.scratchLast])
        XCTAssertEqual(result.lastRemovedText, "Two.")
    }

    func testAssemblerAppliesCommandsLiveAndReportsCue() {
        var a = TranscriptAssembler()
        a.apply(segment: "Lunch at noon.", isFinal: true)
        a.apply(segment: "Scratch that.", isFinal: true)
        XCTAssertEqual(a.finalizedText, "")
        XCTAssertEqual(a.commandCount, 1)
        XCTAssertEqual(a.lastCommand, .scratchLast)

        a.apply(segment: "Dinner at seven.", isFinal: true)
        a.apply(segment: "scratch that", isFinal: false)
        XCTAssertEqual(a.combinedText, "")
        XCTAssertEqual(a.commandCount, 1, "volatile preview must not count as fired")
    }
}

private final class FakeCorrector: TranscriptCorrecting, @unchecked Sendable {
    var availabilityValue: SmartCorrectionAvailability = .available
    var output: String = ""
    var delay: TimeInterval = 0
    var shouldThrow = false
    private(set) var callCount = 0
    private let lock = NSLock()

    func availability() -> SmartCorrectionAvailability { availabilityValue }

    func correct(_ text: String) async throws -> String {
        lock.withLock { callCount += 1 }
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        if shouldThrow { throw SmartCorrectionError.unavailable }
        return output
    }
}

final class SmartCorrectionTests: XCTestCase {
    let input = "Meet me Tuesday at 3. Actually make that Wednesday."

    func testDetectsSelfCorrectionPhrasing() {
        XCTAssertTrue(SmartCorrectionPipeline.needsSmartCorrection(input))
        XCTAssertTrue(SmartCorrectionPipeline.needsSmartCorrection("Send it Friday, I mean Monday."))
        XCTAssertTrue(SmartCorrectionPipeline.needsSmartCorrection("Call Bob. No wait, call Alice."))
        XCTAssertTrue(SmartCorrectionPipeline.needsSmartCorrection("Change Tuesday to Wednesday."))
        XCTAssertFalse(SmartCorrectionPipeline.needsSmartCorrection("The weather is nice today."))
        XCTAssertFalse(SmartCorrectionPipeline.needsSmartCorrection("Please fix the sink tomorrow."))
        XCTAssertTrue(SmartCorrectionPipeline.needsSmartCorrection("Call Bob, fix that to Alice."))
    }

    func testUsesModelOutputWhenGood() async {
        let fake = FakeCorrector()
        fake.output = "Meet me Wednesday at 3."
        let outcome = await SmartCorrectionPipeline(corrector: fake).run(input, enabled: true)
        XCTAssertEqual(outcome, .corrected("Meet me Wednesday at 3."))
    }

    func testSkipsWhenDisabledOrNoTrigger() async {
        let fake = FakeCorrector()
        fake.output = "x"
        let pipeline = SmartCorrectionPipeline(corrector: fake)
        let disabled = await pipeline.run(input, enabled: false)
        XCTAssertEqual(disabled, .skipped)
        let plain = await pipeline.run("The weather is nice today.", enabled: true)
        XCTAssertEqual(plain, .skipped)
        XCTAssertEqual(fake.callCount, 0)
    }

    func testFallsBackWhenUnavailable() async {
        let fake = FakeCorrector()
        fake.availabilityValue = .unavailable("Apple Intelligence is off")
        fake.output = "Meet me Wednesday at 3."
        let outcome = await SmartCorrectionPipeline(corrector: fake).run(input, enabled: true)
        XCTAssertEqual(outcome, .fellBack("unavailable"))
        XCTAssertEqual(fake.callCount, 0)
    }

    func testFallsBackOnTimeout() async {
        let fake = FakeCorrector()
        fake.delay = 3
        fake.output = "Meet me Wednesday at 3."
        let start = Date()
        let outcome = await SmartCorrectionPipeline(corrector: fake, timeout: 0.3).run(input, enabled: true)
        XCTAssertEqual(outcome, .fellBack("timeout or error"))
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
    }

    func testFallsBackOnSuspiciousOutput() async {
        let fake = FakeCorrector()
        let pipeline = SmartCorrectionPipeline(corrector: fake)
        fake.output = ""
        let empty = await pipeline.run(input, enabled: true)
        XCTAssertEqual(empty, .fellBack("suspicious output"))

        fake.output = "Here is the corrected text: Meet me Wednesday at 3. I also added a friendly greeting for you and some extra notes."
        let chatter = await pipeline.run(input, enabled: true)
        XCTAssertEqual(chatter, .fellBack("suspicious output"))

        fake.shouldThrow = true
        let thrown = await pipeline.run(input, enabled: true)
        XCTAssertEqual(thrown, .fellBack("timeout or error"))
    }

    func testStripsWrappingQuotes() async {
        let fake = FakeCorrector()
        fake.output = "\"Meet me Wednesday at 3.\""
        let outcome = await SmartCorrectionPipeline(corrector: fake).run(input, enabled: true)
        XCTAssertEqual(outcome, .corrected("Meet me Wednesday at 3."))
    }

    /// Sanity check against the real on-device model when it is available on this Mac.
    func testRealFoundationModelCorrectionIfAvailable() async throws {
        let corrector = FoundationModelCorrector()
        let availability = corrector.availability()
        print("FOUNDATION_MODEL_AVAILABILITY: \(availability)")
        guard availability.isAvailable else { throw XCTSkip("Model unavailable: \(availability.reason ?? "")") }
        let start = Date()
        let outcome = await SmartCorrectionPipeline(corrector: corrector, timeout: 30).run(input, enabled: true)
        print("FOUNDATION_MODEL_OUTCOME: \(outcome) in \(Date().timeIntervalSince(start))s")
        let start2 = Date()
        let outcome2 = await SmartCorrectionPipeline(corrector: corrector, timeout: 1.5).run("Let's meet on Friday. No wait, make that Monday. And remove the last period", enabled: true)
        print("FOUNDATION_MODEL_OUTCOME2: \(outcome2) in \(Date().timeIntervalSince(start2))s")
    }
}
