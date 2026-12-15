// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import CoreGraphics
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class NiriCommandNavigationTests: XCTestCase {
    private final class FocusRecorder {
        var tokens: [WindowToken] = []
    }

    private struct Fixture {
        let controller: WMController
        let monitor: Monitor
        let workspace: WorkspaceDescriptor.ID
        let nextWorkspace: WorkspaceDescriptor.ID
        let nodes: [NiriWindow]
        let recorder: FocusRecorder
    }

    func testIndexedWindowCommandUsesRememberedColumnBeforeViewportSelectionIsInitialized() throws {
        for row in [(source: 0, target: 1), (source: 2, target: 2)] {
            let fixture = try makeFixture(commitInitialViewport: false)
            let manager = fixture.controller.workspaceManager
            XCTAssertTrue(manager.setManagedFocus(
                fixture.nodes[row.source].token,
                in: fixture.workspace,
                onMonitor: fixture.monitor.id
            ))
            XCTAssertEqual(manager.lastFocusedToken(in: fixture.workspace), fixture.nodes[row.source].token)
            XCTAssertNil(manager.niriViewportState(for: fixture.workspace).selectedNodeId)
            fixture.controller.layoutRefreshController.resetState()

            try LayoutRefreshTestSupport
                .withBlocked(fixture.controller, in: fixture.workspace, reason: .layoutCommand) {
                    XCTAssertEqual(
                        fixture.controller.commandHandler.performCommand(.focusNavigation(.windowInColumn(1))),
                        .executed
                    )

                    let target = fixture.nodes[row.target]
                    XCTAssertEqual(fixture.recorder.tokens, [target.token])
                    XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.token, target.token)
                    XCTAssertEqual(manager.niriViewportState(for: fixture.workspace).selectedNodeId, target.id)
                    XCTAssertEqual(manager.lastFocusedToken(in: fixture.workspace), target.token)
                    XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.workspace)
                    let refresh = try XCTUnwrap(fixture.controller.layoutRefreshController.layoutState.pendingRefresh)
                    XCTAssertEqual(refresh.reason, .layoutCommand)
                    XCTAssertEqual(refresh.affectedWorkspaceIds, [fixture.workspace])
                }
        }
    }

    func testWindowOrWorkspaceCommandUsesLocalTargetThenAdjacentWorkspaceWithoutWrapping() throws {
        let rows = [
            (source: 1, down: true, target: Optional(0), switchesWorkspace: false),
            (source: 0, down: true, target: Optional(3), switchesWorkspace: true),
            (source: 1, down: false, target: Optional<Int>.none, switchesWorkspace: false)
        ]
        for row in rows {
            let fixture = try makeFixture()
            select(row.source, in: fixture)
            fixture.controller.layoutRefreshController.resetState()
            let manager = fixture.controller.workspaceManager
            let selected = manager.niriViewportState(for: fixture.workspace).selectedNodeId

            try LayoutRefreshTestSupport
                .withBlocked(fixture.controller, in: fixture.workspace, reason: .layoutCommand) {
                    XCTAssertEqual(fixture.controller.commandHandler.performCommand(
                        .focusNavigation(row.down ? .windowOrWorkspaceDown : .windowOrWorkspaceUp)
                    ), .executed)

                    guard let targetIndex = row.target else {
                        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.workspace)
                        XCTAssertEqual(manager.niriViewportState(for: fixture.workspace).selectedNodeId, selected)
                        XCTAssertTrue(fixture.recorder.tokens.isEmpty)
                        XCTAssertNil(fixture.controller.intentLedger.activeManagedRequest)
                        XCTAssertNil(fixture.controller.layoutRefreshController.layoutState.pendingRefresh)
                        return
                    }
                    let target = fixture.nodes[targetIndex]
                    let refresh = try XCTUnwrap(fixture.controller.layoutRefreshController.layoutState.pendingRefresh)
                    if row.switchesWorkspace {
                        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.nextWorkspace)
                        XCTAssertEqual(refresh.reason, .workspaceTransition)
                        XCTAssertTrue(fixture.recorder.tokens.isEmpty)
                        XCTAssertEqual(manager.niriViewportState(for: fixture.workspace).selectedNodeId, selected)
                        XCTAssertFalse(refresh.postLayoutActions.isEmpty)
                        for action in refresh.postLayoutActions {
                            XCTAssertTrue(action.isCurrent(using: manager))
                            action.runIfCurrent(using: manager)
                        }
                    } else {
                        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.workspace)
                        XCTAssertEqual(refresh.reason, .layoutCommand)
                        XCTAssertEqual(refresh.affectedWorkspaceIds, [fixture.workspace])
                        XCTAssertEqual(manager.niriViewportState(for: fixture.workspace).selectedNodeId, target.id)
                    }
                    XCTAssertEqual(fixture.recorder.tokens, [target.token])
                    XCTAssertEqual(fixture.controller.intentLedger.activeManagedRequest?.token, target.token)
                }
        }
    }

    func testHorizontalWindowOrWorkspaceCommandSkipsEmptyWorkspacesAndLandsOnEdgeColumn() throws {
        let rows = [
            (source: 0, right: true, target: Optional(2), switchesWorkspace: false),
            (source: 2, right: true, target: Optional(3), switchesWorkspace: true),
            (source: 3, right: false, target: Optional(2), switchesWorkspace: true),
            (source: 0, right: false, target: Optional<Int>.none, switchesWorkspace: false)
        ]
        for row in rows {
            let fixture = try makeFixture(emptyWorkspaceBeforeNext: true)
            let sourceWorkspace = row.source == 3 ? fixture.nextWorkspace : fixture.workspace
            let targetWorkspace = row.switchesWorkspace
                ? (sourceWorkspace == fixture.workspace ? fixture.nextWorkspace : fixture.workspace)
                : sourceWorkspace
            select(row.source, in: fixture, workspace: sourceWorkspace)
            fixture.controller.layoutRefreshController.resetState()
            let manager = fixture.controller.workspaceManager

            try LayoutRefreshTestSupport
                .withBlocked(fixture.controller, in: sourceWorkspace, reason: .layoutCommand) {
                    XCTAssertEqual(fixture.controller.commandHandler.performCommand(
                        .focusNavigation(row.right ? .windowOrWorkspaceRight : .windowOrWorkspaceLeft)
                    ), .executed)

                    guard let targetIndex = row.target else {
                        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, sourceWorkspace)
                        XCTAssertTrue(fixture.recorder.tokens.isEmpty)
                        return
                    }
                    let target = fixture.nodes[targetIndex]
                    XCTAssertEqual(fixture.controller.activeWorkspace()?.id, targetWorkspace)
                    if row.switchesWorkspace {
                        let refresh = try XCTUnwrap(
                            fixture.controller.layoutRefreshController.layoutState.pendingRefresh
                        )
                        for action in refresh.postLayoutActions {
                            action.runIfCurrent(using: manager)
                        }
                    }
                    XCTAssertEqual(fixture.recorder.tokens, [target.token])
                    XCTAssertEqual(manager.niriViewportState(for: targetWorkspace).selectedNodeId, target.id)
                }
        }
    }

    func testHorizontalWindowOrWorkspaceCommandSkipsMinimizedEdgeWindow() throws {
        let fixture = try makeFixture(emptyWorkspaceBeforeNext: true)
        let manager = fixture.controller.workspaceManager
        XCTAssertTrue(manager.setWindowMinimized(true, token: fixture.nodes[2].token))
        let target = try XCTUnwrap(fixture.controller.niriEngine?.column(of: fixture.nodes[0])?.activeWindow)
        select(3, in: fixture, workspace: fixture.nextWorkspace)
        fixture.controller.layoutRefreshController.resetState()

        try LayoutRefreshTestSupport
            .withBlocked(fixture.controller, in: fixture.nextWorkspace, reason: .layoutCommand) {
                XCTAssertEqual(
                    fixture.controller.commandHandler.performCommand(.focusNavigation(.windowOrWorkspaceLeft)),
                    .executed
                )
                XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.workspace)
                let refresh = try XCTUnwrap(fixture.controller.layoutRefreshController.layoutState.pendingRefresh)
                for action in refresh.postLayoutActions {
                    action.runIfCurrent(using: manager)
                }
                XCTAssertEqual(fixture.recorder.tokens, [target.token])
                XCTAssertEqual(manager.niriViewportState(for: fixture.workspace).selectedNodeId, target.id)
            }
    }

    private func select(_ index: Int, in fixture: Fixture, workspace: WorkspaceDescriptor.ID? = nil) {
        let workspace = workspace ?? fixture.workspace
        let target = fixture.nodes[index]
        let manager = fixture.controller.workspaceManager
        if workspace != fixture.workspace {
            _ = manager.focusWorkspace(id: workspace)
        }
        XCTAssertTrue(manager.setManagedFocus(target.token, in: workspace, onMonitor: fixture.monitor.id))
        _ = manager.commitWorkspaceSelection(
            nodeId: target.id,
            focusedToken: target.token,
            in: workspace,
            onMonitor: fixture.monitor.id
        )
        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, workspace)
        fixture.recorder.tokens.removeAll()
    }

    private func makeFixture(
        commitInitialViewport: Bool = true,
        emptyWorkspaceBeforeNext: Bool = false
    ) throws -> Fixture {
        let recorder = FocusRecorder()
        let controller = WindowAdmissionTestSupport.controller(
            prefix: "NiriCommandNavigationTests",
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { pid, windowId, _ in
                    recorder.tokens.append(WindowToken(pid: pid, windowId: Int(windowId)))
                },
                afterSubmittedFocus: { _ in },
                raiseWindow: { _ in }
            )
        )
        let directory = controller.settings.settingsFileURL.deletingLastPathComponent().deletingLastPathComponent()
        addTeardownBlock { @MainActor in
            controller.deadlineWheel.stop()
            controller.intentLedger.reset()
            controller.axEventHandler.cleanup()
            controller.layoutRefreshController.resetState()
            controller.hotkeys.stop()
            controller.mouseEventHandler.cleanup()
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
            }
        }
        controller.setAnimationsEnabled(false)
        controller.settings.niri.infiniteLoop = false
        controller.settings.workspaceBar.hideEmptyWorkspaces = false
        let monitor = Monitor(
            id: .init(displayId: 991_401),
            displayId: 991_401,
            frame: CGRect(x: 0, y: 0, width: 1_600, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1_600, height: 900),
            hasNotch: false,
            name: "Command Navigation"
        )
        let manager = controller.workspaceManager
        manager.applyMonitorConfigurationChange([monitor])
        let workspace = try XCTUnwrap(manager.workspaceId(for: "1", createIfMissing: true))
        if emptyWorkspaceBeforeNext {
            let emptyWorkspace = try XCTUnwrap(manager.workspaceId(for: "2", createIfMissing: true))
            manager.assignWorkspaceToMonitor(emptyWorkspace, monitorId: monitor.id)
        }
        let nextWorkspace = try XCTUnwrap(
            manager.workspaceId(for: emptyWorkspaceBeforeNext ? "3" : "2", createIfMissing: true)
        )
        manager.assignWorkspaceToMonitor(workspace, monitorId: monitor.id)
        manager.assignWorkspaceToMonitor(nextWorkspace, monitorId: monitor.id)
        _ = manager.focusWorkspace(id: workspace)
        controller.niriLayoutHandler.enableNiriLayout()
        controller.layoutRefreshController.resetState()
        let engine = try XCTUnwrap(controller.niriEngine)
        var nodes: [NiriWindow] = []
        for index in 0 ..< 4 {
            let token = WindowToken(pid: 991_410 + pid_t(index), windowId: 991_420 + index)
            let destination = index == 3 ? nextWorkspace : workspace
            _ = WindowAdmissionTestSupport.track(token, in: destination, controller: controller)
            nodes.append(engine.addWindow(token: token, to: destination, afterSelection: nodes.last?.id))
        }
        var state = ViewportState(selectedNodeId: nodes[0].id)
        let firstColumn = try XCTUnwrap(engine.column(of: nodes[0]))
        manager.withEngineMutationScope(in: workspace) {
            XCTAssertTrue(engine.consumeWindow(
                nodes[1],
                into: firstColumn,
                enteringFrom: .down,
                context: .init(
                    workspaceId: workspace,
                    motion: .disabled,
                    workingFrame: monitor.visibleFrame,
                    gaps: controller.innerGap(for: monitor),
                    orientation: .horizontal
                ),
                state: &state
            ))
        }
        XCTAssertEqual(engine.columns(in: workspace).count, 2)
        XCTAssertEqual(engine.column(of: nodes[0])?.windowNodes.map(\.token), [nodes[0].token, nodes[1].token])
        if commitInitialViewport {
            manager.updateNiriViewportState(state, for: workspace)
        }
        _ = manager.commitWorkspaceSelection(
            nodeId: nodes[3].id,
            focusedToken: nodes[3].token,
            in: nextWorkspace,
            onMonitor: monitor.id
        )
        _ = manager.focusWorkspace(id: workspace)
        controller.layoutRefreshController.resetState()
        return Fixture(
            controller: controller,
            monitor: monitor,
            workspace: workspace,
            nextWorkspace: nextWorkspace,
            nodes: nodes,
            recorder: recorder
        )
    }
}

@MainActor
extension NiriCommandNavigationTests {
    func testHorizontalWindowOrWorkspaceCommandWalksThroughDwindleWorkspace() throws {
        let fixture = try makeFixture(emptyWorkspaceBeforeNext: true)
        let controller = fixture.controller
        let (leftDwindle, rightDwindle) = try makeNextWorkspaceDwindle(fixture)
        let engine = try XCTUnwrap(controller.dwindleEngine)
        select(2, in: fixture)

        try press(.windowOrWorkspaceRight, in: fixture)
        XCTAssertEqual(controller.activeWorkspace()?.id, fixture.nextWorkspace)
        XCTAssertEqual(fixture.recorder.tokens, [leftDwindle])
        XCTAssertEqual(engine.selectedNode(in: fixture.nextWorkspace)?.tile?.activeToken, leftDwindle)

        try press(.windowOrWorkspaceRight, in: fixture)
        XCTAssertEqual(controller.activeWorkspace()?.id, fixture.nextWorkspace)
        XCTAssertEqual(fixture.recorder.tokens, [rightDwindle])

        try press(.windowOrWorkspaceLeft, in: fixture)
        XCTAssertEqual(fixture.recorder.tokens, [leftDwindle])

        try press(.windowOrWorkspaceLeft, in: fixture)
        XCTAssertEqual(controller.activeWorkspace()?.id, fixture.workspace)
        XCTAssertEqual(fixture.recorder.tokens, [fixture.nodes[2].token])
    }

    func testHorizontalWindowOrWorkspaceCommandVisitsFloatingWindowsAfterTiledOnes() throws {
        let fixture = try makeFixture(emptyWorkspaceBeforeNext: true)
        let controller = fixture.controller
        let first = addFloating(WindowToken(pid: 991_416, windowId: 991_426), to: fixture.workspace, in: fixture)
        let second = addFloating(WindowToken(pid: 991_417, windowId: 991_427), to: fixture.workspace, in: fixture)
        select(2, in: fixture)

        let steps: [(FocusNavigationAction, WorkspaceDescriptor.ID, WindowToken)] = [
            (.windowOrWorkspaceRight, fixture.workspace, first),
            (.windowOrWorkspaceRight, fixture.workspace, second),
            (.windowOrWorkspaceRight, fixture.nextWorkspace, fixture.nodes[3].token),
            (.windowOrWorkspaceLeft, fixture.workspace, second),
            (.windowOrWorkspaceLeft, fixture.workspace, first),
            (.windowOrWorkspaceLeft, fixture.workspace, fixture.nodes[2].token)
        ]
        for (index, (action, workspace, target)) in steps.enumerated() {
            try press(action, in: fixture)
            XCTAssertEqual(controller.activeWorkspace()?.id, workspace, "step \(index)")
            XCTAssertEqual(fixture.recorder.tokens, [target], "step \(index)")
        }
    }

    func testHorizontalWindowOrWorkspaceCommandLeavesDwindleLayoutForFloatingWindow() throws {
        let fixture = try makeFixture(emptyWorkspaceBeforeNext: true)
        let (_, rightDwindle) = try makeNextWorkspaceDwindle(fixture)
        let floating = addFloating(WindowToken(pid: 991_418, windowId: 991_428), to: fixture.nextWorkspace, in: fixture)
        select(2, in: fixture)

        try press(.windowOrWorkspaceRight, in: fixture)
        try press(.windowOrWorkspaceRight, in: fixture)
        XCTAssertEqual(fixture.recorder.tokens, [rightDwindle])

        try press(.windowOrWorkspaceRight, in: fixture)
        XCTAssertEqual(fixture.controller.activeWorkspace()?.id, fixture.nextWorkspace)
        XCTAssertEqual(fixture.recorder.tokens, [floating])

        try press(.windowOrWorkspaceLeft, in: fixture)
        XCTAssertEqual(fixture.recorder.tokens, [rightDwindle])
    }

    private func press(_ action: FocusNavigationAction, in fixture: Fixture) throws {
        let controller = fixture.controller
        fixture.recorder.tokens.removeAll()
        controller.layoutRefreshController.resetState()
        let active = try XCTUnwrap(controller.activeWorkspace()?.id)
        try LayoutRefreshTestSupport.withBlocked(controller, in: active, reason: .layoutCommand) {
            XCTAssertEqual(controller.commandHandler.performCommand(.focusNavigation(action)), .executed)
            if let refresh = controller.layoutRefreshController.layoutState.pendingRefresh {
                for postLayout in refresh.postLayoutActions {
                    postLayout.runIfCurrent(using: controller.workspaceManager)
                }
            }
        }
        // The recorder stands in for the OS, so confirm the focus the way the OS would.
        if let focused = fixture.recorder.tokens.last, let active = controller.activeWorkspace()?.id {
            let manager = controller.workspaceManager
            manager.confirmManagedFocus(
                focused,
                in: active,
                activateWorkspaceOnMonitor: false,
                requestId: manager.focusSessionSnapshot.pendingManagedFocus.requestId
            )
            XCTAssertEqual(controller.focusedManagedTokenForCommand(), focused)
        }
    }

    private func addFloating(
        _ token: WindowToken,
        to workspace: WorkspaceDescriptor.ID,
        in fixture: Fixture
    ) -> WindowToken {
        _ = fixture.controller.workspaceManager.addWindow(
            WindowAdmissionTestSupport.axRef(for: token),
            pid: token.pid,
            windowId: token.windowId,
            to: workspace,
            mode: .floating
        )
        return token
    }

    private func makeNextWorkspaceDwindle(_ fixture: Fixture) throws -> (left: WindowToken, right: WindowToken) {
        let controller = fixture.controller
        let manager = controller.workspaceManager
        var configurations = controller.settings.workspaces.configurations
        if let index = configurations.firstIndex(where: { $0.name == "3" }) {
            configurations[index].layoutType = .dwindle
        } else {
            configurations.append(WorkspaceConfiguration(name: "3", layoutType: .dwindle))
        }
        controller.settings.workspaces.configurations = configurations
        manager.applySettings()
        XCTAssertEqual(manager.activeLayoutKind(for: fixture.nextWorkspace), .dwindle)
        controller.dwindleLayoutHandler.enableDwindleLayout()
        let engine = try XCTUnwrap(controller.dwindleEngine)
        let extra = WindowToken(pid: 991_415, windowId: 991_425)
        _ = WindowAdmissionTestSupport.track(extra, in: fixture.nextWorkspace, controller: controller)
        manager.withEngineMutationScope {
            _ = engine.addWindow(token: fixture.nodes[3].token, to: fixture.nextWorkspace, activeWindowFrame: nil)
            _ = engine.addWindow(token: extra, to: fixture.nextWorkspace, activeWindowFrame: nil)
            _ = engine.calculateLayout(for: fixture.nextWorkspace, screen: fixture.monitor.visibleFrame)
        }
        let tokens = [fixture.nodes[3].token, extra]
        let left = try XCTUnwrap(tokens.min {
            (engine.tileFrame(for: $0, in: fixture.nextWorkspace)?.minX ?? 0)
                < (engine.tileFrame(for: $1, in: fixture.nextWorkspace)?.minX ?? 0)
        })
        return (left, try XCTUnwrap(tokens.first { $0 != left }))
    }
}
