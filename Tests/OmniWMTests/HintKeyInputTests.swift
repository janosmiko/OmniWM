// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Carbon
@testable import OmniWM
import OmniWMIPC
import XCTest

extension HintKeyDecoder {
    fileprivate static let latin = HintKeyDecoder(
        plain: map([kVK_ANSI_A: "a", kVK_ANSI_S: "s", kVK_ANSI_J: "j", kVK_ANSI_7: "7", kVK_LeftArrow: "\u{1C}"]),
        shifted: map([kVK_ANSI_A: "A", kVK_ANSI_S: "S", kVK_ANSI_J: "J", kVK_ANSI_7: "/", kVK_LeftArrow: "\u{1C}"]),
        fallback: [:], characters: ["a", "s"]
    )

    fileprivate static func map(_ keys: [Int: Unicode.Scalar]) -> [UInt16: UInt16] {
        Dictionary(uniqueKeysWithValues: keys.map { (UInt16($0.key), UInt16($0.value.value)) })
    }
}

@MainActor
final class HintKeyInputTests: XCTestCase {
    private let keyA = UInt32(kVK_ANSI_A)
    private let keyJ = UInt32(kVK_ANSI_J)
    private let backspace = UInt32(kVK_Delete)
    private let escape = UInt32(kVK_Escape)
    private let tab = UInt32(kVK_Tab)
    private let hintChord = KeyBinding(keyCode: UInt32(kVK_ANSI_H), modifiers: UInt32(cmdKey | controlKey))

    private var tapEnabled = false
    private var keys: [HintSession.Key?] = []
    private var kinds: [KeyboardModeKind] = []
    private var invocations: [HotkeyInvocation] = []

    private let latin = HintKeyDecoder.latin

    private func hintBinding(_ chord: KeyBinding? = nil) -> HotkeyBinding {
        HotkeyBinding(id: "showHints", command: .showHints(.left), binding: chord ?? hintChord)
    }

    private func center(bindings: [HotkeyBinding]? = nil, hasTap: Bool = true) -> HotkeyCenter {
        let center = HotkeyCenter(tapOverride: HotkeyTapOperations(
            create: { _, _, _ in hasTap ? CFMachPortCreate(kCFAllocatorDefault, nil, nil, nil) : nil },
            isEnabled: { [unowned self] _ in tapEnabled },
            setEnabled: { [unowned self] _, enabled in tapEnabled = enabled }
        ))
        center.carbonRegistrations.syntheticRegistrationCounts = .init()
        center.onHintKey = { [unowned self] in keys.append($0) }
        center.onKeyboardModeChange = { [unowned self] in kinds.append($0) }
        center.onCommand = { [unowned self] in invocations.append($0) }
        center.updateBindings(bindings ?? [hintBinding()], systemHyperTrigger: .none)
        center.start()
        addTeardownBlock { @MainActor in center.stop() }
        return center
    }

    private func hinting(bindings: [HotkeyBinding]? = nil) -> HotkeyCenter {
        let center = center(bindings: bindings)
        XCTAssertTrue(center.beginHintCapture(decoder: latin))
        return center
    }

    private func send(
        _ code: UInt32, _ type: CGEventType = .keyDown, flags: CGEventFlags = [], isRepeat: Bool = false,
        to center: HotkeyCenter
    ) throws -> CGEvent? {
        let event = try XCTUnwrap(CGEvent(
            keyboardEventSource: nil, virtualKey: CGKeyCode(code), keyDown: type != .keyUp
        ))
        event.type = type
        event.flags = flags
        event.setIntegerValueField(.keyboardEventAutorepeat, value: isRepeat ? 1 : 0)
        return center.handleHyperTriggerEvent(type: type, event: event)?.takeUnretainedValue()
    }

    func testOnlyAHintShortcutCreatesTheTap() {
        XCTAssertNil(center(bindings: []).hyperTriggerTap)
        XCTAssertNil(center(bindings: [hintBinding(.unassigned)]).hyperTriggerTap)

        let center = center()
        XCTAssertNotNil(center.hyperTriggerTap)
        XCTAssertFalse(tapEnabled)
        XCTAssertTrue(center.beginHintCapture(decoder: latin))
        XCTAssertTrue(tapEnabled)
        center.endHintCapture()
        XCTAssertFalse(tapEnabled)
        XCTAssertEqual(kinds, [.hints, .normal])
    }

    func testATapFailureShowsARegistrationError() {
        let center = center(hasTap: false)
        XCTAssertEqual(center.registrationFailures, [.showHints(.left): .eventTapUnavailable])
        XCTAssertEqual(center.carbonRegistrations.registeredCommands, [])
        XCTAssertFalse(center.beginHintCapture(decoder: latin))
        XCTAssertEqual(center.keyboardModeKind, .normal)
    }

    func testPlainKeysAreConsumed() throws {
        let center = hinting()
        center.onHintKey = nil
        XCTAssertNil(try send(keyA, to: center))
        XCTAssertNil(try send(keyA, .keyUp, to: center))
        center.onHintKey = { [unowned self] in keys.append($0) }

        let presses: [(UInt32, CGEventFlags)] = [
            (keyA, []), (keyA, .maskShift), (UInt32(kVK_LeftArrow), [.maskNumericPad, .maskSecondaryFn]),
            (UInt32(kVK_F5), .maskSecondaryFn), (keyJ, .maskAlphaShift), (escape, []), (tab, []),
            (UInt32(kVK_Return), []), (UInt32(kVK_ANSI_KeypadEnter), .maskNumericPad), (backspace, [])
        ]
        for (code, flags) in presses {
            XCTAssertNil(try send(code, flags: flags, to: center))
            XCTAssertNil(try send(code, .keyUp, flags: flags, to: center))
        }
        XCTAssertEqual(keys, [
            .character("a"), .character("a"), nil, nil, nil, .escape, .tab, .returnKey, .returnKey, .backspace
        ])
        XCTAssertNotNil(try send(UInt32(kVK_Shift), .flagsChanged, flags: .maskShift, to: center))
        XCTAssertNotNil(try send(UInt32(kVK_Command), .flagsChanged, flags: .maskCommand, to: center))
        XCTAssertEqual(kinds, [.hints])
        XCTAssertEqual(invocations, [])
        XCTAssertFalse(center.heldTapKeys.hasSuppressedKeys)
    }

    func testAFunctionKeyShortcutIsOnlyAKeyInHintMode() throws {
        let functionKey = KeyBinding(keyCode: UInt32(kVK_F5), modifiers: 0)
        let center = hinting(bindings: [
            hintBinding(), HotkeyBinding(id: "focus.left", command: .focus(.left), binding: functionKey)
        ])
        XCTAssertNil(try send(functionKey.keyCode, flags: .maskSecondaryFn, to: center))
        XCTAssertEqual(center.keyboardModeKind, .hints)
    }

    func testChordsEndTheModeAndPass() throws {
        for flags in [CGEventFlags.maskCommand, .maskControl, .maskAlternate, [.maskCommand, .maskShift]] {
            kinds = []
            let center = hinting()
            let event = try XCTUnwrap(try send(keyA, flags: flags, to: center))
            XCTAssertEqual(event.flags, flags)
            XCTAssertEqual(kinds, [.hints, .normal])
            XCTAssertNotNil(try send(keyA, .keyUp, flags: flags, to: center))
        }
        XCTAssertEqual(keys, [])
    }

    func testAChordReachesASidedShortcutAndARemap() throws {
        let leftCommand = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | UInt64(NX_DEVICELCMDKEYMASK))
        let sided = KeyBinding(
            keyCode: keyA, modifiers: UInt32(cmdKey), sidedModifiers: SidedModifiers(left: UInt32(cmdKey))
        )
        let center = hinting(bindings: [hintBinding(sided)])
        center.updateKeyRemaps([KeyRemap(
            from: KeyBinding(keyCode: keyJ, modifiers: UInt32(cmdKey)), to: KeyBinding(keyCode: keyA, modifiers: 0)
        )])
        XCTAssertNil(try send(keyA, flags: leftCommand, to: center))
        XCTAssertEqual(invocations.map(\.command), [.showHints(.left)])
        XCTAssertEqual(kinds, [.hints, .normal])

        XCTAssertTrue(center.beginHintCapture(decoder: latin))
        XCTAssertNil(try send(keyA, flags: leftCommand, isRepeat: true, to: center))
        XCTAssertNil(try send(keyA, .keyUp, to: center))
        XCTAssertEqual(center.keyboardModeKind, .hints)
        XCTAssertEqual(invocations.count, 1)

        let remapped = try XCTUnwrap(try send(keyJ, flags: leftCommand, to: center))
        XCTAssertEqual(remapped.getIntegerValueField(.keyboardEventKeycode), Int64(keyA))
        XCTAssertEqual(center.keyboardModeKind, .normal)
    }

    func testTheWindowSwitcherStartsFromHintMode() throws {
        let center = hinting()
        center.windowSwitcherEnabled = true
        var actions: [WindowSwitcherAction] = []
        center.onWindowSwitcherAction = { action, _ in actions.append(action) }

        XCTAssertNil(try send(tab, flags: .maskCommand, to: center))
        XCTAssertNil(try send(tab, .keyUp, flags: .maskCommand, to: center))
        XCTAssertNotNil(try send(UInt32(kVK_Command), .flagsChanged, to: center))

        guard case .begin? = actions.first else { return XCTFail("The window switcher did not start") }
        XCTAssertEqual(actions.dropFirst(), [.commit])
        XCTAssertEqual(kinds, [.hints, .normal])
        XCTAssertEqual(keys, [])
    }

    func testAWindowSwitcherSessionFromACommandEndsHintMode() {
        let center = hinting()
        XCTAssertNil(center.beginExternalWindowSwitcherSession(holding: .maskCommand) { _, _, _, _, _, _ in nil })
        XCTAssertEqual(center.keyboardModeKind, .hints)

        XCTAssertNotNil(center.beginExternalWindowSwitcherSession(holding: .maskCommand) { _, _, _, _, _, _ in
            CFMachPortCreate(kCFAllocatorDefault, nil, nil, nil)
        })
        XCTAssertTrue(center.windowSwitcherInput.isActive)
        XCTAssertEqual(kinds, [.hints, .normal])
    }

    func testBackspaceRepeats() throws {
        let center = hinting()
        for code in [backspace, keyA] {
            XCTAssertNil(try send(code, to: center))
            XCTAssertNil(try send(code, isRepeat: true, to: center))
            XCTAssertNil(try send(code, .keyUp, to: center))
        }
        XCTAssertEqual(keys, [.backspace, .backspace, .character("a")])
    }

    func testAKeyThatIsDownAtTheStart() throws {
        let center = center()
        for code in [hintChord.keyCode, backspace] {
            XCTAssertNotNil(try send(code, flags: .maskCommand, to: center))
        }
        XCTAssertTrue(center.beginHintCapture(decoder: latin))
        for code in [hintChord.keyCode, backspace] {
            XCTAssertNil(try send(code, flags: .maskCommand, isRepeat: true, to: center))
            XCTAssertNil(try send(code, isRepeat: true, to: center))
            XCTAssertNotNil(try send(code, .keyUp, to: center))
        }
        XCTAssertEqual(center.keyboardModeKind, .hints)
        XCTAssertEqual(keys, [])
    }

    func testAKeyThatIsDownAtTheEnd() throws {
        let center = hinting()
        center.onHintKey = { [unowned center] _ in center.endHintCapture() }
        XCTAssertNil(try send(keyA, to: center))
        XCTAssertEqual(center.keyboardModeKind, .normal)
        XCTAssertTrue(tapEnabled)
        XCTAssertNil(try send(keyA, isRepeat: true, to: center))
        XCTAssertNil(try send(keyA, .keyUp, to: center))
        XCTAssertFalse(tapEnabled)
        XCTAssertNotNil(try send(keyA, to: center))
        XCTAssertNotNil(try send(keyA, .keyUp, to: center))
    }

    func testAChordWhileAPlainKeyIsHeld() throws {
        let center = hinting()
        for code in [keyA, keyJ] {
            XCTAssertNil(try send(code, to: center))
        }
        XCTAssertNil(try send(keyJ, .keyUp, to: center))
        let chordKey = UInt32(kVK_ANSI_C)
        XCTAssertNotNil(try send(chordKey, flags: .maskCommand, to: center))
        XCTAssertNotNil(try send(chordKey, .keyUp, flags: .maskCommand, to: center))
        XCTAssertEqual(center.keyboardModeKind, .normal)
        XCTAssertTrue(tapEnabled)
        XCTAssertNil(try send(keyA, .keyUp, to: center))
        XCTAssertFalse(tapEnabled)
        XCTAssertEqual(keys, [.character("a"), nil])
    }

    func testALateDisableEventKeepsANewHintMode() throws {
        let center = hinting()
        center.endHintCapture()
        XCTAssertTrue(center.beginHintCapture(decoder: latin))
        XCTAssertNil(try send(keyA, to: center))
        XCTAssertNotNil(try send(0, .tapDisabledByUserInput, to: center))
        XCTAssertEqual(kinds, [.hints, .normal, .hints])
        XCTAssertNil(try send(keyA, .keyUp, to: center))
    }

    func testRemapsDoNotApply() throws {
        let center = center()
        center.updateKeyRemaps([
            KeyRemap(from: KeyBinding(keyCode: keyA, modifiers: 0), to: KeyBinding(keyCode: escape, modifiers: 0))
        ])
        let before = try XCTUnwrap(try send(keyA, to: center))
        XCTAssertEqual(before.getIntegerValueField(.keyboardEventKeycode), Int64(escape))
        XCTAssertTrue(center.beginHintCapture(decoder: latin))
        let release = try XCTUnwrap(try send(keyA, .keyUp, to: center))
        XCTAssertEqual(release.getIntegerValueField(.keyboardEventKeycode), Int64(escape))

        XCTAssertNil(try send(keyA, to: center))
        XCTAssertNil(try send(keyA, .keyUp, to: center))
        XCTAssertEqual(keys, [.character("a")])
    }

    func testSecureInputPauseAndLockBlockTheStart() {
        let controller = InputControllerTestSupport.controller(for: self)
        let center = center()
        center.isKeyboardModeArmingBlocked = controller.hotkeys.isKeyboardModeArmingBlocked
        var isSecure = true
        controller.secureInputMonitor.secureInputStateProviderForTests = { isSecure }
        controller.secureInputMonitor.start { _ in }
        defer { controller.secureInputMonitor.stop() }
        XCTAssertFalse(center.beginHintCapture(decoder: latin))
        isSecure = false
        controller.secureInputMonitor.refresh()

        controller.isLockScreenActive = true
        XCTAssertFalse(center.beginHintCapture(decoder: latin))
        controller.isLockScreenActive = false

        XCTAssertTrue(center.performKeyboardModeCommand(.togglePause))
        XCTAssertFalse(center.beginHintCapture(decoder: latin))
        XCTAssertEqual(center.keyboardModeKind, .paused)
        XCTAssertTrue(center.performKeyboardModeCommand(.togglePause))

        center.setCommandHotkeysSuspended(true)
        XCTAssertFalse(center.beginHintCapture(decoder: latin))
        center.setCommandHotkeysSuspended(false)
        XCTAssertTrue(center.beginHintCapture(decoder: latin))
    }

    func testSecureInputAndADisabledTapEndTheMode() throws {
        for type in [CGEventType.tapDisabledByTimeout, .tapDisabledByUserInput] {
            kinds = []
            let center = hinting()
            tapEnabled = false
            XCTAssertNotNil(try send(keyA, type, to: center))
            XCTAssertEqual(kinds, [.hints, .normal])
        }
        let controller = InputControllerTestSupport.controller(for: self)
        for end in [
            { controller.hotkeys.resetTransientInputState() }, { controller.isLockScreenActive = true }
        ] {
            controller.hotkeys.setKeyboardMode(.hints)
            XCTAssertTrue(controller.hintController.isCapturing)
            end()
            XCTAssertEqual(controller.hotkeys.keyboardModeKind, .normal)
            XCTAssertFalse(controller.hintController.isCapturing)
        }
    }
}

extension HintKeyInputTests {
    func testOtherConsumersDoNotSeeHintMode() {
        let controller = InputControllerTestSupport.controller(for: self)
        defer { controller.keyboardModeIndicator.destroy() }
        var modes: [ConfigScriptEventPayload] = []
        let observers = ConfigScriptEventObservers(controller: controller, kinds: [.keybindsSubmap]) {
            modes.append($1)
        }
        defer { observers.stop() }

        controller.hotkeys.setKeyboardMode(.hints)
        XCTAssertEqual(controller.hotkeys.keyboardModeKind, .hints)
        XCTAssertTrue(controller.hintController.isCapturing)
        XCTAssertEqual(controller.keyboardModeKind, .normal)
        XCTAssertEqual(controller.keyboardModeIndicator.kind, .normal)

        controller.hotkeys.endHintCapture()
        XCTAssertFalse(controller.hintController.isCapturing)
        XCTAssertEqual(controller.keyboardModeKind, .normal)
        XCTAssertEqual(modes, [])
    }

    func testHintModeEndsAnotherModeForItsConsumers() {
        let controller = InputControllerTestSupport.controller(for: self)
        var modes: [ConfigScriptEventPayload] = []
        let observers = ConfigScriptEventObservers(controller: controller, kinds: [.keybindsSubmap]) {
            modes.append($1)
        }
        defer { observers.stop() }
        controller.hotkeys.keyboardModeInput.state = .window
        controller.keyboardModeKind = .window

        controller.hotkeys.setKeyboardMode(.hints)
        XCTAssertEqual(controller.keyboardModeKind, .normal)
        controller.hotkeys.endHintCapture()
        XCTAssertEqual(modes, [ConfigScriptEventPayload(name: KeyboardModeKind.normal.rawValue)])
    }

    func testTheCenterDecodesForTheSearch() throws {
        let center = hinting()
        var isSearching = false
        center.isHintSearching = { isSearching }
        XCTAssertNil(try send(keyJ, to: center))
        isSearching = true
        XCTAssertNil(try send(keyJ, flags: .maskShift, to: center))
        XCTAssertEqual(keys, [nil, .character("J")])
    }
}

@MainActor
final class HintKeyDecoderTests: XCTestCase {
    func testSlashWithShift() {
        let latin = HintKeyDecoder.latin
        let seven = UInt16(kVK_ANSI_7)
        XCTAssertEqual(latin.key(keyCode: seven, shift: true, searching: false), .character("/"))
        XCTAssertNil(latin.key(keyCode: seven, shift: false, searching: false))
        XCTAssertEqual(latin.key(keyCode: seven, shift: false, searching: true), .character("7"))
        XCTAssertEqual(latin.key(keyCode: UInt16(kVK_ANSI_S), shift: true, searching: false), .character("s"))
        XCTAssertEqual(latin.key(keyCode: UInt16(kVK_ANSI_S), shift: true, searching: true), .character("S"))
        XCTAssertNil(latin.key(keyCode: UInt16(kVK_LeftArrow), shift: false, searching: true))
    }

    func testAFallbackLayoutGivesTheLabels() {
        let decoder = HintKeyDecoder(
            plain: HintKeyDecoder.map([kVK_ANSI_A: "ф", kVK_ANSI_S: "ы", kVK_ANSI_Slash: "."]),
            shifted: HintKeyDecoder.map([kVK_ANSI_A: "Ф", kVK_ANSI_S: "Ы", kVK_ANSI_Backslash: "/"]),
            fallback: HintKeyDecoder.map([kVK_ANSI_A: "a", kVK_ANSI_S: "s", kVK_ANSI_Slash: "/"]),
            characters: ["a", "s"]
        )
        let keyA = UInt16(kVK_ANSI_A)
        XCTAssertEqual(decoder.key(keyCode: keyA, shift: false, searching: false), .character("a"))
        XCTAssertEqual(decoder.key(keyCode: keyA, shift: true, searching: false), .character("a"))
        XCTAssertEqual(decoder.key(keyCode: keyA, shift: false, searching: true), .character("ф"))
        XCTAssertEqual(decoder.key(keyCode: keyA, shift: true, searching: true), .character("Ф"))
        let slashes = [(kVK_ANSI_Slash, false), (kVK_ANSI_Backslash, true)]
        for (code, shift) in slashes {
            XCTAssertEqual(decoder.key(keyCode: UInt16(code), shift: shift, searching: false), .character("/"))
        }
    }

    func testTheCurrentLayoutCanTypeTheDefaultLabels() {
        let characters = Array("asdfghjkl")
        let decoder = HintKeyDecoder.current(characters: characters)
        let typed = (UInt16(0) ..< 128).compactMap { decoder.key(keyCode: $0, shift: false, searching: false) }
        for character in characters {
            XCTAssertTrue(typed.contains(.character(character)))
        }
        let ascii = KeyboardLayoutKeyCode.charactersByKeyCode(shift: true, asciiCapable: true)
        XCTAssertTrue(ascii.values.contains(KeyboardLayoutKeyCode.letter("A")))
        XCTAssertFalse(ascii.values.contains(KeyboardLayoutKeyCode.letter("a")))
    }
}
