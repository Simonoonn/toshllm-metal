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
    }

    /// One prompt, in the official structure.
    static func expand(_ sentence: String, port: Int, context: Context,
                       model: String? = nil) async throws -> String {
        let system = H3Prompt.guide(context.variant, duration: context.duration, shots: 2)
            + "\n\n请按这个骨架写：\n\n"
            + H3Prompt.skeleton(context.variant, duration: context.duration,
                                references: context.references, hasAudio: context.hasAudio)
        let text = try await LocalLLM.complete(system: system, user: sentence, port: port,
                                               maxTokens: 900, model: model)
        let cleaned = clean(LocalLLM.stripFence(text))
        guard !cleaned.isEmpty else { throw Failure.empty }
        return cleaned
    }

    /// A whole script: logline plus shots with timing that adds up to the clip.
    static func script(_ sentence: String, port: Int, context: Context,
                       shots: Int, model: String? = nil) async throws -> H3Script {
        let system = H3Prompt.guide(context.variant, duration: context.duration, shots: shots)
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
        let text = try await LocalLLM.complete(system: system, user: sentence, port: port,
                                               maxTokens: 1600, temperature: 0.8, json: true,
                                               model: model)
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
    /// "以下是提示词" would otherwise land in the prompt box verbatim.
    static func clean(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        let keys = ["subject_definitions", "integrated_multimodal_description", "summary:",
                    "参考图对齐", "目标视频 0.00 秒处"]
        if let start = lines.firstIndex(where: { line in
            let l = line.trimmingCharacters(in: .whitespaces).lowercased()
            return keys.contains { l.hasPrefix($0.lowercased()) }
        }), start > 0 {
            return lines[start...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return text
    }
}
