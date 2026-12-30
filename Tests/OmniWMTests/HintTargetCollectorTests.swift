// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
@testable import OmniWM
import Synchronization
import XCTest

private struct ScanLog {
    var started: [pid_t] = []
    var running = 0
    var mostRunning = 0
    var manualRequests: [pid_t] = []
}

@MainActor
final class HintTargetCollectorTests: XCTestCase {
    private typealias Request = HintAppScanner.Request
    private typealias Response = HintAppScanner.Response

    private var windows: [HintWindow] = []
    private var surfaces: [(ShellWidgetSurface, CGWindowID)] = []
    private var bundleIds: [pid_t: String] = [:]
    private var stopped: Set<pid_t> = []
    private var ownWindowBlocks = true
    private var scan: @Sendable (Request) -> Response = { HintTargetCollectorTests.response($0) }
    private var reread: @Sendable (AXUIElement, MenuAXDeadline) -> CGRect? = { _, _ in nil }
    private var expire: @Sendable (TimeInterval) async -> Void = { _ in
        try? await Task.sleep(for: .seconds(failureBound))
    }

    private func collector(limits: HintScanLimits = .init(), parallelScans: Int = 6) -> HintTargetCollector {
        HintTargetCollector(
            environment: .init(
                windows: { self.windows },
                displays: { [CGRect(x: 0, y: 0, width: 1920, height: 1080)] },
                surfaces: { self.surfaces },
                ownWindowBlocks: { _, _ in self.ownWindowBlocks },
                bundleId: { self.bundleIds[$0] },
                isRunning: { !self.stopped.contains($0) },
                scan: scan,
                reread: reread,
                expire: expire
            ),
            limits: limits, parallelScans: parallelScans
        )
    }

    private func window(
        _ id: CGWindowID, pid: pid_t, level: NSWindow.Level = .normal, alpha: Double = 1,
        frame: CGRect? = nil
    ) -> HintWindow {
        HintWindow(
            id: id, pid: pid, layer: level.rawValue, alpha: alpha,
            frame: frame ?? CGRect(x: CGFloat(id) * 100, y: 100, width: 90, height: 90)
        )
    }

    private nonisolated static func element(_ frame: CGRect, title: String = "", depth: Int = 1) -> HintElement {
        HintElement(
            element: AXUIElementCreateSystemWide(), frame: frame, visibleFrame: frame, title: title, depth: depth
        )
    }

    // One element for each window, with the window id as its title.
    private nonisolated static func response(_ request: Request) -> Response {
        var response = Response(pid: request.pid)
        response.windows = request.windows.map {
            ($0.id, [element($0.frame.insetBy(dx: 20, dy: 20), title: "\($0.id)")])
        }
        response.visited = request.windows.count
        return response
    }

    func testTheFocusedWindowComesFirstThenOmniWMThenTheOthers() async throws {
        let widget = try ShellRenderedWidget(
            name: "hints",
            source: "function render(ctx) return ui.box{ w = 20, h = 10, onClick = 'x', ui.text{ text = 'bar' } } end"
        )
        widget.render(ShellBarData())
        let barWindow = NSWindow(
            contentRect: ScreenCoordinateSpace.toAppKit(rect: CGRect(x: 10, y: 10, width: 20, height: 10)),
            styleMask: .borderless, backing: .buffered, defer: true
        )
        barWindow.isReleasedWhenClosed = false
        barWindow.contentView = widget.surface.view
        surfaces = [(widget.surface, 5)]
        windows = [
            window(1, pid: 1), window(2, pid: 2), window(3, pid: getpid()), window(4, pid: 1),
            window(5, pid: getpid(), level: .popUpMenu, frame: CGRect(x: 0, y: 0, width: 200, height: 30))
        ]

        let collected = await collector().collect(rules: [], focusedWindow: 4)

        XCTAssertEqual(collected.targets.map(\.title), ["4", "3", "bar", "1", "2"])
        XCTAssertEqual(collected.targets.map(\.windowID), [4, 3, 5, 1, 2])
        XCTAssertEqual(collected.stats.targets, 5)
        XCTAssertEqual(collected.stats.apps, 3)
        XCTAssertEqual(collected.stats.visited, 4)
        XCTAssertEqual(collected.stats.limitsReached, 0)
    }

    func testInsideAWindowTheOrderIsTopToBottomThenLeftToRight() async {
        windows = [window(1, pid: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 500))]
        scan = { request in
            var response = Response(pid: request.pid)
            response.windows = [(1, [
                Self.element(CGRect(x: 10, y: 40, width: 20, height: 20), title: "below"),
                Self.element(CGRect(x: 80, y: 7, width: 20, height: 20), title: "right"),
                Self.element(CGRect(x: 10, y: 9, width: 20, height: 20), title: "left")
            ])]
            return response
        }

        let collected = await collector().collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(collected.targets.map(\.title), ["left", "right", "below"])
    }

    func testVisibilityRemovesTargets() async {
        windows = [
            window(2, pid: 2, frame: CGRect(x: 0, y: 0, width: 50, height: 50)),
            window(1, pid: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 500))
        ]
        scan = { request in
            var response = Response(pid: request.pid)
            guard request.pid == 1 else { return response }
            response.windows = [(1, [
                Self.element(CGRect(x: 10, y: 10, width: 20, height: 20), title: "covered"),
                Self.element(CGRect(x: 498, y: 100, width: 20, height: 20), title: "thin"),
                Self.element(CGRect(x: 100, y: 100, width: 20, height: 20), title: "parent", depth: 1),
                Self.element(CGRect(x: 101, y: 100, width: 20, height: 20), title: "child", depth: 2)
            ])]
            return response
        }

        let collected = await collector().collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(collected.targets.map(\.title), ["child"])
    }

    func testAnOwnWindowThatLetsTheMouseThroughDoesNotCover() async {
        windows = [
            window(9, pid: getpid(), frame: CGRect(x: 0, y: 0, width: 1920, height: 1080)), window(1, pid: 1)
        ]
        scan = { $0.pid == 1 ? Self.response($0) : Response(pid: $0.pid) }

        let blocked = await collector().collect(rules: [], focusedWindow: nil)
        XCTAssertTrue(blocked.targets.isEmpty)

        ownWindowBlocks = false
        let clear = await collector().collect(rules: [], focusedWindow: nil)
        XCTAssertEqual(clear.targets.map(\.title), ["1"])
    }

    func testOnlyUsefulWindowsAreScanned() async {
        bundleIds = [7: "com.apple.notificationcenterui"]
        let item = CGRect(x: 1000, y: 0, width: 30, height: 30)
        let menuLevel = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 1)
        let dock = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))
        windows = [
            window(1, pid: 1), window(2, pid: 2, level: .floating), window(3, pid: 3, level: .modalPanel),
            window(4, pid: 4, level: .popUpMenu), window(5, pid: 5, level: menuLevel),
            window(6, pid: 6, level: menuLevel, frame: item), window(7, pid: 7, level: .screenSaver),
            window(8, pid: 8, level: dock), window(9, pid: 9, level: .mainMenu), window(10, pid: 10, alpha: 0),
            window(11, pid: 11, frame: CGRect(x: 1919, y: 0, width: 900, height: 900))
        ]

        let collected = await collector().collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(collected.targets.map(\.title), ["1", "2", "3", "4", "5", "7"])
        XCTAssertEqual(collected.stats.apps, 6)
    }

    func testRulesReachTheScanOfTheirApp() async {
        bundleIds = [1: "com.example.app"]
        windows = [window(1, pid: 1), window(2, pid: 2)]
        scan = { request in
            var response = Self.response(request)
            if !request.roles.contains("AXGroup") { response.windows = [] }
            return response
        }

        let collected = await collector().collect(
            rules: [HintAppRule(bundleId: "com.example.app", addRoles: ["AXGroup"], removeRoles: [])],
            focusedWindow: nil
        )

        XCTAssertEqual(collected.targets.map(\.title), ["1"])
    }

    func testTheScanOfTheFocusedAppStartsFirstWithTheFocusedWindow() async {
        windows = [window(1, pid: 1), window(2, pid: 2), window(3, pid: 3), window(4, pid: 2)]
        let log = Mutex<[[CGWindowID]]>([])
        scan = { request in
            log.withLock { $0.append(request.windows.map(\.id)) }
            return Self.response(request)
        }

        _ = await collector(parallelScans: 1).collect(rules: [], focusedWindow: 4)

        XCTAssertEqual(log.withLock(\.self), [[4, 2], [1], [3]])
    }

    func testAtMostSixScansRunAtTheSameTime() async {
        windows = (1 ... 10).map { window(CGWindowID($0), pid: pid_t($0)) }
        let log = Mutex(ScanLog())
        let gate = DispatchSemaphore(value: 0)
        let sixRun = expectation(description: "Six scans run")
        sixRun.expectedFulfillmentCount = 6
        sixRun.assertForOverFulfill = false
        scan = { request in
            log.withLock {
                $0.running += 1
                $0.mostRunning = max($0.mostRunning, $0.running)
            }
            sixRun.fulfill()
            _ = gate.wait(timeout: .now() + failureBound)
            log.withLock { $0.running -= 1 }
            return Self.response(request)
        }

        let collector = collector()
        let task = Task { await collector.collect(rules: [], focusedWindow: nil) }
        await fulfillment(of: [sixRun], timeout: failureBound)
        (0 ..< 10).forEach { _ in gate.signal() }
        let collected = await task.value

        XCTAssertEqual(log.withLock(\.mostRunning), 6)
        XCTAssertEqual(collected.targets.count, 10)
    }

    func testAStuckScanDoesNotStopTheOthersAndHoldsOneThread() async {
        windows = (1 ... 4).map { window(CGWindowID($0), pid: pid_t($0)) }
        let log = Mutex(ScanLog())
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let (last, lastStarted) = AsyncStream<Void>.makeStream()
        expire = { _ in for await _ in last { return } }
        // Two threads: app 1 holds one, and the others run on the second one after another.
        scan = { request in
            log.withLock { $0.started.append(request.pid) }
            if request.pid == 1 { _ = gate.wait(timeout: .now() + failureBound) }
            if request.pid == 4 { lastStarted.yield() }
            return Self.response(request)
        }
        let collector = collector(parallelScans: 2)

        for _ in 0 ..< 3 {
            let collected = await collector.collect(rules: [], focusedWindow: 1)

            XCTAssertEqual(Set(collected.targets.map(\.title)).subtracting(["4"]), ["2", "3"])
            XCTAssertGreaterThanOrEqual(collected.stats.limitsReached, 1)
            XCTAssertTrue(collected.secondScan.contains(1))
        }
        XCTAssertEqual(log.withLock { $0.started.count(where: { $0 == 1 }) }, 1)
    }
}

extension HintTargetCollectorTests {
    func testTheSecondScanIsDueOnlyAfterTheFirstManualAccessibility() async {
        windows = [window(1, pid: 1), window(2, pid: 2), window(3, pid: getpid())]
        let log = Mutex(ScanLog())
        scan = { request in
            var response = Self.response(request)
            if request.setsManualAccessibility {
                log.withLock { $0.manualRequests.append(request.pid) }
                response.didSendManualAccessibility = true
            }
            return response
        }
        let collector = collector(limits: HintScanLimits(secondScanDelay: 0), parallelScans: 1)

        let first = await collector.collect(rules: [], focusedWindow: nil)
        let second = await collector.collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(first.secondScan, [1, 2])
        XCTAssertEqual(second.secondScan, [])
        XCTAssertEqual(log.withLock(\.manualRequests), [1, 2])

        stopped = [1]
        let restarted = await collector.collect(rules: [], focusedWindow: nil)
        XCTAssertEqual(restarted.secondScan, [1])
    }

    func testAScanThatEndsTooLateStillCountsAsTheFirstOne() async {
        windows = [window(1, pid: 1), window(2, pid: 2)]
        let log = Mutex(ScanLog())
        let gate = DispatchSemaphore(value: 0)
        let expires = Mutex(true)
        expire = { _ in
            if !expires.withLock(\.self) { try? await Task.sleep(for: .seconds(failureBound)) }
        }
        scan = { request in
            var response = Self.response(request)
            if request.pid == 1, request.setsManualAccessibility {
                log.withLock { $0.manualRequests.append(1) }
                _ = gate.wait(timeout: .now() + failureBound)
                response.didSendManualAccessibility = true
            }
            return response
        }
        let collector = collector(limits: HintScanLimits(secondScanDelay: failureBound))

        let late = await collector.collect(rules: [], focusedWindow: nil)
        XCTAssertTrue(late.secondScan.contains(1))

        expires.withLock { $0 = false }
        gate.signal()
        let next = await collector.collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(log.withLock(\.manualRequests), [1], "The attribute is sent once")
        XCTAssertEqual(next.secondScan, [1], "The app did not have the time to build its tree")
    }

    func testTheSecondScanReadsOnlyTheAppsThatNeedItAndKeepsTheOtherTargets() async {
        windows = [window(1, pid: 1), window(2, pid: 2), window(3, pid: 3)]
        let log = Mutex(ScanLog())
        scan = { request in
            log.withLock { $0.started.append(request.pid) }
            var response = Self.response(request)
            guard request.pid == 2 else { return response }
            response.needsRetry = true
            if log.withLock({ $0.started.count(where: { $0 == 2 }) }) == 1 { response.windows = [] }
            return response
        }
        let collector = collector()

        let first = await collector.collect(rules: [], focusedWindow: nil)
        XCTAssertEqual(first.targets.map(\.title), ["1", "3"])
        XCTAssertEqual(first.secondScan, [2])
        log.withLock { $0.started = [2] }
        let second = await collector.collect(rules: [], focusedWindow: nil, after: first)

        XCTAssertEqual(log.withLock(\.started), [2, 2])
        XCTAssertEqual(second.targets.map(\.title), ["1", "2", "3"])
        XCTAssertEqual(second.stats.apps, 1)
        XCTAssertEqual(second.secondScan, [], "A session has only one second scan")
    }

    func testRefreshReadsTheFrameAgain() async throws {
        windows = [window(1, pid: 1, frame: CGRect(x: 0, y: 0, width: 500, height: 500))]
        let frame = Mutex<CGRect?>(CGRect(x: 480, y: 200, width: 40, height: 20))
        reread = { _, _ in frame.withLock(\.self) }
        let collector = collector()
        let collected = await collector.collect(rules: [], focusedWindow: nil)
        let target = try XCTUnwrap(collected.targets.first)

        let moved = await collector.refresh(target)
        XCTAssertEqual(moved?.visibleFrame, CGRect(x: 480, y: 200, width: 20, height: 20))
        XCTAssertEqual(moved?.clickPoint, CGPoint(x: 490, y: 210))
        XCTAssertEqual(moved?.title, "1")

        windows.insert(window(2, pid: 2, frame: CGRect(x: 480, y: 200, width: 100, height: 100)), at: 0)
        let covered = await collector.refresh(target)
        XCTAssertNil(covered)
        windows.removeFirst()

        frame.withLock { $0 = CGRect(x: 600, y: 200, width: 40, height: 20) }
        let hidden = await collector.refresh(target)
        XCTAssertNil(hidden)

        frame.withLock { $0 = nil }
        let gone = await collector.refresh(target)
        XCTAssertNil(gone)

        frame.withLock { $0 = CGRect(x: 10, y: 10, width: 40, height: 20) }
        windows = []
        let closed = await collector.refresh(target)
        XCTAssertNil(closed)
    }

    private var appTarget: HintTarget {
        HintTarget(
            visibleFrame: CGRect(x: 110, y: 110, width: 20, height: 20), title: "", clicks: [.left, .right],
            windowID: 1, source: .accessibility(AXUIElementCreateApplication(900_001), pid: 1)
        )
    }

    func testRefreshDoesNotWaitForAStuckScanOfTheSameApp() async {
        windows = [window(1, pid: 1)]
        let gate = DispatchSemaphore(value: 0)
        let scanIsStuck = Mutex(true)
        let readDuringTheScan = Mutex(false)
        let started = expectation(description: "The scan runs")
        scan = { request in
            started.fulfill()
            _ = gate.wait(timeout: .now() + failureBound)
            scanIsStuck.withLock { $0 = false }
            return Self.response(request)
        }
        reread = { _, _ in
            readDuringTheScan.withLock { $0 = scanIsStuck.withLock(\.self) }
            return CGRect(x: 110, y: 110, width: 20, height: 20)
        }
        let collector = collector()
        let scanning = Task { await collector.collect(rules: [], focusedWindow: nil) }
        await fulfillment(of: [started], timeout: failureBound)

        let refreshed = await collector.refresh(appTarget)

        XCTAssertNotNil(refreshed)
        XCTAssertTrue(readDuringTheScan.withLock(\.self))
        gate.signal()
        _ = await scanning.value
    }

    func testAStuckRefreshEndsAfterItsOwnLimit() async {
        windows = [window(1, pid: 1)]
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let waits = Mutex<[TimeInterval]>([])
        expire = { limit in waits.withLock { $0.append(limit) } }
        reread = { _, _ in
            _ = gate.wait(timeout: .now() + failureBound)
            return CGRect(x: 110, y: 110, width: 20, height: 20)
        }

        let refreshed = await collector().refresh(appTarget)

        XCTAssertNil(refreshed)
        XCTAssertEqual(waits.withLock(\.self), [0.3])
    }

    func testRefreshOfAWidgetElement() async throws {
        let widget = try ShellRenderedWidget(
            name: "hints",
            source: "function render(ctx) return ui.box{ w = 20, h = 10, onClick = ctx.data.seconds and 'y' or 'x' } end"
        )
        widget.render(ShellBarData())
        let frame = CGRect(x: 10, y: 10, width: 20, height: 10)
        let barWindow = NSWindow(
            contentRect: ScreenCoordinateSpace.toAppKit(rect: frame),
            styleMask: .borderless, backing: .buffered, defer: true
        )
        barWindow.isReleasedWhenClosed = false
        barWindow.contentView = widget.surface.view
        surfaces = [(widget.surface, 5)]
        windows = [window(5, pid: getpid(), level: .popUpMenu, frame: frame)]
        let collector = collector()
        let collected = await collector.collect(rules: [], focusedWindow: nil)
        let target = try XCTUnwrap(collected.targets.first)
        XCTAssertEqual(target.visibleFrame, frame)

        windows = [window(5, pid: getpid(), level: .popUpMenu, frame: CGRect(x: 10, y: 10, width: 12, height: 10))]
        let cut = await collector.refresh(target)
        XCTAssertEqual(cut?.visibleFrame, CGRect(x: 10, y: 10, width: 12, height: 10))

        windows.insert(window(2, pid: 2, frame: frame), at: 0)
        let covered = await collector.refresh(target)
        XCTAssertNil(covered)
        windows.removeFirst()

        widget.set("seconds") { $0.number(1) }
        widget.render(ShellBarData())
        let changed = await collector.refresh(target)
        XCTAssertNil(changed, "The same handle has another action")

        surfaces = []
        let gone = await collector.refresh(target)
        XCTAssertNil(gone)
    }
}

extension HintTargetCollectorTests {
    func testAnAppThatNeedsARetryMakesASecondScanDue() async {
        windows = [window(1, pid: 1), window(2, pid: 2)]
        scan = { request in
            var response = Self.response(request)
            response.needsRetry = request.pid == 2
            return response
        }

        let collected = await collector().collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(collected.secondScan, [2])
        XCTAssertEqual(collected.targets.map(\.title), ["1", "2"])
    }

    func testTheStatsHaveOneEntryForEachApp() async {
        windows = [window(1, pid: 1), window(2, pid: 2), window(3, pid: 1), window(4, pid: 3)]
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let (answered, continuation) = AsyncStream<Void>.makeStream()
        expire = { _ in for await _ in answered { return } }
        // App 3 starts after the answer of app 1 arrived, because app 2 holds the other thread.
        scan = { request in
            if request.pid == 3 { continuation.yield() }
            if request.pid == 2 { _ = gate.wait(timeout: .now() + failureBound) }
            var response = Self.response(request)
            response.visited = 7
            response.needsRetry = true
            response.reachedLimit = true
            response.milliseconds = 3.5
            return response
        }

        let stats = await collector(parallelScans: 2).collect(rules: [], focusedWindow: nil).stats

        XCTAssertEqual(stats.apps, 3)
        XCTAssertEqual(stats.perApp.first?.pid, 1)
        XCTAssertEqual(stats.perApp.map(\.pid).sorted(), [1, 2, 3])
        XCTAssertEqual(stats.perApp.first?.windows, 2)
        XCTAssertEqual(stats.perApp.first?.visited, 7)
        XCTAssertEqual(stats.perApp.first?.needsRetry, true)
        XCTAssertEqual(stats.perApp.first?.reachedLimit, true)
        XCTAssertEqual(stats.perApp.first?.milliseconds, 3.5)

        let stuck = stats.perApp.first { $0.pid == 2 }
        XCTAssertEqual(stuck?.windows, 0)
        XCTAssertEqual(stuck?.visited, 0)
        XCTAssertEqual(stuck?.needsRetry, true)
        XCTAssertEqual(stuck?.reachedLimit, true)
        XCTAssertEqual(stuck?.milliseconds ?? 0, 700, accuracy: 0.001)
    }

    func testRequestsCarryTheDisplays() async {
        windows = [window(1, pid: 1)]
        let displays = Mutex<[CGRect]>([])
        scan = { request in
            displays.withLock { $0 = request.displays }
            return Self.response(request)
        }

        _ = await collector().collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(displays.withLock(\.self), [CGRect(x: 0, y: 0, width: 1920, height: 1080)])
    }
}

private struct OwnScanLog {
    var mainThread: [pid_t: Bool] = [:]
    var deadlines: [pid_t: TimeInterval] = [:]
    var ownStart: TimeInterval = 0
}

extension HintTargetCollectorTests {
    func testTheOwnScanRunsOnTheMainThreadAfterTheOthersStarted() async {
        windows = [window(1, pid: getpid()), window(2, pid: 2), window(3, pid: 3)]
        let log = Mutex(OwnScanLog())
        let othersStarted = DispatchSemaphore(value: 0)
        let missing = Mutex(2)
        scan = { request in
            log.withLock { $0.mainThread[request.pid] = Thread.isMainThread }
            guard request.pid == getpid() else {
                othersStarted.signal()
                return Self.response(request)
            }
            for _ in 0 ..< 2 where othersStarted.wait(timeout: .now() + failureBound) == .success {
                missing.withLock { $0 -= 1 }
            }
            return Self.response(request)
        }

        let collected = await collector().collect(rules: [], focusedWindow: 1)

        XCTAssertEqual(log.withLock(\.mainThread), [getpid(): true, 2: false, 3: false])
        XCTAssertEqual(missing.withLock(\.self), 0)
        XCTAssertEqual(collected.targets.map(\.title), ["1", "2", "3"])
        XCTAssertEqual(collected.stats.perApp.map(\.pid).sorted(), [2, 3, getpid()])
        XCTAssertEqual(collected.secondScan, [])
    }

    func testTheOwnScanHasAShortDeadlineInsideTheTotalLimit() async throws {
        windows = [window(1, pid: getpid()), window(2, pid: 2)]
        let log = Mutex(OwnScanLog())
        scan = { request in
            log.withLock {
                $0.deadlines[request.pid] = request.deadline.expiresAt
                if request.pid == getpid() { $0.ownStart = ProcessInfo.processInfo.systemUptime }
            }
            return Self.response(request)
        }

        _ = await collector().collect(rules: [], focusedWindow: nil)
        let long = log.withLock(\.self)
        let own = try XCTUnwrap(long.deadlines[getpid()])
        XCTAssertLessThanOrEqual(own, long.ownStart + HintScanLimits().own)
        XCTAssertGreaterThan(try XCTUnwrap(long.deadlines[2]), own)

        _ = await collector(limits: HintScanLimits(total: HintScanLimits().own / 2))
            .collect(rules: [], focusedWindow: nil)
        let short = log.withLock(\.deadlines)
        XCTAssertEqual(try XCTUnwrap(short[getpid()]), try XCTUnwrap(short[2]), accuracy: 0.0001)
    }

    func testTheOwnResultSurvivesAnExpiredPool() async {
        windows = [window(1, pid: getpid()), window(2, pid: 2)]
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        expire = { _ in }
        scan = { request in
            if request.pid == 2 { _ = gate.wait(timeout: .now() + failureBound) }
            var response = Self.response(request)
            response.reachedLimit = true
            return response
        }

        let collected = await collector().collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(collected.targets.map(\.title), ["1"])
        XCTAssertEqual(collected.stats.apps, 2)
        XCTAssertEqual(collected.stats.limitsReached, 2)
        XCTAssertEqual(collected.stats.perApp.first { $0.pid == getpid() }?.visited, 1)
        XCTAssertEqual(collected.secondScan, [2])
    }

    func testAnOwnElementIsReadAgainOnTheMainThread() async throws {
        windows = [window(1, pid: getpid()), window(2, pid: 2)]
        let log = Mutex(OwnScanLog())
        let frame = CGRect(x: 110, y: 110, width: 20, height: 20)
        let collected = await collector().collect(rules: [], focusedWindow: nil)

        for target in collected.targets {
            let pid = try XCTUnwrap(windows.first { $0.id == target.windowID }?.pid)
            reread = { _, deadline in
                log.withLock {
                    $0.mainThread[pid] = Thread.isMainThread
                    $0.deadlines[pid] = deadline.expiresAt - ProcessInfo.processInfo.systemUptime
                }
                return frame.offsetBy(dx: pid == 2 ? 100 : 0, dy: 0)
            }
            let refreshed = await collector().refresh(target)
            XCTAssertNotNil(refreshed)
        }

        let reads = log.withLock(\.self)
        XCTAssertEqual(reads.mainThread, [getpid(): true, 2: false])
        XCTAssertLessThanOrEqual(try XCTUnwrap(reads.deadlines[getpid()]), HintScanLimits().own)
    }

    func testAPoolThreadRefusesAnOwnElementInTheTreeOfAnotherApp() async {
        windows = [window(2, pid: 2)]
        let failure = Mutex<MenuExtractionError?>(nil)
        scan = { request in
            do {
                _ = try HintAppScanner().environment.readAttributes(
                    AXUIElementCreateApplication(getpid()), [kAXRoleAttribute] as CFArray,
                    Float(HintScanLimits().message)
                )
            } catch {
                failure.withLock { $0 = error as? MenuExtractionError }
            }
            return Self.response(request)
        }

        _ = await collector().collect(rules: [], focusedWindow: nil)

        XCTAssertEqual(failure.withLock(\.self), .ax(.invalidUIElement))
    }
}
