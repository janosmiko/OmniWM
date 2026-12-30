// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class MissionControlSceneTests: XCTestCase {
    private let windowManagerPid: pid_t = 50
    private let display = CGRect(x: 0, y: 0, width: 1000, height: 800)
    private let thumbnail = CGRect(x: 100, y: 100, width: 300, height: 200)

    func testIsAbsentWithoutADisplaySizedWindowManagerSurface() {
        XCTAssertNil(read([window(7, pid: 1, frame: thumbnail)]))
        XCTAssertNil(read([window(9, pid: 1, layer: 19, frame: display)]), "another owner")
        XCTAssertNil(
            read([window(9, pid: windowManagerPid, layer: 19, frame: thumbnail)]),
            "a Stage Manager strip thumbnail"
        )
        XCTAssertNil(read([window(9, pid: windowManagerPid, layer: 14, frame: display)]), "another layer")
    }

    func testReadsOnlyNormalLayerAppWindows() throws {
        let scene = try XCTUnwrap(read([
            surface(),
            window(8, pid: windowManagerPid, frame: thumbnail.insetBy(dx: -6, dy: -6)),
            window(7, pid: 1, frame: thumbnail),
            window(6, pid: 1, layer: 3, frame: thumbnail)
        ]))
        XCTAssertEqual(scene.thumbnails, [.init(token: WindowToken(pid: 1, windowId: 7), frame: thumbnail)])
    }

    func testIsSettledOnlyWhenTheSameWindowsHoldStill() throws {
        let scene = try XCTUnwrap(read([surface(), window(7, pid: 1, frame: thumbnail)]))
        let drifted = try XCTUnwrap(read([surface(), window(7, pid: 1, frame: thumbnail.offsetBy(dx: 1, dy: 0))]))
        let moved = try XCTUnwrap(read([surface(), window(7, pid: 1, frame: thumbnail.offsetBy(dx: 20, dy: 0))]))
        let replaced = try XCTUnwrap(read([surface(), window(5, pid: 1, frame: thumbnail)]))
        XCTAssertTrue(drifted.isSettled(since: scene))
        XCTAssertFalse(moved.isSettled(since: scene))
        XCTAssertFalse(replaced.isSettled(since: scene))
        XCTAssertFalse(scene.isSettled(since: nil))
    }

    func testButtonIsCenteredOnTheTopLeftCornerInQuartzCoordinates() {
        let button = MissionControlScene.buttonFrame(in: thumbnail)
        XCTAssertEqual(button.midX, thumbnail.minX)
        XCTAssertEqual(button.midY, thumbnail.minY)
    }

    func testButtonStaysWhileThePointerIsOnItsOuterHalf() throws {
        let scene = try XCTUnwrap(read([surface(), window(7, pid: 1, frame: thumbnail)]))
        let outerHalf = CGPoint(x: thumbnail.minX - 5, y: thumbnail.minY - 5)
        var hover = MissionControlHover()
        func update(at pointer: CGPoint) -> Int? {
            hover.update(scene, pointer: pointer) { _ in true }?.token.windowId
        }
        for _ in 0 ..< 3 { XCTAssertNil(update(at: outerHalf), "the window was not hovered yet") }
        XCTAssertEqual(update(at: CGPoint(x: thumbnail.midX, y: thumbnail.midY)), 7)
        XCTAssertEqual(update(at: outerHalf), 7)
        hover.dismiss(WindowToken(pid: 1, windowId: 7))
        XCTAssertNil(update(at: outerHalf))
        XCTAssertNil(update(at: .zero))
        XCTAssertNil(update(at: outerHalf))
    }

    func testHoverWaitsForSettledThumbnailsAndSkipsWindowsThatCannotClose() throws {
        let scene = try XCTUnwrap(read([
            surface(), window(6, pid: 2, frame: thumbnail), window(7, pid: 1, frame: thumbnail)
        ]))
        let pointer = CGPoint(x: thumbnail.midX, y: thumbnail.midY)
        var hover = MissionControlHover()
        func update(_ scene: MissionControlScene?, at pointer: CGPoint) -> Int? {
            hover.update(scene, pointer: pointer) { $0.pid == 1 }?.token.windowId
        }
        XCTAssertNil(update(scene, at: pointer))
        XCTAssertNil(update(scene, at: pointer))
        XCTAssertEqual(update(scene, at: pointer), 7)
        XCTAssertNil(update(scene, at: .zero))

        hover.dismiss(WindowToken(pid: 1, windowId: 7))
        XCTAssertEqual(update(scene, at: .zero), nil)
        XCTAssertEqual(update(scene, at: pointer), 7, "leaving the window clears the dismissal")
        hover.dismiss(WindowToken(pid: 1, windowId: 7))
        XCTAssertNil(update(scene, at: pointer))

        let moved = try XCTUnwrap(read([
            surface(), window(6, pid: 2, frame: thumbnail), window(7, pid: 1, frame: display)
        ]))
        XCTAssertTrue(hover.isCurrent(scene))
        XCTAssertFalse(hover.isCurrent(moved), "the thumbnails fly back")
        XCTAssertFalse(hover.isCurrent(nil), "Mission Control closed after the last read")

        XCTAssertNil(update(nil, at: pointer))
        XCTAssertFalse(hover.isMissionControlOpen)
        XCTAssertNil(update(scene, at: pointer), "a new session settles again")
    }

    private func read(_ windows: [[String: Any]]) -> MissionControlScene? {
        MissionControlScene(windows: windows, displays: [display]) { $0 == windowManagerPid }
    }

    private func surface() -> [String: Any] {
        window(9, pid: windowManagerPid, layer: 19, frame: display)
    }

    private func window(_ id: Int, pid: pid_t, layer: Int = 0, frame: CGRect) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer,
            kCGWindowBounds as String: frame.dictionaryRepresentation
        ]
    }
}

final class MissionControlTapTests: XCTestCase {
    private let button = MissionControlButton(
        token: WindowToken(pid: 1, windowId: 7), frame: CGRect(x: 100, y: 100, width: 22, height: 22)
    )
    private let inside = CGPoint(x: 110, y: 110)
    private let outside = CGPoint(x: 300, y: 300)

    func testClickOnTheButtonFiresOnReleaseAndNeverReachesMissionControl() {
        var snapshot = TapFilterSnapshot()
        snapshot.missionControlButton = button
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseDown, at: inside), .swallow)
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseDragged, at: inside), .swallow)
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseUp, at: inside), .close(button.token))
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseUp, at: inside), .pass)
    }

    func testReleaseOutsideTheButtonCancelsTheClose() {
        var snapshot = TapFilterSnapshot()
        snapshot.missionControlButton = button
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseDown, at: inside), .swallow)
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseUp, at: outside), .swallow)
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseUp, at: outside), .pass)
    }

    func testReleaseAfterTheButtonLeftIsSwallowedWithoutClosing() {
        var snapshot = TapFilterSnapshot()
        snapshot.missionControlButton = button
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseDown, at: inside), .swallow)
        snapshot.missionControlButton = nil
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseUp, at: inside), .swallow)
    }

    func testTapDropsTheClickOnTheButtonAndReturnsOthers() throws {
        let tap = InputTapThread()
        tap.updateFilterSnapshot { [button] in $0.missionControlButton = button }
        func event(_ type: CGEventType, at point: CGPoint) throws -> CGEvent {
            try XCTUnwrap(CGEvent(
                mouseEventSource: nil, mouseType: type,
                mouseCursorPosition: ScreenCoordinateSpace.toWindowServer(point: point), mouseButton: .left
            ))
        }
        XCTAssertNil(tap.evaluateTap(type: .leftMouseDown, event: try event(.leftMouseDown, at: inside)))
        XCTAssertNil(tap.evaluateTap(type: .leftMouseUp, event: try event(.leftMouseUp, at: outside)))
        let missed = try event(.leftMouseDown, at: outside)
        XCTAssertTrue(tap.evaluateTap(type: .leftMouseDown, event: missed) === missed)
    }

    func testOtherClicksPass() {
        var snapshot = TapFilterSnapshot()
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseDown, at: inside), .pass)
        snapshot.missionControlButton = button
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseDown, at: outside), .pass)
        XCTAssertEqual(snapshot.handleMissionControlClick(.leftMouseUp, at: inside), .pass)
        XCTAssertEqual(snapshot.handleMissionControlClick(.rightMouseDown, at: inside), .pass)
    }
}
