// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

enum HintLabels {
    static let maximumLength = 3

    static func labels(count: Int, characters: [Character]) -> [String] {
        var labels = characters.map(String.init)
        while labels.count < count {
            guard let shortest = labels.map(\.count).min(), shortest < maximumLength,
                  let index = labels.lastIndex(where: { $0.count == shortest })
            else { break }
            let prefix = labels[index]
            // Replacing in place keeps the character order.
            labels.replaceSubrange(index ... index, with: characters.map { prefix + String($0) })
        }
        let shortestFirst = (1 ... maximumLength).flatMap { length in labels.filter { $0.count == length } }
        return Array(shortestFirst.prefix(count))
    }
}
