// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// How the decode slices a canvas up. One tile size cannot serve every shape: a
/// 640x384 draft is a sixth of the pixels of 1344x768, so a 320 px tile covers a
/// quarter of it and the seams (with 0.25 overlap) repeat far more of the frame
/// than they would on a big canvas. Small canvases therefore get a smaller tile,
/// and can afford a tighter overlap because there is less per-frame state to hold.
///
/// The numbers come from what the H3 VAE actually tolerates: the CLI default of
/// 0.5 turns a whole clip into a flat brown frame, 0.25 reproduces the untiled
/// image. 0.20 is the next step down for small shapes and has not been run on the
/// card yet, so it is only used where the tile is small (256 px) and the seam
/// count is low.
enum VideoVAETiles {
    struct Plan: Equatable {
        /// Tile edge in pixels.
        let side: Int
        /// Overlap to pass to `--vae-tile-overlap`, already formatted.
        let overlap: String
    }

    /// Long edge decides the tile: the decoder's peak memory scales with tile
    /// area, and below 640 the whole frame is barely bigger than one big tile.
    static func side(for size: VideoGenSize) -> Int {
        let longEdge = max(size.width, size.height)
        if longEdge <= 640 { return 256 }
        if longEdge <= 832 { return 288 }
        return 320
    }

    /// Smaller tiles need less overlap: the seam is a smaller share of the frame,
    /// and the tile already holds proportionally more context.
    static func overlap(for side: Int) -> String {
        side <= 256 ? "0.20" : "0.25"
    }

    static func plan(for size: VideoGenSize) -> Plan {
        let side = side(for: size)
        return Plan(side: side, overlap: overlap(for: side))
    }

    /// The overlap to pass for a run of `size`. A model that never declared an
    /// overlap is decoding fine at the CLI default, so it gets nothing back and
    /// keeps the engine's own value. `nil` size means the panel has not run
    /// anything yet: keep whatever the model declares.
    static func overlap(for model: VideoGenModel, size: VideoGenSize?) -> String? {
        guard model.vaeTileOverlap != nil else { return nil }
        guard let size else { return model.vaeTileOverlap }
        return plan(for: size).overlap
    }

    /// What the log says when the tiling was chosen, so a bad decode can be traced
    /// back to the numbers that produced it.
    static func note(for size: VideoGenSize) -> String {
        let plan = plan(for: size)
        return "vae tiles: \(plan.side) px, overlap \(plan.overlap) for \(size.label)"
    }
}
