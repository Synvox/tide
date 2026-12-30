import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import OSLog

@MainActor
public final class GlobalHotkeyMonitor {
    private var stateMachine: PushToTalkStateMachine
    private var eventTap: CFMachPort?
    private var eventTapSource: CFRunLoopSource?
    private var globalFlagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var doubleTapTimeoutWorkItem: DispatchWorkItem?
    private var permissionRetryTimer: Timer?
    private var systemObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var recovery: HotkeyRecoveryController?
    private var isRunning = false
    private var generation = 0
    private var verificationPending = false
    private static let logger = Logger(subsystem: "com.ryanallred.tide", category: "hotkey")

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

    public private(set) var isUnavailable = false
    public var onAvailabilityChanged: ((Bool) -> Void)?

    public init(hotkey: HotkeyOption = .defaultHotkey) {
        self.stateMachine = PushToTalkStateMachine(hotkey: hotkey)
        recovery = HotkeyRecoveryController(
            state: { [weak self] in self?.tapState ?? .missing },
            enable: { [weak self] in
                guard let tap = self?.eventTap, CFMachPortIsValid(tap) else { return }
                CGEvent.tapEnable(tap: tap, enable: true)
            },
            recreate: { [weak self] in
                guard let self else { return }
                Self.logger.notice("Recreating hotkey listener")
                self.removeModifierMonitor()
                self.installModifierMonitor()
            },
            access: { HotkeyInputAccess.current() }
        )
    }

    private var tapState: HotkeyTapState {
        guard let eventTap else { return .missing }
        guard CFMachPortIsValid(eventTap) else { return .invalid }
        return CGEvent.tapIsEnabled(tap: eventTap) ? .enabled : .disabled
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
        isRunning = true
        installCarbonHandlerIfNeeded()

        if stateMachine.hotkey.usesRegisteredHotkey {
            registerCarbonDictationHotkey()
        } else {
            installModifierMonitor()
            recovery?.reset()
            startHealthMonitoring()
        }
        publishHealth()
        Self.logger.notice("Hotkey started: \(self.stateMachine.hotkey.rawValue, privacy: .public), mechanism: \(self.activeMechanism, privacy: .public), unavailable: \(self.isUnavailable, privacy: .public)")
    }

    public func stop() {
        isRunning = false
        generation += 1
        cancelDoubleTapTimer()
        permissionRetryTimer?.invalidate()
        permissionRetryTimer = nil
        for (center, observer) in systemObservers {
            center.removeObserver(observer)
        }
        systemObservers.removeAll()
        removeModifierMonitor()
        unregisterCarbonDictationHotkey()
        unregisterEscapeHotkey()
        stateMachine.reset()
        activeMechanism = "none"
        setUnavailable(false)
    }

    deinit {
        permissionRetryTimer?.invalidate()
        doubleTapTimeoutWorkItem?.cancel()
        for (center, observer) in systemObservers {
            center.removeObserver(observer)
        }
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
                            if monitor.recovery?.blockedByPermission == true {
                                monitor.recovery?.receivedEvent()
                                monitor.publishHealth()
                            }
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
        }
    }

    private func reenableTap() {
        Self.logger.notice("Hotkey event tap was disabled by macOS")
        // Recover outside the tap callback.
        let currentGeneration = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning, self.generation == currentGeneration else { return }
            self.checkHealth(.disabledBySystem)
        }
    }

    private func observe(
        _ center: NotificationCenter,
        _ name: Notification.Name,
        _ action: @escaping @MainActor (GlobalHotkeyMonitor) -> Void
    ) {
        let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isRunning else { return }
                action(self)
            }
        }
        systemObservers.append((center, observer))
    }

    private func startHealthMonitoring() {
        let timer = Timer(timeInterval: 3.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.checkHealth(.periodic)
            }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        permissionRetryTimer = timer

        let workspace = NSWorkspace.shared.notificationCenter
        observe(workspace, NSWorkspace.willSleepNotification) { $0.suspend("sleep") }
        observe(workspace, NSWorkspace.didWakeNotification) { $0.resume("sleep") }
        observe(workspace, NSWorkspace.sessionDidResignActiveNotification) { $0.suspend("session") }
        observe(workspace, NSWorkspace.sessionDidBecomeActiveNotification) { $0.resume("session") }
        observe(workspace, NSWorkspace.screensDidWakeNotification) { monitor in
            monitor.checkHealth(.systemResume)
        }

        let distributed = DistributedNotificationCenter.default()
        observe(distributed, Notification.Name("com.apple.screenIsLocked")) { $0.suspend("lock") }
        observe(distributed, Notification.Name("com.apple.screenIsUnlocked")) { $0.resume("lock") }

        observe(NotificationCenter.default, NSApplication.didBecomeActiveNotification) {
            $0.checkHealth(.periodic)
        }
    }

    private func suspend(_ reason: String) {
        // The release may never arrive if the Mac sleeps or locks during dictation.
        if stateMachine.isActive {
            resetState()
            onCancelRecording?()
        }
    }

    private func resume(_ reason: String) {
        checkHealth(.systemResume)
    }

    @discardableResult
    func checkHealth(_ trigger: HotkeyRecoveryTrigger = .periodic) -> Bool {
        guard isRunning else { return !isUnavailable }
        if stateMachine.hotkey.usesRegisteredHotkey {
            if activeMechanism != "carbonHotkey" {
                registerCarbonDictationHotkey()
            }
            publishHealth()
            return !isUnavailable
        }

        let previous = tapState
        let touched = recovery?.check(trigger) ?? false
        let available = tapState == .enabled
        if touched {
            recoverInterruptedDictation(available: available)
        }
        if previous != tapState && recovery?.blockedByPermission != true {
            Self.logger.notice("Hotkey event tap state changed; enabled: @I(available, privacy: .public)")
        }
        if recovery?.isDegraded == true && recovery?.blockedByPermission == false && available && !verificationPending {
            verificationPending = true
            let currentGeneration = generation
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in
                guard let self else { return }
                self.verificationPending = false
                guard self.isRunning, self.generation == currentGeneration else { return }
                self.checkHealth(.periodic)
            }
        }
        publishHealth()
        return !isUnavailable
    }

    private func recoverInterruptedDictation(available: Bool) {
        if !available {
            // Do not leave the microphone open when Tide can no longer see the stop key.
            if stateMachine.isActive {
                resetState()
                onCancelRecording?()
            }
            return
        }
        let keyReleased = !CGEventSource.flagsState(.combinedSessionState)
            .contains(stateMachine.hotkey.requiredFlag)
        switch stateMachine.state {
        case .holding:
            if keyReleased {
                resetState()
                onCancelRecording?()
            }
        case .finishingHandsFree:
            if keyReleased {
                resetState()
            }
        case .idle, .awaitingSecondTap, .handsFreeLocked:
            break
        }
    }

    private func publishHealth() {
        guard isRunning else { return }
        if stateMachine.hotkey.usesRegisteredHotkey {
            setUnavailable(activeMechanism != "carbonHotkey")
        } else {
            setUnavailable(tapState != .enabled || recovery?.isDegraded == true)
        }
    }

    private func setUnavailable(_ unavailable: Bool) {
        guard isUnavailable != unavailable else { return }
        isUnavailable = unavailable
        Self.logger.notice("Hotkey listener unavailable: \(unavailable, privacy: .public), input monitoring: \(CGPreflightListenEventAccess(), privacy: .public)")
        onAvailabilityChanged?(unavailable)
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
        if action != .ignore {
            Self.logger.notice("Hotkey received: \(String(describing: action), privacy: .public)")
        }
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
