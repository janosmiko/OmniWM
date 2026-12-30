// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import ApplicationServices
import Foundation

struct HintElement: @unchecked Sendable { // AXUIElement is a thread-safe CF type
    let element: AXUIElement
    let frame: CGRect // window server coordinates
    let visibleFrame: CGRect // cut by scroll areas and by the root clip
    let title: String // title and description, joined with a space
    let depth: Int
}

struct HintScanLimits {
    var total = 0.6
    var reread = 0.3 // the user waits for the click
    var message = 0.1
    var own = 0.1 // the scan of OmniWM itself blocks the main thread
    var depth = 50
    var elements = 5000
    var secondScanDelay = 0.3
}

struct HintTreeScanner {
    struct Result {
        var elements: [HintElement]
        var visited: Int
        var reachedLimit: Bool
        var didReadRoot = false
    }

    private static let frameAttributes = [kAXPositionAttribute, kAXSizeAttribute]
    private static let attributes = frameAttributes + [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute,
        kAXDescriptionAttribute, kAXEnabledAttribute, kAXChildrenAttribute
    ]

    private let environment: MenuExtractorEnvironment
    private let limits: HintScanLimits

    init(environment: MenuExtractorEnvironment, limits: HintScanLimits = .init()) {
        self.environment = environment
        self.limits = limits
    }

    func scan(root: AXUIElement, clip: CGRect, roles: Set<String>, deadline: MenuAXDeadline) -> Result {
        var result = Result(elements: [], visited: 0, reachedLimit: false)
        var queue = [(element: root, clip: clip, depth: 0, isWeb: false)]
        var next = 0

        while next < queue.count {
            guard result.visited < limits.elements,
                  let remaining = try? deadline.remaining(at: environment.now())
            else {
                result.reachedLimit = true
                break
            }
            let (element, clip, depth, isWeb) = queue[next]
            next += 1
            result.visited += 1

            guard let values = read(element, Self.attributes, timeout: min(Float(limits.message), remaining))
            else {
                if (try? deadline.remaining(at: environment.now())) == nil { result.reachedLimit = true }
                continue
            }
            let role = values[kAXRoleAttribute] as? String
            if depth == 0 { result.didReadRoot = role != nil }
            var childClip = clip
            if let frame = Self.frame(in: values) {
                let visibleFrame = frame.intersection(clip)
                // Web content can place a visible child outside its row, and a row can report no area.
                let isRow = !isWeb && [kAXRowRole, kAXCellRole].contains(role) && !frame.isEmpty
                if role == kAXScrollAreaRole || isRow, visibleFrame.isEmpty { continue }
                if role == kAXScrollAreaRole { childClip = visibleFrame }
                let subrole = values[kAXSubroleAttribute] as? String
                if !visibleFrame.isEmpty,
                   [role, subrole].contains(where: { $0.map(roles.contains) ?? false }),
                   values[kAXEnabledAttribute] as? Bool != false
                {
                    var title = Self.title(in: values)
                    if title.isEmpty, role == kAXStaticTextRole { title = text(of: element, deadline: deadline) }
                    result.elements.append(HintElement(
                        element: element,
                        frame: frame,
                        visibleFrame: visibleFrame,
                        title: title,
                        depth: depth
                    ))
                }
            }

            // The rows outside the visible part can use the complete element limit.
            let isTable = !isWeb && [kAXTableRole, kAXOutlineRole].contains(role)
            let children = (isTable ? visibleRows(of: element, deadline: deadline) : nil)
                ?? values[kAXChildrenAttribute] as? [AXUIElement] ?? []
            // The queue keeps the read entries, so its count is every element taken so far.
            let room = depth < limits.depth ? limits.elements - queue.count : 0
            let isWebChild = isWeb || role == "AXWebArea"
            queue.append(contentsOf: children.prefix(room).map { ($0, childClip, depth + 1, isWebChild) })
            if children.count > room { result.reachedLimit = true }
        }
        return result
    }

    // The header and the visible rows, or nil if the table does not tell its visible rows.
    private func visibleRows(of table: AXUIElement, deadline: MenuAXDeadline) -> [AXUIElement]? {
        guard let remaining = try? deadline.remaining(at: environment.now()),
              let values = read(
                  table, [kAXVisibleRowsAttribute, kAXHeaderAttribute],
                  timeout: min(Float(limits.message), remaining)
              ),
              let rows = values[kAXVisibleRowsAttribute] as? [AXUIElement], !rows.isEmpty
        else { return nil }
        let header = AXUIElement.from(values[kAXHeaderAttribute] as CFTypeRef?)
        return (header.map { [$0] } ?? []) + rows
    }

    // Only for plain text: the value of an input field is what the user typed, and hints must not read it.
    private func text(of element: AXUIElement, deadline: MenuAXDeadline) -> String {
        guard let remaining = try? deadline.remaining(at: environment.now()),
              let values = read(element, [kAXValueAttribute], timeout: min(Float(limits.message), remaining))
        else { return "" }
        return (values[kAXValueAttribute] as? String).map { String($0.prefix(256)) } ?? ""
    }

    // Returns nil if the element is gone or does not answer within the message limit.
    func reread(_ element: AXUIElement) -> CGRect? {
        read(element, Self.frameAttributes, timeout: Float(limits.message)).flatMap(Self.frame)
    }

    // A failed attribute arrives as an AXValue of type .axError, which every typed cast below rejects.
    private func read(_ element: AXUIElement, _ names: [String], timeout: Float) -> [String: Any]? {
        guard let values = try? environment.readAttributes(element, names as CFArray, timeout),
              values.count == names.count
        else { return nil }
        return Dictionary(uniqueKeysWithValues: zip(names, values))
    }

    private static func title(in values: [String: Any]) -> String {
        [kAXTitleAttribute, kAXDescriptionAttribute]
            .compactMap { (values[$0] as? String).map { String($0.prefix(256)) } }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    // AXAttributeValue.frame converts to AppKit coordinates, so it does not fit here.
    private static func frame(in values: [String: Any]) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard decode(values[kAXPositionAttribute], .cgPoint, into: &origin),
              decode(values[kAXSizeAttribute], .cgSize, into: &size),
              [origin.x, origin.y, size.width, size.height].allSatisfy(\.isFinite)
        else { return nil }
        return CGRect(origin: origin, size: size)
    }

    private static func decode<T: BitwiseCopyable>(_ value: Any?, _ type: AXValueType, into result: inout T) -> Bool {
        guard let value, CFGetTypeID(value as CFTypeRef) == AXValueGetTypeID() else { return false }
        return AXValueGetValue(unsafeDowncast(value as AnyObject, to: AXValue.self), type, &result)
    }
}
