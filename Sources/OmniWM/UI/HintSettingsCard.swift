// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import SwiftUI

extension SettingsControlContext {
    func editHintApps(_ name: String, field mark: SettingsFieldMark, _ edit: (inout [HintAppRule]) -> Void) {
        var next = settings.hints.apps
        edit(&next)
        withUndoName(name).choose(next, in: everywhere(settings.hints, \.apps, field: mark))
    }
}

struct HintSettingsCard: View {
    let context: SettingsControlContext
    let open: (HotkeyPane) -> Void
    @State private var apps: [RunningAppInfo] = []

    var body: some View {
        SettingsCard(title: "Keyboard hints", icon: "character.cursor.ibeam", tint: .blue) {
            SettingsCaption("Show letters on what you can click, then type them to click it.")
            ForEach(context.settings.hotkeyBindings.filter { if case .showHints = $0.command { return true }
                return false
            }) { row in
                Button { open(.command(row.id)) } label: {
                    LabeledContent(
                        row.command.displayName,
                        value: HotkeySettingsDisplayModel.displayString(for: row.binding)
                    ).contentShape(.rect)
                }.buttonStyle(.plain).padding(.vertical, 4)
            }
            Divider()
            characters
            SettingsControlView(key: .hintFontSize, context: context)
                .modifier(SettingsPinnable(block: .control(.hintFontSize), display: nil))
            Divider()
            Text("App rules").fontWeight(.medium)
            SettingsCaption(
                "Add or remove accessibility roles for one app, such as AXGroup. Separate names with commas."
            )
            ForEach(context.settings.hints.apps) { rule in
                row(rule)
                Divider()
            }
            Button("Add App Rule", systemImage: "plus") {
                context.editHintApps("Add App Rule", field: .init(.hintsApps)) {
                    $0.append(HintAppRule(bundleId: "", addRoles: [], removeRoles: []))
                }
            }
            .settingsField(.hintsApps)
        }
        .onAppear(perform: refreshApps)
        .onReceive(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
        ) { _ in refreshApps() }
    }

    private var characters: some View {
        LabeledContent("Letters") {
            RuleTextField(prompt: SettingsExport.Hints.defaultCharacters, value: Binding(
                get: { context.settings.hints.characters },
                set: { text in
                    guard let letters = SettingsExport.Hints.validCharacters(text) else { return }
                    let field = context.everywhere(
                        context.settings.hints, \.characters, field: .init(.hintsCharacters)
                    )
                    context.withUndoName("Hint Letters").choose(letters, in: field)
                }
            )) { text in
                SettingsExport.Hints.validCharacters(text) == nil ? "Use 6 to 26 different letters from a to z." : nil
            }
        }
        .settingsField(.hintsCharacters)
    }

    private func row(_ rule: HintAppRule) -> some View {
        let id = rule.id.uuidString
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                appMenu(rule).settingsField(.hintsApps, row: id, leaf: "bundleId")
                Spacer(minLength: 0)
                Button("Delete App Rule", systemImage: "trash") {
                    context.editHintApps("Delete App Rule", field: .init(.hintsApps, row: id)) {
                        $0.removeAll { $0.id == rule.id }
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
            }
            LabeledContent("Add roles") { roles(rule, \.addRoles) }
                .settingsField(.hintsApps, row: id, leaf: "addRoles")
            LabeledContent("Remove roles") { roles(rule, \.removeRoles) }
                .settingsField(.hintsApps, row: id, leaf: "removeRoles")
        }
    }

    private func appName(_ rule: HintAppRule) -> String {
        apps.first { $0.bundleId == rule.bundleId }?.appName
            ?? (rule.bundleId.isEmpty ? "Choose App" : rule.bundleId)
    }

    private func appMenu(_ rule: HintAppRule) -> some View {
        let name = appName(rule)
        return Menu(name) {
            ForEach(apps) { app in
                if let bundleId = app.bundleId {
                    Button(app.appName) {
                        update(rule.id, "bundleId") { $0.bundleId = bundleId }
                    }
                }
            }
        }
        .fixedSize()
        .accessibilityLabel("App for this rule, \(name)")
    }

    private func roles(_ rule: HintAppRule, _ path: WritableKeyPath<HintAppRule, [String]>) -> some View {
        let isAdded = path == \HintAppRule.addRoles
        return RuleTextField(prompt: "None", value: Binding(
            get: { rule[keyPath: path].joined(separator: ", ") },
            set: { text in
                update(rule.id, isAdded ? "addRoles" : "removeRoles") { $0[keyPath: path] = Self.roleNames(text) }
            }
        ))
        .accessibilityLabel("\(isAdded ? "Add" : "Remove") roles, \(appName(rule))")
    }

    private func update(_ id: UUID, _ leaf: String, _ change: (inout HintAppRule) -> Void) {
        let mark = SettingsFieldMark(.hintsApps, row: id.uuidString, leaf: leaf)
        context.editHintApps("Hint App Rule", field: mark) { rules in
            if let index = rules.firstIndex(where: { $0.id == id }) { change(&rules[index]) }
        }
    }

    private func refreshApps() {
        apps = context.controller.runningAppsForRulePicker()
    }

    static func roleNames(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
