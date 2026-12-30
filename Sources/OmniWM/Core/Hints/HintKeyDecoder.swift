// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon

struct HintKeyDecoder {
    private let plain: [UInt16: UInt16]
    private let shifted: [UInt16: UInt16]
    private let labels: [UInt16: UInt16]
    private let characters: Set<Character>

    init(
        plain: [UInt16: UInt16], shifted: [UInt16: UInt16], fallback: [UInt16: UInt16], characters: [Character]
    ) {
        self.plain = plain
        self.shifted = shifted
        self.characters = Set(characters)
        labels = self.characters.isSubset(of: plain.values.compactMap(Self.character)) ? plain : fallback
    }

    @MainActor
    static func current(characters: [Character]) -> HintKeyDecoder {
        HintKeyDecoder(
            plain: KeyboardLayoutKeyCode.charactersByKeyCode(),
            shifted: KeyboardLayoutKeyCode.charactersByKeyCode(shift: true),
            fallback: KeyboardLayoutKeyCode.charactersByKeyCode(asciiCapable: true),
            characters: characters
        )
    }

    func key(keyCode: UInt16, shift: Bool, searching: Bool) -> HintSession.Key? {
        switch Int(keyCode) {
        case kVK_Delete: return .backspace
        case kVK_Return,
             kVK_ANSI_KeypadEnter: return .returnKey
        case kVK_Tab: return .tab
        case kVK_Escape: return .escape
        default: break
        }
        let typed = (shift ? shifted : plain)[keyCode].flatMap(Self.character)
        if searching { return typed.map(HintSession.Key.character) }
        let label = labels[keyCode].flatMap(Self.character)
        if let label, characters.contains(label) { return .character(label) }
        return typed == "/" || label == "/" && !shift ? .character("/") : nil
    }

    private static func character(_ unit: UInt16) -> Character? {
        // The layout gives control characters for arrows and function keys.
        guard let scalar = Unicode.Scalar(unit), scalar.properties.generalCategory != .control else { return nil }
        return Character(scalar)
    }
}
