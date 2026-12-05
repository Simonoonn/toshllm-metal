// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// An adapter is a delta on one network's tensors. The panel used to pass any
/// ticked file to whatever model was selected, so switching to Wan kept H3's
/// turbo LoRA tagged in the prompt.
final class VideoLoraFamilyTests: XCTestCase {

    private var h3: VideoGenModel { VideoGenCatalog.minimaxH3FL2VA }
    private var ref2va: VideoGenModel { VideoGenCatalog.minimaxH3Ref2VA }
    private var wan: VideoGenModel { VideoGenCatalog.wan22TI2V5B }

    func testTheShippedAccelerationLorasBelongToH3() {
        XCTAssertEqual(VideoLoraLibrary.family(ofLora: "h3_fl2v_turbo_4step_sd"), .h3)
        XCTAssertEqual(VideoLoraLibrary.family(ofLora: "h3_fl2v_turbo_8step_sd"), .h3)
        XCTAssertEqual(VideoLoraLibrary.family(ofLora: "minimax_h3_style"), .h3)
    }

    func testWanAdaptersAreRecognised() {
        XCTAssertEqual(VideoLoraLibrary.family(ofLora: "wan2.2_lightning_4step"), .wan)
    }

    func testAnUnknownNameIsTreatedAsGeneric() {
        XCTAssertNil(VideoLoraLibrary.family(ofLora: "film-grain-v2"))
        XCTAssertTrue(VideoLoraLibrary.fits("film-grain-v2", model: wan),
                      "a style adapter with no family in its name is not blocked")
    }

    func testH3LorasDoNotFitWanAndViceVersa() {
        XCTAssertTrue(VideoLoraLibrary.fits("h3_fl2v_turbo_8step_sd", model: h3))
        XCTAssertTrue(VideoLoraLibrary.fits("h3_fl2v_turbo_8step_sd", model: ref2va))
        XCTAssertFalse(VideoLoraLibrary.fits("h3_fl2v_turbo_8step_sd", model: wan))
        XCTAssertFalse(VideoLoraLibrary.fits("wan2.2_lightning_4step", model: h3))
        XCTAssertTrue(VideoLoraLibrary.fits("wan2.2_lightning_4step", model: wan))
    }

    func testModelFamiliesComeFromTheCatalogNames() {
        XCTAssertEqual(VideoLoraLibrary.family(of: h3), .h3)
        XCTAssertEqual(VideoLoraLibrary.family(of: ref2va), .h3)
        XCTAssertEqual(VideoLoraLibrary.family(of: wan), .wan)
    }
}
