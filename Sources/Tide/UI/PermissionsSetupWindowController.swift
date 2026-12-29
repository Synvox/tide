import AppKit
import SwiftUI

@MainActor
public final class PermissionsSetupWindowController: NSObject, NSWindowDelegate {
    private let model: PermissionsSetupModel
    private weak var observedWindow: NSWindow?
    private var ownedWindow: NSWindow?
    private var pollTimer: Timer?
    private var didBecomeActiveObserver: NSObjectProtocol?
    private var didElevateActivationPolicy: Bool = false

    public init(model: PermissionsSetupModel) {
        self.model = model
        super.init()

        model.onRequestOpenWindow = { [weak self] in
            self?.showWindow()
        }
        model.onRequestCloseWindow = { [weak self] in
            self?.closeWindow()
        }
    }

    public func showWindow() {
        let window = ensureWindow()
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
            didElevateActivationPolicy = true
        }
        if !window.isVisible {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startMonitoring()
    }

    public func closeWindow() {
        stopMonitoring()
        if let window = ownedWindow, window.isVisible {
            window.close()
        } else {
            restoreActivationPolicyIfNeeded()
        }
    }

    private func ensureWindow() -> NSWindow {
        if let existing = ownedWindow {
            return existing
        }

        let contentView = PermissionsSetupView(model: model)
        let hostingController = NSHostingController(rootView: contentView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "Set up Tide"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.standardWindowButton(.miniaturizeButton)?.isHidden = true
        window.standardWindowButton(.zoomButton)?.isHidden = true
        window.delegate = self

        ownedWindow = window
        observedWindow = window
        return window
    }

    private func startMonitoring() {
        if pollTimer == nil {
            pollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.model.refreshStatus()
                }
            }
        }

        if didBecomeActiveObserver == nil {
            didBecomeActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.model.refreshStatus()
                }
            }
        }
    }

    private func stopMonitoring() {
        pollTimer?.invalidate()
        pollTimer = nil
        if let didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(didBecomeActiveObserver)
            self.didBecomeActiveObserver = nil
        }
    }

    private func restoreActivationPolicyIfNeeded() {
        if didElevateActivationPolicy {
            didElevateActivationPolicy = false
            NSApp.setActivationPolicy(.accessory)
        }
    }

    // MARK: - NSWindowDelegate

    public func windowWillClose(_ notification: Notification) {
        stopMonitoring()
        restoreActivationPolicyIfNeeded()
        model.handleWindowClosedByUser()
    }

    deinit {
        pollTimer?.invalidate()
        if let didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(didBecomeActiveObserver)
        }
        observedWindow?.delegate = nil
    }
}
