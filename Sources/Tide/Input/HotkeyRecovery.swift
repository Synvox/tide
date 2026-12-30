import ApplicationServices
import CoreGraphics
import Foundation

enum HotkeyTapState: Equatable {
    case missing, invalid, disabled, enabled
}

enum HotkeyRecoveryTrigger: Equatable {
    case periodic
    case disabledBySystem
    case systemResume
}

struct HotkeyInputAccess: Equatable {
    var inputMonitoring: Bool
    /// Accessibility is never required for the hotkey, but a change can affect whether
    /// macOS delivers events, so recreate the listen-only tap when it changes.
    var accessibility: Bool

    static func current() -> HotkeyInputAccess {
        HotkeyInputAccess(
            inputMonitoring: CGPreflightListenEventAccess(),
            accessibility: AXIsProcessTrusted()
        )
    }
}

/// Restores a modifier listener without resetting the user's saved hotkey.
@MainActor
final class HotkeyRecoveryController {
    private let state: () -> HotkeyTapState
    private let enable: () -> Void
    private let recreate: () -> Void
    private let access: () -> HotkeyInputAccess
    private let now: () -> TimeInterval
    private var lastAccess: HotkeyInputAccess?
    private var lastRetry: TimeInterval?

    /// Repeated attempts are throttled while macOS refuses to enable the tap.
    static let retryInterval: TimeInterval = 15

    init(
        state: @escaping () -> HotkeyTapState,
        enable: @escaping () -> Void,
        recreate: @escaping () -> Void,
        access: @escaping () -> HotkeyInputAccess,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.state = state
        self.enable = enable
        self.recreate = recreate
        self.access = access
        self.now = now
    }

    private(set) var isDegraded = false
    private var lastAttempt: TimeInterval = 0

    func reset() {
        lastAccess = access()
        isDegraded = state() != .enabled
        lastRetry = isDegraded ? now() : nil
        lastAttempt = now()
    }

    @discardableResult
    func replace() -> Bool {
        lastRetry = now()
        lastAttempt = now()
        recreate()
        if state() != .enabled { isDegraded = true }
        return state() == .enabled
    }

    /// Returns true when the listener was repaired or replaced, or is still broken.
    @discardableResult
    func check(_ trigger: HotkeyRecoveryTrigger) -> Bool {
        let currentAccess = access()
        let accessChanged = lastAccess != nil && lastAccess != currentAccess
        lastAccess = currentAccess

        if trigger == .systemResume || accessChanged {
            replace()
            return true
        }

        let current = state()
        if current == .enabled && trigger != .disabledBySystem {
            // macOS may briefly report a tap as enabled before disabling it again
            // because permission is missing. Confirm that it stays enabled.
            if isDegraded && now() - lastAttempt < 1 {
                return false
            }
            isDegraded = false
            lastRetry = nil
            return false
        }

        if current != .enabled && !currentAccess.inputMonitoring {
            isDegraded = true
        }

        if isDegraded, let lastRetry, now() - lastRetry < Self.retryInterval {
            return true
        }

        lastAttempt = now()
        if current == .disabled || current == .enabled {
            enable()
            if state() == .enabled {
                lastRetry = now()
                return true
            }
        }

        isDegraded = true
        if let lastRetry, now() - lastRetry < Self.retryInterval {
            return true
        }
        replace()
        return true
    }

}

public enum HotkeyPreferences {
    public static let key = "Tide.selectedHotkey"
    public static let explicitKey = "Tide.selectedHotkeyExplicit"

    /// Previous versions saved a hotkey only when the user selected one from the menu,
    /// so any existing saved value is preserved unless it is marked as automatic.
    public static func load(from defaults: UserDefaults = .standard) -> HotkeyOption {
        guard let saved = defaults.string(forKey: key) else { return .defaultHotkey }
        if defaults.object(forKey: explicitKey) as? Bool == false {
            defaults.removeObject(forKey: key)
            defaults.removeObject(forKey: explicitKey)
            return .defaultHotkey
        }
        return HotkeyOption(rawValue: saved) ?? .defaultHotkey
    }

    public static func save(_ hotkey: HotkeyOption, to defaults: UserDefaults = .standard) {
        defaults.set(hotkey.rawValue, forKey: key)
        defaults.set(true, forKey: explicitKey)
    }
}
