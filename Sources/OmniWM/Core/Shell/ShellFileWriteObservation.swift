// SPDX-License-Identifier: GPL-2.0-only
// Copyright (C) 2026 OmniNull — https://github.com/OmniNull/OmniWM

import Darwin
import Foundation

// FSEvents reports a write only once the writer closes the file, so a file that stays open needs its own watch.
@MainActor
final class ShellFileWriteObservation {
    // SQLite makes a commit visible just after the log write, so an immediate read can miss it.
    private static let settleDelay: Duration = .milliseconds(100)

    private let url: URL
    private let onWrite: @MainActor () -> Void
    private var source: DispatchSourceFileSystemObject?
    private var settling: Task<Void, Never>?
    private var watched: SettingsFileAccess.Fingerprint?

    init(url: URL, onWrite: @escaping @MainActor () -> Void) {
        self.url = url
        self.onWrite = onWrite
    }

    isolated deinit {
        cancel()
    }

    func sync() {
        let current = SettingsFileAccess.currentFingerprint(at: url)
        guard current?.inode != watched?.inode || current?.deviceID != watched?.deviceID else { return }
        cancel()
        guard let current else { return }
        let descriptor = open(url.path, O_EVTONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .extend], queue: .main
        )
        source.setEventHandler { [weak self] in self?.settle() }
        source.setCancelHandler { @Sendable in close(descriptor) }
        source.resume()
        self.source = source
        watched = current
    }

    private func settle() {
        settling?.cancel()
        settling = Task { [weak self] in
            try? await Task.sleep(for: Self.settleDelay)
            guard !Task.isCancelled else { return }
            self?.onWrite()
        }
    }

    func cancel() {
        settling?.cancel()
        settling = nil
        source?.cancel()
        source = nil
        watched = nil
    }
}
