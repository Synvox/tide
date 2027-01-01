<h1><img src="docs/images/tide-icon.png" width="56" height="56" alt="Tide app icon" align="center"> Tide</h1>

Tide is a native Swift menu bar app for macOS that turns your voice into text. Hold a key, speak, and when you let go the transcript is copied to the clipboard, ready to paste with ⌘V. While you talk, a black panel grows out of the notch and fades into blurred smoked glass, showing a live aurora visualizer behind it and several lines of the words as they are recognized.

<p align="center">
  <img src="docs/images/tide.png" width="720" alt="Tide showing a live transcription in four lines on a dark glass panel extending from the top of the screen, with a blue and purple aurora glowing behind the panel and spilling onto a cloudy blue wallpaper">
</p>

Speech-to-text runs on your Mac. On macOS 26 and later Tide uses Apple's SpeechAnalyzer; on earlier versions it falls back to on-device SFSpeechRecognizer. Audio is never sent to a server.

## Using Tide

- **Hold to dictate.** Hold **Left Option**, speak, and release. Tide copies the text and the notch shows “Copied — press ⌘V to paste” before it closes.
- **Hands-free.** Double-press the key quickly to lock recording on. Press it again to copy and close.
- **Cancel.** Press **Esc** during hands-free recording to stop without pasting. A single quick tap does nothing.

The default key is Left Option. You can pick Right Option, either Option key, Right Command, Fn/Globe, or **Option + Space** from the menu bar menu. Tide remembers the hotkey you choose.

## Voice commands

You can edit dictation by voice while you talk. Say a command as its own short phrase, with a small pause before it, so the recognizer sets it off with punctuation. Tide matches commands case-insensitively and ignores punctuation the recognizer adds.

| Say | What it does |
| --- | --- |
| “scratch that”, “delete that”, “undo that”, “delete this” | Removes the most recent sentence |
| “delete the last word”, “delete last word” | Removes the last word |
| “delete the last sentence” | Removes the last sentence |
| “remove the last period”, “no period” | Removes a trailing period |
| “new line” | Starts a new line |
| “new paragraph” | Starts a new paragraph |
| “period”, “comma”, “question mark”, “exclamation mark” | Inserts that punctuation mark |
| “clear all”, “start over” | Clears everything dictated so far |

For example, “Meet me at noon. Scratch that. Meet me at one.” becomes “Meet me at one.”, and “See you tomorrow. Remove the last period.” becomes “See you tomorrow”.

A command only counts when the whole clause is the command, so ordinary sentences such as “I need to scratch that itch” or “I need to scratch that” are kept as spoken. When a command fires, the notch briefly shows a chip such as “Scratched”, with the removed words struck through.

### Smart corrections

For looser corrections, such as “Meet me Tuesday at 3. Actually make that Wednesday.”, Tide can use Apple's on-device language model (the Foundation Models framework, macOS 26 or later). When you finish dictating, if the text contains likely self-correction phrasing (“actually”, “I mean”, “no wait”, “make that”, “change … to …”, “scratch”, “delete”, “remove”, and similar), the notch shows “Polishing…” and the model rewrites the text with the spoken corrections applied and the correction phrases removed. This happens after the microphone has already shut off, and nothing leaves your Mac.

If the model takes longer than about 1.5 seconds, isn't available, or returns something suspicious (empty, or much longer than what you said), Tide keeps the text as recognized, with the voice commands above applied. **Smart corrections (on-device AI)** in the menu bar menu is on by default; if the model can't be used, the menu shows why, for example that Apple Intelligence is off.

The corrected text is what gets copied, or pasted when Auto-paste is on.

## Aurora visualizer

While you dictate, your transcript appears directly below the notch, with the same padding on the left, right, and bottom as the thickness of the notch. An aurora of luminous ribbons sits behind the panel, centered on its bottom edge, so half the light glows, blurred, through the smoked-glass lower part of the panel and half spills onto the desktop below. The ribbons flow, twist, and brighten with each syllable, respond to low, mid, and high speech frequencies, and settle into a gentle drift when you pause. They are silver when you are quiet and gain their full color as your voice gets louder.

Aurora visualizer ported from React Bits “Strands” by David Haz, https://reactbits.dev.

## Copying and pasting

By default Tide uses **Copy mode**: when you finish dictating, the text is placed on the clipboard (replacing what was there) and the notch says “Copied — press ⌘V to paste”, with the start of the text, for about 2 seconds. This needs no Accessibility permission.

If you would rather have Tide paste for you, turn on **Auto-paste (requires Accessibility)** in the menu bar menu. Auto-paste presses ⌘V in the front app and then restores your previous clipboard. It only works when Accessibility is granted; if it isn't, Tide falls back to Copy mode and shows the ⌘V hint.

In hands-free mode the notch shows a small lock icon.

## Privacy

The microphone is off unless you are dictating. It turns on only while the notch is open for a dictation and shuts off completely when dictation ends. Launching the app, leaving it idle, and previewing the notch overlay never touch the microphone.

## Requirements

- macOS 15 or later. macOS 26 or later uses SpeechAnalyzer; macOS 15 uses the SFSpeechRecognizer fallback.
- Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`)

## Build

```sh
git clone https://github.com/sailsapp/tide.git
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

Tide needs **Microphone** and **Speech Recognition**. It does not need Accessibility unless you turn on Auto-paste.

When you launch Tide with a required permission missing, a setup window opens automatically and walks you through enabling it. It closes once everything required is granted, and you can reopen it anytime from the menu bar via **Set Up Permissions…**.

- **Microphone**, to hear you while you dictate. The microphone is only open while you are dictating.
- **Speech Recognition**, for on-device transcription.
- **Keyboard Monitoring** (Input Monitoring), only if macOS prevents Tide from detecting the selected modifier hotkey. Left Option and the other modifier keys are detected with a listen-only event tap that watches modifier changes. If macOS disables that listener because Input Monitoring is missing, the setup window explains which permission to enable. Tide automatically restores the listener when permission is granted and after timeouts, sleep, or locking. **Option + Space** is a registered system hotkey and needs no keyboard permission. Neither requires Accessibility.
- **Accessibility**, only if **Auto-paste** is turned on. macOS describes this permission as letting an app control your Mac, which is why Copy mode is the default.
