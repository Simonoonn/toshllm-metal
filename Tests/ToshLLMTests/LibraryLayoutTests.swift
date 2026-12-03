// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

final class LibraryLayoutTests: XCTestCase {
    func testEveryKindOfFileHasItsOwnFolder() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        XCTAssertEqual(LibraryLayout.root.path, home + "/toshllm")
        XCTAssertEqual(LibraryLayout.models.path, home + "/toshllm/models")
        XCTAssertEqual(LibraryLayout.input.path, home + "/toshllm/input")
        XCTAssertEqual(LibraryLayout.images.path, home + "/toshllm/image")
        XCTAssertEqual(LibraryLayout.videos.path, home + "/toshllm/video")
        XCTAssertEqual(LibraryLayout.exports.path, home + "/toshllm/output")
        // Models must not live among renders any more.
        XCTAssertFalse(LibraryLayout.images.path.hasPrefix(LibraryLayout.models.path))
    }

    func testTheDefaultModelsFolderSitsInsideTheLibrary() {
        XCTAssertEqual(ModelStore.defaultDirectory, LibraryLayout.models)
    }

    /// Preparing twice must not fail or nest a folder inside itself.
    func testPrepareIsIdempotent() throws {
        LibraryLayout.prepare()
        LibraryLayout.prepare()
        for dir in [LibraryLayout.models, LibraryLayout.input, LibraryLayout.images,
                    LibraryLayout.videos, LibraryLayout.exports] {
            var isDir: ObjCBool = false
            XCTAssertTrue(FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), dir.path)
            XCTAssertTrue(isDir.boolValue, dir.path)
        }
    }


    func testInputLibraryListsOnlyTheKindAskedFor() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tosh-input-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["a.png", "b.wav", "c.txt", "d.mp3"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        XCTAssertEqual(InputLibrary.files(kind: .image, folder: folder).map { $0.lastPathComponent }.sorted(),
                       ["a.png"])
        XCTAssertEqual(InputLibrary.files(kind: .audio, folder: folder).map { $0.lastPathComponent }.sorted(),
                       ["b.wav", "d.mp3"])
        XCTAssertEqual(InputLibrary.files(kind: .any, folder: folder).count, 4)
    }

    func testFootprintCountsNestedFiles() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tosh-footprint-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let data = Data(count: 4096)
        try data.write(to: root.appendingPathComponent("a.png"))
        let nested = root.appendingPathComponent("run", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try data.write(to: nested.appendingPathComponent("frame_001.png"))

        // Allocation is block-padded, so never smaller than the bytes written.
        XCTAssertGreaterThanOrEqual(LibraryLayout.footprint(of: root), 8192)
        XCTAssertFalse(LibraryLayout.sizeText(1_500_000_000).isEmpty)
    }

    func testImageHistoryReadsTheNewestStillsBack() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("tosh-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // A 2x2 PNG is enough for AppKit to decode; the test only cares about order.
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAYAAABytg0kAAAAF0lEQVQIW2P8z8DwnwEIGBkZGRgYAAAeBAH/2w7M7QAAAABJRU5ErkJggg==")!
        let names = ["old.png", "mid.png", "new.png"]
        for (index, name) in names.enumerated() {
            let url = folder.appendingPathComponent(name)
            try png.write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSince1970: 1_000 + Double(index))],
                ofItemAtPath: url.path)
        }

        let found = ImageHistory.recent(in: folder, limit: 2, excluding: [])
        XCTAssertEqual(found.map { $0.url.lastPathComponent }, ["new.png", "mid.png"])
        XCTAssertTrue(found.allSatisfy { $0.isHistory })
        XCTAssertEqual(found.first?.prompt, "")
        // Excluding by path is what keeps a re-entry from duplicating the feed.
        let again = ImageHistory.recent(in: folder, limit: 5,
                                        excluding: [folder.appendingPathComponent("new.png").standardizedFileURL.path])
        XCTAssertEqual(again.map { $0.url.lastPathComponent }, ["mid.png", "old.png"])
    }
}
