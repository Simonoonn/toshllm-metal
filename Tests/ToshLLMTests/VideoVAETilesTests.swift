// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// The tiling plan is arithmetic over the canvas, so the three shapes that were
/// actually run on the card are the ones worth pinning down: the small draft, the
/// middle shape, and the largest one that fits.
final class VideoVAETilesTests: XCTestCase {
    private var h3: VideoGenModel { VideoGenCatalog.minimaxH3FL2VA }

    func testSmallCanvasGetsTheSmallTileAndTheTighterOverlap() {
        let plan = VideoVAETiles.plan(for: VideoGenSize(width: 640, height: 384))
        XCTAssertEqual(plan.side, 256)
        XCTAssertEqual(plan.overlap, "0.20")
    }

    func testPortraitAndLandscapeOfTheSamePixelsAgree() {
        XCTAssertEqual(VideoVAETiles.plan(for: VideoGenSize(width: 640, height: 384)),
                       VideoVAETiles.plan(for: VideoGenSize(width: 384, height: 640)))
    }

    func testMiddleCanvasStepsUpToTheMiddleTile() {
        XCTAssertEqual(VideoVAETiles.plan(for: VideoGenSize(width: 864, height: 480)).side, 320)
        XCTAssertEqual(VideoVAETiles.plan(for: VideoGenSize(width: 832, height: 480)).side, 288)
    }

    func testLargeCanvasUsesTheBigTile() {
        for size in [VideoGenSize(width: 960, height: 544),
                     VideoGenSize(width: 1344, height: 768),
                     VideoGenSize(width: 768, height: 1344)] {
            let plan = VideoVAETiles.plan(for: size)
            XCTAssertEqual(plan.side, 320)
            XCTAssertEqual(plan.overlap, "0.25")
        }
    }

    func testOnlyModelsWithADeclaredOverlapAreTuned() {
        // H3 declares 0.25, so it gets the per-shape plan.
        XCTAssertEqual(VideoVAETiles.overlap(for: h3, size: VideoGenSize(width: 640, height: 384)),
                       "0.20")
        // No size yet (the panel has not run anything): keep what the model says.
        XCTAssertEqual(VideoVAETiles.overlap(for: h3, size: nil), "0.25")
        // Wan has no declared overlap; the CLI default is what it decodes at.
        XCTAssertNil(VideoVAETiles.overlap(for: VideoGenCatalog.wan22TI2V5B,
                                           size: VideoGenSize(width: 832, height: 480)))
    }

    func testTilingArgsCarryThePlanForH3AndStaySilentForWan() {
        let h3Args = VideoGenLimits.tilingArgs(for: h3, enabled: true,
                                               size: VideoGenSize(width: 640, height: 384))
        XCTAssertEqual(h3Args, ["--vae-tiling", "--vae-tile-overlap", "0.20"])

        let wanArgs = VideoGenLimits.tilingArgs(for: VideoGenCatalog.wan22TI2V5B, enabled: true,
                                                size: VideoGenSize(width: 832, height: 480))
        XCTAssertEqual(wanArgs, ["--vae-tiling"])
    }

    func testTilingOffAddsNoOverlapEither() {
        XCTAssertEqual(VideoGenLimits.tilingArgs(for: h3, enabled: false,
                                                 size: VideoGenSize(width: 640, height: 384)),
                       [])
    }

    func testNoteNamesThePlanForTheLog() {
        XCTAssertEqual(VideoVAETiles.note(for: VideoGenSize(width: 960, height: 544)),
                       "vae tiles: 320 px, overlap 0.25 for 960x544")
    }
}
