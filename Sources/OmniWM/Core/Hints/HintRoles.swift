// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation

struct HintAppRule: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var bundleId: String
    var addRoles: [String]
    var removeRoles: [String]
}

extension HintAppRule {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        bundleId = try container.decode(String.self, forKey: .bundleId)
        addRoles = try container.decodeIfPresent([String].self, forKey: .addRoles) ?? []
        removeRoles = try container.decodeIfPresent([String].self, forKey: .removeRoles) ?? []
    }
}

enum HintRoles {
    static let defaults: Set<String> = [
        "AXButton", "AXMenuButton", "AXPopUpButton", "AXComboBox", "AXCheckBox", "AXRadioButton",
        "AXDisclosureTriangle", "AXLink", "AXTextField", "AXTextArea", "AXSlider", "AXMenuItem",
        "AXCell", "AXGenericElement", "AXSwitch", "AXTabButton"
    ]

    static func roles(for bundleId: String?, rules: [HintAppRule]) -> Set<String> {
        let matching = rules.filter { $0.bundleId == bundleId }
        return defaults
            .union(matching.flatMap(\.addRoles))
            .subtracting(matching.flatMap(\.removeRoles))
    }
}
