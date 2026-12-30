// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
import CoreGraphics
import Foundation

struct KeyRemap: Codable, Equatable, Identifiable {
    // One shared ID keeps reloaded script remaps equal, so a reload with the same remaps changes nothing.
    static let scriptID = UUID(uuid: UUID_NULL)

    var id = UUID()
    var from: KeyBinding
    var to: KeyBinding
    var apps: [String] = []

    var isComplete: Bool {
        !from.isUnassigned && !to.isUnassigned
    }

    func includes(_ bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        return apps.contains { $0.caseInsensitiveCompare(bundleID) == .orderedSame }
    }
}

extension KeyRemap {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        from = try container.decode(KeyBinding.self, forKey: .from)
        to = try container.decode(KeyBinding.self, forKey: .to)
        apps = try container.decodeIfPresent([String].self, forKey: .apps) ?? []
    }
}

struct KeyRemapper {
    private(set) var rules: [KeyRemap] = []
    private(set) var frontmostApp: String?
    private var active: [KeyRemap] = []
    private var held: [UInt32: KeyRemap] = [:]

    var needsTap: Bool {
        !held.isEmpty || rules.contains(where: \.isComplete)
    }

    mutating func setRules(_ rules: [KeyRemap]) {
        self.rules = rules
        updateActive()
    }

    mutating func setFrontmostApp(_ bundleID: String?) {
        guard frontmostApp != bundleID else { return }
        frontmostApp = bundleID
        updateActive()
    }

    mutating func releaseAll() {
        held.removeAll()
    }

    mutating func keyDown(_ code: UInt32, rawFlags: UInt64, isRepeat: Bool, allows: (KeyBinding) -> Bool) -> KeyRemap? {
        if isRepeat { return held[code] }
        let rule = active.first {
            CommandHotkeyTapMatcher.matches($0.from, keyCode: code, rawFlags: rawFlags) && allows($0.from)
        }
        held[code] = rule
        return rule
    }

    mutating func keyUp(_ code: UInt32) -> KeyRemap? {
        held.removeValue(forKey: code)
    }

    private mutating func updateActive() {
        let complete = rules.filter(\.isComplete)
        active = complete.filter { $0.includes(frontmostApp) } + complete.filter(\.apps.isEmpty)
    }
}

extension KeyRemap {
    private static let keypadKeys: Set<Int> = [kVK_LeftArrow, kVK_RightArrow, kVK_UpArrow, kVK_DownArrow]
    private static let functionKeys: Set<Int> = keypadKeys.union([
        kVK_Home, kVK_End, kVK_PageUp, kVK_PageDown, kVK_ForwardDelete, kVK_Help
    ])

    func apply(to event: CGEvent) {
        var flags = event.flags.rawValue
        for mask in ModifierFlagMask.all where from.modifiers & mask.carbon != 0 {
            flags &= ~(mask.independent | mask.left | mask.right)
        }
        flags &= ~(CGEventFlags.maskNumericPad.rawValue | CGEventFlags.maskSecondaryFn.rawValue)
        for mask in ModifierFlagMask.all where to.modifiers & mask.carbon != 0 {
            flags |= mask.independent
            flags |= to.sidedModifiers.right & mask.carbon != 0 ? mask.right : mask.left
        }
        if Self.keypadKeys.contains(Int(to.keyCode)) { flags |= CGEventFlags.maskNumericPad.rawValue }
        if Self.functionKeys.contains(Int(to.keyCode)) { flags |= CGEventFlags.maskSecondaryFn.rawValue }
        event.setIntegerValueField(.keyboardEventKeycode, value: Int64(to.keyCode))
        event.flags = CGEventFlags(rawValue: flags)
    }
}

extension HotkeyCenter {
    func updateKeyRemaps(_ rules: [KeyRemap]) {
        guard keyRemapper.rules != rules else { return }
        keyRemapper.setRules(rules)
        guard isRunning else { return }
        if hyperTriggerTap == nil {
            refreshCommandHotkeyRegistrations(preservingRegistrations: true)
        } else {
            updateEventTapEnablement()
        }
    }

    func setFrontmostApp(_ bundleID: String?) {
        keyRemapper.setFrontmostApp(bundleID)
    }

    func allowsRemap(of chord: KeyBinding) -> Bool {
        !commandHotkeysSuspended && keyboardModeInput.kind != .paused && !yieldsToPresentation(chord)
    }
}
