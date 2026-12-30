// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import XCTest

final class HintAppScannerTests: XCTestCase {
    private let app = AXUIElementCreateApplication(900_000)
    private let windowFrame = CGRect(x: 0, y: 0, width: 200, height: 200)
    private var nodes: [AXUIElement: [String: Any]] = [:]
    private var windowIDs: [AXUIElement: CGWindowID] = [:]
    private var windowIDRequests = 0
    private var windowListError: AXError?
    private var reads = 0
    private var secondsForWindowList: TimeInterval = 0
    private var secondsPerWindowID: TimeInterval = 0
    private var elementAtCenter: AXUIElement?
    private var centerRequests = 0
    private var now: TimeInterval = 0
    private var secondsPerRead: TimeInterval = 0
    private var manualRequests = 0

    private func node(
        _ role: String, frame: CGRect? = CGRect(x: 10, y: 10, width: 20, height: 20), children: [AXUIElement] = []
    ) -> AXUIElement {
        let element = AXUIElementCreateApplication(900_001 + pid_t(nodes.count))
        nodes[element] = ["AXRole": role, "AXChildren": children]
        if var origin = frame?.origin, var size = frame?.size {
            nodes[element]?["AXPosition"] = AXValueCreate(.cgPoint, &origin)
            nodes[element]?["AXSize"] = AXValueCreate(.cgSize, &size)
        }
        for child in children {
            nodes[child]?["AXParent"] = element
        }
        return element
    }

    private func scanner(limits: HintScanLimits = .init()) -> HintAppScanner {
        HintAppScanner(
            environment: MenuExtractorEnvironment(
                now: { self.now },
                readAttribute: { element, name, _ in
                    self.now += self.secondsForWindowList
                    if let error = self.windowListError { throw MenuExtractionError.ax(error) }
                    return self.nodes[element]?[name as String]
                },
                readAttributes: { element, names, _ in
                    self.now += self.secondsPerRead
                    self.reads += 1
                    guard let node = self.nodes[element] else { throw MenuExtractionError.ax(.invalidUIElement) }
                    return (names as? [String] ?? []).map { node[$0] ?? kCFNull as Any }
                }
            ),
            limits: limits,
            windowID: { element, _ in
                self.windowIDRequests += 1
                self.now += self.secondsPerWindowID
                return self.windowIDs[element]
            },
            elementAt: { _, _, _ in
                self.centerRequests += 1
                return self.elementAtCenter
            },
            setManualAccessibility: { _, _ in
                self.manualRequests += 1
            }
        )
    }

    private func request(
        _ windows: [HintWindow], displays: [CGRect] = [CGRect(x: 0, y: 0, width: 1920, height: 1080)],
        setsManualAccessibility: Bool = false, timeLeft: TimeInterval = 1
    ) -> HintAppScanner.Request {
        HintAppScanner.Request(
            pid: 900_000, windows: windows, displays: displays, roles: HintRoles.defaults,
            setsManualAccessibility: setsManualAccessibility,
            deadline: MenuAXDeadline(start: 0, timeout: timeLeft)
        )
    }

    private func window(_ id: CGWindowID, level: NSWindow.Level = .normal, frame: CGRect? = nil) -> HintWindow {
        HintWindow(id: id, pid: 900_000, layer: level.rawValue, alpha: 1, frame: frame ?? windowFrame)
    }

    func testAWindowIsFoundByItsIdThenByItsFrame() {
        let first = node("AXButton")
        let second = node("AXButton")
        let byId = node("AXWindow", frame: windowFrame, children: [first])
        let byFrame = node("AXWindow", frame: windowFrame.offsetBy(dx: 2, dy: 0), children: [second])
        nodes[app] = ["AXWindows": [byId, byFrame]]
        windowIDs = [byId: 1]

        let response = scanner().scan(request([
            window(1), window(2), window(3, frame: windowFrame.offsetBy(dx: 50, dy: 0))
        ]))

        XCTAssertEqual(response.windows.map(\.id), [1, 2])
        XCTAssertEqual(response.windows.map { $0.elements.map(\.element) }, [[first], [second]])
        XCTAssertEqual(response.visited, 4)
        XCTAssertFalse(response.reachedLimit)
    }

    func testAWindowWithAnotherIdIsNotFoundByItsFrame() {
        let minimized = node("AXWindow", frame: windowFrame, children: [node("AXButton")])
        nodes[app] = ["AXWindows": [minimized]]
        windowIDs = [minimized: 9]

        XCTAssertTrue(scanner().scan(request([window(1)])).windows.isEmpty)
    }

    func testAfterTheDeadlineNoWindowIdIsRead() {
        nodes[app] = ["AXWindows": [node("AXWindow", frame: windowFrame), node("AXWindow", frame: windowFrame)]]
        secondsPerWindowID = 1

        let response = scanner().scan(request([window(1)]))

        XCTAssertEqual(windowIDRequests, 1)
        XCTAssertTrue(response.reachedLimit)
        XCTAssertTrue(response.windows.isEmpty)
    }

    func testTheTreeIsCutByThePartOfTheWindowOnTheDisplays() {
        let shown = node("AXButton", frame: CGRect(x: 90, y: 10, width: 20, height: 20))
        let hidden = node("AXRow", frame: CGRect(x: 120, y: 10, width: 20, height: 20), children: [node("AXButton")])
        let other = node("AXButton", frame: CGRect(x: 10, y: 150, width: 20, height: 20))
        let root = node("AXWindow", frame: windowFrame, children: [shown, hidden, other])
        nodes[app] = ["AXWindows": [root]]
        let left = CGRect(x: 0, y: 0, width: 100, height: 100)
        let below = CGRect(x: 0, y: 100, width: 100, height: 300)
        let beside = CGRect(x: 200, y: 0, width: 500, height: 500)

        let one = scanner().scan(request([window(1)], displays: [left, beside]))
        XCTAssertEqual(one.windows.first?.elements.map(\.element), [shown], "The complete frame finds the window")
        XCTAssertEqual(
            one.windows.first?.elements.first?.visibleFrame, CGRect(x: 90, y: 10, width: 10, height: 20)
        )
        XCTAssertEqual(one.visited, 4)

        let two = scanner().scan(request([window(1)], displays: [left, below]))
        XCTAssertEqual(two.windows.first?.elements.map(\.element), [shown, other])
    }

    func testAnAppWithoutAnAnswerNeedsARetry() {
        let root = node("AXWindow", frame: windowFrame)
        nodes[app] = ["AXWindows": [root]]
        windowIDs = [root: 1]
        XCTAssertFalse(scanner().scan(request([window(1)])).needsRetry)
        XCTAssertFalse(scanner().scan(request([window(1), window(2)])).needsRetry, "One window is enough")
        XCTAssertTrue(scanner().scan(request([window(2)])).needsRetry, "No window has a root")
        XCTAssertTrue(scanner().scan(request([window(1)], timeLeft: 0)).needsRetry)

        let item = node("AXMenuItem")
        _ = node("AXMenu", frame: windowFrame, children: [item])
        elementAtCenter = item
        let menu = request([window(3, level: .popUpMenu)])
        XCTAssertFalse(scanner().scan(menu).needsRetry)
        windowListError = .attributeUnsupported
        let failed = scanner().scan(menu)
        XCTAssertEqual(failed.windows.map(\.id), [3])
        XCTAssertTrue(failed.needsRetry, "The window list failed")
    }

    func testAnAppThatDoesNotAnswerGetsNoMoreMessages() {
        elementAtCenter = node("AXMenu", frame: windowFrame)
        windowListError = .cannotComplete

        let response = scanner().scan(request([window(1), window(2), window(3, level: .popUpMenu)]))

        XCTAssertTrue(response.needsRetry)
        XCTAssertTrue(response.windows.isEmpty)
        XCTAssertEqual(reads + centerRequests + windowIDRequests, 0)
    }

    func testAnAppWhoseRootsCannotBeReadNeedsARetry() {
        let broken = [CGWindowID(1), 2].map { id in
            let root = node("AXWindow", frame: windowFrame)
            windowIDs[root] = id
            return root
        }
        nodes[app] = ["AXWindows": broken]
        nodes[broken[0]] = nil
        XCTAssertFalse(scanner().scan(request([window(1), window(2)])).needsRetry, "One root is enough")

        nodes[broken[1]] = nil
        let response = scanner().scan(request([window(1), window(2)]))
        XCTAssertEqual(response.windows.map(\.id), [1, 2])
        XCTAssertTrue(response.needsRetry)
    }

    func testAScanMeasuresItsTime() {
        nodes[app] = ["AXWindows": [node("AXWindow", frame: windowFrame)]]
        now = 0.5
        secondsForWindowList = 0.25

        XCTAssertEqual(scanner().scan(request([window(1)])).milliseconds, 250, accuracy: 0.001)
        XCTAssertEqual(scanner().scan(request([window(1)], timeLeft: 0)).milliseconds, 0)
    }

    func testAMenuIsFoundFromTheElementAtItsCenter() {
        let item = node("AXMenuItem")
        let menu = node("AXMenu", frame: windowFrame, children: [item])
        _ = node("AXMenuBarItem", children: [menu])
        elementAtCenter = item

        let frame = windowFrame.offsetBy(dx: 3, dy: 0)
        let found = scanner().scan(request([window(1, level: .popUpMenu, frame: frame)]))
        XCTAssertEqual(found.windows.first?.elements.map(\.element), [item])
        XCTAssertTrue(
            scanner().scan(request([window(1, frame: frame)])).windows.isEmpty, "Only a menu needs no equal frame"
        )
    }

    func testASheetIsFoundFromTheElementAtItsCenter() {
        let sheetFrame = CGRect(x: 50, y: 50, width: 100, height: 100)
        let button = node("AXButton", frame: CGRect(x: 60, y: 60, width: 20, height: 20))
        let group = node("AXGroup", frame: sheetFrame, children: [button])
        let sibling = node("AXButton", frame: CGRect(x: 100, y: 60, width: 20, height: 20))
        let sheet = node("AXSheet", frame: sheetFrame.offsetBy(dx: 2, dy: 0), children: [group, sibling])
        let parent = node("AXWindow", frame: windowFrame, children: [sheet])
        nodes[app] = ["AXWindows": [parent]]
        windowIDs = [parent: 1]
        elementAtCenter = button

        for level in [NSWindow.Level.normal, .popUpMenu] {
            centerRequests = 0
            let response = scanner().scan(request([window(2, level: level, frame: sheetFrame)]))

            XCTAssertEqual(response.windows.map(\.id), [2])
            XCTAssertEqual(
                response.windows.first?.elements.map(\.element), [sibling, button],
                "The outermost parent with the frame is the root"
            )
            XCTAssertEqual(centerRequests, 1)
        }
    }

    func testASheetWinsOverAParentWindowWithTheSameFrame() {
        for role in ["AXSheet", "AXPopover"] {
            let button = node("AXButton")
            let sheet = node(
                role,
                frame: windowFrame,
                children: [node("AXGroup", frame: windowFrame, children: [button])]
            )
            let parent = node("AXWindow", frame: windowFrame, children: [node("AXButton"), sheet])
            nodes[app] = ["AXWindows": [parent]]
            windowIDs = [parent: 1]
            elementAtCenter = button

            let response = scanner().scan(request([window(2)]))

            XCTAssertEqual(response.windows.first?.elements.map(\.element), [button], role)
        }
    }

    func testAnElementOutsideAParentWithTheWindowFrameGivesNoRoot() {
        let button = node("AXButton")
        _ = node("AXWindow", frame: windowFrame, children: [button])
        elementAtCenter = button

        let response = scanner().scan(request([window(2, frame: windowFrame.offsetBy(dx: 3, dy: 0))]))

        XCTAssertTrue(response.windows.isEmpty)
        XCTAssertFalse(response.reachedLimit)
        XCTAssertEqual(centerRequests, 1)
    }

    func testAfterTheDeadlineTheCenterIsNotRead() {
        let other = node("AXWindow", frame: windowFrame)
        nodes[app] = ["AXWindows": [other]]
        elementAtCenter = other
        secondsPerRead = 1

        let response = scanner().scan(request([window(2, frame: windowFrame.offsetBy(dx: 50, dy: 0))]))

        XCTAssertEqual(centerRequests, 0)
        XCTAssertTrue(response.reachedLimit)
    }

    func testTheWindowsOfAnAppShareTheElementLimit() {
        let windows = [CGWindowID(1), 2].map { id in
            let element = node("AXWindow", frame: windowFrame, children: [node("AXButton"), node("AXButton")])
            windowIDs[element] = id
            return element
        }
        nodes[app] = ["AXWindows": windows]
        var limits = HintScanLimits()
        limits.elements = 4

        let response = scanner(limits: limits).scan(request([window(1), window(2)]))

        XCTAssertEqual(response.visited, 4)
        XCTAssertTrue(response.reachedLimit)
    }

    func testAScanAfterTheDeadlineReadsNothing() {
        let response = scanner().scan(request([window(1)], setsManualAccessibility: true, timeLeft: 0))

        XCTAssertTrue(response.reachedLimit)
        XCTAssertEqual(manualRequests, 0)
    }

    func testManualAccessibilityCountsAlsoIfTheAppRefusesIt() {
        XCTAssertFalse(scanner().scan(request([window(1)])).didSendManualAccessibility)
        XCTAssertEqual(manualRequests, 0)
        XCTAssertTrue(scanner().scan(request([], setsManualAccessibility: true)).didSendManualAccessibility)
        XCTAssertEqual(manualRequests, 1)

        // No app has this process id, so the real call gives an error.
        var refused = scanner()
        refused.setManualAccessibility = HintAppScanner().setManualAccessibility
        XCTAssertTrue(refused.scan(request([], setsManualAccessibility: true)).didSendManualAccessibility)
    }

    func testAFrameThatIsReadAgainIsCutByItsScrollAreas() {
        let row = node("AXCell", frame: CGRect(x: 0, y: 90, width: 100, height: 20))
        let group = node("AXGroup", frame: CGRect(x: 0, y: 0, width: 10, height: 10), children: [row])
        let area = node("AXScrollArea", frame: CGRect(x: 0, y: 0, width: 100, height: 100), children: [group])
        _ = node("AXWindow", frame: windowFrame, children: [area])
        let deadline = request([]).deadline

        XCTAssertEqual(scanner().reread(row, deadline: deadline), CGRect(x: 0, y: 90, width: 100, height: 10))
        nodes[row] = nil
        XCTAssertNil(scanner().reread(row, deadline: deadline))
    }
}
