// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class WorkspaceBarTopEdgeStateTests: XCTestCase {
    private let left = Monitor.ID(displayId: 1)
    private let right = Monitor.ID(displayId: 2)
    private var monitors: [(id: Monitor.ID, frame: CGRect)] {
        [
            (left, CGRect(x: 0, y: 0, width: 1_000, height: 800)),
            (right, CGRect(x: 1_000, y: 0, width: 1_000, height: 800))
        ]
    }

    private func update(
        _ state: inout WorkspaceBarTopEdgeState,
        _ pointer: CGPoint,
        at now: TimeInterval,
        menuOpen: Bool = false
    ) {
        _ = state.update(pointer: pointer, monitors: monitors, now: now, menuOpen: { menuOpen })
    }

    func testDoesNotHideNearButBelowTheTopEdge() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 795), at: 0)
        XCTAssertTrue(state.hidden.isEmpty)
    }

    func testTopEdgeIsInclusive() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 800), at: 0)
        XCTAssertEqual(state.hidden, [left])
    }

    func testOtherMonitorIsNotHidden() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 1_500, y: 800), at: 0)
        XCTAssertEqual(state.hidden, [right])
    }

    func testHoldsInsideTheHysteresisBand() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 800), at: 0)
        update(&state, CGPoint(x: 500, y: 770), at: 1)
        update(&state, CGPoint(x: 500, y: 770), at: 5)
        XCTAssertEqual(state.hidden, [left])
        XCTAssertTrue(state.pendingReveals.isEmpty)
    }

    func testBandBoundariesAreOneInclusiveAndFiftyExclusive() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 798), at: 0)
        XCTAssertTrue(state.hidden.isEmpty)
        update(&state, CGPoint(x: 500, y: 799), at: 0)
        XCTAssertEqual(state.hidden, [left])
        update(&state, CGPoint(x: 500, y: 751), at: 1)
        XCTAssertTrue(state.pendingReveals.isEmpty)
        update(&state, CGPoint(x: 500, y: 750), at: 1)
        XCTAssertEqual(state.pendingReveals, [left])
    }

    func testRevealsAfterDelayOnceBelowTheBand() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 800), at: 0)
        update(&state, CGPoint(x: 500, y: 400), at: 1)
        XCTAssertEqual(state.hidden, [left])
        update(&state, CGPoint(x: 500, y: 400), at: 1.14)
        XCTAssertEqual(state.hidden, [left])
        update(&state, CGPoint(x: 500, y: 400), at: 1.16)
        XCTAssertTrue(state.hidden.isEmpty)
    }

    func testReenteringTheBandCancelsAPendingReveal() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 800), at: 0)
        update(&state, CGPoint(x: 500, y: 400), at: 1)
        update(&state, CGPoint(x: 500, y: 770), at: 1.1)
        update(&state, CGPoint(x: 500, y: 400), at: 1.2)
        update(&state, CGPoint(x: 500, y: 400), at: 1.3)
        XCTAssertEqual(state.hidden, [left])
        update(&state, CGPoint(x: 500, y: 400), at: 1.4)
        XCTAssertTrue(state.hidden.isEmpty)
    }

    func testPointerOnAnotherMonitorReveals() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 800), at: 0)
        update(&state, CGPoint(x: 1_500, y: 400), at: 1)
        update(&state, CGPoint(x: 1_500, y: 400), at: 1.2)
        XCTAssertTrue(state.hidden.isEmpty)
    }

    func testOpenMenuBlocksRevealAndRestartsTheClock() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 800), at: 0)
        update(&state, CGPoint(x: 500, y: 400), at: 1, menuOpen: true)
        update(&state, CGPoint(x: 500, y: 400), at: 2, menuOpen: true)
        XCTAssertEqual(state.hidden, [left])
        XCTAssertEqual(state.pendingReveals, [left])
        update(&state, CGPoint(x: 500, y: 400), at: 3)
        XCTAssertEqual(state.hidden, [left])
        update(&state, CGPoint(x: 500, y: 400), at: 3.2)
        XCTAssertTrue(state.hidden.isEmpty)
    }

    func testMenuProbeRunsOnlyForAHiddenBarAndIsThrottled() {
        var state = WorkspaceBarTopEdgeState()
        var probes = 0
        func tick(_ y: CGFloat, _ now: TimeInterval) {
            _ = state.update(pointer: CGPoint(x: 500, y: y), monitors: monitors, now: now, menuOpen: {
                probes += 1
                return false
            })
        }
        tick(400, 0)
        tick(400, 0.1)
        XCTAssertEqual(probes, 0)
        tick(800, 0.2)
        tick(400, 0.3)
        XCTAssertEqual(probes, 1)
        tick(400, 0.4)
        XCTAssertEqual(probes, 1)
        tick(400, 0.6)
        XCTAssertEqual(probes, 2)
    }

    func testMonitorsThatLeaveTheListAreForgotten() {
        var state = WorkspaceBarTopEdgeState()
        update(&state, CGPoint(x: 500, y: 800), at: 0)
        _ = state.update(pointer: .zero, monitors: [monitors[1]], now: 1, menuOpen: { false })
        XCTAssertTrue(state.hidden.isEmpty)
    }

    func testMenuProbeIgnoresTransparentPopUpWindows() {
        let layer = Int(CGWindowLevelForKey(.popUpMenuWindow))
        let displays = [CGRect(x: 0, y: 0, width: 1_000, height: 800)]
        func window(alpha: Double) -> [String: Any] {
            [
                kCGWindowLayer as String: layer,
                kCGWindowOwnerPID as String: 42,
                kCGWindowAlpha as String: alpha,
                kCGWindowBounds as String: CGRect(x: 750, y: 31, width: 388, height: 388)
                    .dictionaryRepresentation
            ]
        }
        XCTAssertFalse(PopUpMenuProbe.containsMenu([window(alpha: 0)], ownPid: 1, displays: displays))
        XCTAssertTrue(PopUpMenuProbe.containsMenu([window(alpha: 1)], ownPid: 1, displays: displays))
    }
}
