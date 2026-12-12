// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

@MainActor
final class ImagePromptReaderTests: XCTestCase {
    // MARK: cleaning what a small model actually writes

    func testFenceAndPrefixAreStripped() {
        let raw = """
        ```text
        提示词：A red fox stands in tall grass at golden hour.
        ```
        """
        XCTAssertEqual(ImagePromptReader.clean(raw),
                       "A red fox stands in tall grass at golden hour.")
    }

    func testPromptLabelInEnglishIsStripped() {
        XCTAssertEqual(ImagePromptReader.clean("Prompt: A quiet harbour at dawn."),
                       "A quiet harbour at dawn.")
    }

    func testQuotesAroundTheParagraphAreDropped() {
        XCTAssertEqual(ImagePromptReader.clean("“A fox in snow.”"), "A fox in snow.")
    }

    /// The engine wants one paragraph; a chat model likes to hand back five lines.
    func testBlankLinesCollapseIntoOneParagraph() {
        let raw = "A fox in tall grass.\n\nWarm rim light from the left.\n\nMuted olive palette."
        XCTAssertEqual(ImagePromptReader.clean(raw),
                       "A fox in tall grass. Warm rim light from the left. Muted olive palette.")
    }

    /// The 2B Qwen3-VL loops: it repeats the last three sentences forever. The
    /// paragraph has to stop at the first repeat instead of filling the box.
    func testRepeatingParagraphIsCutAtTheFirstRepeat() {
        let one = "The image is a photograph with a natural, realistic look."
        let two = "The lighting is golden hour and the palette is warm."
        let three = "The fox is in profile, its tail long and bushy."
        let looped = ([one, two, three, one, two, three, one, two, three]).joined(separator: " ")
        let cleaned = ImagePromptReader.clean(looped)
        XCTAssertEqual(cleaned, [one, two, three].joined(separator: " "))
    }

    func testDedupeKeepsShortRepeatsThatAreReal() {
        let text = "A fox. A fox walks. A fox walks away."
        XCTAssertEqual(ImagePromptReader.dedupe(text), text)
    }

    func testDedupeCapsTheLength() {
        var parts: [String] = []
        for i in 0 ..< 200 { parts.append("Sentence number \(i) adds a little more detail.") }
        let capped = ImagePromptReader.dedupe(parts.joined(separator: " "))
        XCTAssertLessThanOrEqual(capped.count, 1450)
    }

    /// The real 2B answer: one comma-run sentence, then the same tail again.
    func testCommaLoopIsCutWhereItStartsAgain() {
        let looped = "A medium shot of a red fox walking through tall dry grass in a field, "
            + "the light is golden and warm, the background is blurred, "
            + "the image has a cinematic quality, the fox is in profile, the grass is dry and golden, "
            + "the light is golden and warm, the background is blurred, "
            + "the image has a cinematic quality, the fox is in profile, the grass is dry and golden."
        let cleaned = ImagePromptReader.clean(looped)
        XCTAssertEqual(cleaned,
                       "A medium shot of a red fox walking through tall dry grass in a field, "
                       + "the light is golden and warm, the background is blurred, "
                       + "the image has a cinematic quality, the fox is in profile, "
                       + "the grass is dry and golden.")
    }

    func testEmptyAnswerStaysEmpty() {
        XCTAssertEqual(ImagePromptReader.clean("   \n\n  "), "")
    }

    /// The system prompt must ask for prose, not a shopping list, and must forbid
    /// inventing what the picture does not show.
    func testSystemPromptAsksForOneParagraphAndNoInventedFacts() {
        let prompt = ImagePromptReader.systemPrompt(family: .classic)
        XCTAssertTrue(prompt.contains("ONE English paragraph"))
        XCTAssertTrue(prompt.contains("never invent"))
        XCTAssertTrue(prompt.contains("no bullet points"))
    }

    func testQwenFamilyAsksForTheLongerShape() {
        XCTAssertTrue(ImagePromptReader.systemPrompt(family: .qwen).contains("120–180 words"))
        XCTAssertTrue(ImagePromptReader.systemPrompt(family: .classic).contains("80–140 words"))
    }

    // MARK: the sidecar that makes "reuse prompt" survive a restart

    func testSidecarRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("toshllm_0001.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: image)

        let meta = ImageSidecar(prompt: "A fox in tall grass", negativePrompt: "blur",
                                seed: 42, width: 1024, height: 576, steps: 25,
                                model: "Qwen-Image 2.1", instanceLabel: "1 · Qwen-Image 2.1")
        meta.write(for: image)

        XCTAssertEqual(ImageSidecar.url(for: image).lastPathComponent, "toshllm_0001.png.json")
        XCTAssertEqual(ImageSidecar.read(image), meta)
    }

    func testMissingSidecarReadsAsNil() {
        let image = FileManager.default.temporaryDirectory.appendingPathComponent("nope_\(UUID()).png")
        XCTAssertNil(ImageSidecar.read(image))
    }

    /// An old sidecar written before a field existed must still decode, or the
    /// prompt would silently vanish on the next launch.
    func testPartialSidecarDecodes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let image = dir.appendingPathComponent("toshllm_0002.png")
        try Data([0x89]).write(to: image)
        try Data(#"{"prompt":"A harbour"}"#.utf8).write(to: ImageSidecar.url(for: image))

        let meta = ImageSidecar.read(image)
        XCTAssertEqual(meta?.prompt, "A harbour")
        XCTAssertEqual(meta?.seed, -1)
        XCTAssertEqual(meta?.steps, 0)
    }
}