// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Turns a sentence into the structure MiniMax-H3 expects (or a shot-by-shot
/// script), using the local model the chat tab already has loaded.
enum VideoPromptExpander {
    typealias Failure = LocalLLM.Failure

    struct Context {
        var variant: H3Prompt.Variant
        var duration: Double
        var references: Int
        var hasAudio: Bool
        /// The video model this prompt is for. H3 has its own five-mode structure;
        /// Wan / LTX / Hunyuan only take one descriptive paragraph, and handing
        /// them H3's sections writes noise into the prompt box.
        var model: String = ""
        /// One line per picture that is actually attached (`<Picture N> = …`), so
        /// the writer can put the right subject in the right slot instead of
        /// inventing "the person in the reference".
        var roster: [String] = []
        /// Captions of the reference pictures in prompt order, for the skeleton's
        /// `<Subject N> 是 <Picture N> 里的主体：…` lines.
        var referenceNotes: [String] = []
        /// Picture files that go to the model as images, in the same order as the
        /// roster. The writer then works from what is in the picture instead of
        /// from a one-line caption (an upsampler that sees the pictures writes a
        /// better prompt, for the same reason).
        var pictures: [String] = []
        var isH3: Bool { VideoPromptExpander.isH3(model) }
    }

    /// H3 is the only model family here with a mandated prompt structure.
    static func isH3(_ model: String) -> Bool {
        let name = model.lowercased()
        return name.contains("h3") || name.contains("minimax")
    }

    /// The rules for a model that just wants a good description: one paragraph,
    /// in the order the diffusion text encoder reads best.
    static func genericSystemPrompt(_ context: Context) -> String {
        let soundNote = context.hasAudio
            ? "这个模型会生成音轨：最后补一句这一镜的声音（环境声、动作声、有没有配乐），和画面对得上。"
            : "这个模型不出声音，只写画面。"
        return """
        你是视频提示词编辑，为 \(context.model.isEmpty ? "本地视频模型" : context.model) 服务。

        任务：把用户的一句话扩写成一段可以直接生视频的提示词，100–160 字，一段连贯的叙述，不分点、不列表、不加标题。

        按这个顺序写到：主体（外形、材质、动作或表情）→ 主体怎么动、镜头怎么跟着动（推、拉、摇、跟、手持）→ 环境与道具 → 光线与时间 → 景别与视角（如近景、低角度、35mm）→ 风格与质感。

        要求：
        1. 只写画面里看得见、镜头里发生得了的东西；不要写“高清”“杰作”“8K”“最佳质量”，也不要列权重、参数、负面词。
        2. 画面描述的是这一段时间里的**一个连续动作**；时长约 \(H3Prompt.seconds(context.duration))，不要塞进多个场景或剪辑。
        3. 不改变用户给的主体、数量、风格和情绪；信息不足时用稳妥的细节补全。
        4. \(soundNote)
        5. 只输出提示词正文，不要解释、不要引号、不要“提示词：”前缀。
        """
    }

    /// The system prompt for this run: H3's structure when the clip is H3,
    /// the plain descriptive one otherwise.
    static func systemPrompt(_ context: Context) -> String {
        let rosterNote = context.roster.isEmpty ? "" : """


        本次实际附上的画面（写提示词时必须按这个编号指代，不要把 <Picture 1> 的事写到 <Picture 2> 上）：
        """ + context.roster.joined(separator: "\n")
            + (context.pictures.isEmpty ? "" : """


            这些画面已经作为图片一起发给你了：先看图上真实的样子（人物外形与衣着、环境、光线、构图），
            写提示词时按图上的细节来写，不要凭空加图上没有的东西。
            """)
        guard context.isH3 else { return genericSystemPrompt(context) + rosterNote }
        return H3Prompt.guide(context.variant, duration: context.duration, shots: 2)
            + "\n\n请按这个骨架写：\n\n"
            + H3Prompt.skeleton(context.variant, duration: context.duration,
                                references: context.references, hasAudio: context.hasAudio,
                                referenceNotes: context.referenceNotes)
            + rosterNote
    }

    /// One prompt, in the structure this model expects.
    static func expand(_ sentence: String, port: Int, context: Context,
                       model: String? = nil) async throws -> String {
        let system = systemPrompt(context)
        // Two pictures are enough to anchor the subject and the setting; more
        // only cost tokens on the vision pass.
        let text = try await LocalLLM.complete(system: system, user: sentence,
                                               images: Array(context.pictures.prefix(2)),
                                               port: port, maxTokens: 900, model: model)
        let cleaned = clean(LocalLLM.stripFence(text), h3: context.isH3)
        guard !cleaned.isEmpty else { throw Failure.empty }
        return cleaned
    }

    /// A whole script: logline plus shots with timing that adds up to the clip.
    static func script(_ sentence: String, port: Int, context: Context,
                       shots: Int, model: String? = nil) async throws -> H3Script {
        let rules = context.isH3
            ? H3Prompt.guide(context.variant, duration: context.duration, shots: shots)
            : genericSystemPrompt(context)
        let system = rules
            + """


            这次要输出**剧本**，用 JSON，不要任何解释。字段：
            {"title": "片名", "logline": "一句话梗概",
             "shots": [{"index": 1, "start": 0.0, "duration": 0.0,
                        "size": "景别与构图", "camera": "运镜，例如 缓慢推近",
                        "picture": "画面：主体、环境、道具、动作、光线",
                        "dialogue": "台词，没有就空字符串", "sound": "这一镜的声音"}],
             "soundscape": "全片环境声与动作声", "music": "配乐，没有就 N/A"}
            共 \(shots) 个镜头，start 从 0 开始严格递增，duration 之和等于 \(H3Prompt.seconds(context.duration))。
            """
        // 900 tokens is not enough for a script plus JSON scaffolding.
        let text = try await LocalLLM.complete(system: system, user: sentence,
                                               images: Array(context.pictures.prefix(2)),
                                               port: port, maxTokens: 1600, temperature: 0.8,
                                               json: true, model: model)
        return try parseScript(text)
    }

    /// Lenient JSON reader: models wrap it in fences, or emit the object inside a
    /// sentence; the first `{` to the last `}` is what we try.
    static func parseScript(_ text: String) throws -> H3Script {
        let stripped = LocalLLM.stripFence(text)
        let json = extractJSON(stripped)
        guard let data = json.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let shotList = obj["shots"] as? [[String: Any]], !shotList.isEmpty else {
            throw Failure.serverSaid("模型没有按剧本格式返回，请重试。")
        }
        /// First non-empty of several aliases: the model may answer with either the
        /// English keys or the Chinese ones the instructions use.
        func str(_ dict: [String: Any], _ keys: String...) -> String {
            for key in keys {
                if let v = dict[key] as? String, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return v.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return ""
        }
        func num(_ dict: [String: Any], _ keys: String...) -> Double {
            for key in keys {
                if let d = dict[key] as? Double { return d }
                if let i = dict[key] as? Int { return Double(i) }
                if let s = dict[key] as? String, let d = Double(s) { return d }
            }
            return 0
        }
        var shots: [H3Shot] = []
        for (i, raw) in shotList.enumerated() {
            shots.append(H3Shot(index: i + 1,
                                start: num(raw, "start", "开始", "起"),
                                duration: num(raw, "duration", "时长", "秒"),
                                size: str(raw, "size", "景别", "构图"),
                                camera: str(raw, "camera", "运镜", "镜头"),
                                picture: str(raw, "picture", "画面", "描述", "内容"),
                                dialogue: str(raw, "dialogue", "台词", "对白"),
                                sound: str(raw, "sound", "声音", "音效")))
        }
        return H3Script(title: str(obj, "title", "片名", "标题"),
                        logline: str(obj, "logline", "梗概", "一句话"),
                        shots: shots,
                        soundscape: str(obj, "soundscape", "环境声", "音效"),
                        music: str(obj, "music", "配乐", "音乐"))
    }

    static func extractJSON(_ text: String) -> String {
        guard let first = text.firstIndex(of: "{"),
              let last = text.lastIndex(of: "}"), first < last else { return text }
        return String(text[first...last])
    }

    /// Cuts anything before the first structural key: a heading, a preamble or
    /// "以下是提示词" would otherwise land in the prompt box verbatim. A plain
    /// paragraph has no keys to cut on, so only the label and quotes go.
    static func clean(_ text: String, h3: Bool = true) -> String {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["提示词：", "提示词:", "Prompt:", "prompt:", "以下是提示词："] {
            if body.hasPrefix(prefix) {
                body = String(body.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                break
            }
        }
        guard h3 else { return body }
        let lines = body.components(separatedBy: .newlines)
        let keys = ["subject_definitions", "integrated_multimodal_description", "summary:",
                    "参考图对齐", "目标视频 0.00 秒处"]
        if let start = lines.firstIndex(where: { line in
            let l = line.trimmingCharacters(in: .whitespaces).lowercased()
            return keys.contains { l.hasPrefix($0.lowercased()) }
        }), start > 0 {
            return lines[start...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return body
    }
}
