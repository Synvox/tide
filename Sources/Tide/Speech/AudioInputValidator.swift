import AVFoundation
import CoreAudio
import Foundation

enum AudioInputValidator {
    static func defaultInputDevice() -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var device = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device
        )
        guard status == noErr, device != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return device
    }

    static func hasInputStreams(_ device: AudioDeviceID) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        let status = AudioObjectGetPropertyDataSize(device, &address, 0, nil, &size)
        return status == noErr && size >= UInt32(MemoryLayout<AudioStreamID>.size)
    }

    static func requireDefaultInput() throws {
        guard let device = defaultInputDevice(), hasInputStreams(device) else {
            throw SpeechEngineError.microphoneUnavailable
        }
    }

    static func validate(hardware: AVAudioFormat, output: AVAudioFormat) throws {
        guard hardware.channelCount > 0, hardware.sampleRate.isFinite, hardware.sampleRate > 0,
              output.channelCount > 0, output.sampleRate.isFinite, output.sampleRate > 0,
              hardware.sampleRate == output.sampleRate else {
            throw SpeechEngineError.microphoneUnavailable
        }
    }

    static func format(for input: AVAudioInputNode) throws -> AVAudioFormat {
        try requireDefaultInput()
        let hardware = input.inputFormat(forBus: 0)
        let output = input.outputFormat(forBus: 0)
        try validate(hardware: hardware, output: output)
        return output
    }

    static func revalidate(_ input: AVAudioInputNode, expected: AVAudioFormat) throws {
        let current = try format(for: input)
        try validate(hardware: current, output: expected)
        guard current.channelCount == expected.channelCount else {
            throw SpeechEngineError.microphoneUnavailable
        }
    }
}

/// Watches input-device changes without opening the microphone.
final class MicrophoneDeviceMonitor {
    private let listener: AudioObjectPropertyListenerBlock
    private static let selectors = [
        kAudioHardwarePropertyDefaultInputDevice,
        kAudioHardwarePropertyDevices
    ]

    @MainActor
    init(onChange: @escaping @MainActor () -> Void) {
        listener = { _, _ in
            Task { @MainActor in onChange() }
        }
        for selector in Self.selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectAddPropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener
            )
        }
    }

    deinit {
        for selector in Self.selectors {
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, listener
            )
        }
    }
}
