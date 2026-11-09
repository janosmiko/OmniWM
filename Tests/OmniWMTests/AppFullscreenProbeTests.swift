// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
@testable import OmniWM
import XCTest

final class AppFullscreenProbeTests: XCTestCase {
    private let displays: [(id: CGDirectDisplayID, bounds: CGRect)] = [
        (3, CGRect(x: 0, y: 0, width: 2408, height: 1008)),
        (5, CGRect(x: 2408, y: 0, width: 1792, height: 1008))
    ]

    private func window(
        pid: Int = 42,
        frame: CGRect,
        layer: Int = 0,
        alpha: Double = 1
    ) -> [String: Any] {
        [
            kCGWindowOwnerPID as String: pid,
            kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: alpha,
            kCGWindowBounds as String: frame.dictionaryRepresentation
        ]
    }

    private func covered(_ windows: [[String: Any]], frontmostPid: Int = 42) -> Set<CGDirectDisplayID> {
        AppFullscreenProbe.coveredDisplays(windows, frontmostPid: frontmostPid, displays: displays)
    }

    func testFrontmostWindowThatCoversADisplayHidesOnlyThatDisplay() {
        XCTAssertEqual(covered([window(frame: displays[0].bounds)]), [3])
    }

    func testWindowBelowTheMenuBarAreaDoesNotCount() {
        XCTAssertEqual(covered([window(frame: CGRect(x: 0, y: 28, width: 2408, height: 980))]), [])
    }

    func testOtherAppsTransparentAndRaisedWindowsDoNotCount() {
        let full = displays[0].bounds
        XCTAssertEqual(covered([window(pid: 7, frame: full)]), [])
        XCTAssertEqual(covered([window(frame: full, alpha: 0)]), [])
        XCTAssertEqual(covered([window(frame: full, layer: 25)]), [])
    }
}
