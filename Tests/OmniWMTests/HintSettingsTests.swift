// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Foundation
@testable import OmniWM
import XCTest

@MainActor
final class HintSettingsTests: XCTestCase {
    private func decode(_ hints: String) throws -> SettingsExport.Hints {
        try SettingsLuauFixture.decode(Data("return { hints = { \(hints) } }".utf8)).hints
    }

    func testDefaultsWithoutASection() throws {
        let hints = try SettingsLuauFixture.decode(Data("return {}".utf8)).hints
        XCTAssertEqual(hints, SettingsExport.defaults().hints)
        XCTAssertEqual(hints.characters, "asdfghjkl")
        XCTAssertEqual(hints.fontSize, 12)
        XCTAssertEqual(hints.apps, [])
    }

    func testTheSectionSurvivesARoundTrip() throws {
        let source = Data((
            "return { hints = { characters = 'qwerty', fontSize = 16, "
                + "apps = { { bundleId = 'com.example.Mail', addRoles = { 'AXGroup' } } } } }"
        ).utf8)
        let export = try SettingsLuauFixture.decode(source)
        XCTAssertEqual(export.hints.characters, "qwerty")
        XCTAssertEqual(export.hints.fontSize, 16)
        XCTAssertEqual(export.hints.apps.map(\.bundleId), ["com.example.Mail"])
        XCTAssertEqual(export.hints.apps.map(\.addRoles), [["AXGroup"]])
        XCTAssertEqual(export.hints.apps.map(\.removeRoles), [[]])

        var changed = export
        changed.hints.characters = "zxcvbn"
        changed.hints.apps[0].removeRoles = ["AXLink"]
        changed.hints.apps.append(HintAppRule(bundleId: "com.example.Notes", addRoles: [], removeRoles: ["AXCell"]))
        let saved = try SettingsLuauFixture.decode(SettingsLuauFixture.editing(source, to: changed)).hints
        XCTAssertEqual(saved.characters, "zxcvbn")
        XCTAssertEqual(saved.apps.map(\.bundleId), ["com.example.Mail", "com.example.Notes"])
        XCTAssertEqual(saved.apps.map(\.removeRoles), [["AXLink"], ["AXCell"]])
    }

    func testBadCharactersGiveTheDefault() throws {
        for bad in ["abc", "aabcdef", "asdfgh1", "ásdfgh", "aAsdfg", "abcdefghijklmnopqrstuvwxyza"] {
            XCTAssertEqual(try decode("characters = '\(bad)'").characters, "asdfghjkl", bad)
        }
        XCTAssertEqual(try decode("characters = 'abcdef'").characters, "abcdef")
        XCTAssertEqual(try decode("characters = 'QWERTY'").characters, "qwerty")
    }

    func testFontSizeStaysInItsRange() throws {
        XCTAssertEqual(try decode("fontSize = 4").fontSize, 8)
        XCTAssertEqual(try decode("fontSize = 99").fontSize, 24)
    }

    func testTheStoreSavesAndLoadsTheSection() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func store() -> SettingsStore {
            SettingsStore(
                persistence: SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false),
                runtimeState: RuntimeStateStore(directory: directory, deferSaves: false)
            )
        }
        let first = store()
        first.hints.characters = "qwerty"
        first.hints.fontSize = 18
        first.hints.apps = [HintAppRule(bundleId: "com.example.Mail", addRoles: ["AXGroup"], removeRoles: [])]

        let second = store()
        XCTAssertEqual(second.hints.hintCharacters, Array("qwerty"))
        XCTAssertEqual(second.hints.fontSize, 18)
        XCTAssertEqual(second.hints.apps, first.hints.apps)
    }

    func testRoleNamesComeFromACommaSeparatedText() {
        XCTAssertEqual(HintSettingsCard.roleNames(" AXGroup, AXImage ,,AXGroup "), ["AXGroup", "AXImage"])
        XCTAssertEqual(HintSettingsCard.roleNames("  "), [])
    }
}
