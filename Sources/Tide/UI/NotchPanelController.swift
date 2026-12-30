import AppKit
import Combine
import SwiftUI

@MainActor
public final class NotchPanelController {
    public let model: NotchOverlayModel
    private var panel: NotchPanel?
    private var hostingView: NSHostingView<NotchOverlayView>?
    /// Transparent window directly below the panel that carries the aurora and outer shadow.
    private var auroraPanel: NotchPanel?
    private var auroraHostingView: NSHostingView<AuroraBackdropView>?
    private var screenObserver: NSObjectProtocol?
    private var phaseCancellable: AnyCancellable?
    private var hideWorkItem: DispatchWorkItem?
    private var pointerTimer: Timer?

    public init(model: NotchOverlayModel? = nil) {
        self.model = model ?? NotchOverlayModel()
        setupPanel()
        observeScreenChanges()
        observePhaseChanges()
    }

    public var isPanelVisible: Bool {
        panel?.isVisible ?? false
    }

    public var panelFrame: CGRect? {
        panel?.frame
    }

    public var isAuroraWindowVisible: Bool {
        auroraPanel?.isVisible ?? false
    }

    public var auroraWindowLevel: NSWindow.Level? {
        auroraPanel?.level
    }

    public var panelLevel: NSWindow.Level? {
        panel?.level
    }

    private func setupPanel() {
        let screen = NotchGeometry.preferredScreen()
        let metrics = screen.map { NotchGeometry.metrics(for: $0) } ?? model.metrics
        model.metrics = metrics

        let frame = NotchOverlayLayout.fixedPanelFrame(metrics: metrics)
        let panel = NotchPanel(contentRect: frame)
        let host = NSHostingView(rootView: NotchOverlayView(model: model))
        // The controller owns the fixed window size; only SwiftUI content animates.
        host.sizingOptions = []
        // Insets are handled explicitly by NotchOverlayLayout; avoid applying them twice.
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        self.panel = panel
        self.hostingView = host

        let aurora = NotchPanel(contentRect: frame)
        aurora.level = NSWindow.Level(rawValue: panel.level.rawValue - 1)
        aurora.ignoresMouseEvents = true
        let auroraHost = NSHostingView(rootView: AuroraBackdropView(model: model))
        auroraHost.sizingOptions = []
        auroraHost.safeAreaRegions = []
        auroraHost.frame = NSRect(origin: .zero, size: frame.size)
        auroraHost.autoresizingMask = [.width, .height]
        aurora.contentView = auroraHost
        self.auroraPanel = aurora
        self.auroraHostingView = auroraHost

        syncPanelFrame()
    }

    private func observeScreenChanges() {
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.repositionOnPreferredScreen()
            }
        }
    }

    private func observePhaseChanges() {
        phaseCancellable = model.$phase
            .receive(on: DispatchQueue.main)
            .sink { [weak self] phase in
                self?.handlePhaseChange(phase)
            }
    }

    private func syncPanelFrame() {
        guard let panel else { return }
        let desired = NotchOverlayLayout.fixedPanelFrame(metrics: model.metrics)
        guard panel.frame != desired || auroraPanel?.frame != desired else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            panel.setFrame(desired, display: false, animate: false)
            auroraPanel?.setFrame(desired, display: false, animate: false)
        }
        hostingView?.frame = NSRect(origin: .zero, size: desired.size)
        hostingView?.layoutSubtreeIfNeeded()
        auroraHostingView?.frame = NSRect(origin: .zero, size: desired.size)
        auroraHostingView?.layoutSubtreeIfNeeded()
    }

    public func repositionOnPreferredScreen() {
        guard let screen = NotchGeometry.preferredScreen() else { return }
        let metrics = NotchGeometry.metrics(for: screen)
        if model.metrics != metrics {
            model.metrics = metrics
        }
        syncPanelFrame()
    }

    private func handlePhaseChange(_ phase: OverlayPhase) {
        // Published values are delivered asynchronously; ignore a stale delivery.
        guard phase == model.phase else { return }
        hideWorkItem?.cancel()
        hideWorkItem = nil

        guard let panel else { return }
        stopPointerTracking()

        if phase.isExpanded {
            if panel.isVisible {
                // Keep the same screen while an existing panel changes state.
                syncPanelFrame()
            } else {
                repositionOnPreferredScreen()
                showWindows()
            }
            if phase.allowsPointerInteraction {
                updatePointerInteraction()
                let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.updatePointerInteraction() }
                }
                RunLoop.main.add(timer, forMode: .common)
                pointerTimer = timer
            } else {
                panel.ignoresMouseEvents = true
            }
        } else {
            panel.ignoresMouseEvents = true
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.model.phase == .hidden else { return }
                self.hideWorkItem = nil
                // The window is already transparent and its shape has collapsed.
                self.panel?.orderOut(nil)
                self.auroraPanel?.orderOut(nil)
            }
            hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + NotchOverlayTiming.hideDelay, execute: work)
        }
    }

    /// Shows the aurora window directly beneath the dictation panel.
    private func showWindows() {
        guard let panel else { return }
        if let auroraPanel {
            auroraPanel.orderFrontRegardless()
            panel.order(.above, relativeTo: auroraPanel.windowNumber)
        } else {
            panel.orderFrontRegardless()
        }
    }

    /// Transparent space around the visible pill must not block clicks in other apps.
    private func updatePointerInteraction() {
        guard let panel else { return }
        let phase = model.phase
        guard phase.allowsPointerInteraction else {
            panel.ignoresMouseEvents = true
            return
        }
        let metrics = model.metrics
        let height = NotchOverlayLayout.pillHeight(
            phase: phase,
            finalized: model.finalizedTranscript,
            volatile: model.volatileTranscript,
            metrics: metrics
        )
        let rect = CGRect(
            x: panel.frame.midX - NotchOverlayLayout.expandedWidth(metrics: metrics) / 2,
            y: panel.frame.maxY - height,
            width: NotchOverlayLayout.expandedWidth(metrics: metrics),
            height: height
        )
        let ignore = !rect.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents != ignore {
            panel.ignoresMouseEvents = ignore
        }
    }

    private func stopPointerTracking() {
        pointerTimer?.invalidate()
        pointerTimer = nil
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        hideWorkItem?.cancel()
        pointerTimer?.invalidate()
    }
}

enum NotchOverlayTiming {
    static let contentFadeOut: Double = 0.12
    static let contentRevealDelay: Double = 0.22
    static let collapseDelay: Double = 0.07
    static let hideDelay: Double = 0.58
}
