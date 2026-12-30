// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit

@MainActor
struct HintClicker {
    let pointer: SyntheticPointer
    var post: (CGEvent) -> Void = { HostEffects.post($0, tap: .cghidEventTap) }

    static func events(at point: CGPoint, click: HintClick) -> (down: CGEvent, up: CGEvent)? {
        let button: CGMouseButton = click == .left ? .left : .right
        let source = CGEventSource(stateID: .hidSystemState)
        source?.localEventsSuppressionInterval = 0
        guard let source,
              let down = CGEvent(
                  mouseEventSource: source, mouseType: click == .left ? .leftMouseDown : .rightMouseDown,
                  mouseCursorPosition: point, mouseButton: button
              ),
              let up = CGEvent(
                  mouseEventSource: source, mouseType: click == .left ? .leftMouseUp : .rightMouseUp,
                  mouseCursorPosition: point, mouseButton: button
              )
        else { return nil }
        for event in [down, up] {
            event.flags = []
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.setIntegerValueField(.mouseEventButtonNumber, value: Int64(button.rawValue))
        }
        return (down, up)
    }

    // Returns nil if the element is gone.
    func click(_ target: HintTarget, _ click: HintClick) async -> SyntheticPointer.Delivery? {
        switch target.source {
        case .accessibility:
            guard let events = Self.events(at: target.clickPoint, click: click) else { return .aborted }
            let tag = SyntheticClickAcknowledgement.tag()
            events.up.setIntegerValueField(.eventSourceUserData, value: tag)
            return await pointer.clickKeepingPointer(at: target.clickPoint, tag: tag) {
                post(events.down)
                post(events.up)
            }
        case let .surface(surface, _):
            return await withCheckedContinuation { continuation in
                // A menu returns only after it closes, and inside a task it would block the main queue until then.
                scheduleOnMainRunLoop {
                    guard let window = surface.view.window, window.isVisible,
                          let current = HintSurfaceTargets.current(target, cut: { _ in target.visibleFrame }),
                          current.clicks.contains(click)
                    else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: .confirmed)
                    Self.press(surface, in: window, at: target.clickPoint, click)
                }
            }
        }
    }

    private static func press(
        _ surface: ShellWidgetSurface, in window: NSWindow, at clickPoint: CGPoint, _ click: HintClick
    ) {
        let point = surface.view.convert(
            window.convertPoint(fromScreen: ScreenCoordinateSpace.toAppKit(point: clickPoint)), from: nil
        )
        if click == .right, surface.openContextMenu(at: point, option: false) { return }
        var event = ShellEvent(button: click == .left ? .left : .right)
        event.clicks = 1
        surface.press(at: point, button: event.button, event: event)
        surface.releaseFromMouse(visiblePoint: point, at: point, event: event, timestamp: CACurrentMediaTime())
    }
}
