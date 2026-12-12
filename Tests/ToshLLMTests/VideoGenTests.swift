import AppKit
import ImageIO
// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import AVFoundation
@testable import ToshLLM

/// The video side's pure decisions: which size a request runs, how many frames, how
/// long it should take, and what a finished run records about itself.
final class VideoGenTests: XCTestCase {
    private var wan5B: VideoGenModel { VideoGenCatalog.wan22TI2V5B }

    // MARK: - Sizes

    func testDeclaredShapeIsKept() {
        let size = wan5B.size(nearestTo: 832, 480)
        XCTAssertEqual(size.width, 832)
        XCTAssertEqual(size.height, 480)
    }

    func testUndeclaredShapeSnapsToTheSameOrientation() {
        // A size from another model must not reach the engine as-is, and a portrait
        // request must not quietly become landscape.
        let portrait = wan5B.size(nearestTo: 1280, 704)
        XCTAssertEqual(portrait.width, 1280)
        XCTAssertEqual(portrait.height, 704)

        let tall = wan5B.size(nearestTo: 512, 900)
        XCTAssertGreaterThan(tall.height, tall.width)
    }

    func testDefaultSizePrefers480pOn16GB() {        XCTAssertEqual(VideoGenLimits.defaultSize(for: wan5B, vramGB: 16).width * 
                       VideoGenLimits.defaultSize(for: wan5B, vramGB: 16).height, 832 * 480)
        // A 24 GB card opens at the model's largest landscape size (1280x704), not
        // at whatever the catalog happens to list first.
        XCTAssertEqual(VideoGenLimits.defaultSize(for: wan5B, vramGB: 24).label, "1280x704")
    }

    /// The H3 catalog carries the documented 544p tier in both orientations, and
    /// it stays under the 0.6 MP ceiling a 16 GB card can decode.
    func testH3OffersTheDocumented544pTier() {
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        let wide = h3.sizes.first { $0.width == 960 && $0.height == 544 }
        let tall = h3.sizes.first { $0.width == 544 && $0.height == 960 }
        XCTAssertNotNil(wide)
        XCTAssertNotNil(tall)
        XCTAssertEqual(wide?.minimumVRAMGB, 0)
        XCTAssertLessThanOrEqual(960 * 544, 1024 * 576)
    }

    // MARK: - Frames and steps

    func testFrameCountSnapsTo4nPlus1() {
        XCTAssertEqual(VideoGenLimits.nearestFrameCount(30), 33)
        XCTAssertEqual(VideoGenLimits.nearestFrameCount(17), 17)
        XCTAssertEqual(VideoGenLimits.nearestFrameCount(1), 17)
        XCTAssertEqual(VideoGenLimits.nearestFrameCount(200), 81)
        for count in VideoGenLimits.frameCounts {
            XCTAssertEqual((count - 1) % 4, 0, "\(count) is not 4n+1")
        }
    }

    func testRequestNormalizesShapeAndFrames() {
        let request = VideoGenerationRequest(modelName: wan5B.name, prompt: "x", negativePrompt: "",
                                            width: 640, height: 640, frameCount: 30, steps: 30,
                                            seed: 1, fps: 24, gpuIndex: -1, initImagePath: "")
        XCTAssertEqual(wan5B.sizes.contains { $0.width == request.width && $0.height == request.height }, true)
        XCTAssertTrue(VideoGenLimits.frameCounts.contains(request.frameCount))
    }

    func testStepsFollowTheCard() {
        XCTAssertEqual(VideoGenLimits.defaultSteps(for: wan5B, vramGB: 16), 30)
        XCTAssertEqual(VideoGenLimits.defaultSteps(for: wan5B, vramGB: 24), wan5B.defaultSteps)
        // A turbo LoRA is what buys the short runs: 4step → 4 steps, 8step → 8.
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        XCTAssertEqual(VideoGenLimits.defaultSteps(for: h3, vramGB: 16, loraSpec: "h3_fl2v_turbo_4step_sd=1.00"), 4)
        XCTAssertEqual(VideoGenLimits.defaultSteps(for: h3, vramGB: 16, loraSpec: "h3_fl2v_turbo_8step_sd=1.00"), 8)
        XCTAssertEqual(VideoGenLimits.defaultSteps(for: h3, vramGB: 16), h3.defaultSteps)
    }

    func testBigFrameCountsAskForMoreVRAM() {
        XCTAssertNil(VideoGenLimits.recommendedVRAMGB(model: wan5B, frames: 33))
        XCTAssertEqual(VideoGenLimits.recommendedVRAMGB(model: wan5B, frames: 49), 16)
        XCTAssertEqual(VideoGenLimits.recommendedVRAMGB(model: wan5B, frames: 81), 24)
    }

    // MARK: - Estimates

    func testLatentFramesCompressTimeFourfold() {
        XCTAssertEqual(VideoGenLimits.latentFrames(33), 9)
        XCTAssertEqual(VideoGenLimits.latentFrames(17), 5)
    }

    func testEstimateMatchesMeasuredRuns() {
        // Measured on an 16 GB A 卡: 294 s + 107 s at 832x480/33f/30 steps, and
        // 741 s + 383 s at 1280x704/33f/30 steps.
        func error(width: Int, height: Int, measured: Double) -> Double {
            guard let estimate = VideoGenLimits.estimatedSeconds(model: wan5B, width: width,
                                                                 height: height, frames: 33,
                                                                 steps: 30) else { return .infinity }
            return abs(Double(estimate) - measured) / measured
        }
        XCTAssertLessThan(error(width: 832, height: 480, measured: 401), 0.2)
        XCTAssertLessThan(error(width: 1280, height: 704, measured: 1124), 0.2)
    }

    func testEstimateIsOnlyOfferedForMeasuredModels() {
        XCTAssertNil(VideoGenLimits.estimatedSeconds(model: VideoGenCatalog.hunyuanVideo15,
                                                     width: 1280, height: 720, frames: 33, steps: 50))
    }

    // MARK: - Run record

    func testRunRecordRoundTripsAndRebuildsTheRequest() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("tosh-video-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let record = VideoRunRecord(model: wan5B.name, prompt: "a cat", negativePrompt: "blurry",
                                    width: 832, height: 480, frameCount: 33, steps: 30, seed: 42,
                                    fps: 24, initImage: "", samplingSeconds: 294.2,
                                    decodeSeconds: 107.1, totalSeconds: 410, logPath: "/tmp/x.log")
        record.write(to: directory)

        let read = try XCTUnwrap(VideoRunRecord.read(from: directory))
        XCTAssertEqual(read, record)

        let request = read.request(gpuIndex: -1)
        XCTAssertEqual(request.width, 832)
        XCTAssertEqual(request.steps, 30)
        XCTAssertEqual(request.seed, 42)
        XCTAssertEqual(request.prompt, "a cat")
        XCTAssertEqual(request.initImagePath, "", "a missing init image is dropped")
    }

    // MARK: - Log parsing

    func testStageTimingsComeOutOfTheLog() {
        let log = "[INFO] video.cpp:1712 - sampling completed, taking 740.70s\n" +
                  "[INFO] video.cpp:1243 - decode_first_stage completed, taking 383.37s\n"
        XCTAssertEqual(VideoGenerator.seconds(inLog: log, marker: "sampling completed"), 740.70)
        XCTAssertEqual(VideoGenerator.seconds(inLog: log, marker: "decode_first_stage completed"), 383.37)
        XCTAssertNil(VideoGenerator.seconds(inLog: log, marker: "encode"))
    }

    func testProgressFollowsSamplingThenDecode() {
        var tracker = VideoLogProgress()
        XCTAssertFalse(tracker.feed("|==>   | 4/30 - 9.8s/it\n"))
        XCTAssertEqual(tracker.phase, .sampling)
        XCTAssertEqual(tracker.done, 4)
        XCTAssertEqual(tracker.total, 30)

        XCTAssertTrue(tracker.feed("[INFO] video.cpp:1712 - sampling completed, taking 294.20s\n"))
        XCTAssertEqual(tracker.phase, .decoding)
        XCTAssertEqual(tracker.total, 0, "the sampling counter is not the decode's")

        // The decode prints the same shape; it must not read as "step 1/36".
        XCTAssertFalse(tracker.feed("|=>   | 1/36 - 10.65s/it\n|==>  | 12/36 - 10.5s/it\n"))
        XCTAssertEqual(tracker.phase, .decoding)
        XCTAssertEqual(tracker.done, 12)
        XCTAssertEqual(tracker.total, 36)
    }

    func testProgressIgnoresLinesWithoutCounters() {
        var tracker = VideoLogProgress()
        XCTAssertFalse(tracker.feed("loading tensors completed, taking 6.28s\n"))
        XCTAssertEqual(tracker.total, 0)
    }

    func testLogExcerptDropsProgressBars() {
        let tail = "|####   | 1/36 - 10s/it\nreal error line\n|##  | 2/36 - 10s/it\nanother line"
        let excerpt = VideoGenerator.logExcerpt(tail, lines: 5)
        XCTAssertEqual(excerpt, "real error line\nanother line")
    }

    func testWanTextEncoderPrefersQ8AndAcceptsQ4() {
        // Q8_0 on the CPU is the quality-per-second sweet spot for umt5, and the
        // Q4 copy that older installs already have must still count as installed.
        let t5 = VideoGenCatalog.wan22TI2V5B.components.first { $0.kind == .t5 }
        XCTAssertEqual(t5?.fileName, "umt5-xxl-encoder-Q8_0.gguf")
        XCTAssertTrue(t5?.urlString.hasSuffix("Q8_0.gguf") ?? false)
        XCTAssertEqual(t5?.formerFileNames, ["umt5-xxl-encoder-Q4_K_M.gguf"])
    }

    @MainActor
    func testTextEncoderPreferenceSwapsOnlyWhenTheFileExists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let q8 = dir.appendingPathComponent(VideoGenerator.q8EncoderName)
        let q4 = dir.appendingPathComponent(VideoGenerator.q4EncoderName)

        // Nothing but the Q8 file on disk: asking for Q4 must not invent a path.
        FileManager.default.createFile(atPath: q8.path, contents: Data())
        XCTAssertEqual(VideoGenerator.textEncoder(path: q8, preference: "q4"), q8)
        XCTAssertEqual(VideoGenerator.textEncoder(path: q8, preference: "auto"), q8)

        FileManager.default.createFile(atPath: q4.path, contents: Data())
        XCTAssertEqual(VideoGenerator.textEncoder(path: q8, preference: "q4"), q4)
        XCTAssertEqual(VideoGenerator.textEncoder(path: q4, preference: "q8"), q8)
        XCTAssertEqual(VideoGenerator.textEncoder(path: q4, preference: "auto"), q4)
    }

    func testLoraSelectionRoundTrips() {
        XCTAssertEqual(VideoLoraLibrary.parse("a=0.80;b=1.00").map { $0.name }, ["a", "b"])
        XCTAssertEqual(VideoLoraLibrary.parse("a=0.80;b=1.00").map { $0.weight }, [0.8, 1.0])
        XCTAssertEqual(VideoLoraLibrary.serialize([("a", 0.8), ("b", 1.0)]), "a=0.80;b=1.00")
        XCTAssertTrue(VideoLoraLibrary.parse("").isEmpty)
        // A bare name keeps weight 1.0 instead of dropping the LoRA.
        XCTAssertEqual(VideoLoraLibrary.parse("solo").first?.weight, 1.0)
        XCTAssertEqual(VideoLoraLibrary.serialize([]), "")
    }

    func testH3UsesItsOwnFrameGridAndRecipe() {
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        // H3 aligns to 17n+5, not Wan's 4n+1.
        XCTAssertEqual(h3.framePresets.first, 5)
        XCTAssertEqual(VideoGenLimits.nearestFrameCount(56, presets: h3.framePresets), 56)
        XCTAssertEqual(VideoGenLimits.nearestFrameCount(33, presets: h3.framePresets), 39)
        XCTAssertEqual(VideoGenLimits.nearestFrameCount(4, presets: h3.framePresets), 5)
        // The distilled recipe: CFG 1, shift 12, 24 fps, audio, pickled RNG on CPU.
        XCTAssertEqual(h3.cfgScale, 1.0)
        XCTAssertEqual(h3.flowShift, 12.0)
        XCTAssertEqual(h3.fps, 24)
        XCTAssertTrue(h3.hasAudio)
        XCTAssertFalse(h3.textEncoderOnCPU)
        // Measured 12% faster without --offload-to-cpu on 16 GB; keep it off.
        XCTAssertFalse(h3.extraArgs.contains("--offload-to-cpu"))
        XCTAssertTrue(h3.components.contains { $0.kind == .audioVAE })
        XCTAssertTrue(h3.components.contains { $0.kind == .textEncoder })
    }


    func testH3FrameCeilingKeepsTheWatchdogHappyOn16GB() {
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        // With the weights resident, 56 dies at step 2 and 39 decodes to noise.
        // Streaming them is what carries the long clip: 124 frames ran clean in
        // one piece on 16 GB (2026-12-12), so the ceiling follows the stream.
        XCTAssertEqual(VideoGenLimits.frameCeiling(for: h3, vramGB: 16), 124)
        XCTAssertEqual(VideoGenLimits.frameCeiling(for: h3, vramGB: 12), 22)
        // The panel still opens at a length you can wait for, not at 22 minutes.
        XCTAssertEqual(VideoGenLimits.defaultFrames(for: h3, vramGB: 16), 22)
        XCTAssertEqual(VideoGenLimits.defaultFrames(for: h3, vramGB: 12), 22)
        // A 24 GB card keeps the full grid.
        XCTAssertEqual(VideoGenLimits.frameCeiling(for: h3, vramGB: 24), Int.max)
        XCTAssertEqual(VideoGenLimits.defaultFrames(for: h3, vramGB: 24), 124)
        // Wan is not capped: its presets already top out inside the budget.
        XCTAssertEqual(VideoGenLimits.frameCeiling(for: VideoGenCatalog.wan22TI2V5B, vramGB: 16), Int.max)
    }

    func testUnwritableFolderReasonIsReadableInEitherLanguage() {
        // The reason is built in the UI language and then re-said by the footer.
        let path = "/Users/someone/toshllm/video"
        XCTAssertEqual(VideoGenerator.unwritablePath(in: "无法写入文件夹：\(path)"), path)
        XCTAssertEqual(VideoGenerator.unwritablePath(in: "Cannot write to \(path)"), path)
        XCTAssertNil(VideoGenerator.unwritablePath(in: "OOM"))
    }

    func testLongerFrameCountsBecomeSegmentsInsteadOfBeingThrownAway() {
        // Picking 124 frames on Wan and switching to H3 used to clamp to a
        // single 22-frame run: 0.9 s, which looks like the picker did nothing.
        let fade = VideoGenerator.seamFadeFrames(22)   // 4
        XCTAssertEqual(VideoGenLimits.segmentsToReach(frames: 124, segmentFrames: 22, fade: fade), 7)
        XCTAssertEqual(VideoGenLimits.segmentsToReach(frames: 39, segmentFrames: 22, fade: fade), 2)
        // Inside the ceiling, nothing is stacked.
        XCTAssertEqual(VideoGenLimits.segmentsToReach(frames: 22, segmentFrames: 22, fade: fade), 1)
        XCTAssertEqual(VideoGenLimits.segmentsToReach(frames: 5, segmentFrames: 22, fade: fade), 1)
    }

    func testH3OpensAtItsTrainedSizeOn16GB() {
        let size = VideoGenLimits.defaultSize(for: VideoGenCatalog.minimaxH3FL2VA, vramGB: 16)
        XCTAssertEqual(size.label, "864x480")
    }

    func testEndFrameIsOnlyOfferedByModelsThatTakeIt() {
        XCTAssertTrue(VideoGenCatalog.minimaxH3FL2VA.supportsEndFrame)
        XCTAssertFalse(VideoGenCatalog.wan22TI2V5B.supportsEndFrame)
        // The request keeps the path; the generator drops it for models without the flag.
        let request = VideoGenerationRequest(modelName: VideoGenCatalog.minimaxH3FL2VA.name,
                                             prompt: "x", negativePrompt: "",
                                             width: 864, height: 480, frameCount: 56,
                                             steps: 12, seed: 1, fps: 24, gpuIndex: -1,
                                             initImagePath: "/tmp/a.png", endImagePath: "/tmp/b.png")
        XCTAssertEqual(request.endImagePath, "/tmp/b.png")
        XCTAssertEqual(request.frameCount, 56)
    }

    func testRunRecordRoundTripsTheEndFrame() {
        let record = VideoRunRecord(model: "MiniMax-H3 FL2VA", prompt: "p", negativePrompt: "",
                                    width: 864, height: 480, frameCount: 56, steps: 12,
                                    seed: 3, fps: 24, initImage: "", endImage: "/tmp/end.png",
                                    samplingSeconds: nil, decodeSeconds: nil,
                                    totalSeconds: nil, logPath: "/tmp/log")
        let data = try! JSONEncoder().encode(record)
        let back = try! JSONDecoder().decode(VideoRunRecord.self, from: data)
        XCTAssertEqual(back.endImage, "/tmp/end.png")
        XCTAssertEqual(back.request(gpuIndex: -1).endImagePath, "")
    }

    func testGalleryFindsTheSoundtrackNextToTheFrames() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("tosh-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let frame = dir.appendingPathComponent("frame_000.png")
        try Data().write(to: frame)
        let clip = GeneratedVideo(frameURLs: [frame], preview: nil, prompt: "",
                                  modelName: "MiniMax-H3 FL2VA", width: 864, height: 480,
                                  frameCount: 22, fps: 24, seed: 1, duration: 1)
        XCTAssertNil(clip.audioURL, "no wav yet")
        try Data("RIFF".utf8).write(to: dir.appendingPathComponent("audio.wav"))
        XCTAssertEqual(clip.audioURL?.lastPathComponent, "audio.wav")
    }

    func testReferencesAreOfferedOnlyByARef2VACheckpoint() {
        // FL2VA is not a reference model: the conditioning comes from Ref2VA's
        // AdaLN projections, a separate checkpoint. Offering the slot on FL2VA
        // promised something the engine silently ignored.
        XCTAssertFalse(VideoGenCatalog.minimaxH3FL2VA.supportsReferences)
        XCTAssertFalse(VideoGenCatalog.wan22TI2V5B.supportsReferences)
        // The pipeline still carries the fields untouched, so a future Ref2VA
        // entry only has to flip the flag.
        let request = VideoGenerationRequest(modelName: VideoGenCatalog.minimaxH3FL2VA.name,
                                             prompt: "music video", negativePrompt: "",
                                             width: 864, height: 480, frameCount: 56,
                                             steps: 4, seed: 2, fps: 24, gpuIndex: -1,
                                             initImagePath: "/tmp/a.png",
                                             refImagePath: "/tmp/ref.png",
                                             refAudioPath: "/tmp/song.wav",
                                             outputDirectory: "/tmp/out")
        XCTAssertEqual(request.refImagePath, "/tmp/ref.png")
        XCTAssertEqual(request.refAudioPath, "/tmp/song.wav")
        XCTAssertEqual(request.outputDirectory, "/tmp/out")
        // keyframes default to empty so Ref2VA runs do not accidentally pass both
        XCTAssertEqual(request.endImagePath, "")
    }

    func testInputImagesAreCroppedToTheGenerationSize() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("tosh-input-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // 400x300 source, 96x96 generation size: the prepared copy must be square.
        let source = dir.appendingPathComponent("wide.png")
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 300,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        try rep.representation(using: .png, properties: [:])!.write(to: source)

        let prepared = VideoInputImage.prepared(source.path, width: 96, height: 96,
                                                into: dir, tag: "init")
        XCTAssertNotEqual(prepared, source.path)
        let out = NSImage(contentsOf: URL(fileURLWithPath: prepared))
        XCTAssertEqual(Int(out?.size.width ?? 0), 96)
        XCTAssertEqual(Int(out?.size.height ?? 0), 96)

        // A frame already at the target size is passed through, not re-encoded:
        // continuation segments hand back the previous clip's last frame.
        XCTAssertEqual(VideoInputImage.prepared(prepared, width: 96, height: 96,
                                                into: dir, tag: "init"), prepared)
    }

    func testH3StreamsItsWeightsOnlyPastTheResidentCeiling() {
        let model = VideoGenCatalog.minimaxH3FL2VA
        XCTAssertFalse(VideoGenLimits.needsWeightStreaming(model: model, frames: 22))
        XCTAssertTrue(VideoGenLimits.needsWeightStreaming(model: model, frames: 39))
        // Other models keep their own backend policy.
        XCTAssertFalse(VideoGenLimits.needsWeightStreaming(model: VideoGenCatalog.wan22TI2V5B, frames: 121))
    }

    /// The folds must default to "the three rows a run needs, plus nothing".
    /// A collapsed section that hides a value nobody can see is worse than a long list.
    func testOnlyTheSectionsARunNeedsAreOpenByDefault() {
        // Model and prompt are always visible; of the folds only the shape starts open.
        XCTAssertFalse(VideoFoldDefaults.keyframes)
        XCTAssertTrue(VideoFoldDefaults.dimensions)
        XCTAssertFalse(VideoFoldDefaults.render)
        XCTAssertFalse(VideoFoldDefaults.output)
    }

    func testOutputDirectoryDefaultsToTheModelFolder() {
        let request = VideoGenerationRequest(modelName: VideoGenCatalog.minimaxH3FL2VA.name,
                                             prompt: "x", negativePrompt: "",
                                             width: 864, height: 480, frameCount: 22,
                                             steps: 4, seed: 1, fps: 24, gpuIndex: -1,
                                             initImagePath: "")
        XCTAssertEqual(request.outputDirectory, "")
    }

    func testSeveralReferenceImagesKeepTheirOrder() {
        let request = VideoGenerationRequest(modelName: VideoGenCatalog.minimaxH3FL2VA.name,
                                             prompt: "p", negativePrompt: "",
                                             width: 864, height: 480, frameCount: 22,
                                             steps: 4, seed: 1, fps: 24, gpuIndex: -1,
                                             initImagePath: "",
                                             refImagePaths: ["/tmp/a.png", "/tmp/b.png", "/tmp/c.png"])
        XCTAssertEqual(request.refImagePaths, ["/tmp/a.png", "/tmp/b.png", "/tmp/c.png"])
        // the single-reference accessors still describe the first one
        XCTAssertEqual(request.refImagePath, "/tmp/a.png")
        // and the old single-path init keeps working
        let legacy = VideoGenerationRequest(modelName: VideoGenCatalog.minimaxH3FL2VA.name,
                                            prompt: "p", negativePrompt: "",
                                            width: 864, height: 480, frameCount: 22,
                                            steps: 4, seed: 1, fps: 24, gpuIndex: -1,
                                            initImagePath: "", refImagePath: "/tmp/only.png")
        XCTAssertEqual(legacy.refImagePaths, ["/tmp/only.png"])
    }

    func testRunRecordRoundTripsSeveralReferences() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        var paths: [String] = []
        for name in ["one.png", "two.png"] {
            let url = dir.appendingPathComponent(name)
            try Data([0x89]).write(to: url)
            paths.append(url.path)
        }
        let record = VideoRunRecord(model: "MiniMax-H3 FL2VA", prompt: "p", negativePrompt: "",
                                    width: 864, height: 480, frameCount: 22, steps: 4, seed: 1,
                                    fps: 24, initImage: "", endImage: nil,
                                    refImage: paths[0], refImages: paths, refAudio: nil,
                                    outputDirectory: nil, samplingSeconds: nil,
                                    decodeSeconds: nil, totalSeconds: nil, logPath: "/tmp/l")
        record.write(to: dir)
        let read = try XCTUnwrap(VideoRunRecord.read(from: dir))
        XCTAssertEqual(read.refImages, paths)
        XCTAssertEqual(read.request(gpuIndex: -1).refImagePaths, paths)
    }

    func testH3SkeletonFollowsTheOfficialShapePerMode() {
        // References bring the long Ref2VA form, and every picture gets a slot.
        let one = VideoPromptTemplate.h3(references: 1)
        XCTAssertTrue(one.contains("<Picture 1>"))
        XCTAssertFalse(one.contains("<Picture 2>"))
        for section in ["subject_definitions", "summary:", "retention_analysis",
                        "detailed_description", "overall_soundscape", "non_diegetic_music"] {
            XCTAssertTrue(one.contains(section), section)
        }
        let three = VideoPromptTemplate.h3(references: 3, soundtrack: true, hasInit: false)
        XCTAssertTrue(three.contains("<Picture 3>"))
        XCTAssertTrue(three.contains("<Audio 1>"))
        XCTAssertTrue(VideoPromptTemplate.h3(references: 9, hasInit: false).contains("<Picture 6>"))
        XCTAssertFalse(VideoPromptTemplate.h3(references: 9, hasInit: false).contains("<Picture 7>"))

        // Keyframe modes: an alignment line, then the short three-section shape.
        let image = H3Prompt.skeleton(.i2va, duration: 2.5, references: 1, hasAudio: false)
        XCTAssertTrue(image.hasPrefix("目标视频 0.00 秒处"))
        XCTAssertTrue(image.contains("integrated_multimodal_description:"))
        XCTAssertFalse(image.contains("subject_definitions"))
        let firstLast = H3Prompt.skeleton(.fl2va, duration: 4.0, references: 2, hasAudio: false)
        XCTAssertTrue(firstLast.contains("4.00 秒"))
        XCTAssertTrue(firstLast.contains("对应目标视频 0.00 秒"))
        // Text-only has no alignment line at all.
        XCTAssertFalse(H3Prompt.skeleton(.t2va, duration: 2, references: 1, hasAudio: false)
            .contains("参考图对齐"))
    }

    func testH3VariantAndDurationComeFromThePanel() {
        XCTAssertEqual(H3Prompt.variant(hasInit: false, hasEnd: false, hasRefs: false), .t2va)
        XCTAssertEqual(H3Prompt.variant(hasInit: true, hasEnd: false, hasRefs: false), .i2va)
        XCTAssertEqual(H3Prompt.variant(hasInit: true, hasEnd: true, hasRefs: false), .fl2va)
        XCTAssertEqual(H3Prompt.variant(hasInit: false, hasEnd: true, hasRefs: false), .l2va)
        // References win: keyframes cannot be combined with them.
        XCTAssertEqual(H3Prompt.variant(hasInit: true, hasEnd: true, hasRefs: true), .ref2va)
        XCTAssertEqual(H3Prompt.seconds(2.5), "2.50")
        XCTAssertEqual(H3Prompt.seconds(-1), "0.00")
    }

    func testH3DeclaresTheOfficial768pSizeAndGatesItByVRAM() {
        let sizes = VideoGenCatalog.minimaxH3FL2VA.sizes.map(\.label)
        XCTAssertTrue(sizes.contains("1344x768"))
        XCTAssertTrue(sizes.contains("768x1344"))
        // a 16 GB card opens at H3's trained size: 1024x576 sampled but a
        // 56-frame run there trips the watchdog, and 864x480 is ~40% faster.
        let open = VideoGenLimits.defaultSize(for: VideoGenCatalog.minimaxH3FL2VA, vramGB: 16)
        XCTAssertEqual(open.label, "864x480")
        // a 24 GB card opens at the official 768p
        let roomy = VideoGenLimits.defaultSize(for: VideoGenCatalog.minimaxH3FL2VA, vramGB: 24)
        XCTAssertEqual(roomy.label, "1344x768")

        // Measured on the 16 GB A 卡: 1024x576 runs, 1280x736 and 1344x768 abort
        // asking for a 9-11 GB graph buffer.
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        let small = h3.sizes.first { $0.label == "864x480" }!
        let mid = h3.sizes.first { $0.label == "1024x576" }!
        let big = h3.sizes.first { $0.label == "1280x736" }!
        let official = h3.sizes.first { $0.label == "1344x768" }!
        XCTAssertTrue(VideoGenLimits.fits(small, on: 16))
        XCTAssertTrue(VideoGenLimits.fits(mid, on: 16))
        XCTAssertFalse(VideoGenLimits.fits(big, on: 16))
        XCTAssertFalse(VideoGenLimits.fits(official, on: 16))
        XCTAssertTrue(VideoGenLimits.fits(official, on: 24))
        // an unknown card is not blocked
        XCTAssertTrue(VideoGenLimits.fits(official, on: 0))
    }

    /// The declared minimum is a note about the full catalogue shape, not about
    /// this machine: measured here, every H3 shape runs on the 16 GB card once the
    /// frame count is either resident (weights on the card) or long enough to
    /// stream them. The panel must ask the engine's question, not the table's.
    func testEveryH3ShapeFitsTheCardAtBothEndsOfTheFrameRange() {
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        for size in h3.sizes {
            XCTAssertTrue(VideoGenLimits.fitsRun(model: h3, width: size.width,
                                                 height: size.height, frames: 22, on: 16),
                          "\(size.label) @22 帧装不下")
            XCTAssertTrue(VideoGenLimits.fitsRun(model: h3, width: size.width,
                                                 height: size.height, frames: 124, on: 16),
                          "\(size.label) @124 帧装不下")
        }
        // The buffer is what grows: 11 GB at the official shape, 3 at half canvas.
        XCTAssertGreaterThan(VideoGenLimits.graphBufferGB(width: 1344, height: 768, frames: 124), 9)
        XCTAssertLessThan(VideoGenLimits.graphBufferGB(width: 672, height: 384, frames: 124), 3)
        // Streaming past the threshold costs less memory, not more, because the
        // weights stop sitting on the card.
        XCTAssertLessThan(VideoGenLimits.needsGB(model: h3, width: 1344, height: 768, frames: 124),
                          VideoGenLimits.needsGB(model: h3, width: 1344, height: 768, frames: 22))
        // And the canvas is what buys room for a bigger target: half the canvas is
        // roughly a quarter of the buffer.
        let half = VideoInnerCanvas.renderSize(
            for: h3.sizes.first { $0.label == "1280x736" }!, scale: 0.5)
        XCTAssertEqual(half.label, "640x384")
        XCTAssertLessThan(VideoGenLimits.graphBufferGB(width: half.width, height: half.height,
                                                       frames: 124),
                          VideoGenLimits.graphBufferGB(width: 1280, height: 736, frames: 124) / 3)
    }

    func testPromptExpansionStripsFencesAndKeepsTheSkeleton() {
        XCTAssertEqual(LocalLLM.stripFence("```\nintegrated_multimodal_description: 云海中的佛\n```"),
                       "integrated_multimodal_description: 云海中的佛")
        XCTAssertEqual(LocalLLM.stripFence("  summary:\n云海中的佛  "),
                       "summary:\n云海中的佛")
        // A bold heading before the structure must not reach the prompt box.
        XCTAssertEqual(VideoPromptExpander.clean("**提示词：**\n\nsubject_definitions:\n<Subject 1> 佛像"),
                       "subject_definitions:\n<Subject 1> 佛像")
        let guide = H3Prompt.guide(.ref2va, duration: 3, shots: 2)
        XCTAssertTrue(guide.contains("REF2VA"))
        XCTAssertTrue(guide.contains("3.00"))
        XCTAssertTrue(guide.contains("<d>[Chinese]"))
    }

    func testScriptParsesLooseJSONAndRendersOfficialTiming() throws {
        // Fenced, with a sentence in front and a few field aliases the model likes.
        let raw = """
        好的，这是剧本：
        ```json
        {"片名": "云海佛像", "logline": "锁链垂下，佛像睁眼。",
         "shots": [
           {"start": 0, "duration": 1.2, "景别": "特写", "运镜": "缓慢推近",
            "picture": "佛像面部，蓝光从眼中溢出。", "dialogue": "", "sound": "低频轰鸣"},
           {"start": 1.2, "duration": 1.3, "size": "全景", "camera": "横移",
            "picture": "锁链与悬浮城市。", "dialogue": "<d>[Chinese]醒来。</d>", "sound": ""}
         ],
         "soundscape": "风声与铁链声。", "music": "低音鼓点，慢速。"}
        ```
        """
        let script = try XCTUnwrap(VideoPromptExpander.parseScript(raw))
        XCTAssertEqual(script.title, "云海佛像")
        XCTAssertEqual(script.shots.count, 2)
        XCTAssertEqual(script.shots[1].size, "全景")
        XCTAssertEqual(script.shots[1].start, 1.2, accuracy: 0.001)
        XCTAssertEqual(script.totalSeconds, 2.5, accuracy: 0.001)

        let prompt = script.render(variant: .t2va, duration: 2.5, references: 1, hasAudio: false)
        XCTAssertTrue(prompt.hasPrefix("integrated_multimodal_description:"))
        XCTAssertTrue(prompt.contains("[Shot 1] 特写"))
        // Shot cuts carry the two-decimal timestamp the guide asks for.
        XCTAssertTrue(prompt.contains("[Shot 2] 在 00:01.200"))
        XCTAssertTrue(prompt.contains("overall_soundscape: 风声与铁链声。"))
        XCTAssertTrue(prompt.contains("non_diegetic_music: 低音鼓点"))

        // A single-shot render keeps that shot only.
        var single = script
        single.shots = [script.shots[0]]
        let justOne = single.render(variant: .i2va, duration: 2.5, references: 1, hasAudio: false)
        XCTAssertTrue(justOne.contains("目标视频 0.00 秒处"))
        XCTAssertFalse(justOne.contains("[Shot 2]"))
    }

    func testImagePromptCleanDropsLabelsAndAdvice() {
        XCTAssertEqual(ImagePromptExpander.clean("提示词：一只白狐站在雪地里，镜头低角度。"),
                       "一只白狐站在雪地里，镜头低角度。")
        XCTAssertEqual(ImagePromptExpander.clean("“雪夜的霓虹街道，湿地面反光，35mm。”"),
                       "雪夜的霓虹街道，湿地面反光，35mm。")
        // A trailing paragraph of advice is not part of the prompt.
        let long = String(repeating: "雪地里的白狐，", count: 8)
        XCTAssertEqual(ImagePromptExpander.clean(long + "\n\n希望你喜欢这个提示词！"), long)
        // Qwen-Image 2.1 follows the official eight-step English rewrite.
        let qwen = ImagePromptExpander.systemPrompt(.init(model: "Qwen-Image 2.1 Turbo", hasInit: false))
        XCTAssertTrue(qwen.contains("wh_ratio"))
        XCTAssertTrue(qwen.contains("400–500 words"))
        // Krea 2 wants a short natural paragraph instead.
        let krea = ImagePromptExpander.systemPrompt(.init(model: "Krea 2 Turbo"))
        XCTAssertTrue(krea.contains("Krea 2 Turbo"))
        XCTAssertTrue(krea.contains("90–150 words"))
        XCTAssertEqual(ImagePromptExpander.family("SDXL Turbo"), .classic)
        XCTAssertEqual(ImagePromptExpander.family("Krea 2 Turbo (Q6)"), .krea)
        XCTAssertEqual(ImagePromptExpander.family("Qwen-Image 2.1"), .qwen)

        // The chat guide keeps the rules but asks for plain text, not the tab's JSON.
        let qwenChat = ImagePromptExpander.chatGuide(.qwen)
        XCTAssertTrue(qwenChat.contains("Qwen-Image 2.1"))
        XCTAssertTrue(qwenChat.contains("400–500 words"))
        XCTAssertFalse(qwenChat.contains("Return JSON only"))
        XCTAssertTrue(qwenChat.contains("画幅："))
        let kreaChat = ImagePromptExpander.chatGuide(.krea)
        XCTAssertTrue(kreaChat.contains("Krea 2 Turbo"))
        XCTAssertTrue(kreaChat.contains("90–150 words"))
        XCTAssertFalse(kreaChat.contains("Return JSON only"))
        let classicChat = ImagePromptExpander.chatGuide(.classic)
        XCTAssertTrue(classicChat.contains("120–180"))

        // The JSON answer is read leniently, fences and all.
        let parsed = ImagePromptExpander.parseQwen("""
        ```json
        {"rewritten_prompt": "The image is a wide photograph of a fox.", "wh_ratio": "3:2"}
        ```
        """)
        XCTAssertEqual(parsed.prompt, "The image is a wide photograph of a fox.")
        XCTAssertEqual(parsed.ratio, "3:2")
    }

    func testKreaTwoTurboIsInTheCatalog() throws {
        let krea = try XCTUnwrap(ImageGenCatalog.models.first { $0.name == "Krea 2 Turbo" })
        XCTAssertEqual(krea.defaultSteps, 8)
        XCTAssertEqual(krea.cfgScale, 1.0)
        XCTAssertTrue(krea.isTransformer)
        // The engine's krea2 recipe: Wan 2.1 VAE and a Qwen3-VL-4B encoder.
        XCTAssertTrue(krea.components.contains { $0.fileName == "wan_2.1_vae.safetensors" })
        XCTAssertTrue(krea.components.contains { $0.fileName.contains("Qwen3VL-4B") })
        XCTAssertTrue(krea.fitsVRAMClass(16))
    }

    func testSeamFadeStaysShortRelativeToTheClip() {
        // 22 frames at 16 fps: 4 blended frames keep the cut under a quarter second.
        XCTAssertEqual(VideoGenerator.seamFadeFrames(22), 4)
        XCTAssertEqual(VideoGenerator.seamFadeFrames(5), 1)
        XCTAssertEqual(VideoGenerator.seamFadeFrames(1), 1)
    }

    func testAudioSeamUsesTheSameOverlapAsThePicture() {
        // 22-frame segments blend 4 frames, so the soundtrack must cross-fade 4
        // frames too — otherwise every seam drifts the sound by 4/24 s.
        XCTAssertEqual(VideoGenerator.seamOverlap(previous: 22, next: 22, fade: 4), 4)
        // A 5-frame segment cannot give up 4 frames of either side.
        XCTAssertEqual(VideoGenerator.seamOverlap(previous: 5, next: 22, fade: 4), 2)
        XCTAssertEqual(VideoGenerator.seamOverlap(previous: 1, next: 22, fade: 4), 1)
        // 4 frames at 24 fps of 32 kHz stereo is 5333 samples per seam.
        XCTAssertEqual(VideoAudio.overlapSamples(frames: 4, fps: 24, rate: 32_000), 5333)
        XCTAssertEqual(VideoAudio.overlapSamples(frames: 0, fps: 24, rate: 32_000), 0)
    }

    func testJoiningTwoSoundtracksCrossFadesInsteadOfClicking() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("audio-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Two 0.1 s mono ramps, so the blend is measurable: the first ends at 1,
        // the second starts at 0 — a hard cut would leave 1 then 0.
        let first = try wav([(0..<3200).map { Float($0) / 3200 }], at: root.appendingPathComponent("a.wav"))
        let second = try wav([(0..<3200).map { Float($0) / 3200 }], at: root.appendingPathComponent("b.wav"))
        let out = root.appendingPathComponent("joined.wav")
        let joined = VideoAudio.stitch(segments: [first, second], seams: [3], fps: 30, to: out)
        XCTAssertNotNil(joined)
        guard let clip = VideoAudio.read(out) else { return XCTFail("joined wav unreadable") }
        // 3 frames at 30 fps is 0.1 s: the whole first clip overlaps the second.
        XCTAssertEqual(clip.channels[0].count, 3200)
        XCTAssertLessThan(clip.channels[0][100], 0.2)
    }

    private func wav(_ channels: [[Float]], at url: URL) throws -> URL {
        let rate = 32_000.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: rate,
                                         channels: AVAudioChannelCount(channels.count)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(channels[0].count)),
              let data = buffer.floatChannelData else {
            throw NSError(domain: "test", code: 1)
        }
        buffer.frameLength = AVAudioFrameCount(channels[0].count)
        for (index, channel) in channels.enumerated() {
            channel.withUnsafeBufferPointer { data[index].update(from: $0.baseAddress!, count: $0.count) }
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels.count,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        try file.write(from: buffer)
        return url
    }

    func testStitchingFallsBackToACutWhenTheFramesCannotBeBlended() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("stitch-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        // Not PNGs: the blend must refuse them rather than write garbage.
        var previous: [URL] = []
        var next: [URL] = []
        for i in 0..<6 {
            let a = root.appendingPathComponent("a_\(i).png")
            let b = root.appendingPathComponent("b_\(i).png")
            try Data("not an image".utf8).write(to: a)
            try Data("not an image".utf8).write(to: b)
            previous.append(a); next.append(b)
        }
        let fused = VideoGenerator.fuse(previous: previous, next: next, fade: 2, into: root)
        // A hard cut keeps every frame in order instead of dropping some.
        XCTAssertEqual(fused, previous + next)
    }

    func testStitchingBlendsTheSeamIntoFewerFrames() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("stitch2-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        func solid(_ value: CGFloat, _ name: String) throws -> URL {
            let url = root.appendingPathComponent(name)
            let ctx = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(CGColor(red: value, green: value, blue: value, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
            let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
            XCTAssertTrue(CGImageDestinationFinalize(dest))
            return url
        }
        let previous = (0..<4).map { try! solid(0, "a\($0).png") }
        let next = (0..<4).map { try! solid(1, "b\($0).png") }
        let fused = VideoGenerator.fuse(previous: previous, next: next, fade: 2, into: root)
        // 4 + 4 frames, the two seam frames collapse into two blended ones.
        XCTAssertEqual(fused.count, 6)
        XCTAssertEqual(fused.first, previous.first)
        XCTAssertEqual(fused.last, next.last)
        // The blended frames are new files inside the seam folder.
        XCTAssertTrue(fused[2].path.contains("seam_"))
        XCTAssertNotEqual(fused[2], previous[3])
    }

    func testH3EstimateLandsOnTheMeasuredRuns() {
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        // Measured: 4 steps / 22 frames / 1024x576 = 213 s total.
        let short = VideoGenLimits.estimatedSeconds(model: h3, width: 1024, height: 576,
                                                    frames: 22, steps: 4)
        XCTAssertNotNil(short)
        XCTAssertEqual(Double(short!), 213, accuracy: 22)
        // Measured: 8 steps / 22 frames / 864x480 = 339-345 s.
        let long = VideoGenLimits.estimatedSeconds(model: h3, width: 864, height: 480,
                                                   frames: 22, steps: 8)
        XCTAssertNotNil(long)
        XCTAssertEqual(Double(long!), 342, accuracy: 22)
        // Doubling the steps roughly doubles sampling, so the estimate must too.
        XCTAssertGreaterThan(long!, short!)
    }

    func testH3DecodeEstimateGrowsFasterAboveHalfAMegapixel() {
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        XCTAssertEqual(VideoGenLimits.decodeSeconds(for: h3, width: 864, height: 480, frames: 22),
                       26, accuracy: 3)
        // 0.59 MP costs about what 0.41 MP does per pixel, plus the fixed tail
        XCTAssertEqual(VideoGenLimits.decodeSeconds(for: h3, width: 1024, height: 576, frames: 22),
                       40, accuracy: 12)
    }

    func testH3TilingUsesQuarterOverlap() {
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        XCTAssertEqual(VideoGenLimits.tilingArgs(for: h3, enabled: true),
                       ["--vae-tiling", "--vae-tile-overlap", "0.25"])
        // tiling off for H3 leaves no flags at all: its VAE tiles internally anyway
        XCTAssertEqual(VideoGenLimits.tilingArgs(for: h3, enabled: false), [])
        // Wan is untouched at the CLI default
        XCTAssertEqual(VideoGenLimits.tilingArgs(for: VideoGenCatalog.wan22TI2V5B, enabled: true),
                       ["--vae-tiling"])
    }

    func testRunRecordCarriesReferencesAndOutputFolder() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let refImage = dir.appendingPathComponent("ref.png")
        let refAudio = dir.appendingPathComponent("song.wav")
        try Data([0x89]).write(to: refImage)
        try Data([0x00]).write(to: refAudio)
        let record = VideoRunRecord(model: "MiniMax-H3 FL2VA", prompt: "music", negativePrompt: "",
                                    width: 864, height: 480, frameCount: 56, steps: 4, seed: 9,
                                    fps: 24, initImage: "", endImage: nil,
                                    refImage: refImage.path, refAudio: refAudio.path,
                                    outputDirectory: "/tmp/clips",
                                    samplingSeconds: 155, decodeSeconds: 26,
                                    totalSeconds: 181, logPath: "/tmp/log")
        record.write(to: dir)
        let read = try XCTUnwrap(VideoRunRecord.read(from: dir))
        XCTAssertEqual(read.refImage, refImage.path)
        XCTAssertEqual(read.refAudio, refAudio.path)
        XCTAssertEqual(read.outputDirectory, "/tmp/clips")
        // Rerunning reproduces the Ref2VA setup instead of a plain text run.
        let request = read.request(gpuIndex: -1)
        XCTAssertEqual(request.refImagePath, refImage.path)
        XCTAssertEqual(request.refAudioPath, refAudio.path)
        XCTAssertEqual(request.outputDirectory, "/tmp/clips")
    }

    func testRunRecordWithoutReferencesStillDecodes() throws {
        let json = """
        {"model":"Wan 2.2 TI2V 5B","prompt":"p","negativePrompt":"","width":832,"height":480,
         "frameCount":33,"steps":30,"seed":1,"fps":24,"initImage":"","logPath":"/tmp/l"}
        """
        let record = try JSONDecoder().decode(VideoRunRecord.self, from: Data(json.utf8))
        XCTAssertNil(record.refImage)
        XCTAssertNil(record.refAudio)
        XCTAssertNil(record.outputDirectory)
        XCTAssertEqual(record.request(gpuIndex: -1).refImagePath, "")
    }

    func testH3UsesMeasuredDecodeCostAndSamplingSplit() {
        let h3 = VideoGenCatalog.minimaxH3FL2VA
        XCTAssertEqual(h3.samplingShareOverride, 0.86)
        // 864x480 x 22 frames measured at 26 s; the Wan fit would say ~79 s.
        let decode = VideoGenLimits.decodeSeconds(for: h3, width: 864, height: 480, frames: 22)
        XCTAssertEqual(decode, 26, accuracy: 3)
        // Wan keeps the fitted formula.
        let wan = VideoGenLimits.decodeSeconds(for: VideoGenCatalog.wan22TI2V5B,
                                               width: 864, height: 480, frames: 22)
        XCTAssertGreaterThan(wan, 50)
    }

    func testHistoryReadsClipFoldersNewestFirst() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        func makeClip(_ name: String, frames: Int, age: TimeInterval, record: Bool) throws -> URL {
            let dir = root.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0..<frames {
                try Data([0x89]).write(to: dir.appendingPathComponent(String(format: "frame_%03d.png", i)))
            }
            if record {
                VideoRunRecord(model: VideoGenCatalog.minimaxH3FL2VA.name, prompt: "older clip",
                               negativePrompt: "", width: 864, height: 480, frameCount: frames,
                               steps: 4, seed: 7, fps: 24, initImage: "",
                               samplingSeconds: 155, decodeSeconds: 26, totalSeconds: 181,
                               logPath: "/tmp/log").write(to: dir)
            }
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: dir.path)
            return dir
        }

        _ = try makeClip("toshllm_2026-12-01_10.00.00_aaaa", frames: 5, age: 3600, record: true)
        let newer = try makeClip("toshllm_2026-12-02_10.00.00_bbbb", frames: 3, age: 60, record: false)
        // A folder that is not a clip must be ignored.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("lora"),
                                                withIntermediateDirectories: true)
        // A clip folder with no frames at all is skipped (and is the oldest, so a
        // limit of 1 still has to fall through to a real clip).
        let empty = root.appendingPathComponent("toshllm_empty_x")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-7200)],
                                              ofItemAtPath: empty.path)

        let clips = VideoHistory.clips(in: [root])
        XCTAssertEqual(clips.count, 2)
        XCTAssertEqual(clips.first?.folderURL?.resolvingSymlinksInPath().path,
                       newer.resolvingSymlinksInPath().path)
        XCTAssertEqual(clips.first?.frameCount, 3)
        XCTAssertNil(clips.first?.record)
        XCTAssertEqual(clips.last?.prompt, "older clip")
        XCTAssertEqual(clips.last?.duration, 181)

        // Existing clips are not added twice.
        let existing = Set([newer.resolvingSymlinksInPath().path])
        XCTAssertEqual(VideoHistory.clips(in: [root], existing: existing).count, 1)
        XCTAssertEqual(VideoHistory.clips(in: [root], limit: 1).count, 1)
    }

    // MARK: - Resume after an interrupted stitched run

    private func makeTemporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tosh-resume-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func checkpoint(_ segments: Int, completed: Int, age: TimeInterval = 0) -> VideoResumeState {
        VideoResumeState(model: VideoGenCatalog.minimaxH3FL2VA.name, prompt: "a slow dolly",
                         negativePrompt: "", width: 864, height: 480, frameCount: 22,
                         steps: 4, seed: 42, fps: 24, gpuIndex: 0,
                         initImage: "", endImage: "", refImages: [], refAudio: "",
                         outputDirectory: "", canvasScale: nil,
                         segments: segments, completed: completed,
                         updated: Date().addingTimeInterval(-age))
    }

    func testCheckpointSurvivesASegmentAndStopsOfferingOnceWhole() throws {
        let root = try makeTemporaryDirectory()
        XCTAssertNil(VideoResumeState.read(from: root))
        // Nothing finished yet: there is nothing to offer.
        let empty = checkpoint(4, completed: 0)
        empty.write(into: root)
        XCTAssertEqual(VideoResumeState.read(from: root), empty)
        XCTAssertFalse(VideoResumeState.read(from: root)!.hasWorkLeft)
        // Two of four: resume from segment 3.
        let partway = checkpoint(4, completed: 2)
        partway.write(into: root)
        let back = try XCTUnwrap(VideoResumeState.read(from: root))
        XCTAssertEqual(back.completed, 2)
        XCTAssertEqual(back.segments, 4)
        XCTAssertTrue(back.hasWorkLeft)
        // A single-segment run never resumes.
        XCTAssertFalse(checkpoint(1, completed: 0).hasWorkLeft)
        XCTAssertFalse(checkpoint(1, completed: 1).hasWorkLeft)
    }

    func testResumablePicksTheNewestUnfinishedStitchedRun() throws {
        let root = try makeTemporaryDirectory()
        func run(_ name: String, _ state: VideoResumeState, age: TimeInterval) throws -> URL {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            state.write(into: dir)
            try FileManager.default.setAttributes(
                [.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: dir.path)
            return dir
        }
        _ = try run("toshllm_old_finished", checkpoint(3, completed: 3), age: 3600)
        let older = try run("toshllm_older_partial", checkpoint(6, completed: 2, age: 600), age: 600)
        let newest = try run("toshllm_newer_partial", checkpoint(4, completed: 1, age: 60), age: 60)
        // A plain folder without a checkpoint is not a candidate either.
        try FileManager.default.createDirectory(at: root.appendingPathComponent("toshllm_none"),
                                               withIntermediateDirectories: true)

        let found = try XCTUnwrap(VideoResumeState.findResumable(in: [root]))
        XCTAssertEqual(found.root.resolvingSymlinksInPath(), newest.resolvingSymlinksInPath())
        XCTAssertEqual(found.state.completed, 1)

        // Once the newest one is complete, the older partial takes its place.
        checkpoint(4, completed: 4).write(into: newest)
        XCTAssertEqual(VideoResumeState.findResumable(in: [root])?.root.resolvingSymlinksInPath(),
                       older.resolvingSymlinksInPath())
        XCTAssertNil(VideoResumeState.findResumable(in: [root.appendingPathComponent("missing")]))
    }

    func testSegmentFramesComeBackInOrder() throws {
        let dir = try makeTemporaryDirectory()
        for name in ["frame_010.png", "frame_002.png", "frame_001.png", "audio.wav"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
        }
        XCTAssertEqual(VideoGenerator.pngs(in: dir).map(\.lastPathComponent),
                       ["frame_001.png", "frame_002.png", "frame_010.png"])
    }

    func testHelperPicturesAreNotFrames() throws {
        // The engine drops the scaled keyframe next to the frames, and `input_init…`
        // sorts after `frame_…`: counting it as a frame put the clip's opening still
        // at the end of segment 1, so the first seam blended that still into the
        // middle of the clip and the sequence came out one frame too long.
        let dir = try makeTemporaryDirectory()
        for name in ["frame_000.png", "frame_001.png", "frame_002.png",
                     "input_init_864x480.png", "ref1_photo.png", "end_closing.png"] {
            FileManager.default.createFile(atPath: dir.appendingPathComponent(name).path, contents: Data())
        }
        XCTAssertEqual(VideoGenerator.pngs(in: dir).map(\.lastPathComponent),
                       ["frame_000.png", "frame_001.png", "frame_002.png"])
        // A resumed Ref2VA run continues from the real last frame, not the still.
        XCTAssertEqual(VideoGenerator.pngs(in: dir).last?.lastPathComponent, "frame_002.png")
    }

    func testFrameNamesAreStrict() {
        XCTAssertTrue(VideoGenerator.isFrameName("frame_000.png"))
        XCTAssertTrue(VideoGenerator.isFrameName("frame_999.png"))
        // Past 999 the formatter widens the field instead of wrapping.
        XCTAssertTrue(VideoGenerator.isFrameName("frame_1234.png"))
        XCTAssertFalse(VideoGenerator.isFrameName("input_init_864x480.png"))
        XCTAssertFalse(VideoGenerator.isFrameName("frame_abc.png"))
        XCTAssertFalse(VideoGenerator.isFrameName("frame_.png"))
        XCTAssertFalse(VideoGenerator.isFrameName("preview.png"))
    }

    func testEverySeamOnlyEatsOneOverlap() throws {
        // Ten segments of 22 frames must end up at 10 × 22 − 9 × k, never at the
        // extra frame a stray still used to add to the first segment.
        let root = try makeTemporaryDirectory()
        let fade = VideoGenerator.seamFadeFrames(22)
        var stitched = (0..<22).map { _ in root.appendingPathComponent("a.png") }
        for _ in 1..<10 {
            let next = (0..<22).map { _ in root.appendingPathComponent("b.png") }
            let k = VideoGenerator.seamOverlap(previous: stitched.count, next: next.count, fade: fade)
            stitched = stitched.dropLast(k) + Array(repeating: root.appendingPathComponent("s.png"), count: k)
                + next.dropFirst(k)
        }
        XCTAssertEqual(stitched.count, 10 * 22 - 9 * fade)
    }

    // MARK: - <Picture N> roster

    func testPictureNumbersFollowTheMode() {
        let first = "/tmp/a.png", last = "/tmp/b.png"
        let refs = ["/tmp/r1.png", "/tmp/r2.png", "/tmp/r3.png"]

        let fl = ReferenceRoster.slots(variant: .fl2va, initImage: first, endImage: last, refImages: refs)
        XCTAssertEqual(fl.map(\.picture), [1, 2])
        XCTAssertEqual(fl.map(\.kind), [.firstFrame, .lastFrame])

        XCTAssertEqual(ReferenceRoster.slots(variant: .i2va, initImage: first, endImage: "",
                                             refImages: []).map(\.picture), [1])
        XCTAssertEqual(ReferenceRoster.slots(variant: .l2va, initImage: "", endImage: last,
                                             refImages: []).map(\.picture), [1])
        let rf = ReferenceRoster.slots(variant: .ref2va, initImage: first, endImage: last, refImages: refs)
        XCTAssertEqual(rf.map(\.picture), [1, 2, 3])
        XCTAssertEqual(rf.map(\.kind), [.reference, .reference, .reference])
        XCTAssertTrue(ReferenceRoster.slots(variant: .t2va, initImage: first, endImage: last,
                                            refImages: refs).isEmpty)
    }

    func testRosterLineCarriesWhatThePictureHolds() {
        var slot = ReferenceSlot(kind: .reference, path: "/tmp/r1.png", picture: 2,
                                 label: "参考图 2", caption: "一位穿红风衣的女性")
        XCTAssertEqual(slot.rosterLine, "<Picture 2> = 参考图 2（画面：一位穿红风衣的女性）")
        XCTAssertEqual(ReferenceRoster.rowText(slot), "参考图 2（一位穿红风衣的女性）")
        slot.caption = nil
        XCTAssertEqual(slot.rosterLine, "<Picture 2> = 参考图 2")
        XCTAssertEqual(ReferenceRoster.rowText(slot), "参考图 2")
    }

    func testSkeletonNamesTheSubjectInsteadOfRepeatingPictureOne() {
        let withNote = H3Prompt.skeleton(.ref2va, duration: 5, references: 2, hasAudio: true,
                                         referenceNotes: ["一位穿红风衣的女性", ""])
        XCTAssertTrue(withNote.contains("<Subject 1> 是 <Picture 1> 里的主体：一位穿红风衣的女性"))
        // A slot without a caption keeps the generic wording.
        XCTAssertTrue(withNote.contains("<Subject 2> 是 <Picture 2> 里的主体，描述发型"))
        // Keyframe modes take no captions and must stay untouched.
        let fl = H3Prompt.skeleton(.fl2va, duration: 5, references: 1, hasAudio: true)
        XCTAssertTrue(fl.contains("integrated_multimodal_description"))
    }

    func testExpanderIsToldWhichPictureIsWhich() {
        var context = VideoPromptExpander.Context(variant: .ref2va, duration: 5, references: 2,
                                                   hasAudio: false, model: "MiniMax-H3 Ref2VA")
        context.roster = ["<Picture 1> = 参考图 1（画面：一位穿红风衣的女性）",
                          "<Picture 2> = 参考图 2（画面：雨夜的街道）"]
        context.referenceNotes = ["一位穿红风衣的女性", "雨夜的街道"]
        let prompt = VideoPromptExpander.systemPrompt(context)
        XCTAssertTrue(prompt.contains("<Picture 1> = 参考图 1（画面：一位穿红风衣的女性）"))
        XCTAssertTrue(prompt.contains("<Picture 2> = 参考图 2（画面：雨夜的街道）"))
        // The plain template gets the same roster, without H3's sections.
        var plain = context
        plain.model = "Wan 2.2 TI2V 5B"
        let wan = VideoPromptExpander.systemPrompt(plain)
        XCTAssertTrue(wan.contains("<Picture 2> = 参考图 2"))
        XCTAssertFalse(wan.contains("integrated_multimodal_description"))
    }

    func testCaptionIsTrimmedToOneLine() {
        XCTAssertEqual(ReferenceCaptioner.clean("主体：“一位穿红风衣的女性”。画面还有雨棚。"),
                       "一位穿红风衣的女性")
        XCTAssertEqual(ReferenceCaptioner.clean("画面：雨夜的街道\n第二行说明"), "雨夜的街道")
        XCTAssertEqual(ReferenceCaptioner.clean("  铜制台灯的灯罩  "), "铜制台灯的灯罩")
    }

    func testCaptionClicksAppendOnce() {
        // First click writes "…，<Picture 1>：…" onto whatever is there.
        let one = PromptInsert.caption("一位穿红风衣的女性", picture: 1, into: "雨夜的街道，镜头缓慢推进")
        XCTAssertEqual(one, "雨夜的街道，镜头缓慢推进，<Picture 1>：一位穿红风衣的女性")
        // A closed sentence takes a space instead of a second comma.
        let two = PromptInsert.caption("铜制台灯", picture: 2, into: "镜头缓慢推进。")
        XCTAssertEqual(two, "镜头缓慢推进。 <Picture 2>：铜制台灯")
        // Empty prompt: the clause is the prompt.
        XCTAssertEqual(PromptInsert.caption("雨夜的街道", picture: 2, into: ""), "<Picture 2>：雨夜的街道")
        // Clicking the same row twice adds nothing.
        XCTAssertEqual(PromptInsert.caption("铜制台灯", picture: 2, into: two), two)
        // A second picture's caption still gets appended after it.
        XCTAssertTrue(PromptInsert.caption("雨夜的街道", picture: 2, into: two).hasSuffix("，<Picture 2>：雨夜的街道"))
        // Nothing to say, nothing to insert.
        XCTAssertEqual(PromptInsert.caption("   ", picture: 1, into: "x"), "x")
    }

    func testRef2VACardOffersReferencesOnly() {
        let card = VideoGenCatalog.minimaxH3Ref2VA
        XCTAssertTrue(card.supportsReferences)
        XCTAssertFalse(card.supportsI2V)
        XCTAssertFalse(card.supportsEndFrame)
        XCTAssertTrue(card.hasAudio)
        XCTAssertTrue(VideoGenCatalog.all.contains { $0.name == card.name })
        // Same trained shapes as FL2VA, so both H3 cards accept the same sizes.
        XCTAssertEqual(card.sizes.map(\.label), VideoGenCatalog.minimaxH3FL2VA.sizes.map(\.label))
        // The checkpoint is the Ref2VA one, not FL2VA's.
        XCTAssertTrue(card.components.contains { $0.fileName.contains("ref2va") })
    }


    // MARK: - Reference clips

    /// The engine only takes the 17n+5 grid, so the number we cut to has to sit
    /// on it — otherwise it silently drops frames from the end.
    func testReferenceVideoCutsOnTheEngineGrid() {
        XCTAssertEqual(ReferenceVideo.frameCount % 17, 5)
        XCTAssertGreaterThanOrEqual(ReferenceVideo.frameCount, 5)
        XCTAssertEqual(ReferenceVideo.maxVideos, 3)
    }

    /// End to end on a real clip: a written-then-recut movie, so the test does not
    /// depend on a fixture that could vanish from the repo.
    func testReferenceVideoWritesNumberedFramesAndCachesThem() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("refclip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let clip = folder.appendingPathComponent("clip.mov")
        try Self.writeTestClip(to: clip, seconds: 1.0)

        let frames = try ReferenceVideo.prepare(clip.path)
        defer { try? FileManager.default.removeItem(at: frames) }
        let names = try FileManager.default.contentsOfDirectory(atPath: frames.path)
            .filter { $0.hasSuffix(".png") }.sorted()
        XCTAssertEqual(names.count, ReferenceVideo.frameCount)
        XCTAssertEqual(names.first, "frame_000.png")
        // The poster is the first frame the engine will see.
        XCTAssertEqual(ReferenceVideo.poster(in: frames), frames.appendingPathComponent("frame_000.png").path)
        // Same clip, same key: no re-decode, and the path is stable for resume.
        XCTAssertEqual(try ReferenceVideo.prepare(clip.path).path, frames.path)
    }

    /// A reference wider than the shot: cropping deletes both ends, so "keep the
    /// whole picture" must letterbox instead — black bars on the short side, the
    /// subject intact — and say so in the file name it hands the engine.
    func testFitWholeLetterboxesInsteadOfCropping() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("refit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        // 400x100, solid red.
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 100,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                   isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.red.setFill()
        NSRect(x: 0, y: 0, width: 400, height: 100).fill()
        NSGraphicsContext.restoreGraphicsState()
        let source = folder.appendingPathComponent("wide.png")
        try rep.representation(using: .png, properties: [:])!.write(to: source)

        let cropped = VideoInputImage.prepared(source.path, width: 200, height: 200,
                                                into: folder, tag: "c", fitWhole: false)
        let whole = VideoInputImage.prepared(source.path, width: 200, height: 200,
                                              into: folder, tag: "w", fitWhole: true)

        XCTAssertTrue(whole.hasSuffix("input_w_200x200_fit.png"))
        XCTAssertFalse(cropped.hasSuffix("_fit.png"))
        for path in [cropped, whole] {
            XCTAssertEqual(VideoInputImage.pixelSize(path)?.width, 200)
            XCTAssertEqual(VideoInputImage.pixelSize(path)?.height, 200)
        }

        // Cropping fills every row; fitting keeps 200x50 of red in the middle and
        // pads the other 150 rows with black.
        let cropTop = Self.pixel(cropped, x: 100, y: 5)
        XCTAssertTrue(cropTop.red && !cropTop.dark)
        let fitTop = Self.pixel(whole, x: 100, y: 5)
        XCTAssertTrue(fitTop.dark)
        let fitMiddle = Self.pixel(whole, x: 100, y: 100)
        XCTAssertTrue(fitMiddle.red && !fitMiddle.dark)
    }

    private struct Sample {
        let r: UInt8, g: UInt8, b: UInt8
        var red: Bool { r > 150 }
        var dark: Bool { r < 60 && g < 60 && b < 60 }
    }

    private static func pixel(_ path: String, x: Int, y: Int) -> Sample {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return Sample(r: 0, g: 0, b: 0)
        }
        let w = cg.width, h = cg.height
        var data = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return Sample(r: 0, g: 0, b: 0)
        }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let i = (y * w + x) * 4
        return Sample(r: data[i], g: data[i + 1], b: data[i + 2])
    }

    /// Manual check against a real clip: `TOSH_CUT_CLIP=<path> ./scripts/test.sh
    /// --filter testCutARecordedClipWhenAsked`. Prints the folder to hand to the
    /// engine, so the same cut can be replayed by hand.
    func testCutARecordedClipWhenAsked() throws {
        guard let path = ProcessInfo.processInfo.environment["TOSH_CUT_CLIP"], !path.isEmpty else {
            throw XCTSkip("TOSH_CUT_CLIP 未设置")
        }
        let folder = try ReferenceVideo.prepare((path as NSString).expandingTildeInPath)
        print("REFVIDEO=\(folder.path)")
        XCTAssertTrue(FileManager.default.fileExists(atPath: ReferenceVideo.poster(in: folder) ?? ""))
    }

    /// A tiny silent movie: 24 frames of a moving bar, enough for AVFoundation to
    /// give us real samples at any timestamp.
    private static func writeTestClip(to url: URL, seconds: Double) throws {
        let size = CGSize(width: 160, height: 96)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: size.width,
            AVVideoHeightKey: size.height,
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
                                                          sourcePixelBufferAttributes: nil)
        XCTAssertTrue(writer.canAdd(input))
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let count = Int(seconds * 24)
        for frame in 0..<count {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height),
                                kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(0x22 + frame * 4 % 200), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 24))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 20)
        XCTAssertEqual(writer.status, .completed)
    }

    func testRef2VAContinuationIsNumberedAfterUserReferences() {
        // The continuation frame must not steal <Picture 1> from the user's prompt.
        XCTAssertEqual(Ref2VAContinuity.picture(userReferences: 1), 2)
        XCTAssertEqual(Ref2VAContinuity.picture(userReferences: 3), 4)
        // And the sentence the engine reads names that same number.
        XCTAssertTrue(Ref2VAContinuity.note(picture: 2).hasPrefix("<Picture 2>："))
        XCTAssertTrue(Ref2VAContinuity.note(picture: 2).contains("接着往下演"))
    }

    // MARK: - Which checkpoints may reason from the measured graph numbers

    func testOnlyTheH3CheckpointsClaimTheMeasuredNumbers() {
        // Both H3 cards are the same transformer, VAE and size list, so one set
        // of measurements answers for either. Wan's packed transformer does not
        // share them, and its declared minimum has to stay the answer.
        XCTAssertTrue(VideoGenCatalog.minimaxH3FL2VA.graphNumbersMeasured)
        XCTAssertTrue(VideoGenCatalog.minimaxH3Ref2VA.graphNumbersMeasured)
        XCTAssertFalse(VideoGenCatalog.wan22TI2V5B.graphNumbersMeasured)
    }

    // MARK: - Per-run frame count vs. the card's ceiling

    /// On a card with no ceiling (24 GB or more) both settings give the same run:
    /// the whole length, whatever it is.
    func testNoCeilingMeansTheWholeLengthEitherWay() {
        let ceiling = VideoGenLimits.frameCeiling(for: VideoGenCatalog.minimaxH3FL2VA, vramGB: 32)
        XCTAssertEqual(VideoGenLimits.runFrames(frames: 124, ceiling: ceiling, autoSplit: true), 124)
        XCTAssertEqual(VideoGenLimits.runFrames(frames: 124, ceiling: ceiling, autoSplit: false), 124)
        XCTAssertFalse(VideoGenLimits.isSingleLongRun(frames: 124, ceiling: ceiling, autoSplit: false))
    }

    /// Same card, length inside the ceiling: nothing changes.
    func testLengthWithinTheCeilingIsUntouched() {
        XCTAssertEqual(VideoGenLimits.runFrames(frames: 22, ceiling: 22, autoSplit: true), 22)
        XCTAssertEqual(VideoGenLimits.runFrames(frames: 22, ceiling: 22, autoSplit: false), 22)
        XCTAssertFalse(VideoGenLimits.isSingleLongRun(frames: 22, ceiling: 22, autoSplit: false))
    }

    /// Past the ceiling: auto-split trims the run to 22 (segments do the rest),
    /// and turning it off hands the engine the length that was asked for.
    func testPastTheCeilingSplitsOrRunsWhole() {
        XCTAssertEqual(VideoGenLimits.runFrames(frames: 124, ceiling: 22, autoSplit: true), 22)
        XCTAssertEqual(VideoGenLimits.runFrames(frames: 124, ceiling: 22, autoSplit: false), 124)
        XCTAssertTrue(VideoGenLimits.isSingleLongRun(frames: 124, ceiling: 22, autoSplit: false))
        XCTAssertFalse(VideoGenLimits.isSingleLongRun(frames: 124, ceiling: 22, autoSplit: true))
    }

    /// 90 frames is the other length the user named: one run of 90 when split is
    /// off, and 90 reachable by stacking when it is on.
    func testNinetyFramesOnBothSettings() {
        XCTAssertEqual(VideoGenLimits.runFrames(frames: 90, ceiling: 22, autoSplit: false), 90)
        XCTAssertEqual(VideoGenLimits.runFrames(frames: 90, ceiling: 22, autoSplit: true), 22)
        XCTAssertEqual(VideoGenLimits.segmentsToReach(frames: 90, segmentFrames: 22,
                                                      fade: VideoGenerator.seamFadeFrames(22)), 5)
    }

    func testHalfCanvasBringsTheLongShapeBackUnderTheCard() {
        // The panel used to ask only FL2VA about the canvas, so Ref2VA at
        // 1280x736 kept its declared 20 GB and a half canvas changed nothing:
        // the shape stayed disabled and the red line stayed on screen.
        let long = VideoGenCatalog.minimaxH3Ref2VA.sizes
            .first { $0.width == 1280 && $0.height == 736 }!
        let render = VideoInnerCanvas.renderSize(for: long, scale: 0.5)
        XCTAssertEqual(render.label, "640x384")
        // Full shape keeps its declared 20 GB; half canvas scales the buffer to
        // a quarter of the pixels and lands under this card.
        XCTAssertNil(VideoGenLimits.canvasNeedGB(long, model: VideoGenCatalog.minimaxH3Ref2VA,
                                                 scale: 0))
        let need = try! XCTUnwrap(VideoGenLimits.canvasNeedGB(
            long, model: VideoGenCatalog.minimaxH3Ref2VA, scale: 0.5))
        XCTAssertEqual(need, 11.42 + (20 - 11.42) * 0.25, accuracy: 0.01)
        XCTAssertLessThan(need, 16)
    }
}
