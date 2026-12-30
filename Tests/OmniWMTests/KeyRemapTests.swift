// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import AppKit
import Carbon
@testable import OmniWM
import XCTest

@MainActor
final class KeyRemapTests: XCTestCase {
    private let spark = "com.readdle.SparkDesktop-setapp"
    private let keyN = UInt32(kVK_ANSI_N)
    private let down = UInt32(kVK_DownArrow)
    private let control = CGEventFlags(rawValue: CGEventFlags.maskControl.rawValue | UInt64(NX_DEVICELCTLKEYMASK))

    private var tapEnabled = true

    private func rule(apps: [String]) -> KeyRemap {
        KeyRemap(
            from: KeyBinding(keyCode: keyN, modifiers: UInt32(controlKey)),
            to: KeyBinding(keyCode: down, modifiers: 0),
            apps: apps
        )
    }

    private func center(apps: [String], frontmost: String?) -> HotkeyCenter {
        var port: CFMachPort?
        let center = HotkeyCenter(tapOverride: HotkeyTapOperations(
            create: { _, _, _ in
                port = CFMachPortCreate(kCFAllocatorDefault, nil, nil, nil)
                return port
            },
            isEnabled: { [unowned self] _ in tapEnabled },
            setEnabled: { [unowned self] _, enabled in tapEnabled = enabled }
        ))
        center.updateKeyRemaps([rule(apps: apps)])
        center.setFrontmostApp(frontmost)
        center.start()
        addTeardownBlock { @MainActor in center.stop() }
        return center
    }

    private func send(
        _ code: UInt32, _ type: CGEventType, flags: CGEventFlags = [], isRepeat: Bool = false, to center: HotkeyCenter
    ) throws -> CGEvent {
        let event = try XCTUnwrap(CGEvent(
            keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type == .keyDown
        ))
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        return try XCTUnwrap(center.handleHyperTriggerEvent(type: type, event: event)).takeUnretainedValue()
    }

    private func code(_ event: CGEvent) -> UInt32 {
        UInt32(event.getIntegerValueField(.keyboardEventKeycode))
    }

    func testAListedAppGetsTheTargetKeyWithoutTheSourceModifier() throws {
        let center = center(apps: [spark], frontmost: spark)
        let event = try send(keyN, .keyDown, flags: control, to: center)
        XCTAssertEqual(code(event), down)
        XCTAssertEqual(event.flags.rawValue & control.rawValue, 0)
        let seen = try XCTUnwrap(NSEvent(cgEvent: event))
        XCTAssertEqual(seen.specialKey, .downArrow)
        XCTAssertTrue(seen.modifierFlags.isSuperset(of: [.numericPad, .function]))
    }

    func testOtherAppsAndOtherModifiersKeepTheKey() throws {
        let other = center(apps: [spark], frontmost: "com.apple.TextEdit")
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: other)), keyN)
        let unknown = center(apps: [spark], frontmost: nil)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: unknown)), keyN)
        let listed = center(apps: [spark], frontmost: spark)
        XCTAssertEqual(code(try send(keyN, .keyDown, to: listed)), keyN)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: [control, .maskShift], to: listed)), keyN)
    }

    func testAnEmptyAppListMeansEveryApp() throws {
        let center = center(apps: [], frontmost: nil)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), down)
    }

    func testRepeatsAndReleaseKeepTheTargetAfterControlAndTheAppChange() throws {
        let center = center(apps: [spark], frontmost: spark)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), down)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, isRepeat: true, to: center)), down)
        center.setFrontmostApp("com.apple.TextEdit")
        XCTAssertEqual(code(try send(keyN, .keyDown, isRepeat: true, to: center)), down)
        XCTAssertEqual(code(try send(keyN, .keyUp, to: center)), down)
        XCTAssertEqual(code(try send(keyN, .keyUp, to: center)), keyN)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), keyN)
    }

    func testAKeyHeldBeforeTheAppSwitchDoesNotStartARemap() throws {
        let center = center(apps: [spark], frontmost: "com.apple.TextEdit")
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), keyN)
        center.setFrontmostApp(spark)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, isRepeat: true, to: center)), keyN)
        XCTAssertEqual(code(try send(keyN, .keyUp, to: center)), keyN)
    }

    func testRecordingAShortcutStopsNewRemaps() throws {
        let center = center(apps: [], frontmost: spark)
        center.setCommandHotkeysSuspended(true)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), keyN)
    }

    func testADisabledTapForgetsHeldKeys() throws {
        let center = center(apps: [spark], frontmost: spark)
        _ = try send(keyN, .keyDown, flags: control, to: center)
        center.resetTransientInputState()
        XCTAssertEqual(code(try send(keyN, .keyUp, to: center)), keyN)
    }

    func testRulesKeepTheTapInstalledAndTheirRemovalReleasesIt() {
        let center = center(apps: [spark], frontmost: spark)
        XCTAssertTrue(center.keyboardTapRequiredOutsideModes)
        XCTAssertNotNil(center.hyperTriggerTap)
        center.updateKeyRemaps([])
        XCTAssertFalse(center.keyboardTapRequiredOutsideModes)
    }

    func testARuleForTheAppWinsOverARuleForEveryApp() throws {
        let center = center(apps: [], frontmost: spark)
        let up = UInt32(kVK_UpArrow)
        var specific = rule(apps: [spark.uppercased()])
        specific.to = KeyBinding(keyCode: up, modifiers: 0)
        center.updateKeyRemaps([rule(apps: []), specific])
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), up)
    }

    func testPausedShortcutsStopNewRemaps() throws {
        let center = center(apps: [], frontmost: spark)
        center.performKeyboardModeCommand(.togglePause)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), keyN)
        center.performKeyboardModeCommand(.togglePause)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), down)
    }

    func testAnOpenPaletteKeepsItsOwnShortcuts() throws {
        let center = center(apps: [], frontmost: spark)
        center.setPaletteShortcutChords([rule(apps: []).from])
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), keyN)
        center.setPaletteShortcutChords([])
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), down)
    }

    func testTheTapStaysOnUntilARemappedKeyGoesUp() throws {
        let center = center(apps: [], frontmost: spark)
        _ = try send(keyN, .keyDown, flags: control, to: center)
        center.updateKeyRemaps([])
        XCTAssertTrue(tapEnabled)
        XCTAssertEqual(code(try send(keyN, .keyUp, to: center)), down)
        XCTAssertFalse(tapEnabled)
    }

    func testAnUnfinishedRuleDoesNothing() throws {
        let center = center(apps: [], frontmost: spark)
        var draft = rule(apps: [])
        draft.to = .unassigned
        center.updateKeyRemaps([draft])
        XCTAssertFalse(center.keyboardTapRequiredOutsideModes)
        XCTAssertEqual(code(try send(keyN, .keyDown, flags: control, to: center)), keyN)
    }
}

@MainActor
final class KeyRemapConfigurationTests: XCTestCase {
    private let source = "return { keyRemaps = { { from = 'Control+N', to = 'Down Arrow', apps = { 'com.example.Mail' } }, "
        + "{ from = 'Control+P', to = 'Up Arrow' } } }"

    private func evaluate(_ text: String) async throws -> ConfigScriptEvaluation {
        try await ConfigScriptLoader().evaluate(
            Data(text.utf8), hyperMask: HyperKeyModifiers.default.carbonMask
        )
    }

    func testSettingsFileRulesSurviveARoundTrip() throws {
        let export = try SettingsLuauFixture.decode(Data(source.utf8))
        XCTAssertEqual(export.keyRemaps.map(\.from.humanReadableString), ["Control+N", "Control+P"])
        XCTAssertEqual(export.keyRemaps.map(\.to.keyCode), [UInt32(kVK_DownArrow), UInt32(kVK_UpArrow)])
        XCTAssertEqual(export.keyRemaps.map(\.apps), [["com.example.Mail"], []])

        var changed = export
        changed.keyRemaps[1].apps = ["com.example.Notes"]
        let saved = try SettingsLuauFixture.editing(Data(source.utf8), to: changed)
        XCTAssertEqual(try SettingsLuauFixture.decode(saved).keyRemaps.map(\.apps), changed.keyRemaps.map(\.apps))
        XCTAssertEqual(SettingsExport.defaults().keyRemaps, [])
    }

    func testAnInvalidChordRejectsTheSettingsFile() {
        let text = "return { keyRemaps = { { from = 'Control+Nowhere', to = 'Down Arrow' } } }"
        XCTAssertThrowsError(try SettingsLuauFixture.decode(Data(text.utf8)))
    }

    func testTheScriptDeclaresRemaps() async throws {
        let result = try await evaluate(
            "omniwm.keymap.remap('Control+N', 'Down Arrow', { apps = { 'com.example.Mail' } })\n"
                + "omniwm.keymap.remap('Control+P', 'Up Arrow')"
        )
        XCTAssertEqual(result.remaps.map(\.from.humanReadableString), ["Control+N", "Control+P"])
        XCTAssertEqual(result.remaps.map(\.to.keyCode), [UInt32(kVK_DownArrow), UInt32(kVK_UpArrow)])
        XCTAssertEqual(result.remaps.map(\.apps), [["com.example.Mail"], []])
    }

    func testTheScriptRejectsBadRemaps() async throws {
        let cases = [
            ("omniwm.keymap.remap('Control+N')", "expects a chord, the chord to send"),
            ("omniwm.keymap.remap('Control+Nowhere', 'Down Arrow')", "Invalid keyboard chord"),
            ("omniwm.keymap.remap('Control+N', 'Unassigned')", "Invalid keyboard chord"),
            ("omniwm.keymap.remap('Control+N', 'Down Arrow', { app = 'x' })", "expected apps"),
            ("omniwm.keymap.remap('Control+N', 'Down Arrow', { apps = 'x' })", "dense list of bundle ID"),
            ("omniwm.keymap.remap('Control+N', 'Down Arrow', { apps = {} })", "apps is empty")
        ]
        for (script, message) in cases {
            do {
                _ = try await evaluate(script)
                XCTFail("Expected a rejection: \(script)")
            } catch let error as ConfigScriptError {
                XCTAssertTrue(error.message.contains(message), error.message)
                XCTAssertEqual(error.line, 1, script)
            }
        }
    }

    func testScriptRulesComeBeforeSettingsRulesUntilTheScriptStops() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = SettingsStore(
            persistence: SettingsFilePersistence(directory: directory, startWatching: false, deferSaves: false),
            runtimeState: RuntimeStateStore(directory: directory, deferSaves: false),
            autosaveEnabled: false
        )
        let up = try XCTUnwrap(KeySymbolMapper.fromHumanReadable("Up Arrow"))
        let down = try XCTUnwrap(KeySymbolMapper.fromHumanReadable("Down Arrow"))
        let chord = try XCTUnwrap(KeySymbolMapper.fromHumanReadable("Control+N"))
        settings.keyRemaps = [KeyRemap(from: chord, to: up)]
        let controller = WMController(settings: settings)
        controller.updateHotkeyBindings(settings.hotkeyBindings)
        XCTAssertEqual(controller.hotkeys.keyRemapper.rules.map(\.to), [up])

        let file = directory.appendingPathComponent("init.luau")
        try Data("omniwm.keymap.remap('Control+N', 'Down Arrow')".utf8).write(to: file)
        controller.startConfigScript(at: file)
        let script = try XCTUnwrap(controller.configScript)
        let loaded = expectation(description: "Load init.luau")
        loaded.assertForOverFulfill = false
        script.onReloadProcessed = { loaded.fulfill() }
        await fulfillment(of: [loaded], timeout: failureBound)
        XCTAssertEqual(controller.hotkeys.keyRemapper.rules.map(\.to), [down, up])

        settings.keyRemaps = []
        controller.updateKeyRemaps()
        XCTAssertEqual(controller.hotkeys.keyRemapper.rules.map(\.to), [down])
        controller.stopConfigScript()
        XCTAssertEqual(controller.hotkeys.keyRemapper.rules, [])
    }
}
