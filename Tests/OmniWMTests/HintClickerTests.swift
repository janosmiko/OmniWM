// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

// A test must not show a window, and a click needs a visible one.
private final class VisibleWindow: NSWindow {
    var isShown = true

    override var isVisible: Bool {
        isShown
    }
}

@MainActor
final class HintClickerTests: XCTestCase {
    private let start = CGPoint(x: 5, y: 5)
    private let point = CGPoint(x: 100, y: 200)

    private var cursor = CGPoint.zero
    private var moves: UInt32 = 0
    private var buttonsUp = true
    private var acknowledges = true
    private var warps: [CGPoint] = []
    private var tags: [Int64] = []
    private var posted: [CGEvent] = []
    private var whileSettling: () -> Void = {}

    override func setUp() async throws {
        cursor = start
    }

    private var pointer: SyntheticPointer {
        SyntheticPointer(
            location: { self.cursor },
            motion: { [self.moves] },
            buttonsUp: { self.buttonsUp },
            warp: {
                self.cursor = $0
                self.warps.append($0)
            },
            settle: { self.whileSettling() },
            deliver: { tag, post in
                self.tags.append(tag)
                post()
                return self.acknowledges
            }
        )
    }

    private var clicker: HintClicker {
        HintClicker(pointer: pointer) { self.posted.append($0) }
    }

    private func appTarget() -> HintTarget {
        HintTarget(
            visibleFrame: CGRect(x: 90, y: 190, width: 20, height: 20), title: "", clicks: [.left, .right],
            windowID: 1, source: .accessibility(AXUIElementCreateApplication(900_001), pid: 900_001)
        )
    }

    private func surface(_ content: String) throws -> (widget: ShellRenderedWidget, target: HintTarget) {
        let widget = try ShellRenderedWidget(name: "hints", source: "function render(ctx) return \(content) end")
        widget.render(ShellBarData())
        let window = VisibleWindow(
            contentRect: CGRect(origin: CGPoint(x: 40, y: 50), size: widget.surface.size),
            styleMask: .borderless, backing: .buffered, defer: true
        )
        window.isReleasedWhenClosed = false
        window.contentView = widget.surface.view
        addTeardownBlock { @MainActor in window.close() }
        return try (widget, XCTUnwrap(HintSurfaceTargets.targets(in: widget.surface, windowID: 7).first))
    }

    func testEventsAreOnePlainClick() throws {
        let expected: [(HintClick, [CGEventType])] = [
            (.left, [.leftMouseDown, .leftMouseUp]), (.right, [.rightMouseDown, .rightMouseUp])
        ]
        for (click, types) in expected {
            let events = try XCTUnwrap(HintClicker.events(at: point, click: click))

            XCTAssertEqual([events.down.type, events.up.type], types)
            for event in [events.down, events.up] {
                XCTAssertEqual(event.location, point)
                XCTAssertEqual(event.flags.rawValue, 0, "A held Shift must not reach the click")
                XCTAssertEqual(event.getIntegerValueField(.mouseEventButtonNumber), click == .left ? 0 : 1)
                XCTAssertEqual(event.getIntegerValueField(.mouseEventClickState), 1)
            }
        }
    }

    func testAClickInAnotherAppKeepsThePointerAtTheTarget() async {
        let delivery = await clicker.click(appTarget(), .right)

        XCTAssertEqual(delivery, .confirmed)
        XCTAssertEqual(warps, [point])
        XCTAssertEqual(posted.map(\.type), [.rightMouseDown, .rightMouseUp])
        XCTAssertEqual(posted.last?.getIntegerValueField(.eventSourceUserData), tags.first)
        XCTAssertEqual(tags.count, 1)
    }

    func testAnUnconfirmedClickIsPostedOnce() async {
        acknowledges = false

        let delivery = await clicker.click(appTarget(), .left)

        XCTAssertEqual(delivery, .unconfirmed)
        XCTAssertEqual(posted.map(\.type), [.leftMouseDown, .leftMouseUp])
        XCTAssertEqual(warps, [point])
    }

    func testAMovedPointerOrAHeldButtonAbortsTheClick() async {
        let interferences: [() -> Void] = [
            { self.cursor = CGPoint(x: 300, y: 300) }, { self.moves += 1 }, { self.buttonsUp = false }
        ]
        for interference in interferences {
            (cursor, buttonsUp, warps) = (start, true, [])
            whileSettling = interference

            let delivery = await clicker.click(appTarget(), .left)

            XCTAssertEqual(delivery, .aborted)
            XCTAssertEqual(warps, [point])
        }
        XCTAssertEqual(posted, [])
        XCTAssertEqual(tags, [])
    }

    func testACancelledClickPostsNothing() async {
        let clicker = clicker
        let target = appTarget()
        let task = Task { await clicker.click(target, .left) }
        whileSettling = { task.cancel() }

        let delivery = await task.value

        XCTAssertEqual(delivery, .aborted)
        XCTAssertEqual(posted, [])
    }

    func testAnOmniWMButtonRunsItsActionOnceWithoutThePointer() async throws {
        let (widget, target) = try surface("ui.box{ w = 20, h = 10, onClick = 'focus left' }")

        let delivery = await clicker.click(target, .left)
        await mainRunLoopTurn()

        XCTAssertEqual(delivery, .confirmed)
        XCTAssertEqual(widget.events.map(\.event.button), [.left])
        XCTAssertEqual(widget.events.map(\.event.mouseClick), [true])
        XCTAssertEqual(widget.events.map(\.event.clicks), [1])
        XCTAssertNotEqual(widget.events.first?.action, 0)
        XCTAssertEqual(warps, [])
        XCTAssertEqual(posted, [])
    }

    func testARightClickRunsTheSecondaryAction() async throws {
        let (widget, target) = try surface(
            "ui.box{ w = 20, h = 10, onClick = 'focus left', onRightClick = 'focus right' }"
        )

        _ = await clicker.click(target, .right)
        await mainRunLoopTurn()

        XCTAssertEqual(widget.events.map(\.event.button), [.right])
        XCTAssertEqual(widget.events.map(\.event.mouseClick), [true])
        XCTAssertEqual(posted, [])
    }

    func testARightClickOpensTheMenu() async throws {
        let (widget, target) = try surface("ui.box{ w = 20, h = 10, target = 'workspace 1', menu = true }")
        var menus = 0
        widget.surface.onMenu = { _ in menus += 1 }

        _ = await clicker.click(target, .right)
        await mainRunLoopTurn()

        XCTAssertEqual(menus, 1)
        XCTAssertEqual(widget.events.count, 0)
        XCTAssertEqual(warps, [])
    }

    func testMainActorTasksRunWhileTheMenuIsOpen() async throws {
        let (widget, target) = try surface("ui.box{ w = 20, h = 10, target = 'workspace 1', menu = true }")
        let closed = expectation(description: "The menu closed")
        var taskRan = false
        var taskRanInTheMenu = false
        widget.surface.onMenu = { _ in
            Task {
                taskRan = true
                CFRunLoopStop(CFRunLoopGetMain())
            }
            // A menu also runs a nested run loop until it closes.
            _ = CFRunLoopRunInMode(.defaultMode, failureBound, false)
            taskRanInTheMenu = taskRan
            closed.fulfill()
        }

        _ = await clicker.click(target, .right)
        await fulfillment(of: [closed], timeout: failureBound * 2)

        XCTAssertTrue(taskRanInTheMenu)
    }

    func testAClickOnATextInputFocusesIt() async throws {
        let (widget, target) = try surface("ui.input{ key = 'query', w = 60, h = 20 }")
        guard case let .surface(_, handle) = target.source else { return XCTFail("No surface target") }

        _ = await clicker.click(target, .left)
        await mainRunLoopTurn()

        XCTAssertTrue(widget.surface.declaredFocus)
        XCTAssertEqual(widget.surface.focused, handle)
    }

    func testAnotherActionUnderTheSameHandleGetsNoClick() async throws {
        let changes: [(String, HintClick)] = [
            ("onClick = ctx.data.seconds and 'focus right' or 'focus left'", .left),
            ("onClick = ctx.data.seconds and function() end or 'focus left'", .left),
            ("popout = not ctx.data.seconds, onClick = ctx.data.seconds and 'focus left' or nil", .left),
            ("onRightClick = ctx.data.seconds and 'focus right' or 'focus left'", .right),
            ("menu = true, target = ctx.data.seconds and 'workspace 2' or 'workspace 1'", .right)
        ]
        for (content, click) in changes {
            let (widget, target) = try surface("ui.box{ w = 20, h = 10, \(content) }")
            var menus = 0
            widget.surface.onMenu = { _ in menus += 1 }

            // The run loop keeps the order, so this block runs right before the block of the click.
            scheduleOnMainRunLoop {
                widget.set("seconds") { $0.number(1) }
                widget.render(ShellBarData())
            }
            let delivery = await clicker.click(target, click)
            await mainRunLoopTurn()

            guard case let .surface(_, handle) = target.source else { return XCTFail("No surface target") }
            XCTAssertTrue(widget.surface.layout.core.contains(handle), content)
            XCTAssertNil(delivery, content)
            XCTAssertEqual(widget.events.count + menus, 0, content)
        }
    }

    func testANewNumberOfTheSameHandlerStillClicks() async throws {
        let (widget, target) = try surface("""
        ui.row{ ui.box{ w = 20, h = 10, onClick = ctx.data.seconds and function() end or nil },
            ui.box{ w = 20, h = 10, onClick = function() end } }
        """)
        guard case let .surface(_, handle) = target.source else { return XCTFail("No surface target") }
        let number = widget.surface.layout.core.content(of: handle).action
        widget.set("seconds") { $0.number(1) }
        widget.render(ShellBarData())
        XCTAssertNotEqual(widget.surface.layout.core.content(of: handle).action, number)

        let delivery = await clicker.click(target, .left)
        await mainRunLoopTurn()

        XCTAssertEqual(delivery, .confirmed)
        XCTAssertEqual(widget.events.count, 1)
    }

    func testAPartlyVisibleElementGetsTheClickInItsVisiblePart() async throws {
        let (widget, _) = try surface("""
        ui.stack{ ui.box{ w = 60, h = 10, onClick = 'focus left' }, ui.box{ w = 20, h = 10, onClick = 'focus right' } }
        """)
        let visible = HintSurfaceTargets.targets(in: widget.surface, windowID: 7) {
            CGRect(x: $0.minX, y: $0.minY, width: 8, height: $0.height)
        }
        let target = try XCTUnwrap(visible.min { $0.visibleFrame.minX < $1.visibleFrame.minX })

        let delivery = await clicker.click(target, .left)
        await mainRunLoopTurn()

        XCTAssertEqual(delivery, .confirmed)
        XCTAssertEqual(widget.clicks.map(\.action), ["focus left"])
    }

    func testAHiddenOrRemovedWindowGetsNoClick() async throws {
        let removals: [(VisibleWindow) -> Void] = [{ $0.isShown = false }, { $0.contentView = nil }]
        for remove in removals {
            let (widget, target) = try surface("ui.box{ w = 20, h = 10, onClick = 'focus left' }")
            try remove(XCTUnwrap(widget.surface.view.window as? VisibleWindow))

            let delivery = await clicker.click(target, .left)
            await mainRunLoopTurn()

            XCTAssertNil(delivery)
            XCTAssertEqual(widget.events.count, 0)
        }
    }

    private func mainRunLoopTurn() async {
        await withCheckedContinuation { continuation in
            scheduleOnMainRunLoop { continuation.resume() }
        }
    }
}
