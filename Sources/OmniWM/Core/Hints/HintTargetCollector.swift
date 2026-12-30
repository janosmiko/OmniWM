// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import ApplicationServices
import Synchronization

// Not Sendable, because MenuExtractorEnvironment is not. Each job makes its own scanner.
struct HintAppScanner {
    struct Request: Sendable {
        let pid: pid_t
        let windows: [HintWindow]
        let displays: [CGRect]
        let roles: Set<String>
        var setsManualAccessibility: Bool
        var deadline: MenuAXDeadline
    }

    struct Response: Sendable {
        let pid: pid_t
        var windows: [(id: CGWindowID, elements: [HintElement])] = []
        var visited = 0
        var reachedLimit = false
        var didSendManualAccessibility = false
        var needsRetry = false
        var milliseconds = 0.0
    }

    var environment = Self.live
    var limits = HintScanLimits()
    var windowID: (AXUIElement, Float) -> CGWindowID? = { window, timeout in
        guard mayRead(window) else { return nil }
        return try? MenuAXReader.withMessagingTimeout(on: window, timeout: timeout) { getWindowId(from: window) }
    }

    var elementAt: (AXUIElement, CGPoint, Float) -> AXUIElement? = { app, point, timeout in
        try? MenuAXReader.withMessagingTimeout(on: app, timeout: timeout) {
            var element: AXUIElement?
            let result = AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &element)
            return result == .success ? element : nil
        }
    }

    // Chromium can answer with an error and still build its tree, so the result has no meaning.
    var setManualAccessibility: (AXUIElement, Float) -> Void = { app, timeout in
        _ = try? MenuAXReader.withMessagingTimeout(on: app, timeout: timeout) {
            HostEffects.setAXAttribute(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
    }

    // The tree of another app can lead to an own element, for example from the service process of an open panel.
    private static var live: MenuExtractorEnvironment {
        var environment = MenuExtractorEnvironment.live
        let read = environment.readAttributes
        environment.readAttributes = { element, names, timeout in
            guard mayRead(element) else { throw MenuExtractionError.ax(.invalidUIElement) }
            return try read(element, names, timeout)
        }
        return environment
    }

    private static func mayRead(_ element: AXUIElement) -> Bool {
        var pid: pid_t = 0
        return Thread.isMainThread || AXUIElementGetPid(element, &pid) == .success && pid != getpid()
    }

    func scan(_ request: Request) -> Response {
        let start = environment.now()
        var response = read(request)
        response.milliseconds = (environment.now() - start) * 1000
        return response
    }

    private func read(_ request: Request) -> Response {
        var response = Response(pid: request.pid)
        let app = AXUIElementCreateApplication(request.pid)
        if request.setsManualAccessibility, let timeout = timeout(request.deadline) {
            setManualAccessibility(app, timeout)
            response.didSendManualAccessibility = true
        }
        guard let timeout = timeout(request.deadline) else {
            response.reachedLimit = true
            response.needsRetry = true
            return response
        }
        let value: Any?
        do {
            value = try environment.readAttribute(app, kAXWindowsAttribute as CFString, timeout)
        } catch MenuExtractionError.ax(.cannotComplete) {
            // The app does not answer, and each further message waits for its full time limit.
            response.needsRetry = true
            return response
        } catch {
            value = nil
            response.needsRetry = true
        }
        var candidates: [(element: AXUIElement, id: CGWindowID?)] = []
        for element in value as? [AXUIElement] ?? [] {
            guard let timeout = self.timeout(request.deadline) else { break }
            candidates.append((element, windowID(element, timeout)))
        }

        var didReadRoot = false
        for window in request.windows {
            guard self.timeout(request.deadline) != nil, response.visited < limits.elements else {
                response.reachedLimit = true
                break
            }
            guard let root = root(of: window, app: app, candidates: candidates, request: request) else {
                response.reachedLimit = response.reachedLimit || self.timeout(request.deadline) == nil
                continue
            }
            let clip = request.displays.map(window.frame.intersection)
                .filter { !$0.isEmpty }
                .reduce(CGRect.null) { $0.union($1) }
            var limits = limits
            limits.elements -= response.visited
            let result = HintTreeScanner(environment: environment, limits: limits)
                .scan(root: root, clip: clip, roles: request.roles, deadline: request.deadline)
            response.windows.append((window.id, result.elements))
            response.visited += result.visited
            response.reachedLimit = response.reachedLimit || result.reachedLimit
            didReadRoot = didReadRoot || result.didReadRoot
        }
        if !request.windows.isEmpty, !didReadRoot { response.needsRetry = true }
        return response
    }

    // The frame of the element, cut by the scroll areas around it. Returns nil if the element is gone.
    func reread(_ element: AXUIElement, deadline: MenuAXDeadline) -> CGRect? {
        let scanner = HintTreeScanner(environment: environment, limits: limits)
        guard var frame = scanner.reread(element),
              let path = path(from: element, to: kAXWindowRole, deadline: deadline)
        else { return nil }
        for (parent, role) in path.dropFirst() where role == kAXScrollAreaRole {
            guard timeout(deadline) != nil else { return nil }
            if let clip = scanner.reread(parent) { frame = frame.intersection(clip) }
        }
        return frame
    }

    private func timeout(_ deadline: MenuAXDeadline) -> Float? {
        (try? deadline.remaining(at: environment.now())).map { min(Float(limits.message), $0) }
    }

    private func root(
        of window: HintWindow, app: AXUIElement, candidates: [(element: AXUIElement, id: CGWindowID?)],
        request: Request
    ) -> AXUIElement? {
        lazy var centerPath = timeout(request.deadline)
            .flatMap { elementAt(app, window.frame.center, $0) }
            .flatMap { path(from: $0, to: window.canBeMenu ? kAXMenuRole : kAXWindowRole, deadline: request.deadline) }
            ?? []
        if window.canBeMenu, let last = centerPath.last, last.role == kAXMenuRole { return last.element }
        if let match = candidates.first(where: { $0.id == window.id }) { return match.element }
        let scanner = HintTreeScanner(environment: environment, limits: limits)
        func hasWindowFrame(_ element: AXUIElement) -> Bool {
            guard timeout(request.deadline) != nil, let frame = scanner.reread(element) else { return false }
            return HintVisibility.isSameFrame(frame, window.frame)
        }
        // A known id belongs to another window, for example one on another Space with the same frame.
        if let match = candidates.first(where: { $0.id == nil && hasWindowFrame($0.element) }) { return match.element }
        // AXWindows does not contain sheets and popovers, and a sheet can have the frame of its parent window.
        let match = centerPath.last {
            [kAXSheetRole, kAXPopoverRole].contains($0.role) && hasWindowFrame($0.element)
        } ?? centerPath.last { hasWindowFrame($0.element) }
        return match?.element
    }

    // The element and its parents, up to the first one with the role.
    private func path(
        from element: AXUIElement, to lastRole: String, deadline: MenuAXDeadline
    ) -> [(element: AXUIElement, role: String?)]? {
        let names = [kAXRoleAttribute, kAXParentAttribute] as CFArray
        var path: [(element: AXUIElement, role: String?)] = []
        var next: AXUIElement? = element
        while let current = next, path.count <= limits.depth {
            guard let timeout = timeout(deadline),
                  let values = try? environment.readAttributes(current, names, timeout), values.count == 2
            else { return nil }
            let role = values[0] as? String
            path.append((current, role))
            if role == lastRole { break }
            next = AXUIElement.from(values[1] as CFTypeRef)
        }
        return path
    }
}

@MainActor
final class HintTargetCollector {
    struct Collected {
        var targets: [HintTarget]
        var elements: [CGWindowID: [HintElement]] = [:]
        var secondScan: Set<pid_t> // the processes that need it
        var stats: Stats
    }

    struct AppStats {
        var pid: pid_t
        var windows: Int
        var visited: Int
        var needsRetry: Bool
        var reachedLimit: Bool
        var milliseconds: Double
    }

    struct Stats {
        var apps: Int
        var visited: Int
        var targets: Int
        var limitsReached: Int
        var milliseconds: Double
        var perApp: [AppStats]
    }

    @MainActor
    struct Environment {
        var windows: () -> [HintWindow]
        var displays: () -> [CGRect]
        var surfaces: () -> [(ShellWidgetSurface, CGWindowID)]
        var ownWindowBlocks: (CGWindowID, CGPoint) -> Bool
        var bundleId: (pid_t) -> String?
        var isRunning: (pid_t) -> Bool
        var scan: @Sendable (HintAppScanner.Request) -> HintAppScanner.Response
        var reread: @Sendable (AXUIElement, MenuAXDeadline) -> CGRect?
        var expire: @Sendable (TimeInterval) async -> Void

        static func live(limits: HintScanLimits) -> Environment {
            Environment(
                windows: HintWindow.onScreen,
                displays: { NSScreen.screens.map { ScreenCoordinateSpace.toWindowServer(rect: $0.frame) } },
                surfaces: HintSurfaceTargets.visibleSurfaces,
                ownWindowBlocks: { HintSurfaceTargets.ownWindowBlocks($0, at: $1) },
                bundleId: { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier },
                isRunning: { NSRunningApplication(processIdentifier: $0)?.isTerminated == false },
                scan: { HintAppScanner(limits: limits).scan($0) },
                reread: { HintAppScanner(limits: limits).reread($0, deadline: $1) },
                expire: { try? await Task.sleep(for: .seconds($0)) }
            )
        }
    }

    private struct Screen {
        let windows: [HintWindow]
        let displays: [CGRect]
        let ownWindowBlocks: (CGWindowID, CGPoint) -> Bool?

        func visiblePart(of frame: CGRect, in window: HintWindow) -> CGRect? {
            HintVisibility.visiblePart(of: frame, window: window.frame, displays: displays).flatMap {
                HintVisibility.isCovered(
                    $0.center, target: window.id, windows: windows, ownWindowBlocks: ownWindowBlocks
                ) ? nil : $0
            }
        }
    }

    private static let notificationCenter = "com.apple.notificationcenterui"

    private let environment: Environment
    private let limits: HintScanLimits
    private let pool: HintScanPool
    // A pool runs one job for each process, so in the same pool a click waits for the second scan of its app.
    private let rereadPool: HintScanPool
    // The time when each process got AXManualAccessibility. A job writes it, because a late result is lost.
    private nonisolated let manualAccessibility = Mutex<[pid_t: TimeInterval]>([:])

    init(environment: Environment? = nil, limits: HintScanLimits = .init(), parallelScans: Int = 6) {
        self.environment = environment ?? .live(limits: limits)
        self.limits = limits
        pool = HintScanPool(limit: parallelScans)
        rereadPool = HintScanPool(limit: parallelScans)
    }

    // With the result of the first scan, reads only the processes that need a second one.
    func collect(
        rules: [HintAppRule], focusedWindow: CGWindowID?, after first: Collected? = nil
    ) async -> Collected {
        let start = ProcessInfo.processInfo.systemUptime
        for pid in manualAccessibility.withLock({ Array($0.keys) }) where !environment.isRunning(pid) {
            manualAccessibility.withLock { $0[pid] = nil }
        }
        let screen = screen()
        let surfaces = Dictionary(grouping: environment.surfaces(), by: \.1)
        let requests = requests(
            for: screen, surfaceWindows: Set(surfaces.keys), rules: rules, focusedWindow: focusedWindow,
            deadline: MenuAXDeadline(start: start, timeout: limits.total)
        ).filter { first?.secondScan.contains($0.pid) != false }
        let responses = await scan(requests)
        let perApp = perApp(requests, responses)
        let recentlySent = manualAccessibility.withLock { sent in
            sent.filter { $0.value > start - limits.secondScanDelay }
        }

        let elements = Dictionary(
            responses.flatMap(\.windows).map { ($0.id, $0.elements) }, uniquingKeysWith: +
        ).merging(first?.elements ?? [:]) { new, _ in new }
        let targets = Self.ordered(screen.windows, focusedWindow: focusedWindow).flatMap { window in
            let own = (surfaces[window.id] ?? []).flatMap { surface, id in
                HintSurfaceTargets.targets(in: surface, windowID: id) { screen.visiblePart(of: $0, in: window) }
            }
            return Self.inReadingOrder(own + Self.targets(of: elements[window.id] ?? [], in: window, screen: screen))
        }
        return Collected(
            targets: targets,
            elements: elements,
            secondScan: first != nil ? [] : Set(
                perApp.filter { $0.needsRetry || recentlySent[$0.pid] != nil }.map(\.pid)
            ),
            stats: Stats(
                apps: requests.count,
                visited: responses.reduce(0) { $0 + $1.visited },
                targets: targets.count,
                limitsReached: requests.count - responses.count(where: { !$0.reachedLimit }),
                milliseconds: (ProcessInfo.processInfo.systemUptime - start) * 1000,
                perApp: perApp
            )
        )
    }

    private func perApp(
        _ requests: [HintAppScanner.Request], _ responses: [HintAppScanner.Response]
    ) -> [AppStats] {
        let answered = Set(responses.map(\.pid))
        return responses.map {
            AppStats(
                pid: $0.pid, windows: $0.windows.count, visited: $0.visited, needsRetry: $0.needsRetry,
                reachedLimit: $0.reachedLimit, milliseconds: $0.milliseconds
            )
        } + requests.filter { !answered.contains($0.pid) }.map {
            AppStats(
                pid: $0.pid, windows: 0, visited: 0, needsRetry: true, reachedLimit: true,
                milliseconds: waitLimit * 1000
            )
        }
    }

    func refresh(_ target: HintTarget) async -> HintTarget? {
        switch target.source {
        case let .accessibility(element, pid):
            guard let frame = await reread(element, pid: pid) else { return nil }
            let screen = screen()
            guard let window = screen.windows.first(where: { $0.id == target.windowID }),
                  let visibleFrame = screen.visiblePart(of: frame, in: window)
            else { return nil }
            return HintTarget(
                visibleFrame: visibleFrame, title: target.title, clicks: target.clicks,
                windowID: target.windowID, source: target.source
            )
        case let .surface(surface, _):
            let screen = screen()
            guard environment.surfaces().contains(where: { $0.0 === surface && $0.1 == target.windowID }),
                  let window = screen.windows.first(where: { $0.id == target.windowID })
            else { return nil }
            return HintSurfaceTargets.current(target) { screen.visiblePart(of: $0, in: window) }
        }
    }

    private func screen() -> Screen {
        let windows = environment.windows()
        let own = Set(windows.filter { $0.pid == getpid() }.map(\.id))
        let blocks = environment.ownWindowBlocks
        return Screen(windows: windows, displays: environment.displays()) {
            own.contains($0) ? blocks($0, $1) : nil
        }
    }

    private func requests(
        for screen: Screen, surfaceWindows: Set<CGWindowID>, rules: [HintAppRule],
        focusedWindow: CGWindowID?, deadline: MenuAXDeadline
    ) -> [HintAppScanner.Request] {
        let scanned = screen.windows.filter { !surfaceWindows.contains($0.id) && isScanned($0, screen.displays) }
        let windows = scanned.filter { $0.id == focusedWindow } + scanned.filter { $0.id != focusedWindow }
        var pids: [pid_t] = []
        for window in windows where !pids.contains(window.pid) {
            pids.append(window.pid)
        }
        return pids.map { pid in
            HintAppScanner.Request(
                pid: pid,
                windows: windows.filter { $0.pid == pid },
                displays: screen.displays,
                roles: HintRoles.roles(for: environment.bundleId(pid), rules: rules),
                setsManualAccessibility: pid != getpid(),
                deadline: deadline
            )
        }
    }

    private func isScanned(_ window: HintWindow, _ displays: [CGRect]) -> Bool {
        guard window.alpha > 0,
              HintVisibility.visiblePart(of: window.frame, window: window.frame, displays: displays) != nil
        else { return false }
        let isStatusItem = window.layer == HintWindow.menuBarMenuLayer
            && displays.contains { $0.minY == window.frame.minY && $0.intersects(window.frame) }
        return HintWindow.scannedLayers.contains(window.layer) && !isStatusItem
            || environment.bundleId(window.pid) == Self.notificationCenter
    }

    private func scan(_ requests: [HintAppScanner.Request]) async -> [HintAppScanner.Response] {
        let scan = environment.scan
        let scanOther: @Sendable (HintAppScanner.Request) -> HintAppScanner.Response = { [self] request in
            var request = request
            // Read here and not before the start, because the job of an earlier scan can still run then.
            request.setsManualAccessibility = manualAccessibility.withLock { $0[request.pid] == nil }
            let response = scan(request)
            if response.didSendManualAccessibility {
                manualAccessibility.withLock { $0[request.pid] = ProcessInfo.processInfo.systemUptime }
            }
            return response
        }
        let others = pool.start(
            requests.filter { $0.pid != getpid() }.map { request in (request.pid, { scanOther(request) }) },
            expire: expiry(after: waitLimit)
        )
        // macOS runs an AX call to the own process on the calling thread, and AppKit needs the main thread.
        let own = requests.filter { $0.pid == getpid() }.map { request in
            var request = request
            request.deadline = ownDeadline(until: request.deadline)
            return scan(request)
        }
        return await pool.results(of: others) + own
    }

    private func reread(_ element: AXUIElement, pid: pid_t) async -> CGRect? {
        let reread = environment.reread
        let deadline = MenuAXDeadline(start: ProcessInfo.processInfo.systemUptime, timeout: limits.reread)
        if pid == getpid() { return reread(element, ownDeadline(until: deadline)) }
        nonisolated(unsafe) let element = element // AXUIElement is a thread-safe CF type
        let work: @Sendable () -> CGRect? = { reread(element, deadline) }
        let batch = rereadPool.start([(pid, work)], expire: expiry(after: limits.reread))
        return await rereadPool.results(of: batch).first ?? nil
    }

    private func ownDeadline(until total: MenuAXDeadline) -> MenuAXDeadline {
        let start = ProcessInfo.processInfo.systemUptime
        return MenuAXDeadline(start: start, timeout: min(limits.own, total.expiresAt - start))
    }

    // The last message of a scan can end after the total limit, and the scan then returns what it has.
    private var waitLimit: TimeInterval {
        limits.total + limits.message
    }

    private func expiry(after limit: TimeInterval) -> @Sendable () async -> Void {
        let expire = environment.expire
        return { await expire(limit) }
    }

    private static func ordered(_ windows: [HintWindow], focusedWindow: CGWindowID?) -> [HintWindow] {
        let shown = windows.filter { $0.alpha > 0 }
        let others = shown.filter { $0.id != focusedWindow }
        return shown.filter { $0.id == focusedWindow }
            + others.filter { $0.pid == getpid() }
            + others.filter { $0.pid != getpid() }
    }

    private static func targets(of elements: [HintElement], in window: HintWindow, screen: Screen) -> [HintTarget] {
        let visible = elements.compactMap { element -> HintElement? in
            screen.visiblePart(of: element.visibleFrame, in: window).map {
                HintElement(
                    element: element.element, frame: element.frame, visibleFrame: $0,
                    title: element.title, depth: element.depth
                )
            }
        }
        return HintVisibility.withoutDuplicates(visible).map {
            HintTarget(
                visibleFrame: $0.visibleFrame, title: $0.title, clicks: [.left, .right],
                windowID: window.id, source: .accessibility($0.element, pid: window.pid)
            )
        }
    }

    private static func inReadingOrder(_ targets: [HintTarget]) -> [HintTarget] {
        targets.sorted {
            let rows = (($0.visibleFrame.minY / 4).rounded(), ($1.visibleFrame.minY / 4).rounded())
            return rows.0 == rows.1 ? $0.visibleFrame.minX < $1.visibleFrame.minX : rows.0 < rows.1
        }
    }
}
