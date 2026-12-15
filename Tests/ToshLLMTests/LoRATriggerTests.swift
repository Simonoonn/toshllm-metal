// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// The trigger words come out of the LoRA file itself: Krea 2 LoRAs trained with
/// ai-toolkit store their caption counts under `ss_tag_frequency`, and that
/// caption is what makes the adapter bite at a normal weight.
final class LoRATriggerTests: XCTestCase {
    /// Writes a safetensors-shaped file: 8-byte little-endian header length, then
    /// the header JSON. No tensor payload, which is all the reader ever opens.
    private func fakeLoRA(metadata: [String: Any]) throws -> String {
        let header: [String: Any] = ["__metadata__": metadata, "w": ["dtype": "F16"]]
        let data = try JSONSerialization.data(withJSONObject: header)
        var out = Data()
        var length = UInt64(data.count).littleEndian
        withUnsafeBytes(of: &length) { out.append(contentsOf: $0) }
        out.append(data)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("trigger-\(UUID().uuidString).safetensors")
        try out.write(to: url)
        return url.path
    }

    func testReadsTagFrequency() throws {
        let freq = #"{"1_线条动漫": {"线条动漫": 12}}"#
        let path = try fakeLoRA(metadata: ["ss_tag_frequency": freq])
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(ImageGenerator.triggerWords(forLoRA: path), ["线条动漫"])
    }

    func testKohyaFileHasNoTrigger() throws {
        let path = try fakeLoRA(metadata: ["ss_output_name": "FantasyRealism_krea2"])
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertEqual(ImageGenerator.triggerWords(forLoRA: path), [])
    }

    func testMissingFileIsEmpty() {
        XCTAssertEqual(ImageGenerator.triggerWords(forLoRA: "/nonexistent/x.safetensors"), [])
        XCTAssertEqual(ImageGenerator.triggerWords(forLoRA: ""), [])
    }
}
/// The tag never shows up in the prompt box, but a tag the user typed by hand
/// must not be sent twice either.
final class LoRATagPromptTests: XCTestCase {
    func testAppendsTagWhenPromptHasNone() {
        let out = ImageGenerator.prompt("女仆装，窗边", applying: ["<lora:anime_flat:1.50>"])
        XCTAssertEqual(out, "女仆装，窗边 <lora:anime_flat:1.50>")
    }

    func testReusesTagTheUserAlreadyTyped() {
        let out = ImageGenerator.prompt("女仆装 <lora:anime_flat:0.80>",
                                        applying: ["<lora:anime_flat:1.50>"])
        XCTAssertEqual(out, "女仆装 <lora:anime_flat:1.50>")
        XCTAssertEqual(out.components(separatedBy: "<lora:").count - 1, 1)
    }

    func testDropsTagsThePromptStillCarries() {
        let out = ImageGenerator.prompt("a <lora:other:1.0> b",
                                        applying: ["<lora:anime_flat:1.50>"])
        XCTAssertEqual(out, "a b <lora:anime_flat:1.50>")
    }

    func testTagOnlyPromptBecomesTheTag() {
        XCTAssertEqual(ImageGenerator.prompt("", applying: ["<lora:anime_flat:1.50>"]),
                       "<lora:anime_flat:1.50>")
    }
}

/// The lists are split by name first, and the user can overrule that, because
/// nothing inside a Krea 2 LoRA says which family it belongs to.
final class LoRAKindTests: XCTestCase {
    func testEditNamesAreGuessedAsEdit() {
        XCTAssertEqual(ImageGenPool.guessedKind(forFileName: "krea2_identity_edit_v2_r64.safetensors"), .edit)
        XCTAssertEqual(ImageGenPool.guessedKind(forFileName: "krea2_style_reference.safetensors"), .edit)
        XCTAssertEqual(ImageGenPool.guessedKind(forFileName: "Anime_Inpaint.safetensors"), .edit)
        XCTAssertEqual(ImageGenPool.guessedKind(forFileName: "krea_general_edit.safetensors"), .edit)
    }

    func testStyleNamesStayStyle() {
        XCTAssertEqual(ImageGenPool.guessedKind(forFileName: "Krea2-2D动漫Anime_Flat_V20_nnegret.safetensors"), .style)
        XCTAssertEqual(ImageGenPool.guessedKind(forFileName: "Krea2-asia_cosplay_krea_2.safetensors"), .style)
    }
}
