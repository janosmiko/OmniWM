// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
@testable import OmniWM
import XCTest

private final class FakeAXTree {
    var now: TimeInterval = 0
    var secondsPerRead: TimeInterval = 0
    var failing: Set<AXUIElement> = []
    var timeouts: [Float] = []
    private var nodes: [AXUIElement: [String: Any]] = [:]
    private var nextPid: pid_t = 900_001

    var environment: MenuExtractorEnvironment {
        MenuExtractorEnvironment(
            now: { self.now },
            readAttribute: { _, _, _ in throw MenuExtractionError.invalidResponse },
            readAttributes: { element, names, timeout in
                self.timeouts.append(timeout)
                self.now += self.secondsPerRead
                guard !self.failing.contains(element), let node = self.nodes[element] else {
                    throw MenuExtractionError.ax(.invalidUIElement)
                }
                return (names as? [String] ?? []).map { node[$0] ?? kCFNull as Any }
            }
        )
    }

    func node(
        _ role: String,
        subrole: String? = nil,
        frame: CGRect? = CGRect(x: 0, y: 0, width: 100, height: 100),
        title: String? = nil,
        attributes: [String: Any] = [:],
        children: [AXUIElement] = []
    ) -> AXUIElement {
        let element = AXUIElementCreateApplication(nextPid)
        nextPid += 1
        var node: [String: Any] = ["AXRole": role, "AXChildren": children]
        node["AXSubrole"] = subrole
        node["AXTitle"] = title
        if var origin = frame?.origin, var size = frame?.size {
            node["AXPosition"] = AXValueCreate(.cgPoint, &origin)
            node["AXSize"] = AXValueCreate(.cgSize, &size)
        }
        nodes[element] = node.merging(attributes) { _, new in new }
        return element
    }
}

final class HintTreeScannerTests: XCTestCase {
    private let tree = FakeAXTree()
    private let clip = CGRect(x: 0, y: 0, width: 3000, height: 2000)

    private func scan(
        _ root: AXUIElement,
        roles: Set<String> = HintRoles.defaults,
        limits: HintScanLimits = .init(),
        timeLeft: TimeInterval = 10
    ) -> HintTreeScanner.Result {
        HintTreeScanner(environment: tree.environment, limits: limits).scan(
            root: root,
            clip: clip,
            roles: roles,
            deadline: MenuAXDeadline(start: tree.now, timeout: timeLeft)
        )
    }

    func testAThinContainerKeepsItsChildren() {
        for size in [(2117, 1), (1908, 2), (1, 1), (0, 0)] {
            let button = tree.node("AXButton")
            let group = tree.node(
                "AXGroup",
                frame: CGRect(x: 0, y: 0, width: size.0, height: size.1),
                children: [button]
            )

            XCTAssertEqual(scan(group).elements.map(\.element), [button], "\(size)")
        }
    }

    func testAnElementWithoutAFrameIsNoTargetButItsChildrenAre() {
        let button = tree.node("AXButton")
        let root = tree.node("AXButton", frame: nil, children: [button])

        XCTAssertEqual(scan(root).elements.map(\.element), [button])
    }

    func testAnElementCarriesItsFrameTitleAndDepth() {
        let button = tree.node(
            "AXButton",
            frame: CGRect(x: 2990, y: 20, width: 40, height: 30),
            title: "Save",
            attributes: ["AXDescription": "file"]
        )

        let element = scan(tree.node("AXGroup", children: [button])).elements.first

        XCTAssertEqual(element?.frame, CGRect(x: 2990, y: 20, width: 40, height: 30))
        XCTAssertEqual(element?.visibleFrame, CGRect(x: 2990, y: 20, width: 10, height: 30))
        XCTAssertEqual(element?.title, "Save file")
        XCTAssertEqual(element?.depth, 1)
    }

    func testARoleOrASubroleMakesATarget() {
        let toggle = tree.node("AXCheckBox", subrole: "AXSwitch")
        let tab = tree.node("AXRadioButton", subrole: "AXTabButton")
        let root = tree.node("AXGroup", children: [toggle, tab])

        XCTAssertEqual(scan(root).elements.map(\.element), [toggle, tab])
        XCTAssertEqual(scan(root, roles: ["AXSwitch", "AXTabButton"]).elements.map(\.element), [toggle, tab])
    }

    func testADisabledElementIsNoTargetButItsChildrenAre() {
        let child = tree.node("AXButton")
        let disabled = tree.node("AXButton", attributes: ["AXEnabled": false], children: [child])

        XCTAssertEqual(scan(disabled).elements.map(\.element), [child])
    }

    func testAMissingEnabledAttributeCountsAsEnabled() {
        let button = tree.node("AXButton")

        XCTAssertEqual(scan(button).elements.map(\.element), [button])
    }

    func testARowOutsideItsScrollAreaIsCut() {
        let below = tree.node("AXCell", frame: CGRect(x: 0, y: 120, width: 100, height: 20))
        let half = tree.node("AXCell", frame: CGRect(x: 0, y: 90, width: 100, height: 20))
        let list = tree.node("AXGroup", frame: .zero, children: [below, half])
        let area = tree.node("AXScrollArea", children: [list])

        let elements = scan(area).elements

        XCTAssertEqual(elements.map(\.element), [half])
        XCTAssertEqual(elements.first?.visibleFrame, CGRect(x: 0, y: 90, width: 100, height: 10))
    }

    func testAScrollAreaWithoutAVisiblePartIsNotRead() {
        let area = tree.node(
            "AXScrollArea",
            frame: CGRect(x: 4000, y: 0, width: 100, height: 100),
            children: [tree.node("AXButton"), tree.node("AXButton")]
        )

        let result = scan(tree.node("AXGroup", children: [area]))

        XCTAssertEqual(result.visited, 2)
        XCTAssertFalse(result.reachedLimit)
    }

    func testARowOrACellWithoutAVisiblePartIsNotRead() {
        for role in ["AXRow", "AXCell"] {
            for origin in [CGPoint(x: 4000, y: 0), CGPoint(x: 3000, y: 0)] {
                let outside = tree.node(
                    role, frame: CGRect(origin: origin, size: CGSize(width: 100, height: 20)),
                    children: [tree.node("AXButton")]
                )

                let result = scan(tree.node("AXGroup", children: [outside]))

                XCTAssertEqual(result.visited, 2, "\(role) \(origin)")
                XCTAssertTrue(result.elements.isEmpty)
                XCTAssertFalse(result.reachedLimit)
            }
        }
    }

    func testAStickyCellOfARowOutsideIsFoundOnlyInAWebArea() {
        let sticky = tree.node("AXCell")
        let row = tree.node("AXRow", frame: CGRect(x: 0, y: 4000, width: 100, height: 20), children: [sticky])
        let table = tree.node("AXTable", children: [row])

        XCTAssertEqual(scan(tree.node("AXWebArea", children: [table])).elements.map(\.element), [sticky])
        XCTAssertTrue(scan(tree.node("AXGroup", children: [table])).elements.isEmpty)

        let area = tree.node(
            "AXScrollArea", frame: CGRect(x: 0, y: 4000, width: 100, height: 100), children: [tree.node("AXButton")]
        )
        XCTAssertEqual(scan(tree.node("AXWebArea", children: [area])).visited, 2, "A scroll area cuts everywhere")
    }

    private func rows(_ count: Int) -> (rows: [AXUIElement], cells: [AXUIElement]) {
        let cells = (0 ..< count).map { _ in tree.node("AXCell") }
        return (cells.map { tree.node("AXRow", children: [$0]) }, cells)
    }

    func testALargeTableReadsOnlyItsHeaderAndItsVisibleRows() {
        let (rows, cells) = rows(6000)
        for role in ["AXTable", "AXOutline"] {
            let title = tree.node("AXButton")
            let table = tree.node(
                role,
                attributes: [
                    "AXVisibleRows": Array(rows[5500 ..< 5503]), "AXHeader": tree.node("AXGroup", children: [title])
                ],
                children: rows
            )

            let result = scan(table)

            XCTAssertEqual(result.elements.map(\.element), [title] + cells[5500 ..< 5503], role)
            XCTAssertEqual(result.visited, 9)
            XCTAssertFalse(result.reachedLimit)
        }
    }

    func testATableWithoutVisibleRowsKeepsItsChildren() throws {
        var error = AXError.cannotComplete
        let failure = try XCTUnwrap(AXValueCreate(.axError, &error))
        let (rows, cells) = rows(2)
        for visible in [failure, [AXUIElement]()] as [Any] {
            let table = tree.node("AXTable", attributes: ["AXVisibleRows": visible], children: rows)

            XCTAssertEqual(scan(table).elements.map(\.element), cells)
        }
    }

    func testATableInAWebAreaIsReadOnceWithAllChildren() {
        let (rows, cells) = rows(2)
        let table = tree.node("AXTable", attributes: ["AXVisibleRows": [rows[0]]], children: rows)

        XCTAssertEqual(scan(tree.node("AXWebArea", children: [table])).elements.map(\.element), cells)
        XCTAssertEqual(tree.timeouts.count, 6)
    }

    func testTheVisibleRowsAreReadWithinTheDeadline() {
        let (rows, _) = rows(2)
        let table = tree.node("AXTable", attributes: ["AXVisibleRows": [rows[0]]], children: rows)

        tree.secondsPerRead = 0.45
        XCTAssertTrue(scan(table, timeLeft: 0.5).reachedLimit)
        XCTAssertEqual(tree.timeouts.count, 2)
        XCTAssertEqual(tree.timeouts.last ?? 0, 0.05, accuracy: 0.0001)

        tree.timeouts = []
        XCTAssertTrue(scan(table, timeLeft: 0.4).reachedLimit)
        XCTAssertEqual(tree.timeouts.count, 1)
    }

    func testLongTitlesAreCut() {
        let button = tree.node(
            "AXButton", title: String(repeating: "a", count: 1000),
            attributes: ["AXDescription": String(repeating: "b", count: 1000)]
        )

        XCTAssertEqual(
            scan(button).elements.first?.title,
            String(repeating: "a", count: 256) + " " + String(repeating: "b", count: 256)
        )
    }

    func testOnlyPlainTextUsesItsValueAsTheTitle() {
        let roles: Set<String> = ["AXStaticText", "AXTextField", "AXTextArea", "AXComboBox"]
        let long = String(repeating: "a", count: 1000)
        for (role, title, value, expected) in [
            ("AXStaticText", nil, "leaves_and_holidays", "leaves_and_holidays"),
            ("AXStaticText", "Channel", "general", "Channel"),
            ("AXStaticText", nil, long, String(long.prefix(256))),
            ("AXTextField", nil, "secret", ""), ("AXTextArea", nil, "secret", ""), ("AXComboBox", nil, "secret", "")
        ] as [(String, String?, String, String)] {
            let element = tree.node(role, title: title, attributes: ["AXValue": value])

            XCTAssertEqual(scan(element, roles: roles).elements.first?.title, expected, role)
        }
    }

    func testPlainTextThatIsNoTargetIsReadOnce() {
        _ = scan(tree.node("AXStaticText", attributes: ["AXValue": "message"]))

        XCTAssertEqual(tree.timeouts.count, 1)
    }

    func testAFrameWithAValueThatIsNotFiniteIsMissing() {
        for frame in [
            CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10),
            CGRect(x: 0, y: -CGFloat.infinity, width: 10, height: 10),
            CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10),
            CGRect(x: 0, y: 0, width: 10, height: CGFloat.nan)
        ] {
            let child = tree.node("AXButton")
            let button = tree.node("AXButton", frame: frame, children: [child])

            XCTAssertEqual(scan(button).elements.map(\.element), [child], "\(frame)")
            XCTAssertNil(HintTreeScanner(environment: tree.environment).reread(button))
        }
    }

    func testOnlyARootWithARoleIsRead() throws {
        var error = AXError.cannotComplete
        let failure = try XCTUnwrap(AXValueCreate(.axError, &error))
        let button = tree.node("AXButton")

        XCTAssertTrue(scan(button).didReadRoot)
        XCTAssertFalse(scan(tree.node("AXWindow", attributes: ["AXRole": failure], children: [button])).didReadRoot)
    }

    func testARowWithoutAnAreaAndOtherRolesOutsideKeepTheirChildren() {
        let outside = CGRect(x: 4000, y: 0, width: 100, height: 20)
        for (role, frame) in [
            ("AXRow", CGRect(x: 4000, y: 0, width: 0, height: 20)), ("AXCell", .zero),
            ("AXGroup", outside), ("AXList", outside)
        ] {
            let button = tree.node("AXButton")
            let container = tree.node(role, frame: frame, children: [button])

            XCTAssertEqual(scan(tree.node("AXGroup", children: [container])).elements.map(\.element), [button], role)
        }
    }

    func testOneAttributeErrorKeepsTheElement() throws {
        var error = AXError.cannotComplete
        let failure = try XCTUnwrap(AXValueCreate(.axError, &error))
        let child = tree.node("AXButton")
        let button = tree.node("AXButton", attributes: ["AXTitle": failure], children: [child])

        let elements = scan(button).elements

        XCTAssertEqual(elements.map(\.element), [button, child])
        XCTAssertEqual(elements.first?.title, "")
    }

    func testAFailedElementDoesNotStopTheScan() {
        let broken = tree.node("AXButton")
        let sibling = tree.node("AXButton")
        tree.failing = [broken]

        XCTAssertEqual(scan(tree.node("AXGroup", children: [broken, sibling])).elements.map(\.element), [sibling])
    }

    func testTheDeadlineReturnsPartialResults() {
        tree.secondsPerRead = 1
        let buttons = (0 ..< 5).map { _ in tree.node("AXButton") }

        let result = scan(tree.node("AXButton", children: buttons), timeLeft: 2.5)

        XCTAssertEqual(result.visited, 3)
        XCTAssertEqual(result.elements.count, 3)
        XCTAssertTrue(result.reachedLimit)
    }

    func testAFailedLastReadPastTheDeadlineReachesTheLimit() {
        tree.secondsPerRead = 1
        let button = tree.node("AXButton")
        tree.failing = [button]

        XCTAssertTrue(scan(button, timeLeft: 0.5).reachedLimit)
    }

    func testAContainerWithMoreChildrenThanTheElementLimit() {
        let buttons = (0 ..< 5).map { _ in tree.node("AXButton") }

        let result = scan(tree.node("AXGroup", children: buttons), limits: HintScanLimits(elements: 3))

        XCTAssertEqual(result.elements.map(\.element), Array(buttons.prefix(2)))
        XCTAssertEqual(result.visited, 3)
        XCTAssertTrue(result.reachedLimit)
    }

    func testNestedScrollAreasBothCut() {
        let cut = tree.node("AXCell", frame: CGRect(x: 0, y: 40, width: 100, height: 80))
        let outside = tree.node("AXCell", frame: CGRect(x: 0, y: 120, width: 100, height: 20))
        let inner = tree.node(
            "AXScrollArea",
            frame: CGRect(x: 0, y: 50, width: 100, height: 100),
            children: [cut, outside]
        )

        let elements = scan(tree.node("AXScrollArea", children: [inner])).elements

        XCTAssertEqual(elements.map(\.element), [cut])
        XCTAssertEqual(elements.first?.visibleFrame, CGRect(x: 0, y: 50, width: 100, height: 50))
    }

    func testAContainerWithoutAPositionKeepsItsChildren() throws {
        var error = AXError.cannotComplete
        let failure = try XCTUnwrap(AXValueCreate(.axError, &error))
        let button = tree.node("AXButton")
        let container = tree.node("AXScrollArea", attributes: ["AXPosition": failure], children: [button])

        XCTAssertEqual(scan(container).elements.map(\.element), [button])
    }

    func testMessagesGetTheSmallerTimeout() {
        let button = tree.node("AXButton")

        _ = scan(button, timeLeft: 0.5)
        _ = scan(button, timeLeft: 0.05)

        XCTAssertEqual(tree.timeouts.count, 2)
        XCTAssertEqual(tree.timeouts.first ?? 0, 0.1, accuracy: 0.0001)
        XCTAssertEqual(tree.timeouts.last ?? 0, 0.05, accuracy: 0.0001)
    }

    func testDepthAndElementLimits() {
        let deepest = tree.node("AXButton")
        let middle = tree.node("AXButton", children: [deepest])
        let root = tree.node("AXButton", children: [middle])

        let shallow = scan(root, limits: HintScanLimits(depth: 1))
        XCTAssertEqual(shallow.elements.map(\.element), [root, middle])
        XCTAssertTrue(shallow.reachedLimit)

        let few = scan(root, limits: HintScanLimits(elements: 1))
        XCTAssertEqual(few.visited, 1)
        XCTAssertTrue(few.reachedLimit)

        let exact = scan(root, limits: HintScanLimits(depth: 2, elements: 3))
        XCTAssertEqual(exact.visited, 3)
        XCTAssertFalse(exact.reachedLimit)
    }

    func testBreadthFirstOrder() {
        let deep = tree.node("AXButton")
        let branch = tree.node("AXGroup", children: [deep])
        let shallow = tree.node("AXButton")

        let elements = scan(tree.node("AXGroup", children: [branch, shallow])).elements

        XCTAssertEqual(elements.map(\.element), [shallow, deep])
    }

    func testRereadReturnsTheUncutFrameWithinTheMessageLimit() {
        let button = tree.node("AXButton", frame: CGRect(x: 2990, y: 20, width: 40, height: 30))
        let gone = tree.node("AXButton")
        tree.failing = [gone]
        let scanner = HintTreeScanner(environment: tree.environment)

        XCTAssertEqual(scanner.reread(button), CGRect(x: 2990, y: 20, width: 40, height: 30))
        XCTAssertNil(scanner.reread(gone))
        XCTAssertNil(scanner.reread(tree.node("AXButton", frame: nil)))
        XCTAssertEqual(tree.timeouts.first ?? 0, 0.1, accuracy: 0.0001)
    }

    func testRulesPerApp() {
        let rules = [HintAppRule(
            bundleId: "com.example.app",
            addRoles: ["AXGroup", "AXImage"],
            removeRoles: ["AXCell", "AXImage"]
        )]

        let roles = HintRoles.roles(for: "com.example.app", rules: rules)

        XCTAssertEqual(roles, HintRoles.defaults.union(["AXGroup"]).subtracting(["AXCell"]))
        XCTAssertEqual(HintRoles.roles(for: "com.example.other", rules: rules), HintRoles.defaults)
        XCTAssertEqual(HintRoles.roles(for: nil, rules: rules), HintRoles.defaults)
    }
}
