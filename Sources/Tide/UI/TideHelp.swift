import AppKit
import SwiftUI

struct TideHelpContent: Equatable {
    struct Command: Equatable {
        let phrases: String
        let action: String
    }

    let hold: String
    let handsFree: String
    let cancel = "Press Esc during hands-free dictation to cancel without copying or pasting."
    let deliveryTitle: String
    let delivery: String
    let smartTitle: String
    let smart: String
    let engine: String
    let privacy = "Your audio stays on this Mac. The microphone is on only while you dictate."
    let settings = "Change the hotkey from the Hotkey menu in Tide’s menu bar menu. Manage permissions in the setup window."

    static let commands: [Command] = [
        Command(phrases: "“Scratch that”", action: "Remove the last sentence"),
        Command(phrases: "“Delete last word” / “Delete last sentence”", action: "Remove the last word or sentence"),
        Command(phrases: "“New line” / “New paragraph”", action: "Start a new line or paragraph"),
        Command(phrases: "“Period”, “comma”, “question mark”, “exclamation mark”", action: "Insert punctuation"),
        Command(phrases: "“Clear all”", action: "Clear all dictated text")
    ]

    init(
        hotkey: HotkeyOption,
        autoPasteEnabled: Bool,
        accessibilityGranted: Bool,
        smartCorrectionsEnabled: Bool,
        smartCorrectionAvailability: SmartCorrectionAvailability,
        engine: String
    ) {
        hold = "Hold \(hotkey.displayName), speak, and release to finish."
        handsFree = "Double-tap \(hotkey.plainName) for hands-free dictation. Press it again to finish."
        self.engine = engine

        switch PasteModeSelector.mode(autoPasteEnabled: autoPasteEnabled, accessibilityGranted: accessibilityGranted) {
        case .autoPaste:
            deliveryTitle = "Your text — Auto-paste on"
            delivery = "When you finish, Tide pastes the text at your cursor and restores your previous clipboard."
        case .copy:
            if autoPasteEnabled {
                deliveryTitle = "Your text — Copied"
                delivery = "Auto-paste needs Accessibility permission. Until then, Tide copies your text; press ⌘V to paste it."
            } else {
                deliveryTitle = "Your text — Copied"
                delivery = "When you finish, Tide copies your text to the clipboard. Press ⌘V to paste it."
            }
        }

        if !smartCorrectionsEnabled {
            smartTitle = "Smart corrections — Off"
            smart = "Tide uses your text as spoken, with voice commands applied. Turn this on from Tide’s menu bar menu."
        } else if let reason = smartCorrectionAvailability.reason {
            smartTitle = "Smart corrections — Unavailable"
            let detail = reason.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            smart = "Currently unavailable: \(detail). Tide still applies the voice commands."
        } else {
            smartTitle = "Smart corrections — On"
            smart = "On-device AI applies self-corrections, like “Tuesday. Actually, make that Wednesday.” Turn this off from Tide’s menu bar menu."
        }
    }

    @MainActor
    init(coordinator: AppCoordinator) {
        self.init(
            hotkey: coordinator.selectedHotkey,
            autoPasteEnabled: coordinator.autoPasteEnabled,
            accessibilityGranted: coordinator.permissionsSetupModel.snapshot.accessibilityGranted,
            smartCorrectionsEnabled: coordinator.smartCorrectionsEnabled,
            smartCorrectionAvailability: coordinator.smartCorrectionAvailability,
            engine: coordinator.engineDisplayName
        )
    }
}

struct TideHelpView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var setup: PermissionsSetupModel
    var maxContentHeight: CGFloat = 900

    var body: some View {
        TideHelpBody(
            content: TideHelpContent(coordinator: coordinator),
            maxContentHeight: maxContentHeight,
            openSetup: { coordinator.openPermissionsSetup() }
        )
    }
}

/// Fits the content when possible and scrolls only on smaller displays.
struct TideHelpBody: View {
    let content: TideHelpContent
    var maxContentHeight: CGFloat = 900
    let openSetup: () -> Void
    private var version: String {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String else {
            return ""
        }
        return "Version \(value)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 54, height: 54)
                    .padding(-5)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tide")
                        .font(.title2.weight(.semibold))
                    Text(version)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 18)
            .padding(.bottom, 16)

            Divider()

            ViewThatFits(in: .vertical) {
                details
                ScrollView {
                    details
                }
            }
            .frame(maxHeight: maxContentHeight)

            Divider()

            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Hotkey and permissions")
                        .font(.headline)
                    Text(content.settings)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button("Set Up Permissions…", action: openSetup)
                    .controlSize(.large)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 14)
        }
        .frame(width: 580)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("How to dictate", symbol: "mic") {
                paragraph(content.hold)
                paragraph(content.handsFree)
                paragraph(content.cancel)
            }

            section("Voice commands", symbol: "text.bubble") {
                Text("Say a command as its own phrase, with a short pause before it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 16, verticalSpacing: 7) {
                    ForEach(TideHelpContent.commands, id: \.phrases) { command in
                        GridRow {
                            Text(command.phrases)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(command.action)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(.callout)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 1)
                )
            }

            section(content.deliveryTitle, symbol: "doc.on.clipboard") {
                paragraph(content.delivery)
            }
            section(content.smartTitle, symbol: "wand.and.stars") {
                paragraph(content.smart)
            }
            section("Speech recognition", symbol: "waveform") {
                paragraph("\(content.engine). \(content.privacy)")
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 18)
        .frame(width: 580, alignment: .leading)
    }

    private func section<Content: View>(
        _ title: String,
        symbol: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 5) {
                content()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }


    private func paragraph(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// Both utility windows share the app's activation policy so closing one
/// does not push the other behind another app.
@MainActor
enum TideWindowActivation {
    static let helpIdentifier = NSUserInterfaceItemIdentifier("TideHelpWindow")
    static let setupIdentifier = NSUserInterfaceItemIdentifier("TideSetupWindow")
    private static var elevated = false

    static func elevate() {
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            elevated = true
        }
    }

    static func restore(excluding window: NSWindow?) {
        let others = NSApp.windows.contains { other in
            other !== window && other.isVisible &&
                (other.identifier == helpIdentifier || other.identifier == setupIdentifier)
        }
        guard !others, elevated else { return }
        elevated = false
        NSApp.setActivationPolicy(.accessory)
    }
}

private final class TideHelpNSWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        performClose(nil)
    }
}

@MainActor
final class TideHelpWindowController: NSObject, NSWindowDelegate {
    private weak var coordinator: AppCoordinator?
    private var window: NSWindow?
    private var pollTimer: Timer?
    private var activeObserver: NSObjectProtocol?

    init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        super.init()
    }

    func show() {
        guard let coordinator else { return }
        coordinator.refreshPermissionStatus()
        coordinator.refreshSmartCorrectionAvailability()

        let isNew = window == nil
        let window: NSWindow
        if let existing = self.window {
            window = existing
        } else {
            let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }
                ?? NSScreen.main
            let maxHeight = max(240, (screen?.visibleFrame.height ?? 900) - 210)
            let hosting = NSHostingController(rootView: TideHelpView(
                coordinator: coordinator,
                setup: coordinator.permissionsSetupModel,
                maxContentHeight: maxHeight
            ))
            hosting.sizingOptions = [.preferredContentSize]
            window = TideHelpNSWindow(contentViewController: hosting)
            window.title = "Tide Help"
            window.identifier = TideWindowActivation.helpIdentifier
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.isMovableByWindowBackground = true
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
            window.delegate = self
            self.window = window
        }

        TideWindowActivation.elevate()
        if isNew {
            window.center()
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) }),
               window.screen != screen {
                let visible = screen.visibleFrame
                window.setFrameOrigin(NSPoint(
                    x: visible.midX - window.frame.width / 2,
                    y: visible.midY - window.frame.height / 2
                ))
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        startMonitoring()
    }

    private func startMonitoring() {
        if pollTimer == nil {
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            pollTimer = timer
        }
        if activeObserver == nil {
            activeObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refresh()
                }
            }
        }
    }

    private func refresh() {
        coordinator?.refreshPermissionStatus()
        coordinator?.refreshSmartCorrectionAvailability()
    }

    func windowWillClose(_ notification: Notification) {
        pollTimer?.invalidate()
        pollTimer = nil
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
            self.activeObserver = nil
        }
        guard let closing = window else { return }
        closing.delegate = nil
        window = nil
        TideWindowActivation.restore(excluding: closing)
        // Tear down the hosted view after AppKit finishes closing the window.
        DispatchQueue.main.async {
            closing.contentViewController = nil
        }
    }

    deinit {
        pollTimer?.invalidate()
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
    }
}

enum TideMenuProblem {
    static func title(
        permissions: PermissionSnapshot,
        hotkey: HotkeyOption,
        autoPasteEnabled: Bool,
        hotkeyUnavailable: Bool,
        microphoneMissing: Bool,
        hasError: Bool
    ) -> String? {
        let missing = permissions.missingRequired(hotkey: hotkey, autoPasteEnabled: autoPasteEnabled)
        let dictationMissing = missing.filter { $0 == .microphone || $0 == .speechRecognition }
        if dictationMissing.count > 1 {
            return "Permissions Needed…"
        }
        if dictationMissing.first == .microphone {
            return "Microphone Permission Needed…"
        }
        if dictationMissing.first == .speechRecognition {
            return "Speech Recognition Permission Needed…"
        }
        if microphoneMissing {
            return "Microphone Needed…"
        }
        if hotkeyUnavailable {
            return "Hotkey Unavailable — Set Up Tide…"
        }
        if missing.contains(.accessibility) {
            return "Accessibility Permission Needed…"
        }
        if hasError {
            return "Dictation Error — Set Up Tide…"
        }
        return nil
    }
}
