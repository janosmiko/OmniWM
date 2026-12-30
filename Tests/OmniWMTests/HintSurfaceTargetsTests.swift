// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

@MainActor
final class HintSurfaceTargetsTests: XCTestCase {
    @MainActor
    private struct Fixture {
        let widget: ShellRenderedWidget
        let window: NSWindow

        var surface: ShellWidgetSurface {
            widget.surface
        }

        var targets: [HintTarget] {
            HintSurfaceTargets.targets(in: surface, windowID: 7)
        }

        init(_ tree: String) throws {
            widget = try ShellRenderedWidget(name: "hints", source: "function render(ctx) return \(tree) end")
            widget.render(ShellBarData())
            window = NSWindow(
                contentRect: CGRect(origin: CGPoint(x: 40, y: 50), size: widget.surface.size),
                styleMask: .borderless,
                backing: .buffered,
                defer: true
            )
            window.isReleasedWhenClosed = false
            window.contentView = widget.surface.view
        }
    }

    func testAButtonGivesOneTargetAtItsScreenFrame() throws {
        let fixture =
            try Fixture("ui.row{ ui.box{ w = 30, h = 10 }, ui.box{ w = 20, h = 10, onClick = 'focus left' } }")
        let button = try XCTUnwrap(fixture.surface.layout.core.elements { $0.action != 0 }.first)

        let targets = fixture.targets

        XCTAssertEqual(targets.count, 1)
        XCTAssertEqual(
            targets.first?.visibleFrame,
            ScreenCoordinateSpace.toWindowServer(rect: fixture.surface.anchor(of: button).frame)
        )
        XCTAssertEqual(targets.first?.visibleFrame.size, CGSize(width: 20, height: 10))
        XCTAssertEqual(targets.first?.windowID, 7)
        guard case let .surface(surface, handle) = targets.first?.source else { return XCTFail("No surface target") }
        XCTAssertTrue(surface === fixture.surface)
        XCTAssertEqual(handle, button)
    }

    func testClicksFollowTheContent() throws {
        let expected: [(String, Set<HintClick>?)] = [
            ("onClick = 'focus left'", [.left]),
            ("onPress = function() end", [.left]),
            ("popout = true", [.left]),
            ("focusable = true", [.left]),
            ("onRightClick = 'focus left'", [.right]),
            ("target = 'workspace 1', menu = true", [.right]),
            ("onClick = 'focus left', onRightClick = 'focus right'", [.left, .right]),
            ("menu = true", nil),
            ("gesture = { axis = 'x' }, onGesture = function() end", nil),
            ("pressScale = 0.9", nil)
        ]
        for (content, clicks) in expected {
            let fixture = try Fixture("ui.box{ w = 20, h = 10, \(content) }")

            XCTAssertEqual(fixture.targets.map(\.clicks), clicks.map { [$0] } ?? [], content)
        }
    }

    func testATextInputTakesALeftClick() throws {
        let fixture = try Fixture("ui.input{ key = 'query', w = 60, h = 20 }")

        XCTAssertEqual(fixture.targets.map(\.clicks), [[.left]])
    }

    func testARowOutsideItsScrollContainerIsNoTarget() throws {
        let fixture = try Fixture("""
        ui.column{ w = 20, h = 25, gap = 0, scroll = true,
            ui.box{ w = 20, h = 20, onClick = 'focus left' },
            ui.box{ w = 20, h = 20, onClick = 'focus right' },
            ui.box{ w = 20, h = 20, onClick = 'focus up' } }
        """)

        XCTAssertEqual(
            fixture.targets.map(\.visibleFrame.size.height).sorted(), [5, 20],
            "The container cuts the second row and hides the third"
        )
    }

    func testADecorativeOrCoveredElementIsNoTarget() throws {
        let decorated = try Fixture("""
        ui.stack{
            ui.box{ w = 20, h = 10, onClick = 'focus left' },
            ui.box{ w = 20, h = 10, decorative = true } }
        """)
        XCTAssertEqual(decorated.targets.count, 1, "A decorative element is no target and covers none")

        let covered = try Fixture("""
        ui.stack{
            ui.box{ w = 20, h = 10, onClick = 'focus left' },
            ui.box{ w = 20, h = 10, onClick = 'focus right' } }
        """)
        let front = try XCTUnwrap(covered.surface.layout.core.elements {
            covered.widget.text.string($0.action) == "focus right"
        }.first)
        XCTAssertEqual(covered.targets.count, 1)
        guard case let .surface(_, handle) = covered.targets.first?.source else { return XCTFail("No surface target") }
        XCTAssertEqual(handle, front)
    }

    func testAPressEffectInFrontTakesTheClick() throws {
        let fixture = try Fixture("""
        ui.box{ w = 20, h = 10, onClick = 'focus left', ui.box{ w = 20, h = 10, pressScale = 0.9 } }
        """)

        XCTAssertTrue(fixture.targets.isEmpty)
    }

    func testAMenuAroundARightClickWins() throws {
        let fixture = try Fixture("""
        ui.box{ w = 20, h = 10, target = 'workspace 1', menu = true,
            ui.box{ w = 20, h = 10, onRightClick = 'focus left' } }
        """)
        let menu = try XCTUnwrap(fixture.surface.layout.core.elements { $0.menu }.first)

        XCTAssertEqual(fixture.targets.map(\.clicks), [[.right]])
        guard case let .surface(_, handle) = fixture.targets.first?.source else { return XCTFail("No surface target") }
        XCTAssertEqual(handle, menu)
    }

    func testTheTitleIsTheTextInsideAndThenTheTooltip() throws {
        let fixture = try Fixture("""
        ui.box{ w = 80, h = 20, onClick = 'focus left', help = 'Opens the player',
            ui.row{ ui.symbol{ name = 'play' }, ui.text{ text = 'Song' }, ui.text{ text = 'Artist' } } }
        """)

        XCTAssertEqual(fixture.targets.map(\.title), ["Song Artist Opens the player"])
    }

    func testATargetIsReadAgainFromItsHandle() throws {
        let fixture = try Fixture("ui.box{ w = 20, h = 10, onClick = 'focus left' }")
        guard case let .surface(_, handle) = fixture.targets.first?.source else { return XCTFail("No surface target") }

        XCTAssertNotNil(HintSurfaceTargets.target(for: handle, in: fixture.surface, windowID: 7))
        XCTAssertNil(HintSurfaceTargets.target(for: .none, in: fixture.surface, windowID: 7))
        fixture.surface.reset(text: ShellTextStore())
        XCTAssertNil(HintSurfaceTargets.target(for: handle, in: fixture.surface, windowID: 7))
    }

    func testAnOwnWindowBlocksOnlyWhereItTakesTheMouse() {
        let frame = CGRect(x: 40, y: 50, width: 200, height: 100)
        let inside = ScreenCoordinateSpace.toWindowServer(point: CGPoint(x: 60, y: 70))
        let outside = ScreenCoordinateSpace.toWindowServer(point: CGPoint(x: 200, y: 70))
        let island = ShellIslandPanel(content: NSView())
        island.setFrame(frame, display: false)
        island.paintedRegions = { [CGRect(x: 40, y: 50, width: 50, height: 100)] }
        XCTAssertTrue(HintSurfaceTargets.blocks(island, at: inside))
        XCTAssertFalse(HintSurfaceTargets.blocks(island, at: outside))

        let indicator = NSPanel(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: true)
        XCTAssertTrue(HintSurfaceTargets.blocks(indicator, at: inside))
        indicator.ignoresMouseEvents = true
        XCTAssertFalse(HintSurfaceTargets.blocks(indicator, at: inside))
    }

    func testAShapedPopoutIsFoundFromItsPanel() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first)
        let popout = ShellPopout(
            widget: "popout", key: ShellBarKey(monitor: .fallback),
            anchor: ShellAnchor(frame: screen.visibleFrame, level: .statusBar), screen: screen,
            resources: ShellResources(motion: MotionPolicy(animationsEnabled: false)), directories: [],
            tracksDismissal: false, onDismiss: {}
        )

        XCTAssertTrue(ShellPopout.owner(of: popout.panel) === popout)
        // The mouse passes through the panel now, because the pointer is outside its shape.
        popout.panel.setFrame(CGRect(x: 40, y: 50, width: 200, height: 100), display: false)
        popout.panel.ignoresMouseEvents = true
        XCTAssertTrue(HintSurfaceTargets.blocks(
            popout.panel, at: ScreenCoordinateSpace.toWindowServer(point: CGPoint(x: 60, y: 70))
        ))

        popout.close(animated: false)
        XCTAssertNil(ShellPopout.owner(of: popout.panel))
        XCTAssertFalse(HintSurfaceTargets.blocks(
            popout.panel, at: ScreenCoordinateSpace.toWindowServer(point: CGPoint(x: 60, y: 70))
        ))
    }
}
