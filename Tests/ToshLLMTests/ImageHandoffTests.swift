// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

@MainActor
final class ImageHandoffTests: XCTestCase {
    private func pool() -> ImageGenPool {
        let p = ImageGenPool()
        p.configs = [ImageInstanceConfig()]
        return p
    }

    func testTrailingRatioBecomesTheAspect() {
        let p = pool()
        XCTAssertTrue(p.adoptChatPrompt("The image is a wide photograph of a fox.\n\n画幅：16:9"))
        XCTAssertEqual(p.configs[0].prompt, "The image is a wide photograph of a fox.")
        XCTAssertEqual(p.configs[0].aspect, "16:9")
    }

    func testRatioOutsideThePresetsGoesToCustom() {
        let p = pool()
        XCTAssertTrue(p.adoptChatPrompt("A quiet harbour at dawn.\n画幅： 3:2"))
        XCTAssertEqual(p.configs[0].aspect, ImageAspect.custom.rawValue)
        XCTAssertEqual(p.configs[0].customAspect, "3:2")
    }

    func testBoldRatioLineIsStillRead() {
        let p = pool()
        XCTAssertTrue(p.adoptChatPrompt("Neon alley.\n**画幅：** 9:16"))
        XCTAssertEqual(p.configs[0].prompt, "Neon alley.")
        XCTAssertEqual(p.configs[0].aspect, "9:16")
    }

    func testAPromptWithoutARatioKeepsTheCurrentAspect() {
        let p = pool()
        let before = p.configs[0].aspect
        XCTAssertTrue(p.adoptChatPrompt("只写正文，没有画幅行。"))
        XCTAssertEqual(p.configs[0].prompt, "只写正文，没有画幅行。")
        XCTAssertEqual(p.configs[0].aspect, before)
    }

    func testEmptyTextIsIgnored() {
        let p = pool()
        XCTAssertFalse(p.adoptChatPrompt("   \n\n"))
        XCTAssertFalse(p.adoptChatPrompt("画幅：16:9"))
    }
}
