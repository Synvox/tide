import Carbon.HIToolbox
import CoreGraphics
import Foundation

public enum HotkeyOption: String, CaseIterable, Identifiable, Codable, Sendable {
    case rightOption
    case leftOption
    case eitherOption
    case rightCommand
    case fnGlobe

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .rightOption: return "Right Option (⌥)"
        case .leftOption: return "Left Option (⌥)"
        case .eitherOption: return "Either Option (⌥)"
        case .rightCommand: return "Right Command (⌘)"
        case .fnGlobe: return "Fn / Globe (🌐)"
        }
    }

    public var plainName: String {
        switch self {
        case .rightOption: return "Right Option"
        case .leftOption: return "Left Option"
        case .eitherOption: return "Option"
        case .rightCommand: return "Right Command"
        case .fnGlobe: return "Fn / Globe"
        }
    }

    public var shortBadge: String {
        switch self {
        case .rightOption: return "Right ⌥"
        case .leftOption: return "Left ⌥"
        case .eitherOption: return "⌥ Option"
        case .rightCommand: return "Right ⌘"
        case .fnGlobe: return "Fn"
        }
    }

    public var keyCodes: Set<UInt16> {
        switch self {
        case .rightOption: return [UInt16(kVK_RightOption)]
        case .leftOption: return [UInt16(kVK_Option)]
        case .eitherOption: return [UInt16(kVK_Option), UInt16(kVK_RightOption)]
        case .rightCommand: return [UInt16(kVK_RightCommand)]
        case .fnGlobe: return [UInt16(kVK_Function)]
        }
    }

    public var requiredFlag: CGEventFlags {
        switch self {
        case .rightOption, .leftOption, .eitherOption: return .maskAlternate
        case .rightCommand: return .maskCommand
        case .fnGlobe: return .maskSecondaryFn
        }
    }

    /// Other modifier flags that indicate the user is pressing a shortcut combo rather than bare push-to-talk.
    public var disallowedOtherFlags: CGEventFlags {
        switch self {
        case .rightOption, .leftOption, .eitherOption:
            return [.maskCommand, .maskControl]
        case .rightCommand:
            return [.maskAlternate, .maskControl, .maskShift]
        case .fnGlobe:
            return [.maskCommand, .maskAlternate, .maskControl]
        }
    }
}

public enum PushToTalkAction: Equatable, Sendable {
    case startRecording
    case awaitSecondTap
    case lockHandsFree
    case stopAndPaste
    case cancelRecording
    case ignore
}

/// Pure state machine supporting both hold-to-talk and double-tap hands-free lock.
public struct PushToTalkStateMachine: Sendable {
    public static let defaultShortTapThreshold: TimeInterval = 0.25
    public static let defaultDoubleTapWindow: TimeInterval = 0.35

    public enum State: Equatable, Sendable {
        case idle
        case holding(pressTime: TimeInterval)
        case awaitingSecondTap(releaseTime: TimeInterval)
        case handsFreeLocked(awaitingLockKeyRelease: Bool)
        case finishingHandsFree
    }

    public private(set) var state: State = .idle
    public var hotkey: HotkeyOption
    public var shortTapThreshold: TimeInterval
    public var doubleTapWindow: TimeInterval

    public var isPressed: Bool {
        switch state {
        case .holding, .finishingHandsFree:
            return true
        case .handsFreeLocked(let awaiting):
            return awaiting
        case .idle, .awaitingSecondTap:
            return false
        }
    }

    public var isActive: Bool {
        switch state {
        case .holding, .awaitingSecondTap, .handsFreeLocked:
            return true
        case .idle, .finishingHandsFree:
            return false
        }
    }

    public var isHandsFreeLocked: Bool {
        if case .handsFreeLocked = state { return true }
        return false
    }

    public init(
        hotkey: HotkeyOption = .rightOption,
        shortTapThreshold: TimeInterval = PushToTalkStateMachine.defaultShortTapThreshold,
        doubleTapWindow: TimeInterval = PushToTalkStateMachine.defaultDoubleTapWindow
    ) {
        self.hotkey = hotkey
        self.shortTapThreshold = shortTapThreshold
        self.doubleTapWindow = doubleTapWindow
    }

    public mutating func handleFlagsChanged(
        keyCode: UInt16,
        flags: CGEventFlags,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> PushToTalkAction {
        let flagActive = flags.contains(hotkey.requiredFlag)
        let otherDisallowed = !flags.intersection(hotkey.disallowedOtherFlags).isEmpty
        let isTargetKey = hotkey.keyCodes.contains(keyCode)

        switch state {
        case .idle:
            guard isTargetKey, flagActive, !otherDisallowed else {
                return .ignore
            }
            state = .holding(pressTime: now)
            return .startRecording

        case .holding(let pressTime):
            let heldDuration = now - pressTime
            if otherDisallowed {
                state = .idle
                return heldDuration < shortTapThreshold ? .cancelRecording : .stopAndPaste
            }
            if !flagActive {
                if heldDuration < shortTapThreshold {
                    state = .awaitingSecondTap(releaseTime: now)
                    return .awaitSecondTap
                } else {
                    state = .idle
                    return .stopAndPaste
                }
            }
            return .ignore

        case .awaitingSecondTap(let releaseTime):
            if now - releaseTime > doubleTapWindow {
                state = .idle
                return .cancelRecording
            }
            if otherDisallowed {
                state = .idle
                return .cancelRecording
            }
            if isTargetKey && flagActive {
                state = .handsFreeLocked(awaitingLockKeyRelease: true)
                return .lockHandsFree
            }
            return .ignore

        case .handsFreeLocked(let awaitingLockKeyRelease):
            if awaitingLockKeyRelease {
                if !flagActive {
                    state = .handsFreeLocked(awaitingLockKeyRelease: false)
                }
                return .ignore
            } else {
                if isTargetKey && flagActive && !otherDisallowed {
                    state = .finishingHandsFree
                    return .stopAndPaste
                }
                return .ignore
            }

        case .finishingHandsFree:
            if !flagActive {
                state = .idle
            }
            return .ignore
        }
    }

    public mutating func handleDoubleTapTimeout(
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> PushToTalkAction {
        guard case .awaitingSecondTap(let releaseTime) = state else {
            return .ignore
        }
        if now - releaseTime >= doubleTapWindow {
            state = .idle
            return .cancelRecording
        }
        return .ignore
    }

    public mutating func handleEscape() -> PushToTalkAction {
        switch state {
        case .holding, .awaitingSecondTap, .handsFreeLocked:
            state = .idle
            return .cancelRecording
        case .idle, .finishingHandsFree:
            return .ignore
        }
    }

    public mutating func reset() {
        state = .idle
    }
}
