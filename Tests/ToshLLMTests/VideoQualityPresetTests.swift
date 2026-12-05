// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// The presets are a measured claim about this card, so the numbers they carry
/// have to stay inside what the catalog declares for H3.
final class VideoQualityPresetTests: XCTestCase {

    func testEveryPresetUsesADeclaredH3Shape() {
        let sizes = Set(VideoGenCatalog.minimaxH3FL2VA.sizes.map(\.label))
        for preset in VideoQualityPreset.all {
            XCTAssertTrue(sizes.contains(preset.sizeLabel), "\(preset.id) asks for \(preset.sizeLabel)")
        }
    }

    func testQualityPresetIsTheEightStepRecipeThatWasMeasuredBest() {
        XCTAssertEqual(VideoQualityPreset.quality.lora, "h3_fl2v_turbo_8step_sd")
        XCTAssertEqual(VideoQualityPreset.quality.steps, 8)
        XCTAssertEqual(VideoQualityPreset.quality.sizeLabel, "1024x576")
        XCTAssertEqual(VideoQualityPreset.quality.canvas, 0, "no internal canvas: interpolation is not detail")
    }

    func testFastPresetStaysFast() {
        XCTAssertEqual(VideoQualityPreset.fast.steps, 4)
        XCTAssertEqual(VideoQualityPreset.fast.sizeLabel, "864x480")
    }

    func testMatchingNeedsAllFourValues() {
        XCTAssertEqual(VideoQualityPreset.matching(loraNames: ["h3_fl2v_turbo_8step_sd"], steps: 8,
                                                   sizeLabel: "1024x576", canvas: 0),
                       .quality)
        XCTAssertNil(VideoQualityPreset.matching(loraNames: ["h3_fl2v_turbo_8step_sd"], steps: 12,
                                                 sizeLabel: "1024x576", canvas: 0),
                     "a hand-set step count is not the preset")
        XCTAssertNil(VideoQualityPreset.matching(loraNames: [], steps: 8,
                                                 sizeLabel: "1024x576", canvas: 0))
        XCTAssertNil(VideoQualityPreset.matching(loraNames: ["h3_fl2v_turbo_8step_sd", "other"], steps: 8,
                                                 sizeLabel: "1024x576", canvas: 0),
                     "a second adapter changes the result even at the same steps")
        XCTAssertNil(VideoQualityPreset.matching(loraNames: ["h3_fl2v_turbo_8step_sd"], steps: 8,
                                                 sizeLabel: "1024x576", canvas: 0.5),
                     "half canvas is a look, not the preset")
    }

    func testAPresetWithoutItsLoraStillOffersTheRest() {
        XCTAssertTrue(VideoQualityPreset.quality.applies(["h3_fl2v_turbo_8step_sd"]))
        XCTAssertFalse(VideoQualityPreset.quality.applies(["h3_fl2v_turbo_4step_sd"]),
                       "the menu has to be able to grey itself out when the file is missing")
    }
}
