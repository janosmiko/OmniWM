// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class HintOverlayTests: XCTestCase {
    // Far outside the desktop, so that the panels of the test are never on the screen.
    private let left = monitor(1, CGRect(x: -40000, y: -20000, width: 1440, height: 900))
    private let right = monitor(2, CGRect(x: -38560, y: -20000, width: 1920, height: 1080))

    private static func monitor(_ id: CGDirectDisplayID, _ frame: CGRect) -> Monitor {
        Monitor(
            id: .init(displayId: id),
            displayId: id,
            frame: frame,
            visibleFrame: frame,
            hasNotch: false,
            name: "M\(id)"
        )
    }

    private func makeOverlay() -> (HintOverlay, OwnedWindowRegistry) {
        let registry = OwnedWindowRegistry(surfaceCoordinator: SurfaceCoordinator())
        let overlay = HintOverlay(ownedWindowRegistry: registry)
        overlay.pointer = { [right] in right.frame.center }
        return (overlay, registry)
    }

    private func label(_ text: String, on monitor: Monitor) -> HintOverlay.Label {
        let target = CGRect(x: monitor.frame.minX + 100, y: monitor.frame.minY + 100, width: 80, height: 30)
        return HintOverlay.Label(text: text, typed: 0, target: ScreenCoordinateSpace.toWindowServer(rect: target))
    }

    private func panels(_ registry: OwnedWindowRegistry) -> [NSPanel] {
        registry.visibleWindows(kind: .hintOverlay).compactMap { $0 as? NSPanel }
    }

    private func view(_ registry: OwnedWindowRegistry, on monitor: Monitor) throws -> HintOverlayView {
        let panel = try XCTUnwrap(panels(registry).first { $0.frame == monitor.frame })
        return try XCTUnwrap(panel.contentView as? HintOverlayView)
    }

    func testLabelFrameSitsOnTheBottomCenterOfTheTarget() {
        let frame = HintOverlay.labelFrame(
            size: CGSize(width: 20, height: 10),
            target: CGRect(x: 100, y: 200, width: 60, height: 40),
            display: CGRect(x: 0, y: 0, width: 1000, height: 800)
        )

        XCTAssertEqual(frame, CGRect(x: 120, y: 200, width: 20, height: 10))
    }

    func testLabelFrameStaysInsideADisplayWithNegativeCoordinates() {
        let display = CGRect(x: -1000, y: -800, width: 1000, height: 800)
        let size = CGSize(width: 40, height: 10)
        func frame(_ x: CGFloat, _ y: CGFloat) -> CGRect {
            HintOverlay.labelFrame(size: size, target: CGRect(x: x, y: y, width: 10, height: 10), display: display)
        }

        XCTAssertEqual(frame(-1005, -400).minX, display.minX)
        XCTAssertEqual(frame(-5, -400).maxX, display.maxX)
        XCTAssertEqual(frame(-500, -805).minY, display.minY)
        XCTAssertEqual(frame(-500, 5).maxY, display.maxY)
        XCTAssertEqual(frame(-500, -400).origin, CGPoint(x: -515, y: -400))
    }

    func testEachLabelGoesToTheDisplayOfItsTarget() throws {
        let (overlay, registry) = makeOverlay()
        defer { overlay.hide() }

        overlay.show(
            [label("as", on: left), label("d", on: right)],
            search: nil,
            click: .left,
            fontSize: 12,
            monitors: [left, right]
        )

        let leftView = try view(registry, on: left)
        let rightView = try view(registry, on: right)
        XCTAssertEqual(leftView.labels.map(\.text.string), ["as"])
        XCTAssertEqual(rightView.labels.map(\.text.string), ["d"])
        let drawn = try XCTUnwrap(leftView.labels.first?.frame)
        XCTAssertEqual(drawn.midX, 140, accuracy: 0.5)
        XCTAssertEqual(drawn.minY, 100, accuracy: 0.5)
        XCTAssertNil(leftView.status)
        XCTAssertEqual(rightView.status?.text.string, "Left click")
        XCTAssertEqual(rightView.status?.frame.midX, right.frame.width / 2)
    }

    func testTypedLettersAreDimmedAndTheStatusShowsTheSearch() throws {
        let (overlay, registry) = makeOverlay()
        defer { overlay.hide() }
        let target = label("as", on: right).target

        overlay.show(
            [HintOverlay.Label(text: "as", typed: 1, target: target)],
            search: "mail",
            click: .right,
            fontSize: 12,
            monitors: [right]
        )

        let shown = try view(registry, on: right)
        let text = try XCTUnwrap(shown.labels.first?.text)
        func color(at index: Int) -> NSColor? {
            text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor
        }
        XCTAssertLessThan(try XCTUnwrap(color(at: 0)).alphaComponent, try XCTUnwrap(color(at: 1)).alphaComponent)
        XCTAssertEqual(shown.status?.text.string, "Search: mail · Right click")
    }

    func testLabelsUseTheColorsOfTheTheme() throws {
        let (overlay, registry) = makeOverlay()
        defer { overlay.hide() }
        let fill = NSColor(srgbRed: 0.8, green: 0.1, blue: 0.6, alpha: 1)
        let foreground = NSColor(srgbRed: 1, green: 0.9, blue: 0.2, alpha: 1)
        var theme = ShellTheme.native
        for colors in [\ShellTheme.light, \ShellTheme.dark] {
            theme[keyPath: colors][ShellRole.accent.rawValue] = fill
            theme[keyPath: colors][ShellRole.accentForeground.rawValue] = foreground
        }
        overlay.theme = { theme }

        overlay.show([label("as", on: right)], search: nil, click: .left, fontSize: 12, monitors: [right])

        let shown = try view(registry, on: right)
        let item = try XCTUnwrap(shown.labels.first)
        XCTAssertEqual(item.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor, foreground)
        // Tagged sRGB, so that the pixel values do not depend on the display of the Mac.
        let cache = try XCTUnwrap(shown.bitmapImageRepForCachingDisplay(in: item.frame))
        let image = try XCTUnwrap(cache.retagging(with: .sRGB))
        shown.cacheDisplay(in: item.frame, to: image)
        // Inside the side padding of the label, where there is no text.
        let x = 2 * image.pixelsWide / Int(item.frame.width)
        let pixel = try XCTUnwrap(image.colorAt(x: x, y: image.pixelsHigh / 2))
        XCTAssertEqual(pixel.redComponent, fill.redComponent, accuracy: 0.05)
        XCTAssertEqual(pixel.greenComponent, fill.greenComponent, accuracy: 0.05)
        XCTAssertEqual(pixel.blueComponent, fill.blueComponent, accuracy: 0.05)
    }

    func testPanelsArePassiveOverlaysAbovePopUpMenus() throws {
        let (overlay, registry) = makeOverlay()
        defer { overlay.hide() }

        overlay.show([], search: nil, click: .left, fontSize: 12, monitors: [left, right])

        XCTAssertEqual(panels(registry).count, 2)
        for panel in panels(registry) {
            XCTAssertTrue(panel.ignoresMouseEvents)
            XCTAssertFalse(panel.canBecomeKey)
            XCTAssertFalse(panel.canBecomeMain)
            XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
            XCTAssertTrue(panel.collectionBehavior.contains(.canJoinAllSpaces))
            XCTAssertGreaterThan(panel.level.rawValue, NSWindow.Level.popUpMenu.rawValue)
        }
        for info in registry.visibleSurfaceInfos() {
            XCTAssertEqual(info.kind, .hintOverlay)
            XCTAssertEqual(info.hitTestPolicy, .passthrough)
            XCTAssertEqual(info.capturePolicy, .excluded)
            XCTAssertFalse(info.suppressesManagedFocusRecovery)
        }
    }

    func testARemovedDisplayLosesItsPanelAndHideRemovesAll() {
        let (overlay, registry) = makeOverlay()
        overlay.show([], search: nil, click: .left, fontSize: 12, monitors: [left, right])
        let all = panels(registry)

        overlay.show([], search: nil, click: .left, fontSize: 12, monitors: [right])

        XCTAssertEqual(panels(registry).map(\.frame), [right.frame])
        XCTAssertEqual(registry.visibleSurfaceInfos().count, 1)

        overlay.hide()

        XCTAssertTrue(registry.visibleSurfaceInfos().isEmpty)
        XCTAssertTrue(all.allSatisfy { !$0.isVisible })
    }

    func testASecondNoticeReplacesTheFirstOne() async throws {
        let (overlay, registry) = makeOverlay()
        defer { overlay.hide() }
        overlay.show([label("a", on: left)], search: nil, click: .left, fontSize: 12, monitors: [left, right])

        overlay.notice("First", monitor: left)
        let first = try XCTUnwrap(overlay.noticeExpiry)
        overlay.notice("Second", monitor: right)
        await first.value

        XCTAssertEqual(panels(registry).count, 1)
        let shown = try view(registry, on: right)
        XCTAssertEqual(shown.status?.text.string, "Second")
        XCTAssertTrue(shown.labels.isEmpty)
    }

    func testANoticeRemovesItsPanelAfterTheWait() async throws {
        let (overlay, registry) = makeOverlay()
        overlay.noticeWait = {}

        overlay.notice("Gone", monitor: left)
        let expiry = try XCTUnwrap(overlay.noticeExpiry)
        await expiry.value

        XCTAssertTrue(registry.visibleSurfaceInfos().isEmpty)
    }
}
