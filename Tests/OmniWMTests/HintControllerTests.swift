// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
@testable import OmniWM
import XCTest

@MainActor
final class HintControllerTests: XCTestCase {
    private typealias Collected = HintTargetCollector.Collected

    private struct Gate {
        private let stream: AsyncStream<Void>
        private let continuation: AsyncStream<Void>.Continuation

        init() {
            (stream, continuation) = boundedChanges()
        }

        func open() {
            continuation.finish()
        }

        func pass() async {
            for await _ in stream {}
        }
    }

    private var log: [String] = []
    private var lines: [String] = []
    private var sizes: [CGFloat] = []
    private var isCaptured = false
    private var changes = boundedChanges()

    // XCTest creates all instances before the first test, and the time limit must start with this test.
    override func setUp() async throws {
        changes = boundedChanges()
    }

    private func note(_ entry: String) {
        log.append(entry)
        changes.changed.yield()
    }

    private func makeHints(_ controller: WMController? = nil) -> HintController {
        let hints = (controller ?? InputControllerTestSupport.controller(for: self)).hintController
        hints.beginCapture = { [unowned self] in
            isCaptured = true
            return true
        }
        hints.endCapture = { [unowned self] in isCaptured = false }
        hints.show = { [unowned self] labels, search, click, size in
            sizes.append(size)
            note("show \(labels.map(\.text).joined(separator: ",")) \(search ?? "-") \(click)")
        }
        hints.notice = { [unowned self] in note("notice \($0)") }
        hints.hide = { [unowned self] in note("hide") }
        hints.record = { [unowned self] in lines.append($0) }
        hints.secondScanWait = {}
        hints.collect = { [unowned self] _, _, _ in collected() }
        hints.refresh = { $0 }
        hints.click = { [unowned self] target, click in
            note("click \(target.title) \(click) \(Int(target.clickPoint.x))")
            return .confirmed
        }
        addTeardownBlock { @MainActor in hints.end() }
        return hints
    }

    private func target(_ title: String, x: CGFloat = 0, clicks: Set<HintClick> = [.left, .right]) -> HintTarget {
        HintTarget(
            visibleFrame: CGRect(x: x, y: 0, width: 20, height: 20), title: title, clicks: clicks, windowID: 1,
            source: .accessibility(AXUIElementCreateApplication(900_001), pid: 900_001)
        )
    }

    private func collected(_ titles: String..., secondScan: Set<pid_t> = []) -> Collected {
        Collected(
            targets: titles.map { target($0) }, secondScan: secondScan,
            stats: .init(apps: 1, visited: 1, targets: titles.count, limitsReached: 0, milliseconds: 1, perApp: [])
        )
    }

    private func started(_ collected: Collected) async -> HintController {
        let hints = makeHints()
        hints.collect = { _, _, _ in collected }
        hints.start(click: .left)
        await hints.scan?.value
        log = []
        return hints
    }

    private var notices: [String] {
        log.filter { $0.hasPrefix("notice") }
    }

    private var clicks: [String] {
        log.filter { $0.hasPrefix("click") }
    }

    func testKeysDuringTheScanAreConsumed() async {
        let hints = makeHints()
        let gate = Gate()
        let entered = expectation(description: "collect")
        hints.collect = { [unowned self] _, _, _ in
            entered.fulfill()
            await gate.pass()
            return collected("one", "two")
        }

        hints.start(click: .left)

        XCTAssertTrue(isCaptured)
        await fulfillment(of: [entered], timeout: failureBound)
        hints.handle(.character("a"))
        hints.handle(nil)
        XCTAssertTrue(isCaptured)
        gate.open()
        await hints.scan?.value
        XCTAssertEqual(log, ["hide", "show a,s - left"])
        XCTAssertEqual(clicks, [])
    }

    func testAKeyRightAfterTheShortcutDoesNotReachTheApp() throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let center = HotkeyCenter(tapOverride: HotkeyTapOperations(
            create: { _, _, _ in CFMachPortCreate(kCFAllocatorDefault, nil, nil, nil) },
            isEnabled: { _ in true }, setEnabled: { _, _ in }
        ))
        center.carbonRegistrations.syntheticRegistrationCounts = .init()
        center.onCommand = controller.hotkeys.onCommand
        center.onKeyboardModeChange = { controller.keyboardModeDidChange($0) }
        let chord = KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(cmdKey | controlKey))
        center.updateBindings(
            [HotkeyBinding(id: "showHints", command: .showHints(.left), binding: chord)], systemHyperTrigger: .none
        )
        center.start()
        defer { center.stop() }
        let hints = makeHints(controller)
        hints.beginCapture = { center.beginHintCapture(decoder: .current(characters: ["a"])) }
        hints.endCapture = { center.endHintCapture() }
        controller.eventIntake.open(sink: controller.eventInterpreter)
        defer { controller.eventIntake.close() }
        let key = try XCTUnwrap(CGEvent(
            keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_A), keyDown: true
        ))
        key.flags = []
        XCTAssertNotNil(center.handleHyperTriggerEvent(type: .keyDown, event: key))

        // This test never returns to the main run loop, so the intake queue does not run.
        center.routeHotkeyInvocation(HotkeyInvocation(command: .showHints(.left)))

        XCTAssertTrue(hints.isCapturing)
        XCTAssertNil(center.handleHyperTriggerEvent(type: .keyDown, event: key))
        hints.end()
        XCTAssertEqual(center.keyboardModeKind, .normal)
    }

    func testTheScanGetsTheRulesAndTheOverlayGetsTheFontSizeAndTheTheme() async {
        let controller = InputControllerTestSupport.controller(for: self)
        let rule = HintAppRule(bundleId: "com.example", addRoles: ["AXGroup"], removeRoles: [])
        controller.settings.hints.apps = [rule]
        controller.settings.hints.fontSize = 17
        controller.workspaceBarManager.setup(controller: controller, settings: controller.settings)
        controller.workspaceBarManager.commandPaletteConfigCache = ShellConfig()
        controller.settings.workspaceBar.accentColor = SettingsColor(red: 1, green: 0, blue: 0, alpha: 1)
        let hints = makeHints(controller)
        var rules: [[HintAppRule]] = []
        hints.collect = { [unowned self] in
            rules.append($0)
            XCTAssertNil($2)
            return collected("one")
        }

        hints.start(click: .left)
        await hints.scan?.value

        XCTAssertEqual(rules, [[rule]])
        XCTAssertEqual(sizes, [17])
        let accent = ShellRole.accent.rawValue
        let expected = controller.workspaceBarManager.appTheme().light[accent]
        XCTAssertEqual(hints.overlay.theme().light[accent], expected)
        XCTAssertNotEqual(expected, ShellTheme.native.light[accent])
    }

    func testZeroTargetsShowANotice() async {
        let hints = makeHints()
        hints.collect = { [unowned self] _, _, _ in collected() }

        hints.start(click: .left)
        await hints.scan?.value

        XCTAssertEqual(log, ["hide", "notice No click targets"])
        XCTAssertFalse(isCaptured)
        XCTAssertNil(hints.session)
    }

    func testZeroTargetsWaitForTheSecondScan() async {
        for second in [collected(), collected("late")] {
            log = []
            let hints = makeHints()
            var scans = 0
            hints.collect = { [unowned self] _, _, previous in
                scans += 1
                return previous == nil ? collected(secondScan: [1]) : second
            }
            hints.secondScanWait = { [unowned self] in
                XCTAssertTrue(isCaptured)
                XCTAssertEqual(log, ["hide"])
            }

            hints.start(click: .left)
            await hints.scan?.value

            XCTAssertEqual(scans, 2)
            XCTAssertEqual(isCaptured, !second.targets.isEmpty)
            XCTAssertEqual(log, ["hide", second.targets.isEmpty ? "notice No click targets" : "show a - left"])
            hints.end()
        }
    }

    private func leftOnly(secondScan: Set<pid_t> = []) -> Collected {
        var result = collected(secondScan: secondScan)
        result.targets = [target("left", clicks: [.left])]
        return result
    }

    func testNoTargetForTheCurrentClickShowsANotice() async {
        for second in [nil, leftOnly(), collected("late")] {
            log = []
            let hints = makeHints()
            hints.collect = { [unowned self] _, _, previous in
                previous == nil ? leftOnly(secondScan: second == nil ? [] : [1]) : second ?? collected()
            }
            hints.secondScanWait = { [unowned self] in XCTAssertTrue(isCaptured) }

            hints.start(click: .right)
            await hints.scan?.value

            let finds = second?.targets.first?.title == "late"
            XCTAssertEqual(isCaptured, finds)
            XCTAssertEqual(log.last, finds ? "show a - right" : "notice No click targets")
            hints.end()
        }
    }

    func testTabToAClickWithoutTargetsKeepsTheMode() async {
        let hints = makeHints()
        hints.collect = { [unowned self] _, _, previous in leftOnly(secondScan: previous == nil ? [1] : []) }
        hints.secondScanWait = { hints.handle(.tab) }

        hints.start(click: .left)
        await hints.scan?.value

        XCTAssertTrue(isCaptured)
        XCTAssertEqual(hints.session?.click, .right)
        XCTAssertEqual(notices, [])
    }

    func testTheSecondScanAddsTargetsOnlyBeforeTyping() async {
        for typesDuringTheScan in [false, true] {
            for types in [false, true] {
                log = []
                let hints = makeHints()
                var previous: [Set<pid_t>?] = []
                hints.collect = { [unowned self] _, _, first in
                    previous.append(first?.secondScan)
                    guard first != nil else { return collected("one", "two", secondScan: [4, 5]) }
                    if types, typesDuringTheScan { hints.handle(.character("/")) }
                    return collected("one", "two", "three")
                }
                hints.secondScanWait = {
                    if types, !typesDuringTheScan { hints.handle(.character("/")) }
                }

                hints.start(click: .left)
                await hints.scan?.value

                XCTAssertEqual(hints.targets.count, types ? 2 : 3)
                XCTAssertEqual(previous, types && !typesDuringTheScan ? [nil] : [nil, [4, 5]])
                XCTAssertEqual(log.contains("show a,s,d - left"), !types)
                hints.end()
            }
        }
    }
}

extension HintControllerTests {
    func testALateScanAfterTheEndShowsNothing() async {
        let hints = makeHints()
        hints.collect = { [unowned self] _, _, _ in
            hints.handle(.escape)
            return collected("one")
        }

        hints.start(click: .left)
        await hints.scan?.value

        XCTAssertFalse(log.contains { $0.hasPrefix("show") || $0.hasPrefix("notice") })
        XCTAssertFalse(isCaptured)
        XCTAssertTrue(hints.targets.isEmpty)
        XCTAssertEqual(lines, [])
    }

    func testASecondStartDropsTheFirstScan() async {
        let hints = makeHints()
        let gate = Gate()
        let entered = expectation(description: "first collect")
        hints.collect = { [unowned self] _, _, _ in
            entered.fulfill()
            await gate.pass()
            return collected("old", "old")
        }
        hints.start(click: .left)
        let first = hints.scan
        await fulfillment(of: [entered], timeout: failureBound)
        hints.collect = { [unowned self] _, _, _ in collected("new") }

        hints.start(click: .right)
        await hints.scan?.value
        gate.open()
        await first?.value

        XCTAssertEqual(hints.targets.map(\.title), ["new"])
        XCTAssertEqual(log.filter { $0.hasPrefix("show") }, ["show a - right"])
        XCTAssertTrue(isCaptured)
    }

    func testTypingRedrawsTheLabels() async {
        let hints = await started(collected("one", "two"))

        hints.handle(.character("/"))
        XCTAssertEqual(log, [], "The tap callback only changes the session")
        await changes.changes.wait("the search is drawn") { log == ["show a,s  left"] }

        XCTAssertEqual(hints.session?.searchText, "")
    }

    func testChoosingATargetHidesTheLabelsAndClicksOnce() async {
        let hints = await started(collected("one", "two"))

        hints.handle(.character("s"))
        XCTAssertFalse(isCaptured)
        hints.handle(.character("s"))
        await hints.clicking?.value

        XCTAssertEqual(log, ["hide", "click two left 10"])
    }

    func testAMovedElementIsClickedAtItsNewPosition() async {
        let hints = await started(collected("one"))
        hints.refresh = { [unowned self] in target($0.title, x: 300) }

        hints.handle(.character("a"))
        await hints.clicking?.value

        XCTAssertEqual(clicks, ["click one left 310"])
    }

    func testAGoneOrCoveredElementIsNotClicked() async {
        for current in [nil, target("one", clicks: [.right])] {
            let hints = await started(collected("one"))
            hints.refresh = { _ in current }

            hints.handle(.character("a"))
            await hints.clicking?.value

            XCTAssertEqual(log, ["hide", "notice The target is gone"])
        }
    }

    func testAnAbortedClickShowsANotice() async {
        let expected: [(SyntheticPointer.Delivery?, [String])] = [
            (nil, ["notice The target is gone"]),
            (.aborted, ["notice The pointer moved, no click"]),
            (.unconfirmed, ["hints.click unconfirmed"]),
            (.confirmed, [])
        ]
        for (delivery, reports) in expected {
            let hints = await started(collected("one"))
            hints.click = { _, _ in delivery }
            lines = []

            hints.handle(.character("a"))
            await hints.clicking?.value

            XCTAssertEqual(notices + lines, reports)
        }
    }

    func testANewStartDropsAPendingClick() async {
        let hints = await started(collected("one"))
        let gate = Gate()
        let entered = expectation(description: "refresh")
        hints.refresh = {
            entered.fulfill()
            await gate.pass()
            return $0
        }
        hints.handle(.character("a"))
        let click = hints.clicking
        await fulfillment(of: [entered], timeout: failureBound)

        hints.start(click: .left)
        gate.open()
        await click?.value

        XCTAssertEqual(clicks + notices, [])
    }
}

extension HintControllerTests {
    func testMouseAndEnvironmentEndTheMode() async throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let hints = makeHints(controller)
        hints.collect = { [unowned self] _, _, _ in collected("one") }
        let previous = MouseEventHandler._instance
        MouseEventHandler._instance = controller.mouseEventHandler
        defer { MouseEventHandler._instance = previous }
        controller.layoutRefreshController.suspendForLockScreen()
        let monitor = try XCTUnwrap(controller.workspaceManager.monitors.first)

        let ends: [(String, () throws -> Void)] = [
            ("left", { try self.sendMouse(.leftMouseDown) }),
            ("right", { try self.sendMouse(.rightMouseDown) }),
            ("other", { try self.sendMouse(.otherMouseDown) }),
            ("scroll", { try self.sendScroll(delta: 3) }),
            ("app", { self.send(.application(.activated(pid: 900_001)), to: controller) }),
            ("display", { self.send(.display(.reconfigured(monitor)), to: controller) }),
            ("space", { self.send(.activeSpaceChanged, to: controller) })
        ]
        for (name, end) in ends {
            hints.start(click: .left)
            await hints.scan?.value
            log = []

            try end()
            await changes.changes.wait("\(name) hides the labels") { log == ["hide"] }

            XCTAssertNil(hints.session, name)
            XCTAssertFalse(isCaptured, name)
        }
    }

    func testTheLockScreenEndsTheMode() async {
        let controller = InputControllerTestSupport.controller(for: self)
        let hints = makeHints(controller)
        hints.beginCapture = { controller.hotkeys.setKeyboardMode(.hints) }
        hints.endCapture = { controller.hotkeys.endHintCapture() }
        hints.collect = { [unowned self] _, _, _ in collected("one") }
        hints.start(click: .left)
        await hints.scan?.value
        log = []

        controller.isLockScreenActive = true

        XCTAssertNil(hints.session)
        XCTAssertFalse(hints.isCapturing)
        await changes.changes.wait("the lock hides the labels") { log == ["hide"] }
    }

    func testTheEnvironmentCancelsAPendingClick() async throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let hints = makeHints(controller)
        hints.collect = { [unowned self] _, _, _ in collected("one") }
        controller.layoutRefreshController.suspendForLockScreen()
        let monitor = try XCTUnwrap(controller.workspaceManager.monitors.first)
        let secureInput = controller.secureInputMonitor
        var secureSession: UInt32 = 0
        secureInput.secureInputStateProviderForTests = { false }
        secureInput.registerNotification = { _, session in
            secureSession = session
            return true
        }
        secureInput.unregisterNotification = { _, _ in true }
        secureInput.start { _ in }
        defer { secureInput.stop() }
        let ends: [(String, () -> Void)] = [
            ("secure input", { self.send(.secureInputStateMayHaveChanged(session: secureSession), to: controller) }),
            ("app", { self.send(.application(.activated(pid: 900_001)), to: controller) }),
            ("display", { self.send(.display(.reconfigured(monitor)), to: controller) }),
            ("space", { self.send(.activeSpaceChanged, to: controller) }),
            ("lock", { controller.isLockScreenActive = true })
        ]
        for (name, end) in ends {
            for current in [target("one"), nil] {
                controller.isLockScreenActive = false
                let gate = Gate()
                let entered = expectation(description: "refresh")
                hints.refresh = { _ in
                    entered.fulfill()
                    await gate.pass()
                    return current
                }
                hints.start(click: .left)
                await hints.scan?.value
                log = []
                hints.handle(.character("a"))
                await fulfillment(of: [entered], timeout: failureBound)

                end()
                gate.open()
                await hints.clicking?.value

                XCTAssertEqual(log, ["hide"], name)
            }
        }
    }

    func testAnActivationThatOmniWMRequestedKeepsTheMode() {
        let token = WindowToken(pid: 900_001, windowId: 1)
        let other = WindowToken(pid: 900_002, windowId: 2)
        let workspace = UUID()
        func request(_ ledger: IntentLedger, _ token: WindowToken, _ origin: ManagedFocusOrigin = .primaryNavigation) {
            _ = ledger.beginManagedRequest(token: token, workspaceId: workspace, origin: origin)
        }
        func confirm(_ ledger: IntentLedger) {
            _ = ledger.confirmManagedRequest(token: token, source: .focusedWindowChanged)
        }
        func wait(_ ledger: IntentLedger, _ duration: Duration) {
            let now = ledger.clock()
            ledger.clock = { now + duration }
        }
        let keeping: [(String, (IntentLedger) -> Void)] = [
            ("pending", { request($0, token) }),
            ("confirmed", {
                request($0, token)
                confirm($0)
            }),
            ("superseded", {
                request($0, token)
                request($0, other)
            })
        ]
        let ending: [(String, (IntentLedger) -> Void)] = [
            ("outside", { _ in }),
            ("another app", { request($0, other) }),
            ("focus follows mouse", { request($0, token, .focusFollowsMouse) }),
            ("late", {
                wait($0, .zero)
                request($0, token)
                confirm($0)
                wait($0, IntentLedger.lateEchoWindow + .milliseconds(1))
            })
        ]
        for (index, (name, prepare)) in (keeping + ending).enumerated() {
            let controller = InputControllerTestSupport.controller(for: self)
            controller.layoutRefreshController.suspendForLockScreen()
            let hints = makeHints(controller)
            prepare(controller.intentLedger)
            hints.start(click: .left)

            send(.application(.activated(pid: token.pid)), to: controller)

            XCTAssertEqual(hints.session != nil, index < keeping.count, name)
        }
    }

    func testAnEndRightAfterTheChoiceHidesTheLabels() async {
        let hints = await started(collected("one"))

        hints.handle(.character("a"))
        hints.end()
        await hints.clicking?.value

        XCTAssertEqual(log, ["hide"])
    }

    func testAnAppSwitchFromThePostedClickChangesNothing() async {
        let controller = InputControllerTestSupport.controller(for: self)
        let hints = makeHints(controller)
        hints.collect = { [unowned self] _, _, _ in collected("one") }
        hints.click = { [unowned self] _, _ in
            note("click")
            send(.application(.activated(pid: 900_001)), to: controller)
            return .unconfirmed
        }
        hints.start(click: .left)
        await hints.scan?.value
        (log, lines) = ([], [])

        hints.handle(.character("a"))
        await hints.clicking?.value
        await mainQueueTurn()

        XCTAssertEqual(log, ["hide", "click"])
        XCTAssertEqual(lines, ["hints.click unconfirmed"])
    }

    func testOnlyAnEventAfterTheShortcutEndsTheMode() throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let hints = makeHints(controller)
        hints.collect = { [unowned self] _, _, _ in collected("one") }
        controller.layoutRefreshController.suspendForLockScreen()
        let monitor = try XCTUnwrap(controller.workspaceManager.monitors.first)
        controller.eventIntake.open(sink: controller.eventInterpreter)
        defer { controller.eventIntake.close() }
        let events: [IntakeEvent] = [
            .application(.activated(pid: 900_001)), .display(.reconfigured(monitor)), .activeSpaceChanged
        ]
        for event in events {
            controller.eventIntake.enqueue(event)
            hints.start(click: .left)
            controller.eventIntake.drainNow()
            XCTAssertNotNil(hints.session, "\(event)")

            controller.eventIntake.enqueue(event)
            controller.eventIntake.drainNow()
            XCTAssertNil(hints.session, "\(event)")
        }
    }

    func testAScrollWithoutMovementOrFromInertiaDoesNotEndTheMode() async throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let hints = makeHints(controller)
        hints.collect = { [unowned self] _, _, _ in collected("one") }
        let previous = MouseEventHandler._instance
        MouseEventHandler._instance = controller.mouseEventHandler
        defer { MouseEventHandler._instance = previous }
        hints.start(click: .left)
        await hints.scan?.value

        try sendScroll(delta: 0)
        try sendScroll(delta: 3, momentum: 2)
        await mainQueueTurn()

        XCTAssertNotNil(hints.session)
    }

    func testTheClickOfOmniWMDoesNotEndAnything() async throws {
        let controller = InputControllerTestSupport.controller(for: self)
        let hints = makeHints(controller)
        hints.collect = { [unowned self] _, _, _ in collected("one") }
        let previous = MouseEventHandler._instance
        MouseEventHandler._instance = controller.mouseEventHandler
        defer { MouseEventHandler._instance = previous }
        hints.click = { [unowned self] _, _ in
            try? sendMouse(.leftMouseDown)
            await mainQueueTurn()
            return .aborted
        }
        hints.start(click: .left)
        await hints.scan?.value
        log = []

        hints.handle(.character("a"))
        await hints.clicking?.value
        await mainQueueTurn()

        XCTAssertEqual(log, ["hide", "notice The pointer moved, no click"])
    }

    func testABlockedStartShowsANotice() {
        let controller = InputControllerTestSupport.controller(for: self)
        // The shortcuts of this controller did not start, so the real function refuses the capture.
        let beginCapture = controller.hintController.beginCapture
        let hints = makeHints(controller)
        hints.beginCapture = beginCapture
        hints.collect = { [unowned self] _, _, _ in
            XCTFail("A blocked start scans nothing")
            return collected()
        }

        hints.start(click: .left)

        XCTAssertEqual(log, ["hide", "notice Hints cannot use the keyboard"])
        XCTAssertNil(hints.session)
    }

    func testTheSessionKeepsNoTitlesAfterTheEnd() async {
        let hints = await started(collected("one", "two"))
        XCTAssertNotNil(hints.session)
        XCTAssertEqual(hints.targets.count, 2)

        hints.handle(.escape)

        XCTAssertNil(hints.session)
        XCTAssertTrue(hints.targets.isEmpty)
        XCTAssertFalse(isCaptured)
        await changes.changes.wait("the labels disappear") { log == ["hide"] }
    }

    func testTheTraceContainsTheNumberOfTargetsWithoutALabel() async {
        let hints = makeHints()
        let limit = HintLabels.labels(count: 10000, characters: Array("asdfghjkl")).count
        var many = collected()
        many.targets = Array(repeating: target("secret title"), count: limit + 3)
        hints.collect = { _, _, _ in many }

        hints.start(click: .left)
        await hints.scan?.value

        XCTAssertEqual(lines.last, "hints.labels dropped=3")
        XCTAssertFalse(lines.contains { $0.contains("secret") })
    }

    func testTheSearchTextReachesTheKeyDecoder() async {
        let controller = InputControllerTestSupport.controller(for: self)
        let hints = makeHints(controller)
        hints.collect = { [unowned self] _, _, _ in collected("one") }
        XCTAssertEqual(controller.hotkeys.isHintSearching?(), false)
        hints.start(click: .left)
        await hints.scan?.value

        controller.hotkeys.onHintKey?(.character("/"))

        XCTAssertEqual(controller.hotkeys.isHintSearching?(), true)
    }

    private func mainQueueTurn() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func send(_ event: IntakeEvent, to controller: WMController) {
        controller.eventInterpreter.handleIntakeEvent(StampedIntakeEvent(seq: 1, event: event))
    }

    private func sendMouse(_ type: CGEventType) throws {
        try send(XCTUnwrap(CGEvent(
            mouseEventSource: nil, mouseType: type, mouseCursorPosition: CGPoint(x: -40000, y: -20000),
            mouseButton: .left
        )))
    }

    private func sendScroll(delta: Int32, momentum: Int64 = 0) throws {
        let event = try XCTUnwrap(CGEvent(
            scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: delta, wheel2: 0, wheel3: 0
        ))
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        try send(event)
    }

    // Calls the callback of the tap, so no event reaches the system.
    private func send(_ event: CGEvent) throws {
        let proxy = try XCTUnwrap(OpaquePointer(bitPattern: 1))
        _ = MouseEventHandler.sessionTapCallback(proxy, event.type, event, nil)
    }
}
