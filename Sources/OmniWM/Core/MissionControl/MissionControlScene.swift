// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics
import Foundation

struct MissionControlScene {
    struct Thumbnail: Equatable {
        let token: WindowToken
        let frame: CGRect
    }

    // macOS 27 posts no notification for Mission Control. The only sign is this WindowManager surface.
    private static let surfaceLayer = 19
    private static let settleTolerance: CGFloat = 2
    private static let buttonSize: CGFloat = 32

    let thumbnails: [Thumbnail]

    init?(windows: [[String: Any]], displays: [CGRect], isWindowManager: (pid_t) -> Bool) {
        var surfacePid: pid_t?
        var appWindows: [Thumbnail] = []
        for window in windows {
            guard let layer = window[kCGWindowLayer as String] as? Int, layer == 0 || layer == Self.surfaceLayer,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t,
                  let id = window[kCGWindowNumber as String] as? Int,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
            else { continue }
            if layer == 0 {
                appWindows.append(Thumbnail(token: WindowToken(pid: pid, windowId: id), frame: frame))
            } else if surfacePid == nil, displays.contains(where: frame.contains), isWindowManager(pid) {
                // Stage Manager keeps smaller windows on this layer all the time.
                surfacePid = pid
            }
        }
        guard let surfacePid else { return nil }
        // WindowManager draws its hover highlight as a normal window on top of the thumbnail.
        thumbnails = appWindows.filter { $0.token.pid != surfacePid }
    }

    func isSettled(since previous: MissionControlScene?) -> Bool {
        guard let previous, previous.thumbnails.count == thumbnails.count else { return false }
        let frames = Dictionary(
            previous.thumbnails.map { ($0.token, $0.frame) }, uniquingKeysWith: { first, _ in first }
        )
        return thumbnails.allSatisfy { thumbnail in
            guard let old = frames[thumbnail.token] else { return false }
            return abs(old.minX - thumbnail.frame.minX) <= Self.settleTolerance
                && abs(old.minY - thumbnail.frame.minY) <= Self.settleTolerance
                && abs(old.maxX - thumbnail.frame.maxX) <= Self.settleTolerance
                && abs(old.maxY - thumbnail.frame.maxY) <= Self.settleTolerance
        }
    }

    static func buttonFrame(in thumbnail: CGRect) -> CGRect {
        CGRect(
            x: thumbnail.minX - buttonSize / 2, y: thumbnail.minY - buttonSize / 2,
            width: buttonSize, height: buttonSize
        )
    }
}
