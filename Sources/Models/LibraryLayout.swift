// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Everything the app writes lives under one root, split by what it is:
///
///     ~/toshllm/models    weights (LLMs, whisper, image/video components)
///     ~/toshllm/input     images and audio the user brings in
///     ~/toshllm/image     generated stills
///     ~/toshllm/video     generated clips (one folder per run)
///     ~/toshllm/output    exports: upscales and anything saved out
///
/// Before this existed, models and every render shared `~/models/imagen`, which made
/// 40 GB of weights indistinguishable from a day of stills. `prepare()` fixes that
/// once, at launch, by moving the old folders into place.
enum LibraryLayout {
    private static let fm = FileManager.default

    static var root: URL {
        fm.homeDirectoryForCurrentUser.appendingPathComponent("toshllm", isDirectory: true)
    }
    static var models: URL { root.appendingPathComponent("models", isDirectory: true) }
    static var input: URL { root.appendingPathComponent("input", isDirectory: true) }
    static var images: URL { root.appendingPathComponent("image", isDirectory: true) }
    static var videos: URL { root.appendingPathComponent("video", isDirectory: true) }
    static var exports: URL { root.appendingPathComponent("output", isDirectory: true) }


    /// Total bytes on disk under a folder, counting real allocation so sparse or
    /// block-padded PNG stacks are not under-reported.
    static func footprint(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        guard let walker = fm.enumerator(at: url, includingPropertiesForKeys: keys,
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in walker {
            let values = try? file.resourceValues(forKeys: Set(keys))
            guard values?.isRegularFile == true else { continue }
            total += Int64(values?.totalFileAllocatedSize ?? values?.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// "1.2 GB" without the trailing "bytes" that ByteCountFormatter appends.
    static func sizeText(_ bytes: Int64) -> String {
        let f = ByteCountFormatter()
        f.countStyle = .file
        f.allowedUnits = [.useMB, .useGB]
        f.includesUnit = true
        f.isAdaptive = true
        return f.string(fromByteCount: bytes)
    }

    /// Creates the five folders and migrates an install that still keeps everything
    /// in `~/models`. Cheap and idempotent, so it runs on every launch.
    static func prepare() {
        for dir in [models, input, images, videos, exports] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        migrateModelsFolder()
        relocateLegacyMedia()
        pruneEmptyRuns()
    }

    /// A failed or cancelled run leaves its folder behind with nothing in it. Only
    /// folders this app names (`toshllm_…`) and that hold nothing but Finder's
    /// `.DS_Store` are removed; anything with content is left alone.
    private static func pruneEmptyRuns() {
        let runs = (try? fm.contentsOfDirectory(at: videos, includingPropertiesForKeys: nil)) ?? []
        for run in runs where run.lastPathComponent.hasPrefix("toshllm_") {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: run.path, isDirectory: &isDir), isDir.boolValue else { continue }
            let contents = ((try? fm.contentsOfDirectory(at: run, includingPropertiesForKeys: nil)) ?? [])
                .map(\.lastPathComponent)
                .filter { $0 != ".DS_Store" }
            guard contents.isEmpty else { continue }
            try? fm.removeItem(at: run)
        }
    }

    /// `~/models` becomes `~/toshllm/models`. A custom folder picked in Settings is
    /// left alone: the user already put it somewhere on purpose.
    private static func migrateModelsFolder() {
        guard ModelStore.customDirectoryPath.isEmpty else { return }
        let legacy = fm.homeDirectoryForCurrentUser.appendingPathComponent("models", isDirectory: true)
        guard legacy.standardizedFileURL != models.standardizedFileURL,
              let children = try? fm.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil),
              !children.isEmpty else { return }
        for child in children {
            let dest = models.appendingPathComponent(child.lastPathComponent)
            guard !fm.fileExists(atPath: dest.path) else { continue }
            try? fm.moveItem(at: child, to: dest)
        }
        // Only removes it when every child moved; a file left behind keeps the folder.
        try? fm.removeItem(at: legacy)
    }

    /// Pulls renders out of `models/imagen`, where older builds wrote them next to
    /// the weights.
    private static func relocateLegacyMedia() {
        let imagen = models.appendingPathComponent("imagen", isDirectory: true)
        let media: Set = ["png", "jpg", "jpeg", "webp"]
        let files = (try? fm.contentsOfDirectory(at: imagen, includingPropertiesForKeys: nil)) ?? []
        for file in files {
            let ext = file.pathExtension.lowercased()
            guard media.contains(ext) else { continue }
            let stem = file.deletingPathExtension().lastPathComponent
            let isExport = stem.contains("-x2") || stem.contains("-x4")
            let isInput = stem.hasPrefix("mask_") || stem.hasPrefix("mask-")
            let isRender = stem.hasPrefix("toshllm_")
            let dest: URL
            if isExport { dest = exports } else if isInput { dest = input } else if isRender { dest = images }
            else { continue }
            move(file, into: dest)
        }
        // One folder per clip, so the clip folders are moved as they are.
        let legacyVideo = imagen.appendingPathComponent("video", isDirectory: true)
        let clips = (try? fm.contentsOfDirectory(at: legacyVideo, includingPropertiesForKeys: nil)) ?? []
        for clip in clips { move(clip, into: videos) }
        try? fm.removeItem(at: legacyVideo)
    }

    private static func move(_ source: URL, into dir: URL) {
        var dest = dir.appendingPathComponent(source.lastPathComponent)
        if fm.fileExists(atPath: dest.path) {
            let base = source.deletingPathExtension().lastPathComponent
            let ext = source.pathExtension
            var n = 2
            repeat {
                let name = ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)"
                dest = dir.appendingPathComponent(name)
                n += 1
            } while fm.fileExists(atPath: dest.path)
        }
        try? fm.moveItem(at: source, to: dest)
    }

    /// Copies a file the user picked into `input/` and returns its new path. Files
    /// already there come back untouched, so repeatedly editing one reference does
    /// not pile up copies. If the copy fails (read-only volume, no space) the
    /// original path is returned and the run still works.
    static func adoptInput(_ path: String) -> String {
        let source = URL(fileURLWithPath: path)
        guard source.path.hasPrefix(input.path + "/") == false else { return path }
        guard fm.fileExists(atPath: source.path) else { return path }
        try? fm.createDirectory(at: input, withIntermediateDirectories: true)
        var dest = input.appendingPathComponent(source.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            // Same name and size: it is the copy we made last time.
            let size = (try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -1
            let existing = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? -2
            if size == existing, size >= 0 { return dest.path }
            let base = source.deletingPathExtension().lastPathComponent
            dest = input.appendingPathComponent("\(base)-\(n).\(source.pathExtension)")
            n += 1
        }
        do {
            try fm.copyItem(at: source, to: dest)
            return dest.path
        } catch {
            return path
        }
    }
}
