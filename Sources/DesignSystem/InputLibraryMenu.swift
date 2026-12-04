// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import UniformTypeIdentifiers
import SwiftUI

enum InputLibraryKind {
    case image, video, audio, any

    var extensions: Set<String> {
        switch self {
        case .image: return ["png", "jpg", "jpeg", "webp", "heic", "tif", "tiff"]
        case .video: return ["mp4", "mov", "m4v"]
        case .audio: return ["wav", "mp3", "m4a", "aiff", "flac"]
        case .any: return []
        }
    }
}

/// Files already sitting in `~/toshllm/input`. Every picker in the app copies
/// what you choose into that folder, so after a few sessions it is the obvious
/// place to look; this menu saves a trip through the open panel each time.
enum InputLibrary {
    static func files(kind: InputLibraryKind, limit: Int = 40,
                      folder: URL = LibraryLayout.input) -> [URL] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isRegularFileKey]
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: keys,
                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [(URL, Date)] = []
        for case let url as URL in walker {
            guard kind == .any || kind.extensions.contains(url.pathExtension.lowercased()) else { continue }
            let values = try? url.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            found.append((url, values?.contentModificationDate ?? .distantPast))
        }
        return found.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }
}

struct InputLibraryMenu: View {
    @EnvironmentObject private var loc: Localizer
    var kind: InputLibraryKind
    var onPick: (URL) -> Void

    @State private var files: [URL] = []

    var body: some View {
        Menu {
            if files.isEmpty {
                Text(loc.t("input/ 里还没有文件", "Nothing in input/ yet"))
            }
            ForEach(files, id: \.self) { url in
                Button(url.lastPathComponent) { onPick(url) }
            }
            Divider()
            Button(loc.t("刷新", "Refresh")) { files = InputLibrary.files(kind: kind) }
            Button(loc.t("打开 input 文件夹", "Open input folder")) {
                NSWorkspace.shared.activateFileViewerSelecting([LibraryLayout.input])
            }
        } label: {
            Image(systemName: "tray.full")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onAppear { files = InputLibrary.files(kind: kind) }
        .help(loc.t("Elige un archivo que ya esté en ~/toshllm/input.",
                    "Pick a file that is already in ~/toshllm/input."))
        // Without this the reader announces the SF Symbol's own description
        // ("tray.full" → "Inbox full"), which has nothing to do with the menu.
        .accessibilityLabel(loc.t("Elegir de input/", "Pick from input/"))
    }
}
