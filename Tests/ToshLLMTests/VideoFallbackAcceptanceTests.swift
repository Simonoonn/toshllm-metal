// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// The shape that used to abort on this card, run for real: 1344x768 with the
/// weights resident (22 frames, under the streaming threshold). Measured 2026-12-04
/// at 290 s, and again at 56 frames (816 s) and 124 frames (2110 s) with the
/// weights streamed — which is why the fallback ladder never fires here any more
/// and stays covered by its unit tests only:
///
///     TOSH_REAL_H3=1 TOSH_SD_CLI=... ./scripts/test.sh --filter VideoFallbackAcceptanceTests
@MainActor
final class VideoFallbackAcceptanceTests: XCTestCase {
    func testTheShapeThatUsedToAbortNowCompletes() async throws {
        guard ProcessInfo.processInfo.environment["TOSH_REAL_H3"] == "1" else {
            throw XCTSkip("需要真机 GPU 与 H3 权重：设置 TOSH_REAL_H3=1 再跑")
        }
        UserDefaults.standard.set(0.0, forKey: SettingsKeys.videoInternalScale)

        let model = VideoGenCatalog.minimaxH3FL2VA
        let models = ModelStore()
        let deadline = Date().addingTimeInterval(30)
        while !VideoGenerator.installed(model, in: models), Date() < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTAssertTrue(VideoGenerator.installed(model, in: models), "H3 权重没装好")

        let out = FileManager.default.temporaryDirectory
            .appendingPathComponent("tosh-fallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: out) }

        let gen = VideoGenerator()
        let finished = expectation(description: "run finished")
        gen.onFinish = { finished.fulfill() }
        gen.generate(model: model, models: models,
                     prompt: "晨雾里的寺庙石阶，一只黑猫从下往上慢慢走过。",
                     negativePrompt: model.negativePrompt,
                     width: 1344, height: 768, frames: 22, steps: 4,
                     seed: 20261205, fps: 24, gpuIndex: 0,
                     outputDirectory: out.path, segments: 1)
        await fulfillment(of: [finished], timeout: 2400)

        if case .failed(let why) = gen.state { XCTFail("渲染失败：\(why)") }
        XCTAssertEqual(gen.frameURLs.count, 22)
        // Nothing to fall back from: the run fits as asked.
        XCTAssertEqual(gen.fallbackAttempts, 0)
        XCTAssertTrue(gen.audioURL != nil || FileManager.default.fileExists(atPath: out.appendingPathComponent("audio.wav").path))
    }
}
