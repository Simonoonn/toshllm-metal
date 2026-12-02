// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Turns one sentence into the kind of prompt qwen-image-2.1 likes: a short piece
/// of natural prose, not a pile of quality tags.
enum ImagePromptExpander {
    struct Context {
        /// Display name of the image model, so the guide can adapt (qwen vs SD tags).
        var model: String = "qwen-image-2.1"
        /// Whether an init image will drive composition (img2img).
        var hasInit: Bool = false
    }

    static func systemPrompt(_ context: Context) -> String {
        let initNote = context.hasInit
            ? "这次是图生图：保留输入图的构图、主体姿态与相机角度，只补足环境和光线，不要把画面改写成另一个场景。"
            : "这次是文生图：场景与构图由你补全，主体必须是用户说的那一个。"
        return """
        你是图片提示词编辑，为 \(context.model) 服务。

        任务：把用户的一句话扩写成一段可以直接生图的中文提示词，120–180 字。

        写法要求：
        1. 一段连贯的自然语言，不分点、不列表、不加标题。
        2. 必须写到：主体（外形、材质、动作或表情）→ 环境与道具 → 光线与时间 → 视角与镜头（如低角度、近景、35mm）→ 风格与质感（如写实摄影、电影感、胶片颗粒、水墨）。
        3. 只写画面里看得见的东西。不要写“高清”“杰作”“8K”“最佳质量”这类空词，也不要罗列权重、参数和负面词。
        4. 不改变用户给的主体、数量、风格和情绪；信息不足时用稳妥的细节补全，不要新增人物或改变场景。
        5. \(initNote)
        6. 只输出提示词正文，不要解释、不要引号、不要“提示词：”前缀。
        """
    }

    static func expand(_ sentence: String, port: Int, context: Context = Context()) async throws -> String {
        let text = try await LocalLLM.complete(system: systemPrompt(context),
                                               user: "用户的一句话：" + sentence,
                                               port: port, maxTokens: 420, temperature: 0.7)
        let cleaned = clean(text)
        guard !cleaned.isEmpty else { throw LocalLLM.Failure.empty }
        return cleaned
    }

    /// Drops fences, a leading “提示词：” label, and wrapping quotes the model adds.
    static func clean(_ raw: String) -> String {
        var text = LocalLLM.stripFence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["提示词：", "提示词:", "Prompt:", "prompt:", "描述：", "画面描述："] {
            if text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        let quotes: [(Character, Character)] = [("“", "”"), ("\"", "\""), ("「", "」")]
        for (open, close) in quotes where text.count > 2 && text.first == open && text.last == close {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Models like to append a second paragraph of advice; keep the first block.
        if let split = text.range(of: "\n\n") {
            let head = String(text[..<split.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            if head.count >= 40 { text = head }
        }
        return text
    }
}
