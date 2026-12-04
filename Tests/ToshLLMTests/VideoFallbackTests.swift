// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// The ladder is the part that has to be right before any of it is wired up: a
/// retry that walks back up, flips orientation, or re-tries a shape the card
/// already refused costs a full sampling pass on a machine that takes minutes.
final class VideoFallbackTests: XCTestCase {
    private var h3: VideoGenModel { VideoGenCatalog.minimaxH3FL2VA }
    private var largest: VideoGenSize { VideoGenSize(width: 1344, height: 768) }

    func testLadderOnlyEverGetsSmaller() {
        // The streaming rung repeats the last shape on purpose, so it is left out
        // of the monotonic check: only the shape steps must descend.
        let steps = VideoFallback.ladder(for: h3, from: largest, vramGB: 16, offloadToCPU: false)
        let sizes = steps.filter { $0.extraArgs.isEmpty }.compactMap(\.size)
        XCTAssertFalse(sizes.isEmpty)
        var previous = largest.megapixels
        for size in sizes {
            XCTAssertLessThan(size.megapixels, previous)
            previous = size.megapixels
        }
    }

    func testLadderSkipsShapesTheCardCannotBuild() {
        // 1280x736 and 1344x768 both declare 20 GB, so neither may be a retry.
        let steps = VideoFallback.ladder(for: h3, from: largest, vramGB: 16, offloadToCPU: false)
        XCTAssertFalse(steps.contains { $0.size?.label == "1280x736" })
        XCTAssertEqual(steps.first?.size?.label, "1024x576")
    }

    func testPortraitStaysPortrait() {
        let steps = VideoFallback.ladder(for: h3, from: VideoGenSize(width: 768, height: 1344),
                                        vramGB: 16, offloadToCPU: false)
        XCTAssertEqual(steps.compactMap(\.size).first?.label, "576x1024")
        XCTAssertTrue(steps.compactMap(\.size).allSatisfy(\.isPortrait))
    }

    func testLadderIsCappedAtTwoShapes() {
        let steps = VideoFallback.ladder(for: h3, from: largest, vramGB: 24, offloadToCPU: false)
        XCTAssertLessThanOrEqual(steps.filter { $0.extraArgs.isEmpty }.count, VideoFallback.maxSteps)
    }

    func testLastRungStreamsTheWeights() {
        let steps = VideoFallback.ladder(for: h3, from: largest, vramGB: 16, offloadToCPU: false)
        XCTAssertEqual(steps.last?.extraArgs, ["--offload-to-cpu"])
        XCTAssertEqual(steps.last?.size?.label, steps.dropLast().last?.size?.label)
    }

    func testStreamingRungIsNotAddedTwice() {
        let steps = VideoFallback.ladder(for: h3, from: largest, vramGB: 16, offloadToCPU: true)
        XCTAssertFalse(steps.contains { $0.extraArgs.contains("--offload-to-cpu") })
    }

    func testSmallestShapeHasOnlyTheStreamingRung() {
        let steps = VideoFallback.ladder(for: h3, from: VideoGenSize(width: 640, height: 384),
                                        vramGB: 16, offloadToCPU: false)
        XCTAssertEqual(steps.count, 1)
        XCTAssertEqual(steps[0].extraArgs, ["--offload-to-cpu"])
        XCTAssertEqual(steps[0].size?.label, "640x384")
    }

    func testLabelsSayWhatChanged() {
        let steps = VideoFallback.ladder(for: h3, from: largest, vramGB: 16, offloadToCPU: false)
        XCTAssertEqual(steps.first?.label, "降档重试：1024x576")
        XCTAssertEqual(steps.last?.label, "降档重试：\(steps.last!.size!.label) + --offload-to-cpu")
    }

    func testOutOfMemoryIsRecognisedInEveryWording() {
        for log in ["ggml_backend_metal_buffer_type_alloc_buffer: failed to allocate 11.2 GB",
                    "Error: out of memory",
                    "cannot make enough memory for the graph",
                    "ggml_abort: graph compute aborted"] {
            XCTAssertEqual(VideoFallback.cause(log: log, status: 134), .outOfMemory, log)
        }
    }

    func testWatchdogAndRefusalAreToldApart() {
        XCTAssertEqual(VideoFallback.cause(log: "kIOGPUCommandBufferCallbackErrorTimeout", status: 5),
                       .watchdogTimeout)
        XCTAssertEqual(VideoFallback.cause(log: "error: unknown argument --nope", status: 1),
                       .engineRefused)
    }

    func testCancellationIsNeverARetry() {
        XCTAssertNil(VideoFallback.cause(log: "failed to allocate", status: 15))
        XCTAssertNil(VideoFallback.cause(log: "", status: 0))
    }

    func testOnlyTheTwoResourceCausesAreRetried() {
        XCTAssertTrue(VideoFailureCause.outOfMemory.isWorthRetrying)
        XCTAssertTrue(VideoFailureCause.watchdogTimeout.isWorthRetrying)
        XCTAssertFalse(VideoFailureCause.engineRefused.isWorthRetrying)
    }

    func testRemainingExtrapolatesFromPaidForWork() {
        XCTAssertEqual(VideoEstimate.remaining(done: 2, total: 8, elapsed: 60), 180)
        XCTAssertNil(VideoEstimate.remaining(done: 0, total: 8, elapsed: 60))
        XCTAssertNil(VideoEstimate.remaining(done: 8, total: 8, elapsed: 60))
        XCTAssertEqual(VideoEstimate.decodeRemaining(latentFrames: 6, done: 2, elapsed: 30), 60)
    }

    func testWordsRoundUpSoTheCountdownNeverShowsZero() {
        XCTAssertEqual(VideoEstimate.words(39.2), "40 s")
        XCTAssertEqual(VideoEstimate.words(60), "1 min")
        XCTAssertEqual(VideoEstimate.words(79.5), "1 min 20 s")
    }
}
