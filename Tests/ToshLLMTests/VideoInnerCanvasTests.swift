// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ToshLLM

/// The canvas arithmetic has to stay boring: a run at full size must be exactly
/// what it was before this existed, and a shrunken run must still hand back the
/// shape the user picked.
final class VideoInnerCanvasTests: XCTestCase {
    func testFullSizeChangesNothing() {
        let target = VideoGenSize(width: 864, height: 480)
        XCTAssertNil(VideoInnerCanvas.plan(target: target, scale: 0))
        XCTAssertNil(VideoInnerCanvas.plan(target: target, scale: 1))
        XCTAssertEqual(VideoInnerCanvas.renderSize(for: target, scale: 1), target)
    }

    func testHalfAndThreeQuartersLandOnThePatchGrid() {
        let target = VideoGenSize(width: 1344, height: 768)
        XCTAssertEqual(VideoInnerCanvas.renderSize(for: target, scale: 0.5),
                       VideoGenSize(width: 672, height: 384))
        // 1008x576 is not on the 32 grid: the engine would silently pad it to
        // 1024x576, so ask for that and keep the grown frame undistorted.
        XCTAssertEqual(VideoInnerCanvas.renderSize(for: target, scale: 0.75),
                       VideoGenSize(width: 1024, height: 576))
        // The odd shapes the panel also offers.
        XCTAssertEqual(VideoInnerCanvas.renderSize(for: VideoGenSize(width: 960, height: 544), scale: 0.5),
                       VideoGenSize(width: 480, height: 288))
    }

    func testEverySideIsAMultipleOfThirtyTwo() {
        for size in [VideoGenSize(width: 640, height: 384), VideoGenSize(width: 864, height: 480),
                     VideoGenSize(width: 960, height: 544), VideoGenSize(width: 1024, height: 576)] {
            for scale in [0.5, 0.75] {
                let render = VideoInnerCanvas.renderSize(for: size, scale: scale)
                XCTAssertEqual(render.width % 32, 0, "\(size.label) @\(scale)")
                XCTAssertEqual(render.height % 32, 0, "\(size.label) @\(scale)")
            }
        }
    }

    func testTheRenderIsStrictlySmallerButStillTheSameShape() {
        let target = VideoGenSize(width: 864, height: 480)
        let render = VideoInnerCanvas.renderSize(for: target, scale: 0.5)
        XCTAssertLessThan(render.megapixels, target.megapixels)
        XCTAssertEqual(render.isPortrait, target.isPortrait)
        // 1.75 against 1.8: rounding up to the 32 grid happens to land on the
        // target's aspect for this pair, and stays within a few percent elsewhere.
        XCTAssertEqual(render.aspectRatio, target.aspectRatio, accuracy: 0.1)
    }

    func testPlanCarriesBothShapesAndSaysSoInTheLog() {
        let plan = VideoInnerCanvas.plan(target: VideoGenSize(width: 1344, height: 768), scale: 0.5)
        XCTAssertEqual(plan?.isActive, true)
        XCTAssertEqual(plan?.note, "internal canvas: 672x384 rendered, 1344x768 out")
    }

    func testGrowingAFrameRewritesItAtTheTargetSize() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("canvas-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("frame_000.png")
        let half = CGContext(data: nil, width: 32, height: 18, bitsPerComponent: 8, bytesPerRow: 0,
                             space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        half.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.3, alpha: 1))
        half.fill(CGRect(x: 0, y: 0, width: 32, height: 18))
        let destination = CGImageDestinationCreateWithURL(
            url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, half.makeImage()!, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))

        XCTAssertTrue(VideoInnerCanvas.grow(url, to: VideoGenSize(width: 64, height: 36)))
        let grown = VideoGenerator.pixelSize(url)
        XCTAssertEqual(grown?.width, 64)
        XCTAssertEqual(grown?.height, 36)
        // Growing again to the same size is a no-op, not a re-encode.
        XCTAssertTrue(VideoInnerCanvas.grow(url, to: VideoGenSize(width: 64, height: 36)))
        XCTAssertEqual(VideoGenerator.pixelSize(url)?.width, 64)
    }
}
