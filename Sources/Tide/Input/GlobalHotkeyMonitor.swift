import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

@MainActor
public final class GlobalHotkeyMonitor {
    private var stateMachine: PushToTalkStateMachine
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var doubleTapTimeoutWorkItem: DispatchWorkItem?
    private var permissionRetryTimer: Timer?

    private var carbonHandler: EventHandlerRef?
    private var carbonHotkey: EventHotKeyRef?
    private var escapeHotkey: EventHotKeyRef?
    private static let hotkeySignature: OSType = 0x54494445 // 'TIDE'
    private static let dictationHotkeyID: UInt32 = 1
    private static let escapeHotkeyID: UInt32 = 2

    public var onStartRecording: (() -> Void)?
    public var onLockHandsFree: (() -> Void)?
    public var onStopRecording: (() -> Void)?
    public var onCancelRecording: (() -> Void)?

    /// Which mechanism is currently listening, for diagnostics.
    public private(set) var activeMechanism: String = "none"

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
        start()
    }

    public func resetState() {
        cancelDoubleTapTimer()
        stateMachine.reset()
        updateEscapeHotkeyRegistration()
    }

    public func start() {
        stop()
        installCarbonHandlerIfNeeded()

        if stateMachine.hotkey.usesRegisteredHotkey {
            registerCarbonDictationHotkey()
        } else {
            installModifierMonitor()
        }
    }

    public func stop() {
        cancelDoubleTapTimer()
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = nil
        removeModifierMonitor()
        unregisterCarbonDictationHotkey()
        unregisterEscapeHotkey()
        stateMachine.reset()
        activeMechanism = "none"
    }

    // MARK: - Modifier-only hotkeys (listen-only CGEventTap on flagsChanged)

    private func installModifierMonitor() {
        // Listen-only session tap: observes modifier changes without modifying or blocking them.
        // Never uses Accessibility. Falls back to NSEvent monitors if the tap can't be created
        // (for example before Input Monitoring is granted on systems that require it).
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: { _, type, event, refcon in
                if let refcon {
                    let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
                    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                        MainActor.assumeIsolated {
                            monitor.reenableTap()
                        }
                    } else if type == .flagsChanged {
                        let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
                        let flags = event.flags
                        let now = ProcessInfo.processInfo.systemUptime
                        MainActor.assumeIsolated {
                            monitor.processFlagsChanged(keyCode: keyCode, flags: flags, now: now)
                        }
                    }
                }
                return Unmanaged.passUnretained(event)
            },
            userInfo: refcon
        ) {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            eventTap = tap
            eventTapSource = source
            activeMechanism = "listenOnlyEventTap"
        } else {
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
            activeMechanism = "nsEventMonitor"
            scheduleTapRetry()
        }
    }

    /// If we fell back to NSEvent monitors, periodically try to upgrade to the event tap
    /// (e.g. after the user grants Input Monitoring).
    private func scheduleTapRetry() {
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.activeMechanism == "nsEventMonitor" else { return }
                if CGPreflightListenEventAccess() {
                    self.start()
                }
            }
        }
    }

    private func reenableTap() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: true)
        }
    }

    private func removeModifierMonitor() {
        if let eventTap {
            CGEvent.tapEnable(tap: eventTap, enable: false)
            if let eventTapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), eventTapSource, .commonModes)
            }
            CFMachPortInvalidate(eventTap)
            self.eventTap = nil
            self.eventTapSource = nil
        }
        if let globalFlagsMonitor {
            NSEvent.removeMonitor(globalFlagsMonitor)
            self.globalFlagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
    }

    // MARK: - Registered hotkeys (Carbon RegisterEventHotKey, no permission needed)

    private func installCarbonHandlerIfNeeded() {
        guard carbonHandler == nil else { return }
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, refcon in
            guard let event, let refcon else { return noErr }
            var hkID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hkID
            )
            guard status == noErr, hkID.signature == GlobalHotkeyMonitor.hotkeySignature else {
                return OSStatus(eventNotHandledErr)
            }
            let isPressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let id = hkID.id
            let monitor = Unmanaged<GlobalHotkeyMonitor>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated {
                monitor.handleCarbonHotkey(id: id, isPressed: isPressed)
            }
            return noErr
        }, 2, &specs, refcon, &carbonHandler)
    }

    private func registerCarbonDictationHotkey() {
        guard let carbon = stateMachine.hotkey.carbonHotkey else { return }
        let id = EventHotKeyID(signature: Self.hotkeySignature, id: Self.dictationHotkeyID)
        let status = RegisterEventHotKey(
            carbon.keyCode,
            carbon.modifiers,
            id,
            GetApplicationEventTarget(),
            0,
            &carbonHotkey
        )
        activeMechanism = status == noErr ? "carbonHotkey" : "carbonHotkeyFailed(\(status))"
    }

    private func unregisterCarbonDictationHotkey() {
        if let carbonHotkey {
            UnregisterEventHotKey(carbonHotkey)
            self.carbonHotkey = nil
        }
    }

    private func handleCarbonHotkey(id: UInt32, isPressed: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        if id == Self.escapeHotkeyID {
            guard isPressed else { return }
            processEscape()
            return
        }
        guard id == Self.dictationHotkeyID else { return }
        let action = stateMachine.handleRegisteredHotkey(isPressed: isPressed, now: now)
        handle(action)
    }

    /// Escape cancels hands-free recording. Registered as a Carbon hotkey only while hands-free
    /// is locked so it needs no keyboard permission and doesn't swallow Escape otherwise.
    private func updateEscapeHotkeyRegistration() {
        let wantsEscape = stateMachine.isHandsFreeLocked
        if wantsEscape && escapeHotkey == nil {
            installCarbonHandlerIfNeeded()
            let id = EventHotKeyID(signature: Self.hotkeySignature, id: Self.escapeHotkeyID)
            RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &escapeHotkey)
        } else if !wantsEscape {
            unregisterEscapeHotkey()
        }
    }

    private func unregisterEscapeHotkey() {
        if let escapeHotkey {
            UnregisterEventHotKey(escapeHotkey)
            self.escapeHotkey = nil
        }
    }

    // MARK: - State machine plumbing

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
        updateEscapeHotkeyRegistration()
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
}
