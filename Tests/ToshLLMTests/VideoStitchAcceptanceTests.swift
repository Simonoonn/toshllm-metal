// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import AVFoundation
@testable import ToshLLM

/// The one thing unit tests cannot prove: that two really sampled segments come
/// back as one clip with a continuous soundtrack. It needs the card, the engine
/// and about seven minutes, so it only runs on request:
///
///     TOSH_REAL_H3=1 ./scripts/test.sh --filter VideoStitchAcceptanceTests
///
/// The small 640×384 shape is used on purpose: it samples in about a minute per
/// segment on the RX 6800 and the seams and the audio are the same code at any size.
@MainActor
final class VideoStitchAcceptanceTests: XCTestCase {
    func testTwoRealSegmentsComeBackAsOneClipWithSound() async throws {
        guard ProcessInfo.processInfo.environment["TOSH_REAL_H3"] == "1" else {
            throw XCTSkip("需要真机 GPU 与 H3 权重：设置 TOSH_REAL_H3=1 再跑")
        }
        let model = VideoGenCatalog.minimaxH3FL2VA
        // ModelStore builds its file index off the main actor; the nested
        // imagen/h3/ files are only found once it is there.
        let models = ModelStore()
        let deadline = Date().addingTimeInterval(30)
        while !VideoGenerator.installed(model, in: models), Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(VideoGenerator.installed(model, in: models), "H3 权重没装好")
        XCTAssertTrue(VideoGenerator.engineInstalled, "sd-cli 没装好（可用 TOSH_SD_CLI 指过去）")

        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("tosh-stitch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }

        let gen = VideoGenerator()
        let finished = expectation(description: "run finished")
        gen.onFinish = { finished.fulfill() }
        gen.generate(model: model, models: models,
                     prompt: "晨雾里的寺庙石阶，一只黑猫从下往上慢慢走过，身后留下一行湿脚印。",
                     negativePrompt: model.negativePrompt,
                     width: 640, height: 384, frames: 22, steps: 4,
                     seed: 20261204, fps: 24, gpuIndex: 0,
                     outputDirectory: out.path, segments: 2)
        await fulfillment(of: [finished], timeout: 2400)

        if case .failed(let why) = gen.state { XCTFail("渲染失败：\(why)") }
        // Two 22-frame segments overlap at the seam, so the clip is longer than one.
        XCTAssertGreaterThan(gen.frameURLs.count, 22)
        XCTAssertEqual(gen.seamFrames.count, 1)
        // Every segment wrote a track, and the joined clip must have one too.
        XCTAssertEqual(gen.segmentAudioURLs.count, 2)
        let audio = try XCTUnwrap(gen.audioURL, "两段都有音轨，合成后却是静音")
        let asset = AVURLAsset(url: audio)
        let track = try await asset.loadTracks(withMediaType: .audio).first
        let duration = try await XCTUnwrap(track).load(.timeRange).duration.seconds
        // The soundtrack covers the picture (seam shortening is under a second).
        let pictureSeconds = Double(gen.frameURLs.count) / 24.0
        XCTAssertGreaterThan(duration, pictureSeconds * 0.9)
        // A complete run leaves no checkpoint behind.
        let runRoot = try XCTUnwrap(gen.frameURLs.first?.deletingLastPathComponent())
        XCTAssertNil(VideoResumeState.read(from: runRoot))
    }
}
