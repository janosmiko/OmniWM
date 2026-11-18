// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class PinnedFloatingWindowFollowTests: XCTestCase {
    func testPinnedFloatingWindowFollowsWorkspaceSwitchOnItsMonitor() throws {
        let (controller, workspace1, workspace2) = try makeController()
        defer { controller.layoutRefreshController.resetState() }
        let manager = controller.workspaceManager
        let pinned = addWindow(6001, 101, to: workspace1, mode: .floating, manager: manager)
        let unpinned = addWindow(6002, 102, to: workspace1, mode: .floating, manager: manager)
        let pinnedTiled = addWindow(6003, 103, to: workspace1, mode: .tiling, manager: manager)
        let floatingLevel = Int32(CGWindowLevelForKey(.floatingWindow))
        let levels: [UInt32: Int32] = [101: floatingLevel, 102: 0, 103: floatingLevel]
        controller.axEventHandler.windowInfoProvider = { windowId in
            levels[windowId].map {
                WindowServerInfo(id: windowId, pid: 0, level: $0, frame: CGRect(x: 0, y: 0, width: 400, height: 300))
            }
        }

        XCTAssertTrue(controller.workspaceNavigationHandler.switchWorkspace(rawWorkspaceID: "2"))

        XCTAssertEqual(manager.workspace(for: pinned), workspace2)
        XCTAssertEqual(manager.workspace(for: unpinned), workspace1)
        XCTAssertEqual(manager.workspace(for: pinnedTiled), workspace1)
    }

    private func addWindow(
        _ pid: pid_t,
        _ windowId: Int,
        to workspaceId: WorkspaceDescriptor.ID,
        mode: TrackedWindowMode,
        manager: WorkspaceManager
    ) -> WindowToken {
        manager.addWindow(
            AXWindowRef(element: AXUIElementCreateApplication(pid), windowId: windowId),
            pid: pid,
            windowId: windowId,
            to: workspaceId,
            mode: mode
        )
    }

    private func makeController() throws -> (WMController, WorkspaceDescriptor.ID, WorkspaceDescriptor.ID) {
        let monitor = Monitor(
            id: .init(displayId: 473_000),
            displayId: 473_000,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            visibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 900),
            hasNotch: false,
            name: "PinnedFloatingFollow"
        )
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PinnedFloatingWindowFollowTests-\(UUID().uuidString)", isDirectory: true)
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(
                directory: root.appendingPathComponent("config", isDirectory: true),
                startWatching: false,
                deferSaves: false
            ),
            runtimeState: RuntimeStateStore(
                directory: root.appendingPathComponent("state", isDirectory: true),
                deferSaves: false
            ),
            autosaveEnabled: false
        )
        settings.workspaces.configurations = ["1", "2"].map {
            WorkspaceConfiguration(
                name: $0,
                monitorAssignment: .specificDisplay(OutputId(from: monitor)),
                layoutType: .niri
            )
        }
        let controller = WMController(
            settings: settings,
            windowFocusOperations: WindowFocusOperations(
                activateApp: { _ in },
                focusSpecificWindow: { _, _, _ in },
                raiseWindow: { _ in },
                orderWindow: { _ in }
            )
        )
        controller.workspaceManager.applyMonitorConfigurationChange([monitor])
        controller.workspaceManager.applySettings()
        controller.niriLayoutHandler.enableNiriLayout()
        let workspace1 = try XCTUnwrap(controller.workspaceManager.workspaceId(named: "1"))
        let workspace2 = try XCTUnwrap(controller.workspaceManager.workspaceId(named: "2"))
        XCTAssertTrue(controller.workspaceManager.setActiveWorkspace(workspace1, on: monitor.id))
        controller.layoutRefreshController.resetState()
        return (controller, workspace1, workspace2)
    }
}
