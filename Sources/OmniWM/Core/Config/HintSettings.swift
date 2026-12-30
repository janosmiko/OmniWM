// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Observation

extension SettingsExport {
    struct Hints: Codable, Equatable {
        static let defaultCharacters = "asdfghjkl"
        static let fontSizes = 8.0 ... 24.0

        var characters = Self.defaultCharacters
        var fontSize = 12.0
        var apps: [HintAppRule] = []

        static func validCharacters(_ text: String) -> String? {
            let letters = text.lowercased()
            guard (6 ... 26).contains(letters.count), Set(letters).count == letters.count,
                  letters.allSatisfy({ $0.isASCII && $0.isLetter })
            else { return nil }
            return letters
        }
    }
}

extension SettingsExport.Hints {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let text = try container.decodeIfPresent(String.self, forKey: .characters)
        characters = text.flatMap(Self.validCharacters) ?? Self.defaultCharacters
        let size = try container.decodeIfPresent(Double.self, forKey: .fontSize) ?? 12
        fontSize = min(max(size, Self.fontSizes.lowerBound), Self.fontSizes.upperBound)
        apps = try container.decodeIfPresent([HintAppRule].self, forKey: .apps) ?? []
    }
}

@MainActor @Observable
final class HintSettings {
    private nonisolated static let defaults = SettingsExport.Hints()
    @ObservationIgnored var onChange: (() -> Void)?

    var characters = HintSettings.defaults.characters {
        didSet { onChange?() }
    }

    var fontSize = HintSettings.defaults.fontSize {
        didSet { onChange?() }
    }

    var apps = HintSettings.defaults.apps {
        didSet { onChange?() }
    }

    var hintCharacters: [Character] {
        Array(characters)
    }

    func export() -> SettingsExport.Hints {
        SettingsExport.Hints(characters: characters, fontSize: fontSize, apps: apps)
    }

    func apply(_ values: SettingsExport.Hints) {
        characters = values.characters
        fontSize = values.fontSize
        apps = values.apps
    }
}
