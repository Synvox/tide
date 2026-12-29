import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation

@MainActor
public protocol TextInserting: AnyObject {
    @discardableResult
    func insertAtCursor(_ text: String) -> Bool
}

public struct PasteboardSnapshot: Sendable {
    public struct Item: Sendable {
        public let payloads: [(typeRawValue: String, data: Data)]
    }

    public let items: [Item]

    public init(items: [Item]) {
        self.items = items
    }

    @MainActor
    public static func capture(from pasteboard: NSPasteboard = .general) -> PasteboardSnapshot {
        let captured: [Item] = (pasteboard.pasteboardItems ?? []).map { pbItem in
            let payloads: [(String, Data)] = pbItem.types.compactMap { type in
                guard let data = pbItem.data(forType: type) else { return nil }
                return (type.rawValue, data)
            }
            return Item(payloads: payloads)
        }
        return PasteboardSnapshot(items: captured)
    }

    @MainActor
    public func restore(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let pbItems: [NSPasteboardItem] = items.compactMap { item in
            guard !item.payloads.isEmpty else { return nil }
            let pbItem = NSPasteboardItem()
            for (rawType, data) in item.payloads {
                pbItem.setData(data, forType: NSPasteboard.PasteboardType(rawValue: rawType))
            }
            return pbItem
        }
        if !pbItems.isEmpty {
            pasteboard.writeObjects(pbItems)
        }
    }
}

@MainActor
public final class TextInserter: TextInserting {
    public init() {}

    /// Copies text to the system pasteboard, synthesizes Cmd+V, and restores the prior clipboard.
    /// Returns true if Accessibility permission was present and the paste event was posted.
    @discardableResult
    public func insertAtCursor(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        let pasteboard = NSPasteboard.general
        let snapshot = PasteboardSnapshot.capture(from: pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)
        let injectedChangeCount = pasteboard.changeCount

        guard AXIsProcessTrusted() else {
            return false
        }

        postCommandV()

        // Restore previous clipboard shortly after the target app processes Cmd+V
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            if pasteboard.changeCount == injectedChangeCount {
                snapshot.restore(to: pasteboard)
            }
        }
        return true
    }

    private func postCommandV() {
        let source = CGEventSource(stateID: .combinedSessionState)
        let vKeyCode = CGKeyCode(kVK_ANSI_V)

        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: true)
        keyDown?.flags = .maskCommand

        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: vKeyCode, keyDown: false)
        keyUp?.flags = .maskCommand

        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }
}
