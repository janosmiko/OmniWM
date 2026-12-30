// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import CoreGraphics

enum HintVisibility {
    static let minimumSide: CGFloat = 4
    static let duplicateTolerance: CGFloat = 2

    static func visiblePart(of frame: CGRect, window: CGRect, displays: [CGRect]) -> CGRect? {
        let shown = frame.intersection(window)
        return displays
            .map(shown.intersection)
            .filter { $0.width >= minimumSide && $0.height >= minimumSide }
            .max { $0.width * $0.height < $1.width * $1.height }
    }

    // `ownWindowBlocks` returns nil for a window of another app.
    static func isCovered(
        _ point: CGPoint,
        target: CGWindowID,
        windows: [HintWindow],
        ownWindowBlocks: (CGWindowID, CGPoint) -> Bool?
    ) -> Bool {
        windows.prefix { $0.id != target }.contains { window in
            window.alpha > 0 && window.frame.contains(point)
                && (ownWindowBlocks(window.id, point) ?? HintWindow.scannedLayers.contains(window.layer))
        }
    }

    static func isSameFrame(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        abs(lhs.minX - rhs.minX) <= duplicateTolerance && abs(lhs.minY - rhs.minY) <= duplicateTolerance
            && abs(lhs.width - rhs.width) <= duplicateTolerance && abs(lhs.height - rhs.height) <= duplicateTolerance
    }

    static func withoutDuplicates(_ elements: [HintElement]) -> [HintElement] {
        struct Cell: Hashable {
            let x: CGFloat
            let y: CGFloat
        }
        // The cells are no Int, because a frame of another app can be too large for one.
        // Two equal frames are in the same cell or in neighbor cells, so a large list needs no full comparison.
        func cell(_ frame: CGRect) -> Cell {
            Cell(
                x: (frame.minX / duplicateTolerance).rounded(.down),
                y: (frame.minY / duplicateTolerance).rounded(.down)
            )
        }
        var kept: [Cell: [Int]] = [:]
        for index in elements.indices.sorted(by: { elements[$0].depth > elements[$1].depth }) {
            let frame = elements[index].frame
            let center = cell(frame)
            let isDuplicate = [-1, 0, 1].contains { dx in
                [-1, 0, 1].contains { dy in
                    kept[Cell(x: center.x + dx, y: center.y + dy)]?
                        .contains { isSameFrame(elements[$0].frame, frame) } ?? false
                }
            }
            if !isDuplicate { kept[center, default: []].append(index) }
        }
        return kept.values.joined().sorted().map { elements[$0] }
    }
}
