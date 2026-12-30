// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Synchronization

@MainActor
final class HintController {
    typealias Collected = HintTargetCollector.Collected

    // The mouse tap reads it on its own thread for each event.
    private nonisolated static let isActive = Atomic<Bool>(false)

    private weak var controller: WMController?
    private let collector = HintTargetCollector()
    private(set) var session: HintSession?
    private(set) var targets: [HintTarget] = []
    private(set) var scan: Task<Void, Never>?
    private(set) var clicking: Task<Void, Never>?
    private var generation = 0
    private var startSequence: UInt64 = 0
    var isCapturing = false

    lazy var overlay: HintOverlay = {
        let overlay = HintOverlay()
        overlay.theme = { [weak controller] in controller?.workspaceBarManager.appTheme() ?? .native }
        return overlay
    }()

    lazy var beginCapture: () -> Bool = { [weak controller] in
        guard let controller else { return false }
        return controller.hotkeys.beginHintCapture(
            decoder: .current(characters: controller.settings.hints.hintCharacters)
        )
    }

    lazy var endCapture: () -> Void = { [weak controller] in controller?.hotkeys.endHintCapture() }

    lazy var collect: ([HintAppRule], CGWindowID?, Collected?) async -> Collected = { [collector] in
        await collector.collect(rules: $0, focusedWindow: $1, after: $2)
    }

    var secondScanWait: () async -> Void = {
        try? await Task.sleep(for: .seconds(HintScanLimits().secondScanDelay))
    }

    lazy var show: ([HintOverlay.Label], String?, HintClick, CGFloat) -> Void = { [weak self] in
        guard let self, let monitors = controller?.workspaceManager.monitors else { return }
        overlay.show($0, search: $1, click: $2, fontSize: $3, monitors: monitors)
    }

    lazy var notice: (String) -> Void = { [weak self] text in
        guard let self, let monitors = controller?.workspaceManager.monitors else { return }
        let pointer = overlay.pointer()
        guard let monitor = monitors.first(where: { $0.frame.contains(pointer) }) ?? monitors.first else { return }
        overlay.notice(text, monitor: monitor)
    }

    lazy var hide: () -> Void = { [weak self] in self?.overlay.hide() }
    lazy var refresh: (HintTarget) async -> HintTarget? = { [collector] in await collector.refresh($0) }

    lazy var click: (HintTarget, HintClick) async -> SyntheticPointer.Delivery? = {
        let clicker = HintClicker(pointer: .live { [weak controller] in
            controller?.mouseWarpHandler.noteProgrammaticCursorMove(to: $0)
        })
        return { await clicker.click($0, $1) }
    }()

    var record: (String) -> Void = { line in Log.diagnostics.notice(line) }

    init(controller: WMController) {
        self.controller = controller
    }

    nonisolated static func isEnded(by type: CGEventType, _ event: CGEvent) -> Bool {
        guard isActive.load(ordering: .relaxed) else { return false }
        switch type {
        case .leftMouseDown,
             .otherMouseDown,
             .rightMouseDown:
            return true
        case .scrollWheel:
            // The inertia of an older scroll and fingers that rest on the trackpad also send events.
            return event.getIntegerValueField(.scrollWheelEventMomentumPhase) == 0
                && (event.getIntegerValueField(.scrollWheelEventPointDeltaAxis1) != 0
                    || event.getIntegerValueField(.scrollWheelEventPointDeltaAxis2) != 0)
        default:
            return false
        }
    }

    func start(click: HintClick) {
        stop()
        hide()
        guard let controller, beginCapture() else {
            notice("Hints cannot use the keyboard")
            return
        }
        startSequence = controller.eventIntake.lastSeq
        let settings = controller.settings.hints
        session = HintSession(characters: settings.hintCharacters, click: click)
        Self.isActive.store(true, ordering: .relaxed)
        let rules = settings.apps
        let focused = controller.workspaceManager.nativeManagedFocusToken
            .flatMap { CGWindowID(exactly: $0.windowId) }
        scan = Task { [weak self, collect, secondScanWait, generation] in
            guard !Task.isCancelled else { return }
            let first = await collect(rules, focused, nil)
            guard self?.accept(first, generation) == true else { return }
            if !first.secondScan.isEmpty {
                await secondScanWait()
                guard !Task.isCancelled, self?.session?.acceptsNewItems == true else { return }
                let second = await collect(rules, focused, first)
                guard self?.accept(second, generation) == true else { return }
            }
            // After Tab, the user sees which click is active and can press Tab again.
            guard let self, let session,
                  targets.isEmpty || session.click == click && session.shown.isEmpty
            else { return }
            stop()
            notice("No click targets")
        }
    }

    func handle(_ key: HintSession.Key?) {
        guard let key, let outcome = session?.handle(key), let click = session?.click else { return }
        switch outcome {
        case .unchanged:
            break
        case .updated:
            // Not in the callback of the key tap, because macOS disables a slow tap.
            Task { [weak self, generation] in
                guard let self, self.generation == generation else { return }
                draw()
            }
        case .ended:
            end()
        case let .chosen(index):
            let target = targets[index]
            stop()
            clicking = Task { [weak self, generation] in
                await self?.press(target, click, generation)
            }
        }
    }

    // An older event can still be in the queue, because the shortcut does not wait for the queue.
    func end(at sequence: UInt64) {
        guard sequence > startSequence else { return }
        end()
    }

    // After a choice it only cancels the click, so the effects of a posted click do not hide a notice.
    func end() {
        clicking?.cancel()
        guard session != nil else { return }
        stop()
        Task { [weak self, generation] in
            guard let self, self.generation == generation else { return }
            hide()
        }
    }

    func captureDidEnd() {
        isCapturing = false
        end()
    }

    private func stop() {
        generation += 1
        scan?.cancel()
        clicking?.cancel()
        targets = []
        Self.isActive.store(false, ordering: .relaxed)
        guard session != nil else { return }
        session = nil
        endCapture()
    }

    private func accept(_ collected: Collected, _ generation: Int) -> Bool {
        guard self.generation == generation else { return false }
        trace(collected)
        guard session?.acceptsNewItems == true else { return false }
        targets = collected.targets
        session?.setItems(targets.map { HintSession.Item(title: $0.title, clicks: $0.clicks) })
        let dropped = targets.count - (session?.items.count ?? 0)
        if dropped > 0 { record("hints.labels dropped=\(dropped)") }
        if !targets.isEmpty { draw() }
        return true
    }

    private func draw() {
        guard let session, let controller else { return }
        let labels = session.shown.map {
            HintOverlay.Label(text: $0.label, typed: $0.typed, target: targets[$0.index].visibleFrame)
        }
        show(labels, session.searchText, session.click, controller.settings.hints.fontSize)
    }

    private func press(_ target: HintTarget, _ click: HintClick, _ generation: Int) async {
        guard self.generation == generation else { return }
        hide()
        guard !Task.isCancelled else { return }
        let current = await refresh(target)
        guard self.generation == generation, !Task.isCancelled else { return }
        guard let current, current.clicks.contains(click) else {
            notice("The target is gone")
            return
        }
        let delivery = await self.click(current, click)
        guard self.generation == generation else { return }
        switch delivery {
        case nil: if !Task.isCancelled { notice("The target is gone") }
        case .aborted: if !Task.isCancelled { notice("The pointer moved, no click") }
        case .unconfirmed: record("hints.click unconfirmed")
        case .confirmed: break
        }
    }

    private func trace(_ collected: Collected) {
        let stats = collected.stats
        record(
            "hints.scan apps=\(stats.apps) visited=\(stats.visited) targets=\(stats.targets) "
                + "limits=\(stats.limitsReached) second=\(collected.secondScan.isEmpty ? 0 : 1) "
                + "ms=\(Int(stats.milliseconds.rounded()))"
        )
        for app in stats.perApp {
            record(
                "hints.app pid=\(app.pid) windows=\(app.windows) visited=\(app.visited) "
                    + "retry=\(app.needsRetry ? 1 : 0) limit=\(app.reachedLimit ? 1 : 0) "
                    + "ms=\(Int(app.milliseconds.rounded()))"
            )
        }
    }
}
