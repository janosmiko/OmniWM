// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct WorkspaceBarTopEdgeState {
    /// One point of slack because fractional pointer positions can stop just under maxY.
    static let hideDistance: CGFloat = 1
    static let holdDistance: CGFloat = 50
    static let revealDelay: TimeInterval = 0.15
    static let menuProbeInterval: TimeInterval = 0.25

    private(set) var hidden: Set<Monitor.ID> = []
    private var wantsShownSince: [Monitor.ID: TimeInterval] = [:]
    private var menuBlocked: Set<Monitor.ID> = []
    private var menuProbe: (at: TimeInterval, isOpen: Bool)?

    /// Includes menu-blocked bars, so a timer re-checks after the menu closes while the pointer stays still.
    var pendingReveals: Set<Monitor.ID> {
        Set(wantsShownSince.keys).union(menuBlocked)
    }

    /// `menuOpen` is a WindowServer round trip, so it runs only when a hidden bar decides to reveal.
    mutating func update(
        pointer: CGPoint,
        monitors: [(id: Monitor.ID, frame: CGRect)],
        now: TimeInterval,
        menuOpen: () -> Bool
    ) -> Bool {
        let before = hidden
        let ids = Set(monitors.map(\.id))
        hidden.formIntersection(ids)
        wantsShownSince = wantsShownSince.filter { ids.contains($0.key) }
        menuBlocked = []

        // CGRect.contains excludes maxY, but a pointer pressed to the top edge sits exactly there.
        let current = monitors.first { monitor in
            let frame = monitor.frame
            return frame.minX <= pointer.x && pointer.x < frame.maxX
                && frame.minY <= pointer.y && pointer.y <= frame.maxY
        }

        for monitor in monitors {
            let id = monitor.id
            let distance = id == current?.id ? monitor.frame.maxY - pointer.y : .greatestFiniteMagnitude
            if distance <= Self.hideDistance {
                hidden.insert(id)
                wantsShownSince[id] = nil
            } else if distance < Self.holdDistance || !hidden.contains(id) {
                wantsShownSince[id] = nil
            } else if isMenuOpen(now: now, probe: menuOpen) {
                wantsShownSince[id] = nil
                menuBlocked.insert(id)
            } else {
                let since = wantsShownSince[id] ?? now
                wantsShownSince[id] = since
                if now - since >= Self.revealDelay {
                    hidden.remove(id)
                    wantsShownSince[id] = nil
                }
            }
        }
        return hidden != before
    }

    private mutating func isMenuOpen(now: TimeInterval, probe: () -> Bool) -> Bool {
        if let menuProbe, now - menuProbe.at < Self.menuProbeInterval { return menuProbe.isOpen }
        let isOpen = probe()
        menuProbe = (now, isOpen)
        return isOpen
    }
}

enum PopUpMenuProbe {
    /// Own windows are skipped because the bar can sit at the pop-up menu level.
    static func isMenuOnScreen() -> Bool {
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(UInt32(ids.count), &ids, &count)
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return containsMenu(
            windows,
            ownPid: Int(ProcessInfo.processInfo.processIdentifier),
            displays: ids.prefix(Int(count)).map { CGDisplayBounds($0) }
        )
    }

    /// Fully transparent windows are skipped because some menu bar apps (Crisp) keep one at this level all the time.
    static func containsMenu(_ windows: [[String: Any]], ownPid: Int, displays: [CGRect]) -> Bool {
        let layer = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return windows.contains { window in
            guard (window[kCGWindowLayer as String] as? Int) == layer,
                  (window[kCGWindowOwnerPID as String] as? Int) != ownPid,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { return false }
            return displays.contains { $0.intersects(frame) }
        }
    }
}
