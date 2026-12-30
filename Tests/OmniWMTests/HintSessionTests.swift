// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

@testable import OmniWM
import XCTest

final class HintSessionTests: XCTestCase {
    private func item(_ title: String = "", _ clicks: Set<HintClick> = [.left]) -> HintSession.Item {
        HintSession.Item(title: title, clicks: clicks)
    }

    private func session(_ items: [HintSession.Item]) -> HintSession {
        var session = HintSession(characters: Array("asdfghjkl"), click: .left)
        session.setItems(items)
        return session
    }

    private func tenItems() -> HintSession {
        session(Array(repeating: item(), count: 10))
    }

    private func titled() -> HintSession {
        session([item("Save"), item("Cancel"), item("Autosave")])
    }

    private func type(_ text: String, into session: inout HintSession) {
        for character in text {
            _ = session.handle(.character(character))
        }
    }

    func testKeysBeforeTheItemsChangeNothing() {
        var session = HintSession(characters: Array("asdfghjkl"), click: .left)

        for key: HintSession.Key in [.character("a"), .character("/"), .backspace, .returnKey, .tab] {
            XCTAssertEqual(session.handle(key), .unchanged)
        }
        XCTAssertTrue(session.acceptsNewItems)
        XCTAssertEqual(session.click, .left)
        XCTAssertEqual(session.shown, [])

        session.setItems(Array(repeating: item(), count: 10))
        XCTAssertEqual(session.shown.first, HintSession.Shown(index: 0, label: "a", typed: 0))
    }

    func testEscapeBeforeTheItemsEnds() {
        var session = HintSession(characters: Array("asdfghjkl"), click: .left)

        XCTAssertEqual(session.handle(.escape), .ended)
    }

    func testACompleteLabelChoosesTheItem() {
        var session = session([item(), item()])

        XCTAssertEqual(session.handle(.character("s")), .chosen(1))
    }

    func testAPrefixHidesOtherLabels() {
        var session = tenItems()

        XCTAssertEqual(session.handle(.character("l")), .updated)
        XCTAssertEqual(session.shown.map(\.label), ["la", "ls"])
        XCTAssertEqual(session.shown.map(\.typed), [1, 1])

        XCTAssertEqual(session.handle(.backspace), .updated)
        XCTAssertEqual(session.shown.count, 10)
    }

    func testUppercaseCountsAsTheLetter() {
        var session = session([item(), item()])

        XCTAssertEqual(session.handle(.character("S")), .chosen(1))
    }

    func testALetterWithoutALabelIsDropped() {
        var session = session([item(), item()])

        XCTAssertEqual(session.handle(.character("l")), .unchanged)
        XCTAssertTrue(session.acceptsNewItems)
    }

    func testBackspaceWithoutTypedKeysChangesNothing() {
        var session = session([item(), item()])

        XCTAssertEqual(session.handle(.backspace), .unchanged)
    }

    func testTabHidesItemsWithoutThatClick() {
        var session = session([item("", [.left]), item("", [.left, .right])])

        XCTAssertEqual(session.handle(.tab), .updated)
        XCTAssertEqual(session.click, .right)
        XCTAssertEqual(session.shown, [HintSession.Shown(index: 1, label: "s", typed: 0)])
    }

    func testTabClearsLettersThatMatchNoShownLabel() {
        // Only the item labeled "k" takes a right click.
        var session = session(Array(repeating: item(), count: 7) + [item("", [.right]), item(), item()])
        type("l", into: &session)

        XCTAssertEqual(session.handle(.tab), .updated)
        XCTAssertEqual(session.shown.map(\.typed), [0])
    }

    func testSearchFiltersByTitle() {
        var session = titled()
        type("/sAv", into: &session)

        XCTAssertEqual(session.searchText, "sAv")
        XCTAssertEqual(session.shown.map(\.index), [0, 2])
        XCTAssertFalse(session.acceptsNewItems)
    }

    func testSlashIsSearchTextDuringASearch() {
        var session = session([item("a/b"), item("ab")])
        type("//", into: &session)

        XCTAssertEqual(session.searchText, "/")
        XCTAssertEqual(session.shown.map(\.index), [0])
    }

    func testBackspaceRemovesSearchText() {
        var session = titled()
        type("/ca", into: &session)

        XCTAssertEqual(session.handle(.backspace), .updated)
        XCTAssertEqual(session.searchText, "c")
    }

    func testReturnRelabelsTheMatches() {
        var session = titled()
        type("/sav", into: &session)

        XCTAssertEqual(session.handle(.returnKey), .updated)
        XCTAssertEqual(session.shown.map(\.label), ["a", "s"])
        XCTAssertNil(session.searchText)
        XCTAssertEqual(session.handle(.character("s")), .chosen(2))
    }

    func testTheLabelsDuringASearchStayAfterReturn() {
        var session = titled()
        type("/sav", into: &session)
        let shown = session.shown

        XCTAssertEqual(shown.map(\.label), ["a", "s"])
        _ = session.handle(.returnKey)
        XCTAssertEqual(session.shown, shown)
    }

    func testBackspaceGivesTheRestoredMatchesALabel() {
        var session = titled()
        let all = session.shown
        type("/can", into: &session)
        XCTAssertEqual(session.shown, [HintSession.Shown(index: 1, label: "a", typed: 0)])

        for _ in 0 ..< 3 { _ = session.handle(.backspace) }

        XCTAssertEqual(session.shown, all)
    }

    func testSlashAfterReturnSearchesAllItems() {
        var session = titled()
        type("/sav", into: &session)
        _ = session.handle(.returnKey)

        type("/", into: &session)

        XCTAssertEqual(session.shown.map(\.index), [0, 1, 2])
    }

    func testItemsWithoutALabelAreNeverChosen() {
        var session = HintSession(characters: Array("asdfgh"), click: .left)
        session.setItems(Array(repeating: item(), count: 216) + [item("Last")])

        XCTAssertEqual(session.shown.count, 216)
        XCTAssertFalse(session.shown.contains { $0.index == 216 })
        type("/last", into: &session)
        XCTAssertEqual(session.handle(.returnKey), .unchanged)
    }

    func testReturnWithAnEmptySearchDoesNotFilter() {
        var session = titled()
        type("/", into: &session)
        _ = session.handle(.returnKey)

        XCTAssertEqual(session.handle(.escape), .ended)
    }

    func testReturnKeepsLabelsForMatchesOfTheOtherClick() {
        var session = session([item("Save"), item("Save As", [.right]), item("Save All")])
        type("/save", into: &session)
        _ = session.handle(.returnKey)

        XCTAssertEqual(session.shown.map(\.label), ["a", "d"])
        _ = session.handle(.tab)
        XCTAssertEqual(session.shown, [HintSession.Shown(index: 1, label: "s", typed: 0)])
        _ = session.handle(.tab)
        XCTAssertEqual(session.shown.map(\.label), ["a", "d"])
    }

    func testReturnChoosesTheOnlyMatchWithTheCurrentClick() {
        var session = session([item("Save", [.right]), item("Save As"), item("Cancel")])
        type("/save", into: &session)

        XCTAssertEqual(session.handle(.returnKey), .chosen(1))
    }

    func testReturnWithOneMatchChoosesIt() {
        var session = titled()
        type("/can", into: &session)

        XCTAssertEqual(session.handle(.returnKey), .chosen(1))
    }

    func testReturnWithoutAMatchChangesNothing() {
        var session = titled()
        type("/xyz", into: &session)

        XCTAssertEqual(session.handle(.returnKey), .unchanged)
        XCTAssertEqual(session.searchText, "xyz")
    }

    func testBackspaceInEmptySearchEndsTheSearch() {
        var session = titled()
        type("/", into: &session)

        XCTAssertEqual(session.handle(.backspace), .updated)
        XCTAssertEqual(session.shown.count, 3)
        XCTAssertNil(session.searchText)
    }

    func testEscapeEndsTheSearchFirst() {
        for confirmsSearch in [false, true] {
            var session = titled()
            type("/sav", into: &session)
            if confirmsSearch { _ = session.handle(.returnKey) }

            XCTAssertEqual(session.handle(.escape), .updated)
            XCTAssertEqual(session.shown.map(\.index), [0, 1, 2])
            XCTAssertNil(session.searchText)
            XCTAssertEqual(session.handle(.escape), .ended)
        }
    }

    func testSlashClearsTheTypedLabel() {
        var session = tenItems()
        type("l/", into: &session)
        _ = session.handle(.escape)

        XCTAssertEqual(session.shown.map(\.typed), Array(repeating: 0, count: 10))
    }

    func testNewItemsAfterATypedKeyAreRefused() {
        var session = tenItems()
        type("l", into: &session)
        let shown = session.shown

        XCTAssertFalse(session.acceptsNewItems)
        session.setItems([item()])
        XCTAssertEqual(session.shown, shown)
    }
}
