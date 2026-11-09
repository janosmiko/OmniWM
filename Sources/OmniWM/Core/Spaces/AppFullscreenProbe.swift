// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import CoreGraphics

/// Finds displays that the frontmost app covers with one window, which games do instead of
/// using a native-fullscreen space.
enum AppFullscreenProbe {
    static func coveredDisplays() -> Set<CGDirectDisplayID> {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              pid != ProcessInfo.processInfo.processIdentifier
        else { return [] }
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        CGGetActiveDisplayList(UInt32(ids.count), &ids, &count)
        let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] ?? []
        return coveredDisplays(
            windows,
            frontmostPid: Int(pid),
            displays: ids.prefix(Int(count)).map { ($0, CGDisplayBounds($0)) }
        )
    }

    static func coveredDisplays(
        _ windows: [[String: Any]],
        frontmostPid: Int,
        displays: [(id: CGDirectDisplayID, bounds: CGRect)]
    ) -> Set<CGDirectDisplayID> {
        let frames = windows.compactMap { window -> CGRect? in
            guard (window[kCGWindowOwnerPID as String] as? Int) == frontmostPid,
                  (window[kCGWindowLayer as String] as? Int) == 0,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
        return Set(displays.filter { display in frames.contains { $0.contains(display.bounds) } }.map(\.id))
    }
}
