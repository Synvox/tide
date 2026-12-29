import AppKit
import CoreGraphics
import Foundation

@MainActor
public final class GlobalHotkeyMonitor {
    private var stateMachine: PushToTalkStateMachine
    private var globalMonitor: Any?
    private var localMonitor: Any?

    public var onStartRecording: (() -> Void)?
    public var onStopRecording: (() -> Void)?

    public init(hotkey: HotkeyOption) {
        self.stateMachine = PushToTalkStateMachine(hotkey: hotkey)
    }

    public func updateHotkey(_ hotkey: HotkeyOption) {
        let wasPressed = stateMachine.isPressed
        stateMachine.hotkey = hotkey
        stateMachine.reset()
        if wasPressed {
            onStopRecording?()
        }
    }

    public func start() {
        stop()
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            Task { @MainActor [weak self] in
                self?.processFlagsChanged(keyCode: keyCode, flags: flags)
            }
        }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            self?.processFlagsChanged(keyCode: keyCode, flags: flags)
            return event
        }
    }

    public func stop() {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        stateMachine.reset()
    }

    private func processFlagsChanged(keyCode: UInt16, flags: CGEventFlags) {
        switch stateMachine.handleFlagsChanged(keyCode: keyCode, flags: flags) {
        case .startRecording:
            onStartRecording?()
        case .stopRecording:
            onStopRecording?()
        case .ignore:
            break
        }
    }

    deinit {
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
        }
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
        }
    }
}
