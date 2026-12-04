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

    /// The router only answers to the alias — the lowercased slug the preset uses
    /// as its section name. Sending the file name back is a HTTP 400, which is
    /// exactly what the "expand" button showed when a model was picked.
    func testSelectionBecomesTheRouterAlias() {
        let models = [model("Qwen3-14B-Q4_K_M", 8)]
        let path = models[0].url.path
        XCTAssertEqual(PromptExpander.routerAlias(for: path, in: models), "qwen3-14b-q4-k-m")
        // A selection stored by the previous build: bare file name, no path.
        XCTAssertEqual(PromptExpander.routerAlias(for: "Qwen3-14B-Q4_K_M.gguf", in: models),
                       "qwen3-14b-q4-k-m")
        XCTAssertNil(PromptExpander.routerAlias(for: "", in: models))
    }

    // MARK: - One template per target

    private func videoContext(_ model: String, hasAudio: Bool = false) -> VideoPromptExpander.Context {
        VideoPromptExpander.Context(variant: .fl2va, duration: 5, references: 1,
                                    hasAudio: hasAudio, model: model)
    }

    /// H3 is the only family with a mandated five-section structure. Wan, LTX and
    /// Hunyuan take one paragraph, so their guide must not teach H3's keys.
    func testH3KeepsItsStructureAndTheOthersGetAPlainParagraph() {
        let h3 = VideoPromptExpander.systemPrompt(videoContext("MiniMax-H3 FL2VA"))
        XCTAssertTrue(h3.contains("integrated_multimodal_description"))

        for name in ["Wan 2.2 TI2V 5B", "LTX-2.3 Distilled", "HunyuanVideo 1.5"] {
            let plain = VideoPromptExpander.systemPrompt(videoContext(name))
            XCTAssertFalse(plain.contains("integrated_multimodal_description"), name)
            XCTAssertFalse(plain.contains("subject_definitions"), name)
            XCTAssertTrue(plain.contains("一段连贯的叙述"), name)
            XCTAssertTrue(plain.contains(name), name)
        }
        // The soundtrack sentence follows the model, not the template.
        XCTAssertTrue(VideoPromptExpander.systemPrompt(videoContext("Wan 2.2 TI2V 5B", hasAudio: true))
            .contains("会生成音轨"))
        XCTAssertTrue(VideoPromptExpander.systemPrompt(videoContext("Wan 2.2 TI2V 5B"))
            .contains("不出声音"))
    }

    func testOnlyMiniMaxCountsAsH3() {
        XCTAssertTrue(VideoPromptExpander.isH3("MiniMax-H3 FL2VA"))
        XCTAssertTrue(VideoPromptExpander.isH3("minimax h3 ref2va"))
        XCTAssertFalse(VideoPromptExpander.isH3("Wan 2.2 TI2V 5B"))
        XCTAssertFalse(VideoPromptExpander.isH3(""))
    }

    /// A plain paragraph has no H3 keys to cut on, but a label or a fence still
    /// has to go before it reaches the prompt box.
    func testPlainParagraphKeepsItsWholeBody() {
        let raw = "```\n提示词：一个木工在工作台前刨木板，镜头缓慢推近。\n```"
        XCTAssertEqual(VideoPromptExpander.clean(LocalLLM.stripFence(raw), h3: false),
                       "一个木工在工作台前刨木板，镜头缓慢推近。")
        // An H3 answer still starts at its first structural key.
        let h3 = "以下是提示词：\nsubject_definitions:\n- 木工\nintegrated_multimodal_description: 木工在刨木板"
        XCTAssertTrue(VideoPromptExpander.clean(h3, h3: true).hasPrefix("subject_definitions:"))
    }

    func testExpanderIsToldWhenPicturesComeAlong() {
        var context = VideoPromptExpander.Context(variant: .ref2va, duration: 5, references: 1,
                                                   hasAudio: false, model: "MiniMax-H3 Ref2VA")
        context.roster = ["<Picture 1> = 参考图 1（画面：一位穿红风衣的女性）"]
        // No pictures: the prompt must not claim any came along.
        XCTAssertFalse(VideoPromptExpander.systemPrompt(context).contains("已经作为图片一起发给你"))
        context.pictures = ["/tmp/a.png"]
        let withPicture = VideoPromptExpander.systemPrompt(context)
        XCTAssertTrue(withPicture.contains("已经作为图片一起发给你"))
        XCTAssertTrue(withPicture.contains("按图上的细节来写"))

        var image = ImagePromptExpander.Context(model: "qwen-image-2.1")
        XCTAssertFalse(ImagePromptExpander.systemPrompt(image).contains("这里附上了这次要用的图片"))
        image.pictures = ["/tmp/a.png"]
        XCTAssertTrue(ImagePromptExpander.systemPrompt(image).contains("这里附上了这次要用的图片"))
    }
}
