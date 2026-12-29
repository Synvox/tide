import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

@MainActor
public final class GlobalHotkeyMonitor {
    private var stateMachine: PushToTalkStateMachine
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var globalKeyDownMonitor: Any?
    private var localKeyDownMonitor: Any?
    private var doubleTapTimeoutWorkItem: DispatchWorkItem?

    public var onStartRecording: (() -> Void)?
    public var onLockHandsFree: (() -> Void)?
    public var onStopRecording: (() -> Void)?
    public var onCancelRecording: (() -> Void)?

    public init(hotkey: HotkeyOption) {
        self.stateMachine = PushToTalkStateMachine(hotkey: hotkey)
    }

    public func updateHotkey(_ hotkey: HotkeyOption) {
        let wasActive = stateMachine.isActive
        cancelDoubleTapTimer()
        stateMachine.hotkey = hotkey
        stateMachine.reset()
        if wasActive {
            onCancelRecording?()
        }
    }

    public func resetState() {
        cancelDoubleTapTimer()
        stateMachine.reset()
    }

    public func start() {
        stop()
        globalFlagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            let now = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                self?.processFlagsChanged(keyCode: keyCode, flags: flags, now: now)
            }
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            let keyCode = event.keyCode
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            let now = ProcessInfo.processInfo.systemUptime
            self?.processFlagsChanged(keyCode: keyCode, flags: flags, now: now)
            return event
        }
        globalKeyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == UInt16(kVK_Escape) else { return }
            Task { @MainActor [weak self] in
                self?.processEscape()
            }
        }
        localKeyDownMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == UInt16(kVK_Escape), let self, self.stateMachine.isHandsFreeLocked {
                self.processEscape()
                return nil
            }
            return event
        }
    }

    public func stop() {
        cancelDoubleTapTimer()
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        if let globalKeyDownMonitor {
            NSEvent.removeMonitor(globalKeyDownMonitor)
            self.globalKeyDownMonitor = nil
        }
        if let localKeyDownMonitor {
            NSEvent.removeMonitor(localKeyDownMonitor)
            self.localKeyDownMonitor = nil
        }
        stateMachine.reset()
    }

    private func processFlagsChanged(keyCode: UInt16, flags: CGEventFlags, now: TimeInterval) {
        let action = stateMachine.handleFlagsChanged(keyCode: keyCode, flags: flags, now: now)
        handle(action)
    }

    private func processEscape() {
        guard stateMachine.isHandsFreeLocked else { return }
        let action = stateMachine.handleEscape()
        handle(action)
    }

    private func handle(_ action: PushToTalkAction) {
        switch action {
        case .startRecording:
            cancelDoubleTapTimer()
            onStartRecording?()
        case .awaitSecondTap:
            scheduleDoubleTapTimer()
        case .lockHandsFree:
            cancelDoubleTapTimer()
            onLockHandsFree?()
        case .stopAndPaste:
            cancelDoubleTapTimer()
            onStopRecording?()
        case .cancelRecording:
            cancelDoubleTapTimer()
            onCancelRecording?()
        case .ignore:
            break
        }
    }

    private func scheduleDoubleTapTimer() {
        cancelDoubleTapTimer()
        let window = stateMachine.doubleTapWindow
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.doubleTapTimeoutWorkItem = nil
            let action = self.stateMachine.handleDoubleTapTimeout(
                now: ProcessInfo.processInfo.systemUptime
            )
            self.handle(action)
        }
        doubleTapTimeoutWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + window, execute: work)
    }

    private func cancelDoubleTapTimer() {
        doubleTapTimeoutWorkItem?.cancel()
        doubleTapTimeoutWorkItem = nil
    }

    deinit {
        doubleTapTimeoutWorkItem?.cancel()
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
        }
        if let globalKeyDownMonitor {
            NSEvent.removeMonitor(globalKeyDownMonitor)
        }
        if let localKeyDownMonitor {
            NSEvent.removeMonitor(localKeyDownMonitor)
        }
    }
}
