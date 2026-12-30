// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

struct MissionControlButton: Equatable {
    let token: WindowToken
    let frame: CGRect
}

enum MissionControlClick: Equatable {
    case pass
    case swallow
    case close(WindowToken)
}

extension TapFilterSnapshot {
    mutating func handleMissionControlClick(_ type: CGEventType, at location: CGPoint) -> MissionControlClick {
        switch type {
        case .leftMouseDown:
            missionControlPress = missionControlButton.flatMap { $0.frame.contains(location) ? $0 : nil }
            return missionControlPress == nil ? .pass : .swallow
        case .leftMouseDragged:
            return missionControlPress == nil ? .pass : .swallow
        case .leftMouseUp:
            guard let press = missionControlPress else { return .pass }
            missionControlPress = nil
            return press == missionControlButton && press.frame.contains(location) ? .close(press.token) : .swallow
        default:
            return .pass
        }
    }
}
