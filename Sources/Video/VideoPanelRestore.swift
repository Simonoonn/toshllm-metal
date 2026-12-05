// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// What the panel takes back from a finished run when the user asks to *edit*
/// it rather than reproduce it.
///
/// "Same settings" re-runs the recorded request untouched. The other half of the
/// loop was missing: a clip that came out 90 % right could be re-run, but the
/// prompt and the nine reference pictures behind it were not brought back, so
/// nudging one word meant retyping the description and re-picking every file.
///
/// Paths deleted since the run are dropped here, in order, and the fits move
/// with them: the prompt numbers its material `<Picture 1..n>`, so a hole in the
/// middle would silently renumber everything after it.
struct VideoPanelRestore: Equatable {
    var model: String
    var sizeLabel: String
    var frames: Int
    var steps: Int
    var seed: Int
    var segments: Int
    var negativePrompt: String
    var prompt: String
    var initImage: String
    var endImage: String
    var refImages: [String]
    var refFits: [String: Bool]
    var refVideos: [String]
    var refAudio: String
    /// The internal canvas the clip was rendered with, as a scale (0 = full).
    /// Without it a 1280x736 clip sampled at 50 % came back at full size on reuse:
    /// twice the time, and the run this card could not allocate.
    var canvasScale: Double?
    /// The adapters the run actually used, as `name=weight` entries. Steps were
    /// restored but the 8-step LoRA they belong to was not, so a reused preset
    /// sampled eight steps without the distilled weights — a different picture.
    var loras: [String]

    /// The keyframe/reference section has to be open, or the restored material
    /// would be there but invisible.
    var opensReferences: Bool { hasMaterial }
    /// True when the restored record carried anything into that section.
    var hasMaterial: Bool {
        !refImages.isEmpty || !refVideos.isEmpty || !initImage.isEmpty || !endImage.isEmpty
            || !refAudio.isEmpty
    }

    init(record: VideoRunRecord,
         exists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        model = record.model
        sizeLabel = "\(record.width)x\(record.height)"
        frames = record.frameCount
        steps = record.steps
        seed = record.seed
        segments = record.segments ?? 1
        negativePrompt = record.negativePrompt
        prompt = record.prompt

        initImage = exists(record.initImage) ? record.initImage : ""
        endImage = (record.endImage.map(exists) ?? false) ? (record.endImage ?? "") : ""
        refAudio = (record.refAudio.map(exists) ?? false) ? (record.refAudio ?? "") : ""

        // Old records only carry `refImage`; new ones carry every reference of a
        // multi-reference run in prompt order.
        let stored = record.refImages ?? (record.refImage.map { [$0] } ?? [])
        let storedFits = record.refImageFits ?? []
        var pictures: [String] = []
        var fits: [String: Bool] = [:]
        for (index, path) in stored.enumerated() where exists(path) {
            guard pictures.count < VideoGenCatalog.maxReferences else { break }
            // The same file can legitimately appear twice (two `<Picture N>`
            // entries pointing at one photo); the fit map is keyed by path, so
            // keep "crop" unless any entry asked for the whole frame.
            if !pictures.contains(path) { pictures.append(path) }
            if index < storedFits.count, storedFits[index] { fits[path] = true }
        }
        refImages = pictures
        refFits = fits

        refVideos = (record.refVideos ?? [])
            .filter(exists)
            .reduce(into: [String]()) { kept, path in
                if !kept.contains(path) { kept.append(path) }
            }

        canvasScale = record.canvasScale
        loras = record.loras ?? []
    }
}
