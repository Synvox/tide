import Foundation

@MainActor
public final class PermissionsSetupModel: ObservableObject {
    @Published public private(set) var snapshot: PermissionSnapshot
    @Published public private(set) var isVisible: Bool = false
    @Published public private(set) var isAllGrantedCelebration: Bool = false
    @Published public var hotkeyName: String
    @Published public private(set) var hotkey: HotkeyOption
    @Published public private(set) var autoPasteEnabled: Bool

    public private(set) var hasEvaluatedLaunchPresentation: Bool = false

    public var onRequestOpenWindow: (() -> Void)?
    public var onRequestCloseWindow: (() -> Void)?

    private let permissionProvider: any PermissionProviding
    private let autoCloseDelaySeconds: TimeInterval
    private var openedWithMissingPermissions: Bool = false
    private var autoCloseTask: Task<Void, Never>?

    public init(
        permissionProvider: any PermissionProviding,
        hotkey: HotkeyOption = .rightOption,
        autoPasteEnabled: Bool = false,
        autoCloseDelaySeconds: TimeInterval = 2.0
    ) {
        self.permissionProvider = permissionProvider
        self.hotkey = hotkey
        self.hotkeyName = hotkey.plainName
        self.autoPasteEnabled = autoPasteEnabled
        self.autoCloseDelaySeconds = autoCloseDelaySeconds
        self.snapshot = permissionProvider.snapshot
    }

    /// Permissions required for the current hotkey and paste mode.
    public var requiredPermissions: [RequiredPermission] {
        PermissionSnapshot.requiredPermissions(hotkey: hotkey, autoPasteEnabled: autoPasteEnabled)
    }

    public var missingRequiredPermissions: [RequiredPermission] {
        snapshot.missingRequired(hotkey: hotkey, autoPasteEnabled: autoPasteEnabled)
    }

    public var allRequiredGranted: Bool {
        snapshot.allRequiredGranted(hotkey: hotkey, autoPasteEnabled: autoPasteEnabled)
    }

    public func updateConfiguration(hotkey: HotkeyOption, autoPasteEnabled: Bool) {
        self.hotkey = hotkey
        self.hotkeyName = hotkey.plainName
        self.autoPasteEnabled = autoPasteEnabled
        refreshStatus()
    }

    /// Evaluates whether to present the setup window automatically on app launch.
    /// Runs at most once per launch to prevent repeated reopening loops.
    @discardableResult
    public func evaluateLaunchPresentation() -> Bool {
        guard !hasEvaluatedLaunchPresentation else { return false }
        hasEvaluatedLaunchPresentation = true

        permissionProvider.refresh()
        snapshot = permissionProvider.snapshot

        guard !allRequiredGranted else { return false }
        present()
        return true
    }

    /// Opens the setup window on demand (from the menu bar or when a hotkey press lacks permissions).
    public func present() {
        autoCloseTask?.cancel()
        autoCloseTask = nil

        permissionProvider.refresh()
        snapshot = permissionProvider.snapshot
        openedWithMissingPermissions = !allRequiredGranted
        isAllGrantedCelebration = allRequiredGranted
        isVisible = true
        onRequestOpenWindow?()
    }

    /// Refreshes permission statuses using authorization-status APIs only (never touches the microphone).
    public func refreshStatus() {
        permissionProvider.refresh()
        let updated = permissionProvider.snapshot
        snapshot = updated

        guard isVisible else { return }

        if allRequiredGranted {
            if !isAllGrantedCelebration {
                isAllGrantedCelebration = true
            }
            if openedWithMissingPermissions && autoCloseTask == nil {
                scheduleAutoClose()
            }
        } else {
            isAllGrantedCelebration = false
            openedWithMissingPermissions = true
            autoCloseTask?.cancel()
            autoCloseTask = nil
        }
    }

    public func dismiss() {
        autoCloseTask?.cancel()
        autoCloseTask = nil
        guard isVisible else { return }
        isVisible = false
        onRequestCloseWindow?()
    }

    public func handleWindowClosedByUser() {
        autoCloseTask?.cancel()
        autoCloseTask = nil
        isVisible = false
    }

    public func handleMicrophoneAction() {
        permissionProvider.refresh()
        snapshot = permissionProvider.snapshot
        switch snapshot.microphoneStatus {
        case .notDetermined:
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.permissionProvider.requestMicrophoneIfNeeded()
                self.refreshStatus()
            }
        case .denied:
            permissionProvider.openSystemSettings(.microphone)
        case .granted:
            refreshStatus()
        }
    }

    public func handleSpeechAction() {
        permissionProvider.refresh()
        snapshot = permissionProvider.snapshot
        switch snapshot.speechStatus {
        case .notDetermined:
            Task { @MainActor [weak self] in
                guard let self else { return }
                _ = await self.permissionProvider.requestSpeechRecognitionIfNeeded()
                self.refreshStatus()
            }
        case .denied:
            permissionProvider.openSystemSettings(.speechRecognition)
        case .granted:
            refreshStatus()
        }
    }

    public func handleKeyboardMonitoringAction() {
        permissionProvider.refresh()
        if permissionProvider.snapshot.inputMonitoringStatus == .notDetermined {
            permissionProvider.requestInputMonitoring()
        }
        permissionProvider.openSystemSettings(.inputMonitoring)
        refreshStatus()
    }

    public func handleAccessibilityAction() {
        permissionProvider.promptAccessibility()
        permissionProvider.openSystemSettings(.accessibility)
        refreshStatus()
    }

    private func scheduleAutoClose() {
        autoCloseTask?.cancel()
        let delay = autoCloseDelaySeconds
        autoCloseTask = Task { @MainActor [weak self] in
            let nanos = UInt64(max(0, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self, self.isVisible, self.allRequiredGranted else { return }
            self.dismiss()
        }
    }

    deinit {
        autoCloseTask?.cancel()
    }
}
