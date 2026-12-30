// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct MissionControlHover {
    private static let requiredSettledReads = 2

    private(set) var settledReads = 0
    private var scene: MissionControlScene?
    private var hoveredToken: WindowToken?
    private var dismissed: WindowToken?

    var isMissionControlOpen: Bool {
        scene != nil
    }

    func isCurrent(_ next: MissionControlScene?) -> Bool {
        next?.isSettled(since: scene) ?? false
    }

    mutating func update(
        _ next: MissionControlScene?, pointer: CGPoint, canClose: (WindowToken) -> Bool
    ) -> MissionControlScene.Thumbnail? {
        guard let next else {
            self = Self()
            return nil
        }
        settledReads = next.isSettled(since: scene) ? settledReads + 1 : 0
        scene = next
        guard settledReads >= Self.requiredSettledReads else { return nil }
        let hovered = next.thumbnails.first {
            $0.token == hoveredToken && MissionControlScene.buttonFrame(in: $0.frame).contains(pointer)
        } ?? next.thumbnails.first { $0.frame.contains(pointer) && canClose($0.token) }
        hoveredToken = hovered?.token
        if hovered?.token != dismissed { dismissed = nil }
        return dismissed == nil ? hovered : nil
    }

    mutating func dismiss(_ token: WindowToken) {
        dismissed = token
    }
}
