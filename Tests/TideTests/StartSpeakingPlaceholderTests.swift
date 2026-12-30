import XCTest
@testable import Tide

@MainActor
final class StartSpeakingPlaceholderTests: XCTestCase {
    func testDotsAnimateBackAndForth() {
        XCTAssertEqual(StartSpeakingPlaceholder.text, "Start Speaking")
        XCTAssertEqual(StartSpeakingPlaceholder.stepInterval, 0.4, accuracy: 0.0001)
        let dots = (0..<9).map { StartSpeakingPlaceholder.dots(at: $0) }
        XCTAssertEqual(dots, [".", "..", "...", "..", ".", "..", "...", "..", "."])
        for step in 0..<5 {
            XCTAssertEqual(StartSpeakingPlaceholder.dots(at: step, reduceMotion: true), "...")
        }
    }

    func testPlaceholderVisibilityDuringStartupAndHold() {
        var time: TimeInterval = 0
        var actions: [(TimeInterval, @MainActor () -> Void)] = []
        let spin = SpinDelay(
            now: { time },
            schedule: { after, action in
                actions.append((time + after, action))
                return {}
            }
        )
        func advance(_ target: TimeInterval) {
            time = target
            let due = actions.filter { $0.0 <= target }
            actions.removeAll { $0.0 <= target }
            for item in due { item.1() }
        }
        let model = NotchOverlayModel(spinDelay: spin)
        XCTAssertFalse(model.showsStartSpeakingPlaceholder)

        model.phase = .starting
        XCTAssertFalse(model.showsStartSpeakingPlaceholder)
        advance(0.5)
        XCTAssertTrue(model.showsStartingIndicator)
        XCTAssertFalse(model.showsStartSpeakingPlaceholder)

        advance(0.6)
        model.phase = .listening
        XCTAssertTrue(model.showsStartingIndicator)
        XCTAssertFalse(model.showsStartSpeakingPlaceholder)

        advance(1.5)
        XCTAssertFalse(model.showsStartingIndicator)
        XCTAssertTrue(model.showsStartSpeakingPlaceholder)
        XCTAssertEqual(model.finalizedTranscript, "")
        XCTAssertEqual(model.volatileTranscript, "")
    }

    func testPlaceholderWhileListeningEmptyAndWhenTextArrives() {
        for handsFree in [false, true] {
            let model = NotchOverlayModel()
            model.isHandsFree = handsFree
            model.phase = .starting
            model.phase = .listening
            XCTAssertTrue(model.showsStartSpeakingPlaceholder)

            model.volatileTranscript = "Hello"
            XCTAssertFalse(model.showsStartSpeakingPlaceholder)
            model.volatileTranscript = ""
            model.finalizedTranscript = "Hello."
            XCTAssertFalse(model.showsStartSpeakingPlaceholder)

            // A voice command emptied the transcript.
            model.commandCue = "Scratched"
            model.finalizedTranscript = ""
            XCTAssertFalse(model.showsStartSpeakingPlaceholder)
            model.commandCue = nil
            XCTAssertTrue(model.showsStartSpeakingPlaceholder)
            model.phase = .hidden
        }
    }

    func testPlaceholderHiddenWhenFinishedCancelledOrFailed() {
        let endings: [OverlayPhase] = [
            .finalizing, .polishing, .hidden, .inserted("Hello"), .copied("Hello"),
            .error("Failed"), .permissionRequired(["Microphone"]), .downloadingModel
        ]
        for ending in endings {
            let model = NotchOverlayModel()
            model.phase = .listening
            XCTAssertTrue(model.showsStartSpeakingPlaceholder)
            model.phase = ending
            XCTAssertFalse(model.showsStartSpeakingPlaceholder, "\(ending)")
            XCTAssertEqual(model.finalizedTranscript, "")
            XCTAssertEqual(model.volatileTranscript, "")
        }

        let fast = NotchOverlayModel()
        fast.phase = .starting
        fast.phase = .listening
        fast.volatileTranscript = "Early words"
        XCTAssertFalse(fast.showsStartSpeakingPlaceholder)
    }
}
