// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class MissionControlCloseController {
    private static let surfaceId = "mission-control-close-button"
    private static let closedInterval = Duration.milliseconds(250)
    private static let openInterval = Duration.milliseconds(100)
    // Mission Control can cover a panel that appears while it still draws, so show it again a few times.
    private static let reshowReads: Set<Int> = [6, 14, 22]

    private weak var controller: WMController?
    private var pollTask: Task<Void, Never>?
    private var hover = MissionControlHover()
    private var lastPointer: CGPoint?
    private var button: MissionControlButton?
    private var panel: NSPanel?

    init(controller: WMController) {
        self.controller = controller
    }

    isolated deinit {
        pollTask?.cancel()
    }

    func sync() {
        guard let controller, controller.hasStartedServices, controller.settings.missionControlCloseButtons,
              HostEffects.isEnabled
        else {
            stop()
            return
        }
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let interval = self?.poll() else { return }
                try? await Task.sleep(for: interval, tolerance: interval / 4)
            }
        }
    }

    func close(_ token: WindowToken) {
        // Mission Control can close after the last read, and then the click was not meant for this button.
        let isCurrent = hover.isCurrent(Self.readScene())
        show(nil)
        guard isCurrent else { return }
        hover.dismiss(token)
        guard let controller, let handle = controller.workspaceManager.handle(for: token) else { return }
        if !controller.windowActionHandler.closeWindow(handle: handle) { NSSound.beep() }
    }

    private func stop() {
        pollTask?.cancel()
        pollTask = nil
        hover = MissionControlHover()
        show(nil)
    }

    private func poll() -> Duration {
        guard let controller else { return Self.closedInterval }
        let pointer = controller.currentMouseLocation()
        // The swipe that opens Mission Control does not move the pointer, so a still pointer needs no window list.
        guard hover.isMissionControlOpen || pointer != lastPointer else { return Self.closedInterval }
        lastPointer = pointer

        let thumbnail = hover.update(
            Self.readScene(), pointer: ScreenCoordinateSpace.toWindowServer(point: pointer)
        ) { token in
            controller.workspaceManager.entry(for: token).map { $0.layoutReason != .nativeFullscreen } ?? false
        }
        let next = thumbnail.map {
            MissionControlButton(
                token: $0.token,
                frame: ScreenCoordinateSpace.toAppKit(rect: MissionControlScene.buttonFrame(in: $0.frame))
            )
        }
        if next != button || (next != nil && Self.reshowReads.contains(hover.settledReads)) { show(next) }
        return hover.isMissionControlOpen ? Self.openInterval : Self.closedInterval
    }

    private static func readScene() -> MissionControlScene? {
        let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] ?? []
        let displays = NSScreen.screens.compactMap(\.displayId).map(CGDisplayBounds)
        return MissionControlScene(windows: windows, displays: displays) {
            NSRunningApplication(processIdentifier: $0)?.bundleIdentifier == "com.apple.WindowManager"
        }
    }

    private func show(_ next: MissionControlButton?) {
        guard next != nil || button != nil else { return }
        button = next
        controller?.mouseEventHandler.inputTapThread.updateFilterSnapshot { $0.missionControlButton = next }

        let previous = panel
        // macOS animates a visible window that moves during Mission Control, so each position gets a new panel.
        panel = next.map { Self.makePanel(frame: $0.frame) }
        panel?.orderFrontRegardless()
        let registry = controller?.ownedWindowRegistry
        if let previous {
            registry?.unregister(surfaceId: Self.surfaceId)
            previous.orderOut(nil)
            previous.close()
        }
        if let panel {
            registry?.register(panel, surfaceId: Self.surfaceId, policy: SurfacePolicy(
                kind: .utility,
                hitTestPolicy: .passthrough,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            ))
        }
    }

    private static func makePanel(frame: CGRect) -> NSPanel {
        let panel = NSPanel(
            contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        panel.level = .screenSaver
        // Without .stationary, Mission Control hides the panel.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // The input tap handles the click, so that Mission Control does not select the window.
        panel.ignoresMouseEvents = true
        let image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Close Window")?
            .withSymbolConfiguration(
                .init(pointSize: frame.height * 0.8, weight: .regular)
                    .applying(.init(paletteColors: [.white, .systemGray]))
            )
        let imageView = NSImageView(frame: CGRect(origin: .zero, size: frame.size))
        imageView.image = image
        panel.contentView = imageView
        return panel
    }
}
