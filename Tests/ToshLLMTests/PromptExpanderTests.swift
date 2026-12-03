// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

final class PromptExpanderTests: XCTestCase {
    private func model(_ name: String, _ gigabytes: Double) -> LocalModel {
        LocalModel(url: URL(fileURLWithPath: "/tmp/\(name).gguf"),
                   name: name,
                   sizeBytes: Int64(gigabytes * 1_073_741_824))
    }

    /// An empty string is the "same as chat" choice, and it has to stay empty:
    /// `LocalLLM.complete` treats `nil`/`""` as "let the router decide".
    func testFollowingTheChatIsTheEmptyChoice() {
        XCTAssertEqual(PromptExpander.followChat, "")
    }

    /// The picker exists so a small model can write while the big one stays out
    /// of the way, so the small ones come first.
    func testOptionsComeSmallestFirst() {
        let options = PromptExpander.options([model("big", 24), model("small", 1.5),
                                              model("medium", 8)])
        XCTAssertEqual(options.map(\.name), ["small", "medium", "big"])
    }

    func testOptionsHandleAnEmptyLibrary() {
        XCTAssertTrue(PromptExpander.options([]).isEmpty)
    }
}
