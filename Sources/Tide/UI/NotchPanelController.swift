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
    private var hideWorkItem: DispatchWorkItem?

    public init(model: NotchOverlayModel? = nil) {
        self.model = model ?? NotchOverlayModel()
        setupPanel()
        observeScreenChanges()
        observePhaseChanges()
    }

    public var isPanelVisible: Bool {
        panel?.isVisible ?? false
    }

    private func setupPanel() {
        let screen = NotchGeometry.preferredScreen()
        let metrics = screen.map { NotchGeometry.metrics(for: $0) } ?? model.metrics
        model.metrics = metrics

        let frame = metrics.panelFrame()
        let panel = NotchPanel(contentRect: frame)
        let host = NSHostingView(rootView: NotchOverlayView(model: model))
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

    public func repositionOnPreferredScreen() {
        guard let panel, let screen = NotchGeometry.preferredScreen() else { return }
        let metrics = NotchGeometry.metrics(for: screen)
        model.metrics = metrics
        let frame = metrics.panelFrame()
        panel.setFrame(frame, display: true)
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
    }
}
