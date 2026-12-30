// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
final class HintOverlay {
    struct Label: Equatable {
        let text: String
        let typed: Int
        let target: CGRect // window server coordinates
    }

    private static let statusFontSize: CGFloat = 13
    private static let labelPadding = CGSize(width: 8, height: 2)
    private static let statusPadding = CGSize(width: 28, height: 12)

    private typealias Colors = (fill: NSColor, text: NSColor)

    private let ownedWindowRegistry: OwnedWindowRegistry
    private var panels: [Monitor.ID: NSPanel] = [:]
    private(set) var noticeExpiry: Task<Void, Never>?

    var pointer: () -> CGPoint = { NSEvent.mouseLocation }
    var theme: () -> ShellTheme = { .native }
    var noticeWait: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }

    init(ownedWindowRegistry: OwnedWindowRegistry = .shared) {
        self.ownedWindowRegistry = ownedWindowRegistry
    }

    isolated deinit {
        hide()
    }

    func show(_ labels: [Label], search: String?, click: HintClick, fontSize: CGFloat, monitors: [Monitor]) {
        if noticeExpiry != nil { hide() }
        for monitorId in Array(panels.keys) where !monitors.contains(where: { $0.id == monitorId }) {
            destroyPanel(monitorId)
        }

        let colors = resolveColors()
        var labelsByMonitor: [Monitor.ID: [HintOverlayView.Item]] = [:]
        let font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .bold)
        for label in labels {
            let target = ScreenCoordinateSpace.toAppKit(rect: label.target)
            guard let monitor = monitors.first(where: { $0.frame.contains(target.center) }) else { continue }
            let text = Self.text(label.text, font: font, color: colors.text)
            text.addAttribute(
                .foregroundColor,
                value: colors.text.withAlphaComponent(0.55),
                range: NSRange(location: 0, length: (String(label.text.prefix(label.typed)) as NSString).length)
            )
            let frame = Self.labelFrame(
                size: Self.size(of: text, padding: Self.labelPadding),
                target: target,
                display: monitor.frame
            )
            labelsByMonitor[monitor.id, default: []].append(Self.item(text, frame: frame, on: monitor))
        }

        let clickName = click == .left ? "Left click" : "Right click"
        let status = search.map { "Search: \($0) · \(clickName)" } ?? clickName
        let location = pointer()
        let statusMonitor = monitors.first { $0.frame.contains(location) } ?? monitors.first
        for monitor in monitors {
            present(
                labels: labelsByMonitor[monitor.id] ?? [],
                status: monitor.id == statusMonitor?.id ? statusItem(status, color: colors.text, on: monitor) : nil,
                fill: colors.fill,
                on: monitor
            )
        }
    }

    func notice(_ text: String, monitor: Monitor) {
        hide()
        let colors = resolveColors()
        present(labels: [], status: statusItem(text, color: colors.text, on: monitor), fill: colors.fill, on: monitor)
        noticeExpiry = Task { [weak self, noticeWait] in
            do { try await noticeWait() } catch { return }
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }

    func hide() {
        noticeExpiry?.cancel()
        noticeExpiry = nil
        for monitorId in Array(panels.keys) {
            destroyPanel(monitorId)
        }
    }

    // AppKit coordinates, unlike `Label.target`.
    static func labelFrame(size: CGSize, target: CGRect, display: CGRect) -> CGRect {
        CGRect(
            x: max(display.minX, min(target.midX - size.width / 2, display.maxX - size.width)),
            y: max(display.minY, min(target.minY, display.maxY - size.height)),
            width: size.width,
            height: size.height
        )
    }

    private func resolveColors() -> Colors {
        let theme = theme()
        let dark = WMController.effectiveAppearanceUsesDarkAqua
        return (theme.resolvedColor(.accent, dark: dark), theme.resolvedColor(.accentForeground, dark: dark))
    }

    private static func text(_ string: String, font: NSFont, color: NSColor) -> NSMutableAttributedString {
        NSMutableAttributedString(string: string, attributes: [.font: font, .foregroundColor: color])
    }

    private static func size(of text: NSAttributedString, padding: CGSize) -> CGSize {
        let size = text.size()
        return CGSize(width: ceil(size.width) + padding.width, height: ceil(size.height) + padding.height)
    }

    private static func item(_ text: NSAttributedString, frame: CGRect, on monitor: Monitor) -> HintOverlayView.Item {
        HintOverlayView.Item(text: text, frame: frame.offsetBy(dx: -monitor.frame.minX, dy: -monitor.frame.minY))
    }

    private func statusItem(_ string: String, color: NSColor, on monitor: Monitor) -> HintOverlayView.Item {
        let font = NSFont.systemFont(ofSize: Self.statusFontSize, weight: .semibold)
        let text = Self.text(string, font: font, color: color)
        let size = Self.size(of: text, padding: Self.statusPadding)
        let frame = KeyboardModeIndicatorController.panelFrame(size: size, visibleFrame: monitor.visibleFrame)
        return Self.item(text, frame: frame, on: monitor)
    }

    private func present(
        labels: [HintOverlayView.Item],
        status: HintOverlayView.Item?,
        fill: NSColor,
        on monitor: Monitor
    ) {
        let panel = panels[monitor.id] ?? makePanel(for: monitor.id)
        panel.setFrame(monitor.frame, display: false)
        if let view = panel.contentView as? HintOverlayView {
            view.labels = labels
            view.status = status
            view.fill = fill
            view.needsDisplay = true
        }
        panel.orderFrontRegardless()
    }

    private func makePanel(for monitorId: Monitor.ID) -> NSPanel {
        let panel = HintOverlayPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = HintOverlayView()
        ownedWindowRegistry.register(
            panel,
            surfaceId: Self.surfaceId(for: monitorId),
            policy: SurfacePolicy(
                kind: .hintOverlay,
                hitTestPolicy: .passthrough,
                capturePolicy: .excluded,
                suppressesManagedFocusRecovery: false
            )
        )
        panels[monitorId] = panel
        return panel
    }

    private func destroyPanel(_ monitorId: Monitor.ID) {
        guard let panel = panels.removeValue(forKey: monitorId) else { return }
        panel.orderOut(nil)
        ownedWindowRegistry.unregister(surfaceId: Self.surfaceId(for: monitorId))
        panel.close()
    }

    private static func surfaceId(for monitorId: Monitor.ID) -> String {
        "hint-overlay-\(monitorId.displayId)"
    }
}

private final class HintOverlayPanel: NSPanel {
    override var canBecomeKey: Bool {
        false
    }

    override var canBecomeMain: Bool {
        false
    }
}

final class HintOverlayView: NSView {
    struct Item {
        let text: NSAttributedString
        let frame: CGRect
    }

    var labels: [Item] = []
    var status: Item?
    var fill = NSColor.clear

    override func draw(_: NSRect) {
        for label in labels {
            draw(label, radius: 4)
        }
        if let status {
            draw(status, radius: status.frame.height / 2)
        }
    }

    private func draw(_ item: Item, radius: CGFloat) {
        fill.setFill()
        NSBezierPath(roundedRect: item.frame, xRadius: radius, yRadius: radius).fill()
        let size = item.text.size()
        item.text.draw(at: CGPoint(x: item.frame.midX - size.width / 2, y: item.frame.midY - size.height / 2))
    }
}
