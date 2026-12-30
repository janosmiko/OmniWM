// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

extension SettingsControlContext {
    func editRemaps(_ name: String, field mark: SettingsFieldMark, _ edit: (inout [KeyRemap]) -> Void) {
        var next = settings.keyRemaps
        edit(&next)
        guard next != settings.keyRemaps else { return }
        let field = everywhere(settings, \.keyRemaps, field: mark) { [controller] in controller.updateKeyRemaps() }
        withUndoName(name).choose(next, in: field)
    }
}

struct KeyRemapCard: View {
    private struct Recording: Equatable {
        let id: UUID
        let isSource: Bool
    }

    let context: SettingsControlContext
    @State private var recording: Recording?
    @State private var apps: [RunningAppInfo] = []

    private var scriptRemaps: [KeyRemap] {
        context.controller.configScript?.acceptedRemaps ?? []
    }

    var body: some View {
        SettingsCard(title: "Key remaps", icon: "arrow.left.arrow.right", tint: .mint) {
            SettingsCaption("Send another key when you press a shortcut, in every app or only in the apps you choose.")
            ForEach(context.settings.keyRemaps) { remap in
                row(remap)
                Divider()
            }
            Button("Add Remap", systemImage: "plus") {
                let remap = KeyRemap(from: .unassigned, to: .unassigned)
                edit("Add Remap", field: .init(.keyRemaps)) { $0.append(remap) }
                if context.settings.keyRemaps.contains(remap) { record(remap.id, isSource: true) }
            }
            .settingsField(.keyRemaps)
            if !scriptRemaps.isEmpty {
                Divider()
                Text("From scripts").fontWeight(.medium)
                ForEach(scriptRemaps.indices, id: \.self) { index in
                    let remap = scriptRemaps[index]
                    LabeledContent(
                        "\(remap.from.displayString) → \(remap.to.displayString)", value: appNames(remap)
                    )
                }
            }
        }
        .onAppear(perform: refreshApps)
        // An app such as 1Password joins the list only when it opens a window, so one read is not enough.
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
        ) { _ in refreshApps() }
        .onDisappear(perform: stopRecording)
    }

    private func row(_ remap: KeyRemap) -> some View {
        let id = remap.id.uuidString
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                chord(remap, isSource: true).settingsField(.keyRemaps, row: id, leaf: "from")
                Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityLabel("sends")
                chord(remap, isSource: false).settingsField(.keyRemaps, row: id, leaf: "to")
                Spacer(minLength: 0)
                Button("Delete Remap", systemImage: "trash") {
                    if recording?.id == remap.id { stopRecording() }
                    edit("Delete Remap", field: .init(.keyRemaps, row: id)) { $0.removeAll { $0.id == remap.id } }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            appMenu(remap).settingsField(.keyRemaps, row: id, leaf: "apps")
        }
    }

    @ViewBuilder
    private func chord(_ remap: KeyRemap, isSource: Bool) -> some View {
        let key = isSource ? remap.from : remap.to
        if recording == Recording(id: remap.id, isSource: isSource) {
            KeyRecorderView(
                accessibilityLabel: isSource ? "Recording the key to replace" : "Recording the key to send",
                allowsBareKeys: true,
                allowsMouseButtons: false,
                isHyperActive: { context.controller.isHyperTriggerActive },
                onCapture: { capture($0, for: remap.id, isSource: isSource) },
                onCancel: stopRecording
            )
            .frame(minWidth: 110, minHeight: 28)
        } else {
            Button(key.isUnassigned ? "Record" : key.displayString) { record(remap.id, isSource: isSource) }
                .accessibilityLabel(
                    "\(isSource ? "Key to replace" : "Key to send"), \(key.isUnassigned ? "not set" : key.humanReadableString)"
                )
        }
    }

    private func appMenu(_ remap: KeyRemap) -> some View {
        let running = apps.compactMap { app in app.bundleId.map { (id: $0, name: app.appName) } }
        let closed = remap.apps.filter { id in !running.contains { isSameApp(id, $0.id) } }
        return Menu(appNames(remap)) {
            Button("Every App") { setApps([], for: remap.id) }.disabled(remap.apps.isEmpty)
            Divider()
            ForEach(running + closed.map { (id: $0, name: $0) }, id: \.id) { app in
                Toggle(app.name, isOn: Binding(get: { remap.includes(app.id) }, set: { isOn in
                    let others = remap.apps.filter { !isSameApp($0, app.id) }
                    setApps(isOn ? others + [app.id] : others, for: remap.id)
                }))
            }
        }
        .fixedSize()
        .accessibilityLabel("Apps for this remap, \(appNames(remap))")
    }

    private func appNames(_ remap: KeyRemap) -> String {
        guard !remap.apps.isEmpty else { return "Every app" }
        return remap.apps.map { id in
            apps.first { $0.bundleId.map { isSameApp(id, $0) } == true }?.appName ?? id
        }.formatted(.list(type: .and))
    }

    private func setApps(_ apps: [String], for id: UUID) {
        edit("Remap Apps", field: .init(.keyRemaps, row: id.uuidString, leaf: "apps")) { remaps in
            if let index = remaps.firstIndex(where: { $0.id == id }) { remaps[index].apps = apps }
        }
    }

    private func edit(_ name: String, field: SettingsFieldMark, _ change: (inout [KeyRemap]) -> Void) {
        context.editRemaps(name, field: field, change)
    }

    private func record(_ id: UUID, isSource: Bool) {
        recording = Recording(id: id, isSource: isSource)
        context.controller.setHotkeyRecordingActive(true)
    }

    private func capture(_ trigger: HotkeyTrigger, for id: UUID, isSource: Bool) {
        stopRecording()
        guard let key = trigger.chordBinding else { return }
        edit("Record Remap", field: .init(.keyRemaps, row: id.uuidString, leaf: isSource ? "from" : "to")) { remaps in
            guard let index = remaps.firstIndex(where: { $0.id == id }) else { return }
            if isSource { remaps[index].from = key } else { remaps[index].to = key }
        }
    }

    private func refreshApps() {
        apps = context.controller.runningAppsForRulePicker()
    }

    private func stopRecording() {
        guard recording != nil else { return }
        recording = nil
        context.controller.setHotkeyRecordingActive(false)
    }
}

private func isSameApp(_ lhs: String, _ rhs: String) -> Bool {
    lhs.caseInsensitiveCompare(rhs) == .orderedSame
}
