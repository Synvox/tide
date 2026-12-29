# Tide

Tide is a native Swift menu bar app for macOS that turns your voice into text. Hold a key, speak, and when you let go the transcript is pasted wherever your cursor is. While you talk, a black panel grows out of the notch and shows a live waveform and the words as they are recognized.

Speech-to-text runs on your Mac. On macOS 26 and later Tide uses Apple's SpeechAnalyzer; on earlier versions it falls back to on-device SFSpeechRecognizer. Audio is never sent to a server.

## Using Tide

- **Hold to dictate.** Hold **Right Option**, speak, and release. Tide pastes the text and the notch closes.
- **Hands-free.** Double-press the key quickly to lock recording on. Press it again to paste and close.
- **Cancel.** Press **Esc** during hands-free recording to stop without pasting. A single quick tap does nothing.

The default key is Right Option. You can pick Left Option, either Option key, Right Command, or Fn/Globe from the menu bar menu. In hands-free mode the notch shows a small lock icon.

## Privacy

The microphone is off unless you are dictating. It turns on only while the notch is open for a dictation and shuts off completely when dictation ends. Launching the app, leaving it idle, and previewing the notch overlay never touch the microphone.

## Requirements

- macOS 15 or later. macOS 26 or later uses SpeechAnalyzer; macOS 15 uses the SFSpeechRecognizer fallback.
- Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build

```sh
git clone https://github.com/Synvox/tide.git
cd tide
./scripts/build_and_test.sh
```

The script generates `Tide.xcodeproj` with XcodeGen, runs the unit tests, and builds the Release app at `.build/DerivedData/Build/Products/Release/Tide.app`. Copy it to `~/Applications` and open it:

```sh
cp -R .build/DerivedData/Build/Products/Release/Tide.app ~/Applications/
open ~/Applications/Tide.app
```

The project uses automatic signing. Set `DEVELOPMENT_TEAM` in `project.yml` to your own team if you build it yourself.

## Permissions

Tide needs three permissions, which you can grant in System Settings under Privacy & Security. When you launch Tide with any permission missing, a setup window opens automatically to walk you through enabling them (and closes once all three are granted). You can reopen it anytime from the menu bar via **Set Up Permissions…**.

- **Microphone**, to hear you while you dictate.
- **Speech Recognition**, for on-device transcription.
- **Accessibility**, to paste the text at your cursor. Without it, Tide copies the text to the clipboard instead.
