import Foundation

public enum SpeechEngineFactory {
    public static func makeDefaultEngine() -> any SpeechEngine {
        if #available(macOS 26.0, *) {
            return SpeechAnalyzerEngine()
        } else {
            return SFSpeechRecognizerEngine()
        }
    }
}
