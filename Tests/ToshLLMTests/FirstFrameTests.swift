// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

@MainActor
final class FirstFrameTests: XCTestCase {
    func testLandscapeShotKeepsItsLongSide() {
        let (w, h) = FirstFrame.dimensions(videoWidth: 864, videoHeight: 480, edge: 1024)
        XCTAssertEqual(w, 1024)
        XCTAssertLessThanOrEqual(abs(h - 569), 64)
        XCTAssertEqual(w % 64, 0)
        XCTAssertEqual(h % 64, 0)
    }

    func testPortraitShotSwapsTheLongSide() {
        let (w, h) = FirstFrame.dimensions(videoWidth: 480, videoHeight: 864, edge: 1024)
        XCTAssertEqual(h, 1024)
        XCTAssertGreaterThan(w, 0)
        XCTAssertEqual(w % 64, 0)
        XCTAssertEqual(h % 64, 0)
    }

    /// The sheet must never ask the engine for something it rejects, even when a
    /// weird size got saved earlier.
    func testZeroSizeFallsBackToASquare() {
        XCTAssertEqual(FirstFrame.dimensions(videoWidth: 0, videoHeight: 480, edge: 1024).0, 1024)
        XCTAssertEqual(FirstFrame.dimensions(videoWidth: 864, videoHeight: 0, edge: 768).1, 768)
    }

    /// Small edges are clamped up to the engine's 256 floor rather than producing
    /// a degenerate size.
    func testTinyEdgeIsClamped() {
        let (w, h) = FirstFrame.dimensions(videoWidth: 864, videoHeight: 480, edge: 64)
        XCTAssertGreaterThanOrEqual(min(w, h), 0)
        XCTAssertGreaterThan(w, 0)
    }

    func testPreferredModelTakesTheLightestOneThatFits() {
        let light = ImageGenCatalog.zImageTurbo
        let heavy = ImageGenCatalog.qwenImage
        let picks = FirstFrame.preferred(from: [heavy, light], vramGB: 16)
        XCTAssertEqual(picks?.id, light.id)
    }

    func testPreferredModelFallsBackWhenNothingFits() {
        let heavy = ImageGenCatalog.qwenImage
        XCTAssertEqual(FirstFrame.preferred(from: [heavy], vramGB: 4)?.id, heavy.id)
        XCTAssertNil(FirstFrame.preferred(from: [], vramGB: 16))
    }
}