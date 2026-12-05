// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Two ways to spend this card on H3, measured on the fox clip at 864x480 /
/// 22 frames / one seed, same prompt:
///
/// - 4-step LoRA, 4 steps: 132 s, and the picture is mush — a soft orange blob
///   where the animal should be.
/// - 8-step LoRA, 8 steps @ 864x480: 200 s, a sharp, usable frame.
/// - 8-step LoRA @ 960x544: 257 s; @ 1024x576: 278 s, the crispest of the
///   batch for 78 s more than the quick preset.
///
/// The card is not what limits quality here: step count is. These presets exist
/// so the 4-step recipe is not what a fresh panel quietly runs.
struct VideoQualityPreset: Identifiable, Equatable {
    let id: String
    let titleES: String
    let titleEN: String
    /// LoRA file stem, without the extension.
    let lora: String
    let steps: Int
    let width: Int
    let height: Int
    /// 0 = render at the picked size.
    let canvas: Double

    var sizeLabel: String { "\(width)x\(height)" }

    func title(_ spanish: Bool) -> String { spanish ? titleES : titleEN }

    static let fast = VideoQualityPreset(
        id: "fast", titleES: "Rápido", titleEN: "Fast",
        lora: "h3_fl2v_turbo_4step_sd", steps: 4,
        width: 864, height: 480, canvas: 0)

    static let quality = VideoQualityPreset(
        id: "quality", titleES: "Calidad", titleEN: "Quality",
        lora: "h3_fl2v_turbo_8step_sd", steps: 8,
        width: 1024, height: 576, canvas: 0)

    static let all: [VideoQualityPreset] = [quality, fast]

    /// The preset the panel is currently on, or nil when anything was changed
    /// by hand. Matching is strict: a preset is a promise about all four values.
    static func matching(loraNames: [String], steps: Int,
                         sizeLabel: String, canvas: Double) -> VideoQualityPreset? {
        // Only one adapter on, and it is the preset's: extra LoRAs change the
        // result even at the same step count.
        guard loraNames.count == 1, let name = loraNames.first else { return nil }
        return all.first { $0.lora == name && $0.steps == steps
                            && $0.sizeLabel == sizeLabel && $0.canvas == canvas }
    }

    /// Adapters that are not in the folder cannot be applied; the rest of the
    /// preset still is, so a missing LoRA does not make the menu inert.
    func applies(_ installed: [String]) -> Bool { installed.contains(lora) }
}
