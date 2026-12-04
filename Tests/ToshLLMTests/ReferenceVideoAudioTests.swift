// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import XCTest
@testable import ToshLLM

/// A reference clip's soundtrack has to survive the trip: `--ref-video` only
/// carries the frames, so the wav has to be pulled out of the container and paired
/// back by index. This writes a real clip with real sound and checks it comes back.
final class ReferenceVideoAudioTests: XCTestCase {
    func testExtractsTheClipsOwnSoundtrack() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("refaudio-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let clip = dir.appendingPathComponent("clip.mov")
        try Self.writeClipWithSound(to: clip, seconds: 2)

        let folder = dir.appendingPathComponent("frames", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wav = ReferenceVideo.extractAudio(clip, into: folder)

        let out = try XCTUnwrap(wav)
        XCTAssertEqual(out.lastPathComponent, ReferenceVideo.audioName)
        let read = try XCTUnwrap(VideoAudio.read(out))
        XCTAssertEqual(read.rate, 48_000, accuracy: 1)
        // Two seconds of sound, capped at fifteen, so it is all there.
        let seconds = Double(read.channels[0].count) / read.rate
        XCTAssertEqual(seconds, 2, accuracy: 0.2)
        XCTAssertGreaterThan(read.channels[0].map(abs).max() ?? 0, 0.05)
    }

    func testASilentClipLeavesAMarkerInsteadOfRetryingForever() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("refsilent-\(UUID().uuidString.prefix(6))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let clip = dir.appendingPathComponent("silent.mov")
        try Self.writeClipWithSound(to: clip, seconds: 1, withAudio: false)

        XCTAssertNil(ReferenceVideo.extractAudio(clip, into: dir))
        XCTAssertTrue(FileManager.default.fileExists(
            atPath: dir.appendingPathComponent(ReferenceVideo.noAudioMarker).path))
    }

    /// A one-second movie plus a muted sine, muxed into one container. Written with
    /// AVFoundation rather than shipped as a fixture so the test carries its own
    /// material.
    private static func writeClipWithSound(to url: URL, seconds: Double,
                                           withAudio: Bool = true) throws {
        let size = CGSize(width: 160, height: 96)
        let video = url.deletingLastPathComponent().appendingPathComponent("v-\(UUID().uuidString).mov")
        defer { try? FileManager.default.removeItem(at: video) }
        let writer = try AVAssetWriter(outputURL: video, fileType: .mov)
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
        for frame in 0..<Int(seconds * 24) {
            while !input.isReadyForMoreMediaData { usleep(1000) }
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(kCFAllocatorDefault, Int(size.width), Int(size.height),
                                kCVPixelFormatType_32BGRA, nil, &buffer)
            guard let buffer else { continue }
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, Int32(0x30 + frame * 3 % 180), CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 24))
        }
        input.markAsFinished()
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        _ = done.wait(timeout: .now() + 20)
        guard withAudio else {
            try FileManager.default.moveItem(at: video, to: url)
            return
        }

        let rate = 48_000.0
        let tone = (0..<Int(rate * seconds)).map { i -> Float in
            Float(sin(2 * Double.pi * 440 * Double(i) / rate)) * 0.4
        }
        let wav = url.deletingLastPathComponent().appendingPathComponent("a-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: wav) }
        XCTAssertTrue(VideoAudio.write(channels: [tone, tone], rate: rate, to: wav))

        let composition = AVMutableComposition()
        let source = AVURLAsset(url: video)
        let done2 = DispatchSemaphore(value: 0)
        var tracksReady = false
        Task.detached {
            let videoTracks = (try? await source.loadTracks(withMediaType: .video)) ?? []
            let audioSource = AVURLAsset(url: wav)
            let audioTracks = (try? await audioSource.loadTracks(withMediaType: .audio)) ?? []
            if let v = videoTracks.first,
               let dst = composition.addMutableTrack(withMediaType: .video,
                                                     preferredTrackID: kCMPersistentTrackID_Invalid),
               let range = try? await v.load(.timeRange) {
                try? dst.insertTimeRange(range, of: v, at: .zero)
            }
            if let a = audioTracks.first,
               let dst = composition.addMutableTrack(withMediaType: .audio,
                                                     preferredTrackID: kCMPersistentTrackID_Invalid),
               let range = try? await a.load(.timeRange) {
                try? dst.insertTimeRange(range, of: a, at: .zero)
            }
            tracksReady = composition.tracks.count == 2
            done2.signal()
        }
        _ = done2.wait(timeout: .now() + 20)
        XCTAssertTrue(tracksReady, "the composition should carry both tracks")

        let export = try XCTUnwrap(AVAssetExportSession(asset: composition,
                                                        presetName: AVAssetExportPresetHighestQuality))
        export.outputURL = url
        export.outputFileType = .mov
        let done3 = DispatchSemaphore(value: 0)
        export.exportAsynchronously { done3.signal() }
        _ = done3.wait(timeout: .now() + 60)
        XCTAssertEqual(export.status, .completed, "\(String(describing: export.error))")
    }
}
