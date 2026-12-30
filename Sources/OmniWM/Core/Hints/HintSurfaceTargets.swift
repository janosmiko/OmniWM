// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import OmniWMScriptHost
import OmniWMShellCore

@MainActor
enum HintSurfaceTargets {
    typealias Cut = (CGRect) -> CGRect?

    // `cut` limits a frame in window server coordinates, and the hit test uses the center of the result.
    static func targets(
        in surface: ShellWidgetSurface, windowID: CGWindowID, cut: Cut = { $0 }
    ) -> [HintTarget] {
        surface.layout.core.elements { takesLeftClick($0) || takesRightClick($0) }
            .compactMap { target(for: $0, in: surface, windowID: windowID, cut: cut) }
    }

    static func target(
        for handle: ElementHandle, in surface: ShellWidgetSurface, windowID: CGWindowID, cut: Cut = { $0 }
    ) -> HintTarget? {
        guard surface.layout.core.contains(handle), let window = surface.view.window else { return nil }
        let shown = visibleFrame(of: handle, in: surface)
        guard !shown.isEmpty else { return nil }
        let screen = window.convertToScreen(surface.view.convert(shown, to: nil))
        guard let frame = cut(ScreenCoordinateSpace.toWindowServer(rect: screen)) else { return nil }

        let center = window.convertPoint(fromScreen: ScreenCoordinateSpace.toAppKit(point: frame.center))
        let clicks = clicks(on: handle, at: surface.view.convert(center, from: nil), in: surface)
        guard !clicks.isEmpty else { return nil }
        return HintTarget(
            visibleFrame: frame,
            title: title(of: handle, in: surface),
            clicks: clicks,
            windowID: windowID,
            source: .surface(surface, handle),
            identity: identity(of: handle, in: surface)
        )
    }

    // Returns nil if the element is gone or now does something else.
    static func current(_ target: HintTarget, cut: Cut) -> HintTarget? {
        guard case let .surface(surface, handle) = target.source,
              let current = self.target(for: handle, in: surface, windowID: target.windowID, cut: cut),
              current.identity == target.identity
        else { return nil }
        return current
    }

    static func visibleSurfaces() -> [(ShellWidgetSurface, CGWindowID)] {
        (NSApp?.windows ?? []).flatMap { window -> [(ShellWidgetSurface, CGWindowID)] in
            // A shaped popout ignores the mouse only while the pointer is outside its shape.
            guard window.isVisible, !window.ignoresMouseEvents || ShellPopout.owner(of: window) != nil,
                  let id = CGWindowID(exactly: window.windowNumber), let content = window.contentView
            else { return [] }
            return surfaces(in: content).map { ($0, id) }
        }
    }

    static func ownWindowBlocks(_ id: CGWindowID, at point: CGPoint) -> Bool {
        // OmniWM draws the border in a window without an NSWindow, and the border lets the mouse through.
        NSApp?.window(withWindowNumber: Int(id)).map { blocks($0, at: point) } ?? false
    }

    static func blocks(_ window: NSWindow, at point: CGPoint) -> Bool {
        let point = ScreenCoordinateSpace.toAppKit(point: point)
        if let popout = ShellPopout.owner(of: window) { return popout.contains(screenPoint: point) }
        if window.ignoresMouseEvents { return false }
        if let panel = window as? ShellFocusPanel { return panel.clickableRegions.contains { $0.contains(point) } }
        return !OwnedWindowRegistry.shared.visibleSurfaceInfos()
            .contains { $0.window === window && $0.hitTestPolicy == .passthrough }
    }

    private static func surfaces(in view: NSView) -> [ShellWidgetSurface] {
        guard !view.isHidden else { return [] }
        if let surface = (view as? ShellSurfaceView)?.surface { return [surface] }
        return view.subviews.flatMap(surfaces)
    }

    private static func visibleFrame(of handle: ElementHandle, in surface: ShellWidgetSurface) -> CGRect {
        let layout = surface.layout
        let presentation = surface.presentation
        var frame = CGRect(surface.presentedFrame(of: handle, in: presentation)).intersection(surface.shownBounds)
        var ancestor = layout.core.parent(of: handle)
        while layout.core.contains(ancestor) {
            if layout.core.content(of: ancestor).scrolls || surface.isManipulationClip(ancestor) {
                frame = frame.intersection(CGRect(surface.presentedFrame(of: ancestor, in: presentation)))
            }
            ancestor = layout.core.parent(of: ancestor)
        }
        return frame
    }

    private static func takesLeftClick(_ content: Content) -> Bool {
        content.action != 0 || content.pressAction != 0 || content.opensPopout || content.focusable
    }

    private static func opensMenu(_ content: Content) -> Bool {
        content.menu && content.target != 0
    }

    private static func takesRightClick(_ content: Content) -> Bool {
        content.secondaryAction != 0 || opensMenu(content)
    }

    private static func clicks(
        on handle: ElementHandle, at point: CGPoint, in surface: ShellWidgetSurface
    ) -> Set<HintClick> {
        let content = surface.layout.core.content(of: handle)
        var clicks: Set<HintClick> = []
        if takesLeftClick(content), pressed(at: point, in: surface, by: \.action) == handle { clicks.insert(.left) }
        // The mouse opens a menu before it calls a secondary action.
        let menu = surface.element(at: point, matching: opensMenu)
        if menu == handle
            || menu == .none && content.secondaryAction != 0
            && pressed(at: point, in: surface, by: \.secondaryAction) == handle
        {
            clicks.insert(.right)
        }
        return clicks
    }

    // The same rule as ShellWidgetSurface.press, which cancels a click if another element takes the press.
    private static func pressed(
        at point: CGPoint, in surface: ShellWidgetSurface, by action: KeyPath<Content, UInt32>
    ) -> ElementHandle {
        surface.element(at: point) {
            $0[keyPath: action] != 0 || $0.pressAction != 0 || $0.focusable || $0.gestureAction != 0
                || $0.hasPressEffect || $0.dragItemsRef != 0
        }
    }

    private static func identity(of handle: ElementHandle, in surface: ShellWidgetSurface) -> HintSurfaceIdentity {
        let content = surface.layout.core.content(of: handle)
        func string(_ id: UInt32) -> String {
            surface.text?.string(id) ?? ""
        }
        func action(_ id: UInt32) -> HintSurfaceIdentity.Action {
            if id & OMNI_ACTION_HANDLER != 0 { return .handler }
            return id == OMNI_ACTION_POPOUT ? .popout : .command(string(id))
        }
        return HintSurfaceIdentity(
            action: action(content.action), secondaryAction: action(content.secondaryAction),
            target: string(content.target)
        )
    }

    private static func title(of handle: ElementHandle, in surface: ShellWidgetSurface) -> String {
        guard let text = surface.text else { return "" }
        let layout = surface.layout
        func words(in handle: ElementHandle) -> [String] {
            var found: [String] = []
            switch layout.core.kind(of: handle) {
            case .label: found.append(text.string(layout.core.content(of: handle).text))
            case .input: found.append(text.string(layout.core.content(of: handle).placeholder))
            default: break
            }
            layout.core.forEachChild(of: handle) { child, _ in found += words(in: child) }
            return found
        }
        return (words(in: handle) + [text.string(layout.core.content(of: handle).help)])
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
