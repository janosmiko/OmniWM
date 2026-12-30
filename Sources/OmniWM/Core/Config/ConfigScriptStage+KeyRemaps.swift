// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import OmniWMScriptHost

extension ConfigScriptStage {
    static var remapCallback: omni_config_remap_callback {
        { context, from, to, apps, count, error, capacity in
            guard let context else { return false }
            do throws(ConfigScriptError) {
                let stage = context.assumingMemoryBound(to: ConfigScriptStage.self)
                try stage.pointee.addRemap(from: from, to: to, apps: UnsafeBufferPointer(start: apps, count: count))
                return true
            } catch let failure {
                return failure.write(to: error, capacity: capacity)
            }
        }
    }

    private mutating func addRemap(
        from: omni_config_span, to: omni_config_span, apps: UnsafeBufferPointer<omni_config_span>
    ) throws(ConfigScriptError) {
        var bundleIDs: [String] = []
        for app in apps { bundleIDs.append(try Self.string(app)) }
        try remaps.append(KeyRemap(
            id: KeyRemap.scriptID, from: remapChord(from), to: remapChord(to), apps: bundleIDs
        ))
    }

    private func remapChord(_ span: omni_config_span) throws(ConfigScriptError) -> KeyBinding {
        let raw = try Self.string(span)
        guard let chord = KeySymbolMapper.fromHumanReadable(raw, hyperMask: hyperMask), !chord.isUnassigned else {
            throw ConfigScriptError(line: nil, message: "Invalid keyboard chord '\(raw)'.")
        }
        return chord
    }
}
