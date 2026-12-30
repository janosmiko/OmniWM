// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import OmniWMAutomation
import OmniWMIPC

extension WMController {
    func performKeyboardModeCommand(_ command: IPCKeyboardModeCommand) -> ExternalCommandResult {
        hotkeys.performKeyboardModeCommand(command) ? .executed : .noChange
    }

    func updateKeyboardModeSettings() {
        hotkeys.configureKeyboardModes(settings.keyboardModes.export())
    }

    func keyboardModeDidChange(_ newKind: KeyboardModeKind) {
        if newKind == .hints {
            hintController.isCapturing = true
        } else if hintController.isCapturing {
            hintController.captureDidEnd()
        }
        // The bar, the border, the indicator and scripts see hint mode as normal mode.
        let kind = newKind == .hints ? .normal : newKind
        guard kind != keyboardModeKind || kind == .named else { return }
        if keyboardModeKind != kind {
            keyboardModeKind = kind
            surfaceReconciler.noteBordersAndBarsChanged()
        }
        refreshStatusBar()
        refreshKeyboardModeIndicator()
        if scriptModeObserver != nil {
            ConfigScriptEventObservers.modeChanged(kind, controller: self)
        }
    }

    func endKeyboardModeForLockScreen() {
        hotkeys.cancelArmedKeyboardMode()
        // After a choice the capture is over, but the click can still wait.
        hintController.end()
    }

    var keyboardModeName: String? {
        hotkeys.activeNamedKeyMode?.name
    }

    func refreshKeyboardModeIndicator() {
        guard keyboardModeKind != .normal else {
            keyboardModeIndicator.hide()
            return
        }
        let named = hotkeys.activeNamedKeyMode
        let entries = keyboardModeKind == .paused ? [] : named?.entries ?? hotkeys.keyboardModeTable.entries
        let guide = entries.map {
            KeyboardModeGuideEntry(
                key: $0.binding.displayString,
                title: keyboardModeIndicator.commandLabels[KeyboardModeLabelKey(
                    modeID: named?.id,
                    binding: $0.binding
                )] ?? $0.command.displayName
            )
        }
        keyboardModeIndicator.show(
            kind: keyboardModeKind,
            name: named?.name,
            guide: guide,
            monitors: workspaceManager.monitors,
            interactionMonitorId: monitorForInteraction()?.id
        )
    }
}
