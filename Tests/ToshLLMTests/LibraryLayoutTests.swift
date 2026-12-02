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
}
