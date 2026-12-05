// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// "Reuse and edit" has to bring the whole request back, not just the sliders:
/// the prompt and the material are the parts worth editing.
final class VideoPanelRestoreTests: XCTestCase {

    private func record(prompt: String = "a fox in tall grass",
                        refImages: [String]? = nil,
                        refImage: String? = nil,
                        refImageFits: [Bool]? = nil,
                        refVideos: [String]? = nil,
                        refAudio: String? = nil,
                        initImage: String = "",
                        endImage: String? = nil,
                        canvasScale: Double? = nil,
                        loras: [String]? = nil) -> VideoRunRecord {
        VideoRunRecord(model: VideoGenCatalog.minimaxH3FL2VA.name,
                       prompt: prompt, negativePrompt: "blurry",
                       width: 1344, height: 768, frameCount: 56, steps: 12, seed: 7,
                       fps: 24, initImage: initImage, endImage: endImage,
                       refImage: refImage, refImages: refImages, refAudio: refAudio,
                       refVideos: refVideos, refImageFits: refImageFits,
                       logPath: "/tmp/x.log", segments: 2,
                       canvasScale: canvasScale, loras: loras)
    }

    func testPromptAndEverySettingComeBack() {
        let restore = VideoPanelRestore(record: record(), exists: { _ in true })
        XCTAssertEqual(restore.prompt, "a fox in tall grass")
        XCTAssertEqual(restore.model, VideoGenCatalog.minimaxH3FL2VA.name)
        XCTAssertEqual(restore.sizeLabel, "1344x768")
        XCTAssertEqual(restore.frames, 56)
        XCTAssertEqual(restore.steps, 12)
        XCTAssertEqual(restore.seed, 7)
        XCTAssertEqual(restore.segments, 2)
        XCTAssertEqual(restore.negativePrompt, "blurry")
        XCTAssertFalse(restore.opensReferences, "nothing to show in the reference section")
    }

    func testReferencesKeepPromptOrderAndDropTheMissingOnes() {
        let a = "/tmp/ref-a.png", b = "/tmp/ref-b.png", c = "/tmp/ref-c.png"
        let restore = VideoPanelRestore(
            record: record(refImages: [a, b, c], refImageFits: [true, false, true]),
            exists: { $0 != b })
        XCTAssertEqual(restore.refImages, [a, c], "a deleted picture must not leave a hole")
        XCTAssertEqual(restore.refFits, [a: true, c: true], "the fits move with their picture")
        XCTAssertTrue(restore.opensReferences)
    }

    func testOldRecordsWithASingleReferenceStillRestore() {
        let restore = VideoPanelRestore(record: record(refImage: "/tmp/only.png"),
                                        exists: { _ in true })
        XCTAssertEqual(restore.refImages, ["/tmp/only.png"])
    }

    func testRepeatedPictureIsNotListedTwice() {
        let a = "/tmp/ref-a.png"
        let restore = VideoPanelRestore(record: record(refImages: [a, a]),
                                        exists: { _ in true })
        XCTAssertEqual(restore.refImages, [a], "the fit map is keyed by path")
    }

    func testReferencesAreCappedAtWhatThePanelCanHold() {
        let many = (0..<12).map { "/tmp/ref-\($0).png" }
        let restore = VideoPanelRestore(record: record(refImages: many), exists: { _ in true })
        XCTAssertEqual(restore.refImages.count, VideoGenCatalog.maxReferences)
    }

    func testClipsAndAudioComeBackOnlyWhenTheFilesAreThere() {
        let restore = VideoPanelRestore(
            record: record(refVideos: ["/tmp/clip.mov", "/tmp/gone.mov"], refAudio: "/tmp/gone.wav"),
            exists: { $0 != "/tmp/gone.mov" && $0 != "/tmp/gone.wav" })
        XCTAssertEqual(restore.refVideos, ["/tmp/clip.mov"])
        XCTAssertEqual(restore.refAudio, "")
        XCTAssertTrue(restore.opensReferences)
    }

    func testAudioAloneCountsAsMaterial() {
        // The soundtrack was restored but the section stayed folded, so the only
        // thing the clip conditioned on was invisible.
        let restore = VideoPanelRestore(record: record(refAudio: "/tmp/track.wav"),
                                        exists: { _ in true })
        XCTAssertEqual(restore.refAudio, "/tmp/track.wav")
        XCTAssertTrue(restore.opensReferences)
        XCTAssertTrue(restore.hasMaterial)
    }

    func testCanvasAndAdaptersComeBackWithTheRun() {
        // A 1280x736 clip sampled at half canvas with the 8-step LoRA: reuse used
        // to bring back 8 steps at full size and without the adapter.
        let restore = VideoPanelRestore(
            record: record(canvasScale: 0.5,
                           loras: ["h3_fl2v_turbo_8step_sd=1.00"]),
            exists: { _ in true })
        XCTAssertEqual(restore.canvasScale, 0.5)
        XCTAssertEqual(restore.loras, ["h3_fl2v_turbo_8step_sd=1.00"])
    }

    func testRecordsFromBeforeTheCanvasCarryNoScale() {
        let restore = VideoPanelRestore(record: record(), exists: { _ in true })
        XCTAssertNil(restore.canvasScale, "old run.json means full size, not whatever is set now")
        XCTAssertTrue(restore.loras.isEmpty)
    }

    func testKeyframesComeBackAndOpenTheSection() {
        let restore = VideoPanelRestore(
            record: record(initImage: "/tmp/first.png", endImage: "/tmp/last.png"),
            exists: { _ in true })
        XCTAssertEqual(restore.initImage, "/tmp/first.png")
        XCTAssertEqual(restore.endImage, "/tmp/last.png")
        XCTAssertTrue(restore.opensReferences)
    }
}
