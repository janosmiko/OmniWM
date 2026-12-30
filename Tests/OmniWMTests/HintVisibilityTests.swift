// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

final class HintVisibilityTests: XCTestCase {
    private let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
    private let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)

    private func window(
        _ id: CGWindowID, pid: pid_t = 1, level: NSWindow.Level = .normal, alpha: Double = 1,
        frame: CGRect = CGRect(x: 0, y: 0, width: 100, height: 100)
    ) -> HintWindow {
        HintWindow(id: id, pid: pid, layer: level.rawValue, alpha: alpha, frame: frame)
    }

    private func element(_ frame: CGRect, depth: Int) -> HintElement {
        HintElement(
            element: AXUIElementCreateSystemWide(), frame: frame, visibleFrame: frame, title: "", depth: depth
        )
    }

    private func isCovered(by windows: [HintWindow], ownWindowBlocks: Bool? = nil) -> Bool {
        HintVisibility.isCovered(CGPoint(x: 50, y: 50), target: 1, windows: windows) { _, _ in ownWindowBlocks }
    }

    func testTheWindowEdgeCutsAFrame() {
        XCTAssertEqual(
            HintVisibility.visiblePart(
                of: CGRect(x: 90, y: 10, width: 40, height: 20),
                window: CGRect(x: 0, y: 0, width: 100, height: 100),
                displays: [display]
            ),
            CGRect(x: 90, y: 10, width: 10, height: 20)
        )
    }

    func testAFrameAcrossTwoDisplaysKeepsTheLargerPart() {
        let window = CGRect(x: -500, y: 0, width: 1000, height: 500)
        let part = HintVisibility.visiblePart(
            of: CGRect(x: -30, y: 10, width: 40, height: 20), window: window, displays: [display, left]
        )

        XCTAssertEqual(part, CGRect(x: -30, y: 10, width: 30, height: 20))
    }

    func testAPartBelowFourPointsIsNotVisible() {
        func part(_ size: CGSize) -> CGRect? {
            HintVisibility.visiblePart(of: CGRect(origin: .zero, size: size), window: display, displays: [display])
        }

        XCTAssertNil(part(CGSize(width: 3, height: 10)))
        XCTAssertNil(part(CGSize(width: 10, height: 3)))
        XCTAssertEqual(part(CGSize(width: 4, height: 4)), CGRect(x: 0, y: 0, width: 4, height: 4))
        XCTAssertNil(HintVisibility.visiblePart(of: .null, window: display, displays: [display]))
    }

    func testADisplayLeftOfTheMainDisplay() {
        let frame = CGRect(x: -1900, y: 10, width: 40, height: 20)

        XCTAssertEqual(HintVisibility.visiblePart(of: frame, window: left, displays: [left]), frame)
        XCTAssertNil(HintVisibility.visiblePart(of: frame, window: left, displays: [display]))
    }

    func testOnlyAWindowInFrontCovers() {
        XCTAssertTrue(isCovered(by: [window(2), window(1)]))
        XCTAssertFalse(isCovered(by: [window(1), window(2)]))
        XCTAssertFalse(isCovered(by: [window(2, frame: CGRect(x: 60, y: 0, width: 40, height: 100)), window(1)]))
    }

    func testATransparentWindowDoesNotCover() {
        XCTAssertFalse(isCovered(by: [window(2, alpha: 0), window(1)]))
    }

    func testOnlyScannedLayersCover() {
        for level in [NSWindow.Level.floating, .modalPanel, .popUpMenu] {
            XCTAssertTrue(isCovered(by: [window(2, level: level), window(1)]), "\(level.rawValue)")
        }
        let dock = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        for level in [NSWindow.Level.screenSaver, .mainMenu, dock] {
            XCTAssertFalse(isCovered(by: [window(2, level: level), window(1)]), "\(level.rawValue)")
        }
    }

    func testAnOwnWindowDecidesForItself() {
        XCTAssertFalse(isCovered(by: [window(2), window(1)], ownWindowBlocks: false))
        XCTAssertTrue(isCovered(by: [window(2, level: .screenSaver), window(1)], ownWindowBlocks: true))
    }

    func testTwoFramesWithinTwoPointsKeepTheDeeperElement() {
        let frame = CGRect(x: 10, y: 10, width: 40, height: 20)
        let near = CGRect(x: 8, y: 12, width: 42, height: 18)

        for elements in [
            [element(frame, depth: 1), element(near, depth: 2)],
            [element(near, depth: 2), element(frame, depth: 1)]
        ] {
            XCTAssertEqual(HintVisibility.withoutDuplicates(elements).map(\.frame), [near])
        }
    }

    func testFramesThreePointsApartStay() {
        let frame = CGRect(x: 10, y: 10, width: 40, height: 20)
        for other in [
            CGRect(x: 13, y: 10, width: 40, height: 20), CGRect(x: 10, y: 7, width: 40, height: 20),
            CGRect(x: 10, y: 10, width: 43, height: 20), CGRect(x: 10, y: 10, width: 40, height: 17)
        ] {
            let elements = [element(frame, depth: 1), element(other, depth: 2)]

            XCTAssertEqual(HintVisibility.withoutDuplicates(elements).map(\.frame), [frame, other], "\(other)")
        }
    }

    func testAHugeFrameFromAnAppIsNoProblem() {
        let huge = CGRect(x: -1e30, y: -1e30, width: 2e30, height: 2e30)
        let elements = [element(huge, depth: 1), element(huge, depth: 2), element(.infinite, depth: 1)]

        XCTAssertEqual(HintVisibility.withoutDuplicates(elements).map(\.depth), [2, 1])
        XCTAssertEqual(
            HintVisibility.visiblePart(of: huge, window: CGRect(x: 0, y: 0, width: 50, height: 50), displays: [huge]),
            CGRect(x: 0, y: 0, width: 50, height: 50)
        )
    }
}
