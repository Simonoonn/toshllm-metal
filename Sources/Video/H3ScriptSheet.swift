// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// The script the local model wrote: one row per shot, so a two-second clip can
/// take one shot while a longer one takes the whole thing.
struct H3ScriptSheet: View {
    let script: H3Script
    let variant: H3Prompt.Variant
    let duration: Double
    let references: Int
    let hasAudio: Bool
    let apply: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var loc: Localizer

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(script.title.isEmpty ? loc.t("Guion", "Script") : script.title)
                    .font(.title3.weight(.semibold))
                Spacer()
                Text(loc.t("%@ planos · %@ s", "%@ shots · %@ s",
                           "\(script.shots.count)", H3Prompt.seconds(script.totalSeconds)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !script.logline.isEmpty {
                Text(script.logline).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(script.shots.enumerated()), id: \.element.id) { index, shot in
                        shotRow(shot, index: index)
                    }
                }
                .padding(.trailing, 4)
            }
            if !script.soundscape.isEmpty || !script.music.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    if !script.soundscape.isEmpty {
                        HStack(alignment: .top, spacing: 4) {
                            Text(loc.t("Sonido", "Sound")).fontWeight(.medium)
                            Text(script.soundscape)
                        }
                    }
                    if !script.music.isEmpty {
                        HStack(alignment: .top, spacing: 4) {
                            Text(loc.t("Música", "Music")).fontWeight(.medium)
                            Text(script.music)
                        }
                    }
                }
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(loc.t("El prompt se genera en la estructura oficial ( tiempos incluidos).",
                           "The prompt is generated in the official structure, timing included."))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button(loc.t("Cancelar", "Cancel")) { dismiss() }
                Button(loc.t("Usar todo el guion", "Use the whole script")) {
                    apply(script.render(variant: variant, duration: duration,
                                        references: references, hasAudio: hasAudio))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 620, minHeight: 520)
    }

    private func shotRow(_ shot: H3Shot, index: Int) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("[Shot \(index + 1)]").font(.caption.weight(.semibold)).monospaced()
                Text("\(H3Prompt.seconds(shot.start)) – \(H3Prompt.seconds(shot.start + shot.duration)) s")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button(loc.t("Usar este plano", "Use this shot")) {
                    var single = script
                    single.shots = [shot]
                    apply(single.render(variant: variant, duration: duration,
                                        references: references, hasAudio: hasAudio))
                    dismiss()
                }
                .buttonStyle(.link).font(.caption)
            }
            Text([shot.size, shot.camera].filter { !$0.isEmpty }.joined(separator: " · "))
                .font(.caption).foregroundStyle(Color.appAccent)
            Text(shot.picture).font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if !shot.dialogue.isEmpty {
                Text("“" + shot.dialogue + "”").font(.callout).italic()
            }
            if !shot.sound.isEmpty {
                Text(shot.sound).font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10))
    }
}
