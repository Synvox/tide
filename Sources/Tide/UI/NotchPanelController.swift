import AppKit
import Combine
import SwiftUI

@MainActor
public final class NotchPanelController {
    public let model: NotchOverlayModel
    private var panel: NotchPanel?
    private var hostingView: NSHostingView<NotchOverlayView>?
    private var screenObserver: NSObjectProtocol?
    private var phaseCancellable: AnyCancellable?
    private var contentCancellable: AnyCancellable?
    private var hideWorkItem: DispatchWorkItem?
    private var shrinkWorkItem: DispatchWorkItem?

    public init(model: NotchOverlayModel? = nil) {
        self.model = model ?? NotchOverlayModel()
        setupPanel()
        observeScreenChanges()
        observePhaseChanges()
        observeContentChanges()
    }

    public var isPanelVisible: Bool {
        panel?.isVisible ?? false
    }

    public var panelFrame: CGRect? {
        panel?.frame
    }

    private func setupPanel() {
        let screen = NotchGeometry.preferredScreen()
        let metrics = screen.map { NotchGeometry.metrics(for: $0) } ?? model.metrics
        model.metrics = metrics

        let frame = desiredPanelFrame()
        let panel = NotchPanel(contentRect: frame)
        let host = NSHostingView(rootView: NotchOverlayView(model: model))
        // Don't let SwiftUI's ideal size drive the window; the controller sizes the panel
        // explicitly to match the pill so the content is never clipped.
        host.sizingOptions = []
        // Insets are handled explicitly by NotchOverlayLayout; avoid applying them twice.
        host.safeAreaRegions = []
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        self.panel = panel
        self.hostingView = host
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

    /// Resize the panel whenever the transcript (and therefore the pill height) changes.
    private func observeContentChanges() {
        contentCancellable = model.$finalizedTranscript
            .combineLatest(model.$volatileTranscript, model.$phase)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in
                self?.syncPanelSize(animatedShrink: true)
            }
    }

    private func desiredPanelFrame() -> CGRect {
        let pillHeight = NotchOverlayLayout.pillHeight(
            phase: model.phase,
            finalized: model.finalizedTranscript,
            volatile: model.volatileTranscript,
            metrics: model.metrics
        )
        // While collapsing to hidden, keep the panel large enough for the collapse animation.
        if model.phase == .hidden, let panel {
            var frame = NotchOverlayLayout.panelFrame(metrics: model.metrics, pillHeight: pillHeight)
            frame.size.height = max(frame.height, panel.frame.height)
            frame.origin.y = model.metrics.screenFrame.maxY - frame.height
            frame.size.width = max(frame.width, panel.frame.width)
            frame.origin.x = model.metrics.screenFrame.midX - frame.width / 2
            return frame
        }
        return NotchOverlayLayout.panelFrame(metrics: model.metrics, pillHeight: pillHeight)
    }

    /// Grows immediately so the spring animation is never clipped; shrinks only after the
    /// SwiftUI spring has settled.
    private func syncPanelSize(animatedShrink: Bool) {
        guard let panel else { return }
        let desired = desiredPanelFrame()
        let current = panel.frame
        guard desired != current else {
            shrinkWorkItem?.cancel()
            shrinkWorkItem = nil
            return
        }

        let isShrinking = desired.height < current.height - 0.5 || desired.width < current.width - 0.5
        if isShrinking && animatedShrink {
            shrinkWorkItem?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let panel = self.panel else { return }
                self.shrinkWorkItem = nil
                panel.setFrame(self.desiredPanelFrame(), display: true)
            }
            shrinkWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        } else {
            shrinkWorkItem?.cancel()
            shrinkWorkItem = nil
            panel.setFrame(desired, display: true)
        }
    }

    public func repositionOnPreferredScreen() {
        guard let screen = NotchGeometry.preferredScreen() else { return }
        let metrics = NotchGeometry.metrics(for: screen)
        model.metrics = metrics
        syncPanelSize(animatedShrink: false)
    }

    private func handlePhaseChange(_ phase: OverlayPhase) {
        hideWorkItem?.cancel()
        hideWorkItem = nil

        guard let panel else { return }
        panel.ignoresMouseEvents = !phase.allowsPointerInteraction

        if phase.isExpanded {
            repositionOnPreferredScreen()
            panel.orderFrontRegardless()
        } else {
            let work = DispatchWorkItem { [weak panel] in
                panel?.orderOut(nil)
            }
            hideWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
        hideWorkItem?.cancel()
        shrinkWorkItem?.cancel()
    }
}
