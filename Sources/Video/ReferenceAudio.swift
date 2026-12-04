// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What MiniMax-H3 accepts as reference audio.
///
/// From h3.c's README, which mirrors what the checkpoint was trained on: a
/// reference track is 2–15 seconds, at most three of them, and a standalone track
/// only makes sense next to a picture or a clip — audio on its own gives the model
/// nothing to attach the sound to. Handing it a 40-second track does not fail
/// loudly, it just conditions the clip on something it never saw in training.
enum ReferenceAudio {
    static let minSeconds = 2.0
    static let maxSeconds = 15.0
    static let maxTracks = 3
    static let maxTotalSeconds = 15.0

    enum Issue: Equatable {
        case tooShort
        case tooLong
        /// A standalone track with no picture and no clip to belong to.
        case needsPictureOrClip
    }

    /// Nil while the length is still unknown (0): the panel fills it in after
    /// loading the file, and blocking on "unknown" would flash a warning.
    static func issue(seconds: Double, hasPictureOrClip: Bool) -> Issue? {
        if seconds > 0, seconds < minSeconds { return .tooShort }
        if seconds > maxSeconds { return .tooLong }
        if !hasPictureOrClip { return .needsPictureOrClip }
        return nil
    }

    /// `--ref-video-audio` is paired with `--ref-video` by position, so a run can
    /// only pass it when every reference clip brought its own soundtrack: one
    /// missing would shift the pairing onto the wrong clip. Empty means "none of
    /// these clips have sound, pass no pairing at all".
    static func videoAudioArgs(folders: [URL]) -> [String] {
        guard !folders.isEmpty else { return [] }
        let tracks = folders.map { $0.appendingPathComponent(ReferenceVideo.audioName) }
        guard tracks.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else { return [] }
        return tracks.flatMap { ["--ref-video-audio", $0.path] }
    }
}
