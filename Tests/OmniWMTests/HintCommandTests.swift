// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
@testable import OmniWM
import OmniWMIPC
import XCTest

@MainActor
final class HintCommandTests: XCTestCase {
    private struct Action {
        let id: String
        let title: String
        let command: HotkeyCommand
        let request: IPCCommandRequest
        let word: String
    }

    private let actions = [
        Action(
            id: "showHints", title: "Show Hints", command: .showHints(.left),
            request: .init(.showHints), word: "show-hints"
        ),
        Action(
            id: "showRightClickHints", title: "Show Right-Click Hints", command: .showHints(.right),
            request: .init(.showRightClickHints), word: "show-right-click-hints"
        )
    ]

    func testBothActionsReachTheCatalogTheCLIAndLuauWithoutADefaultShortcut() async throws {
        for action in actions {
            let spec = try XCTUnwrap(ActionCatalog.allSpecs().first { $0.id == action.id })
            XCTAssertEqual(spec.command, action.command)
            XCTAssertEqual(spec.title, action.title)
            XCTAssertEqual(spec.defaultBinding, .unassigned)
            XCTAssertEqual(HotkeyBindingRegistry.defaultBinding(for: action.id)?.binding, .unassigned)
            XCTAssertEqual(IPCCommandRequest(commandWords: [action.word]), action.request)
            XCTAssertEqual(HotkeyCommand(direct: action.request.command), action.command)
            XCTAssertEqual(spec.ipcCommandName, action.request.name)
            let evaluation = try await ConfigScriptLoader().evaluate(
                Data("omniwm.keymap.set('Hyper+H', omniwm.cmd.\(action.id)())".utf8),
                hyperMask: HyperKeyModifiers.default.carbonMask
            )
            XCTAssertEqual(evaluation.bindings.map(\.command), [action.command])
        }
    }

    func testAnAssignedShortcutSurvivesASettingsRoundTrip() {
        let root = temporaryRoot()
        let chord = KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: HyperKeyModifiers.default.carbonMask)
        let settings = makeSettings(root)
        for action in actions {
            settings.updateTrigger(for: action.id, newTrigger: .chord(chord))
            let restored = makeSettings(root).hotkeyBindings.first { $0.id == action.id }
            XCTAssertEqual(restored?.command, action.command)
            XCTAssertEqual(restored?.binding, .chord(chord))
            settings.updateTrigger(for: action.id, newTrigger: .unassigned)
        }
    }

    func testEachCommandStartsHintsWithItsClick() async {
        let controller = makeController()
        var scans = 0
        var lines: [String] = []
        controller.hintController.collect = { _, _, _ in
            scans += 1
            return Self.collected(second: false)
        }
        controller.hintController.record = { lines.append($0) }

        for (command, click) in [(HotkeyCommand.showHints(.left), HintClick.left), (.showHints(.right), .right)] {
            XCTAssertEqual(controller.commandHandler.performCommand(command), .executed)
            XCTAssertEqual(controller.hintController.session?.click, click)
            await controller.hintController.scan?.value
        }

        XCTAssertEqual(scans, 2)
        XCTAssertEqual(
            lines, Array(repeating: Self.lines(second: 0), count: 2).flatMap(\.self)
        )
    }

    func testASecondStartReplacesARunningScan() async {
        let controller = makeController()
        let entered = expectation(description: "first collect")
        let (release, continuation) = AsyncStream<Void>.makeStream()
        var lines: [String] = []
        controller.hintController.record = { lines.append($0) }
        controller.hintController.collect = { _, _, _ in
            entered.fulfill()
            for await _ in release {}
            return Self.collected(second: false)
        }
        controller.hintController.start(click: .left)
        let first = controller.hintController.scan
        await fulfillment(of: [entered], timeout: failureBound)
        controller.hintController.collect = { _, _, previous in Self.collected(second: previous == nil) }

        controller.hintController.start(click: .right)
        await controller.hintController.scan?.value
        continuation.finish()
        await first?.value

        XCTAssertEqual(lines, Self.lines(second: 1) + Self.lines(second: 0))
    }

    func testAScanThatIsCancelledBeforeItStartsDoesNotCollect() async {
        let controller = makeController()
        var scans = 0
        controller.hintController.record = { _ in }
        controller.hintController.collect = { _, _, _ in
            scans += 1
            return Self.collected(second: false)
        }

        controller.hintController.start(click: .left)
        let first = controller.hintController.scan
        controller.hintController.start(click: .right)
        await first?.value
        await controller.hintController.scan?.value

        XCTAssertEqual(scans, 1)
    }

    func testTheScanGetsTheFocusedWindow() async throws {
        let controller = InputControllerTestSupport.controller(for: self)
        controller.layoutRefreshController.suspendForLockScreen()
        withoutEffects(controller)
        let workspace = try XCTUnwrap(controller.activeWorkspace()?.id)
        let pid: pid_t = 901_201
        let token = controller.workspaceManager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: 201),
            pid: pid, windowId: 201, to: workspace
        )
        XCTAssertTrue(controller.workspaceManager.setManagedFocus(token, in: workspace))
        var focused: [CGWindowID?] = []
        controller.hintController.record = { _ in }
        controller.hintController.collect = { _, window, _ in
            focused.append(window)
            return Self.collected(second: false)
        }

        controller.hintController.start(click: .left)
        await controller.hintController.scan?.value

        XCTAssertEqual(focused, [201])
    }

    private static func collected(second: Bool) -> HintTargetCollector.Collected {
        .init(
            targets: [], secondScan: second ? [72] : [],
            stats: .init(
                apps: 2, visited: 30, targets: 4, limitsReached: 1, milliseconds: 12.4,
                perApp: [
                    .init(pid: 71, windows: 2, visited: 30, needsRetry: false, reachedLimit: true, milliseconds: 11.6),
                    .init(pid: 72, windows: 0, visited: 0, needsRetry: true, reachedLimit: false, milliseconds: 3.2)
                ]
            )
        )
    }

    private static func lines(second: Int) -> [String] {
        [
            "hints.scan apps=2 visited=30 targets=4 limits=1 second=\(second) ms=12",
            "hints.app pid=71 windows=2 visited=30 retry=0 limit=1 ms=12",
            "hints.app pid=72 windows=0 visited=0 retry=1 limit=0 ms=3"
        ]
    }

    private func temporaryRoot() -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OmniWMHintCommandTests-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: root)
        }
        return root
    }

    private func makeSettings(_ root: URL) -> SettingsStore {
        SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            )
        )
    }

    // Neither the real keyboard nor a panel on the screen.
    private func withoutEffects(_ controller: WMController) {
        let hints = controller.hintController
        hints.beginCapture = { true }
        hints.show = { _, _, _, _ in }
        hints.notice = { _ in }
        hints.secondScanWait = {}
    }

    private func makeController() -> WMController {
        let controller = WMController(
            settings: makeSettings(temporaryRoot()),
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in }
            )
        )
        withoutEffects(controller)
        return controller
    }
}
