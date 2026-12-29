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
    case stopRecording
    case ignore
}

public struct PushToTalkStateMachine: Sendable {
    public private(set) var isPressed: Bool = false
    public var hotkey: HotkeyOption

    public init(hotkey: HotkeyOption = .rightOption) {
        self.hotkey = hotkey
    }

    public mutating func handleFlagsChanged(keyCode: UInt16, flags: CGEventFlags) -> PushToTalkAction {
        let flagActive = flags.contains(hotkey.requiredFlag)
        let otherDisallowed = !flags.intersection(hotkey.disallowedOtherFlags).isEmpty

        if isPressed {
            if !flagActive || otherDisallowed {
                isPressed = false
                return .stopRecording
            }
            return .ignore
        } else {
            guard hotkey.keyCodes.contains(keyCode) else {
                return .ignore
            }
            if flagActive && !otherDisallowed {
                isPressed = true
                return .startRecording
            }
            return .ignore
        }
    }

    public mutating func reset() {
        isPressed = false
    }
}
