// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import SwiftUI

/// One line that says what the library costs on disk, with a way in. Clips are
/// one PNG stack per run, so a few evenings of testing quietly turn into tens of
/// gigabytes; opening Finder from here is the cleanup entry point.
struct LibraryFootprintBar: View {
    @EnvironmentObject private var loc: Localizer

    /// Which folders this page cares about, in display order. Models are left out
    /// on purpose: they are the one thing the user downloads knowingly.
    let folders: [(title: String, url: URL)]

    @State private var bytes: [Int64] = []
    @State private var scanning = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "internaldrive")
                .font(.caption2)
                .foregroundStyle(.tertiary)
            Text(summary)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 6)
            Button {
                for folder in folders { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
            } label: {
                Label(loc.t("Abrir carpetas", "Open folders"), systemImage: "folder")
                    .font(.caption2)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(loc.t("Abre estas carpetas en el Finder para borrar lo que sobre.",
                        "Reveals these folders in Finder so you can delete what you no longer need."))
        }
        .task(id: folders.map(\.url.path).joined(separator: "|")) { await measure() }
    }

    private var summary: String {
        guard bytes.count == folders.count else {
            return loc.t("Midiendo el disco…", "Measuring disk…")
        }
        let parts = zip(folders, bytes).map { folder, size in
            "\(folder.title) \(LibraryLayout.sizeText(size))"
        }
        return parts.joined(separator: " · ")
    }

    private func measure() async {
        guard !scanning else { return }
        scanning = true
        let urls = folders.map(\.url)
        let sizes = await Task.detached(priority: .utility) {
            urls.map { LibraryLayout.footprint(of: $0) }
        }.value
        bytes = sizes
        scanning = false
    }
}
