import AVFoundation
import XCTest
@testable import Tide

final class AudioInputValidatorTests: XCTestCase {
    func testValidInputFormatIsAccepted() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        XCTAssertNoThrow(try AudioInputValidator.validate(hardware: format, output: format))
    }

    func testMismatchedInputFormatsThrowInsteadOfInstallingTap() throws {
        let hardware = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        let output = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        XCTAssertThrowsError(try AudioInputValidator.validate(hardware: hardware, output: output))
    }

    func testZeroSampleRateInputThrows() throws {
        var description = AudioStreamBasicDescription(
            mSampleRate: 0,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        let invalid = try XCTUnwrap(AVAudioFormat(streamDescription: &description))
        let output = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        XCTAssertThrowsError(try AudioInputValidator.validate(hardware: invalid, output: output))
    }

    func testMissingMicrophoneMessageExplainsHowToFixIt() {
        XCTAssertTrue(SpeechEngineError.microphoneUnavailable.localizedDescription.contains("Sound"))
    }
}
