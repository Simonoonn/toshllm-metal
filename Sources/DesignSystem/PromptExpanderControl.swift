// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI

/// Prompt expansion, behind one icon in the prompt header.
///
/// The model choice used to sit inline there, and a real model name is long —
/// "GLM-4-9B-0414-Q4_K_M.gguf" — so the header asked for that width, squeezed the
/// title into one character per line, and clipped the action buttons away. A
/// popover keeps the header a header: the row only ever shows icons, and the
/// picker, the explanation and the Expand/Script actions live in the panel.
///
/// The selection is a **model path**, not a display name: the router only answers
/// to the alias derived from that path, and handing it "X.gguf" comes back 400.
struct PromptExpanderControl: View {
    @Binding var selection: String
    /// A prompt expansion is running.
    var isBusy: Bool
    /// A script is being written.
    var isScripting: Bool = false
    /// Video has the shot-by-shot script action; images do not.
    var showsScript: Bool = false
    /// False while the prompt is empty: there is nothing to rewrite yet.
    var canExpand: Bool = true
    /// Replaces "Writing…": the first run of a session also has to load the model.
    var busyText: String? = nil
    var onExpand: () -> Void
    var onScript: (() -> Void)? = nil

    @EnvironmentObject private var loc: Localizer
    @EnvironmentObject private var models: ModelStore
    @State private var showing = false

    private var busy: Bool { isBusy || isScripting }

    /// Selections written by the previous build hold a bare file name; map them
    /// back to the model now that paths are what we store.
    private var resolvedSelection: String {
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else { return trimmed }
        return models.models.first { $0.name == trimmed || $0.url.lastPathComponent == trimmed }?.url.path
            ?? trimmed
    }

    private var boundSelection: Binding<String> {
        Binding(get: { resolvedSelection }, set: { selection = $0 })
    }

    private var shortName: String {
        let file = (resolvedSelection as NSString).lastPathComponent
        return file.hasSuffix(".gguf") ? String(file.dropLast(5)) : file
    }

    private var choice: String {
        resolvedSelection.isEmpty ? loc.t("跟随聊天", "Same as chat") : shortName
    }

    var body: some View {
        Button { showing.toggle() } label: {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "wand.and.stars").font(.caption)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.appAccent)
        .help(loc.t("用本地小模型把这句话扩写成完整提示词。点开可换模型、写分镜剧本。\n当前：%@",
                    "Have a small local model turn this sentence into a full prompt. Open it to pick the model or write a shot script.\nNow: %@",
                    choice))
        .popover(isPresented: $showing, arrowEdge: .bottom) { panel }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "wand.and.stars").font(.caption).foregroundStyle(Color.appAccent)
                Text(loc.t("扩写提示词", "Expand prompt")).font(.headline)
            }

            Picker("", selection: boundSelection) {
                Text(loc.t("跟随聊天", "Same as chat")).tag(PromptExpander.followChat)
                ForEach(PromptExpander.options(models.models)) { m in
                    Text("\(m.name) · \(m.sizeGB)").tag(m.url.path)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .frame(maxWidth: .infinity, alignment: .leading)

            Text(loc.t("小模型只负责把这句话写完整。生成前聊天服务器会自己退出，把显卡让给生成。",
                       "The small model only rewrites the sentence. The chat server quits before generating so the card is free."))
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(busyText ?? loc.t("正在写…", "Writing…")).font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Button {
                    showing = false
                    onExpand()
                } label: {
                    Text(loc.t("扩写", "Expand")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!canExpand)
            }

            if showsScript, let onScript, !isScripting {
                Button {
                    showing = false
                    onScript()
                } label: {
                    Text(loc.t("按分镜写剧本", "Write a shot script")).frame(maxWidth: .infinity)
                }
                .controlSize(.large)
                .disabled(!canExpand)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}
