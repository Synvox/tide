import AVFoundation
import Foundation
import Speech

@available(macOS 26.0, *)
public final class SpeechAnalyzerEngine: SpeechEngine {
    public let displayName = "Apple SpeechAnalyzer (On-Device)"
    public let isOnDevice = true

    private var audioEngine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var transcriber: SpeechTranscriber?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<String, Error>?
    private var isRunning = false

    public init() {}

    public func start(
        onTranscript: @escaping @Sendable (TranscriptUpdate) -> Void,
        onAudioLevel: @escaping @Sendable (CGFloat) -> Void,
        onStatus: @escaping @Sendable (SpeechEngineStatus) -> Void
    ) async throws {
        guard !isRunning else { throw SpeechEngineError.alreadyRunning }
        isRunning = true

        do {
            let preferredLocale = Locale.current
            let resolvedLocale: Locale
            if let supported = await SpeechTranscriber.supportedLocale(equivalentTo: preferredLocale) {
                resolvedLocale = supported
            } else if let enUS = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) {
                resolvedLocale = enUS
            } else {
                throw SpeechEngineError.localeUnsupported(preferredLocale.identifier)
            }

            let transcriber = SpeechTranscriber(
                locale: resolvedLocale,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: []
            )

            // Ensure on-device model assets are installed
            let assetStatus = await AssetInventory.status(forModules: [transcriber])
            switch assetStatus {
            case .installed:
                break
            case .supported, .downloading:
                onStatus(.downloadingModel)
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await request.downloadAndInstall()
                }
            case .unsupported:
                throw SpeechEngineError.localeUnsupported(resolvedLocale.identifier)
            @unknown default:
                break
            }

            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let hardwareFormat = inputNode.outputFormat(forBus: 0)
            guard hardwareFormat.channelCount > 0, hardwareFormat.sampleRate > 0 else {
                throw SpeechEngineError.microphoneUnavailable
            }

            let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
                compatibleWith: [transcriber],
                considering: hardwareFormat
            ) ?? hardwareFormat

            let converter: AVAudioConverter? = (hardwareFormat == targetFormat)
                ? nil
                : AVAudioConverter(from: hardwareFormat, to: targetFormat)

            if hardwareFormat != targetFormat && converter == nil {
                throw SpeechEngineError.audioConversionFailed
            }

            var continuationRef: AsyncStream<AnalyzerInput>.Continuation?
            let inputStream = AsyncStream<AnalyzerInput>(bufferingPolicy: .bufferingNewest(64)) { continuation in
                continuationRef = continuation
            }

            let analyzer = SpeechAnalyzer(modules: [transcriber])

            self.audioEngine = engine
            self.analyzer = analyzer
            self.transcriber = transcriber
            self.inputContinuation = continuationRef

            // Consume streaming results concurrently
            self.resultsTask = Task {
                var assembler = TranscriptAssembler()
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    assembler.apply(segment: text, isFinal: result.isFinal)
                    let update = TranscriptUpdate(
                        finalized: assembler.finalizedText,
                        volatile: assembler.volatileText,
                        combined: assembler.combinedText
                    )
                    onTranscript(update)
                }
                return assembler.combinedText
            }

            try await analyzer.start(inputSequence: inputStream)

            inputNode.installTap(onBus: 0, bufferSize: 1024, format: hardwareFormat) { buffer, _ in
                let level = AudioLevelSmoother.normalizedLevel(from: buffer)
                onAudioLevel(level)

                if let converter = converter {
                    if let converted = Self.convert(buffer: buffer, using: converter, to: targetFormat) {
                        continuationRef?.yield(AnalyzerInput(buffer: converted))
                    }
                } else {
                    continuationRef?.yield(AnalyzerInput(buffer: buffer))
                }
            }

            engine.prepare()
            try engine.start()
            onStatus(.listening)
        } catch {
            await cleanup()
            throw error
        }
    }

    public func stop() async throws -> String {
        guard isRunning else { return "" }

        stopAudioCapture()
        inputContinuation?.finish()
        inputContinuation = nil

        if let analyzer = analyzer {
            try? await analyzer.finalizeAndFinishThroughEndOfInput()
        }

        let finalText: String
        if let task = resultsTask {
            finalText = (try? await task.value) ?? ""
        } else {
            finalText = ""
        }

        await cleanup()
        return finalText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public func cancel() async {
        stopAudioCapture()
        inputContinuation?.finish()
        inputContinuation = nil
        if let analyzer = analyzer {
            await analyzer.cancelAndFinishNow()
        }
        resultsTask?.cancel()
        await cleanup()
    }

    private func stopAudioCapture() {
        if let engine = audioEngine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }

    private func cleanup() async {
        stopAudioCapture()
        audioEngine = nil
        analyzer = nil
        transcriber = nil
        inputContinuation = nil
        resultsTask = nil
        isRunning = false
    }

    private static func convert(
        buffer: AVAudioPCMBuffer,
        using converter: AVAudioConverter,
        to format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            return nil
        }

        var error: NSError?
        var consumed = false
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            if consumed {
                outStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, error == nil, outputBuffer.frameLength > 0 else {
            return nil
        }
        return outputBuffer
    }
}
