// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMShellCore

struct HintWindow: Equatable, Sendable {
    let id: CGWindowID
    let pid: pid_t
    let layer: Int
    let alpha: Double
    let frame: CGRect // window server coordinates

    // Status items share this layer with the menus that they open.
    static let menuBarMenuLayer = NSWindow.Level.mainMenu.rawValue + 1
    static let scannedLayers: Set<Int> = [
        NSWindow.Level.normal.rawValue, NSWindow.Level.floating.rawValue, NSWindow.Level.modalPanel.rawValue,
        NSWindow.Level.popUpMenu.rawValue, menuBarMenuLayer
    ]

    var canBeMenu: Bool {
        layer == NSWindow.Level.popUpMenu.rawValue || layer == Self.menuBarMenuLayer
    }

    static func onScreen() -> [HintWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rows = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return rows.compactMap(HintWindow.init)
    }
}

extension HintWindow {
    init?(row: [String: Any]) {
        guard let id = row[kCGWindowNumber as String] as? CGWindowID,
              let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              let layer = row[kCGWindowLayer as String] as? Int,
              let bounds = row[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        self.init(
            id: id, pid: pid, layer: layer, alpha: row[kCGWindowAlpha as String] as? Double ?? 1, frame: frame
        )
    }
}

// After a new render, the same element handle can hold another action.
struct HintSurfaceIdentity: Equatable {
    enum Action: Equatable {
        case command(String)
        case handler // its number changes at each render
        case popout
    }

    let action: Action
    let secondaryAction: Action
    let target: String
}

@MainActor
struct HintTarget {
    enum Source {
        case accessibility(AXUIElement, pid: pid_t)
        case surface(ShellWidgetSurface, ElementHandle)
    }

    let visibleFrame: CGRect // window server coordinates
    let title: String
    let clicks: Set<HintClick>
    let windowID: CGWindowID
    let source: Source
    var identity: HintSurfaceIdentity?

    var clickPoint: CGPoint {
        visibleFrame.center
    }
}
