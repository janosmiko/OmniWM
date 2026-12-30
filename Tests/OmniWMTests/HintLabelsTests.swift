// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

final class HintLabelsTests: XCTestCase {
    private let keys = Array("asdfghjkl")

    func testNoTargetsGiveNoLabels() {
        XCTAssertEqual(HintLabels.labels(count: 0, characters: keys), [])
    }

    func testEachTargetGetsOneCharacterWhileThereAreEnough() {
        XCTAssertEqual(HintLabels.labels(count: 9, characters: keys), keys.map(String.init))
    }

    func testTheLastSingleLetterBecomesAPrefix() {
        XCTAssertEqual(
            HintLabels.labels(count: 10, characters: keys),
            ["a", "s", "d", "f", "g", "h", "j", "k", "la", "ls"]
        )
    }

    func testTheSecondPrefixKeepsTheCharacterOrder() {
        let labels = HintLabels.labels(count: 18, characters: keys)

        XCTAssertEqual(Array(labels[6 ... 9]), ["j", "ka", "ks", "kd"])
    }

    func testLabelsStopAtThreeCharacters() {
        XCTAssertEqual(HintLabels.labels(count: 1000, characters: keys).count, 729)
    }

    func testNoLabelStartsAnotherLabel() {
        for set in [keys, Array("asdfgh")] {
            for count in [2, 10, 81, 82, 200, 729] {
                let labels = HintLabels.labels(count: count, characters: set)
                let context = "count \(count), \(set.count) characters"

                XCTAssertEqual(Set(labels).count, labels.count, context)
                for label in labels {
                    XCTAssertFalse(labels.contains { $0 != label && $0.hasPrefix(label) }, context)
                }
                XCTAssertEqual(labels.map(\.count), labels.map(\.count).sorted(), context)
                XCTAssertLessThanOrEqual(labels.map(\.count).max() ?? 0, HintLabels.maximumLength, context)
            }
        }
    }
}
