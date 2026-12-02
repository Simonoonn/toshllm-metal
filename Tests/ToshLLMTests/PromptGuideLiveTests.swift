// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// Talks to a real `llama-server` to check that the chat guides produce usable
/// text, not just that they contain the right rules. Skipped unless
/// `TOSH_LLM_PORT` points at a running server.
final class PromptGuideLiveTests: XCTestCase {
    private var port: Int? {
        ProcessInfo.processInfo.environment["TOSH_LLM_PORT"].flatMap(Int.init)
    }

    func testQwenChatGuideWritesOneEnglishParagraphAndARatio() async throws {
        guard let port else { throw XCTSkip("set TOSH_LLM_PORT") }
        let out = try await LocalLLM.complete(
            system: ImagePromptExpander.chatGuide(.qwen),
            user: "给我写 Qwen-Image 2.1 生图提示词：雨夜的霓虹街角，一只机械猫蹲在积水边。",
            port: port, maxTokens: 1400, temperature: 0.6)
        print("--- qwen guide ---\n\(out)")
        XCTAssertFalse(out.contains("{"), "the tab's JSON must not leak into chat")
        XCTAssertTrue(out.contains("画幅"), "the ratio line is missing")
        XCTAssertGreaterThan(out.split(separator: " ").count, 150, "too short for the spec")
    }

    func testKreaChatGuideWritesAShortParagraph() async throws {
        guard let port else { throw XCTSkip("set TOSH_LLM_PORT") }
        let out = try await LocalLLM.complete(
            system: ImagePromptExpander.chatGuide(.krea),
            user: "给我写 Krea 2 的提示词：清晨的渔港，湿木栈道，逆光。",
            port: port, maxTokens: 600, temperature: 0.7)
        print("--- krea guide ---\n\(out)")
        XCTAssertFalse(out.contains("{"))
        XCTAssertGreaterThan(out.split(separator: " ").count, 60)
    }
}
