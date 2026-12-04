// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import ToshLLM

/// H3's reference-audio limits, and the all-or-nothing rule for pairing a clip
/// with its own soundtrack — one missing track would put every later one on the
/// wrong clip.
final class ReferenceAudioTests: XCTestCase {
    func testTheDocumentedWindowIsTwoToFifteenSeconds() {
        XCTAssertEqual(ReferenceAudio.minSeconds, 2)
        XCTAssertEqual(ReferenceAudio.maxSeconds, 15)
        XCTAssertEqual(ReferenceAudio.maxTotalSeconds, 15)
    }

    func testInsideTheWindowIsFine() {
        for seconds in [2.0, 4.5, 9.0, 15.0] {
            XCTAssertNil(ReferenceAudio.issue(seconds: seconds, hasPictureOrClip: true), "\(seconds)")
        }
    }

    func testOutsideTheWindowIsRefused() {
        XCTAssertEqual(ReferenceAudio.issue(seconds: 1.4, hasPictureOrClip: true), .tooShort)
        XCTAssertEqual(ReferenceAudio.issue(seconds: 15.2, hasPictureOrClip: true), .tooLong)
    }

    func testAnUnknownLengthDoesNotAccuseTheFile() {
        // 0 is "not loaded yet", not "zero seconds".
        XCTAssertNil(ReferenceAudio.issue(seconds: 0, hasPictureOrClip: true))
    }

    func testAStandaloneTrackNeedsSomethingToBelongTo() {
        XCTAssertEqual(ReferenceAudio.issue(seconds: 6, hasPictureOrClip: false), .needsPictureOrClip)
    }

    func testPairingIsAllOrNothing() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("refaudio-\(UUID().uuidString.prefix(6))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let one = root.appendingPathComponent("one", isDirectory: true)
        let two = root.appendingPathComponent("two", isDirectory: true)
        for folder in [one, two] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        // Neither has a track yet.
        XCTAssertEqual(ReferenceAudio.videoAudioArgs(folders: [one, two]), [])
        FileManager.default.createFile(atPath: one.appendingPathComponent(ReferenceVideo.audioName).path,
                                       contents: Data([0, 0]))
        // One out of two is a partial list, which would mispair the second clip.
        XCTAssertEqual(ReferenceAudio.videoAudioArgs(folders: [one, two]), [])
        FileManager.default.createFile(atPath: two.appendingPathComponent(ReferenceVideo.audioName).path,
                                       contents: Data([0, 0]))
        XCTAssertEqual(ReferenceAudio.videoAudioArgs(folders: [one, two]),
                       ["--ref-video-audio", one.appendingPathComponent("audio.wav").path,
                        "--ref-video-audio", two.appendingPathComponent("audio.wav").path])
    }

    func testNoClipsMeansNoPairing() {
        XCTAssertEqual(ReferenceAudio.videoAudioArgs(folders: []), [])
    }
}
