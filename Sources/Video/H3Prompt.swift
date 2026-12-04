// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// MiniMax-H3's prompt shape, following the official `h3-prompt-writing` skill:
/// one alignment line for keyframe modes, then
/// `integrated_multimodal_description` / `overall_soundscape` / `non_diegetic_music`,
/// or the six Ref2VA sections when reference material is attached.
enum H3Prompt {
    enum Variant: String {
        case t2va, i2va, fl2va, l2va, ref2va
    }

    static func variant(hasInit: Bool, hasEnd: Bool, hasRefs: Bool) -> Variant {
        if hasRefs { return .ref2va }
        if hasInit && hasEnd { return .fl2va }
        if hasInit { return .i2va }
        if hasEnd { return .l2va }
        return .t2va
    }

    /// "1.40" — the guides ask for exactly two decimals.
    static func seconds(_ value: Double) -> String {
        String(format: "%.2f", max(0, value))
    }

    /// "00:03.500" — the cut timestamp format the guides use, minutes and millis.
    static func timestamp(_ value: Double) -> String {
        let clamped = max(0, value)
        let minutes = Int(clamped / 60)
        return String(format: "%02d:%06.3f", minutes, clamped - Double(minutes * 60))
    }

    /// The alignment sentence that opens keyframe modes. T2VA and Ref2VA do not
    /// take one.
    static func instruction(_ variant: Variant, duration: Double, shots: Int) -> String? {
        let total = seconds(duration)
        let lastShot = max(1, shots)
        switch variant {
        case .i2va:
            return "目标视频 0.00 秒处，<Picture 1>（来自 [Shot 1]）被完整引用。"
        case .fl2va:
            return "参考图对齐：<Picture 1>（来自 [Shot 1]）对应目标视频 0.00 秒；"
                + "<Picture 2>（来自 [Shot \(lastShot)]）对应目标视频 \(total) 秒。"
        case .l2va:
            return "参考图对齐：<Picture 1>（来自 [Shot \(lastShot)]）对应目标视频 \(total) 秒。"
        case .t2va, .ref2va:
            return nil
        }
    }

    /// What to drop in the box as a starting point.
    /// `referenceNotes` carries the caption of each reference in prompt order, so
    /// the skeleton names what `<Picture N>` actually is instead of "the subject in
    /// <Picture 1>": the writer and the engine then agree on who is who.
    static func skeleton(_ variant: Variant, duration: Double, references: Int,
                         hasAudio: Bool, referenceNotes: [String] = []) -> String {
        var head = ""
        if let line = instruction(variant, duration: duration, shots: 1) {
            head = line + "\n\n"
        }
        var out = ""
        if variant == .ref2va {
            let count = max(1, min(6, references))
            out += "subject_definitions:\n"
            for n in 1...count {
                let note = n <= referenceNotes.count
                    ? referenceNotes[n - 1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if note.isEmpty {
                    out += "<Subject \(n)> 是 <Picture \(n)> 里的主体，描述发型、服装、颜色、材质、辨识特征。\n"
                } else {
                    out += "<Subject \(n)> 是 <Picture \(n)> 里的主体：\(note)。写清发型、服装、颜色、材质与不能变的辨识特征。\n"
                }
            }
            out += """

            summary:
            一句话说清发生了什么、有谁、在哪里。

            retention_analysis:
            <Subject 1>（出现在 [Shot 1]）：fully_preserved —— 写清楚哪些特征不能变。

            detailed_description:
            [Shot 1] 构图、主体走位、动作、镜头运动、光线。用 <Subject 1> 指代，不写「那个人」。

            """
        } else {
            out += "[Shot 1] 风格、景别与构图、主体外观与位置、环境与道具、动作、镜头运动、同步声音。\n"
        }
        let audio = hasAudio ? "环境声跟随 <Audio 1>，只补充动作本身的声音。" : "环境声与动作声，1–4 句，不重复台词。"
        out += """

        overall_soundscape:
        \(audio)

        non_diegetic_music:
        乐器、速度、节奏与强弱；没有就写 N/A。
        """
        if variant == .ref2va {
            return head + out
        }
        return head + "integrated_multimodal_description: " + out
    }

    /// The rules handed to the local model (and shown by the chat guide). Distilled
    /// from the official skill, in Chinese, with the timing tied to this clip.
    static func guide(_ variant: Variant, duration: Double, shots: Int) -> String {
        let total = seconds(duration)
        var rules = """
        你是 MiniMax-H3 的提示词助手，正在写 \(variant.rawValue.uppercased()) 模式、总长 \(total) 秒的视频提示词。规则：
        1. 全部用中文写；台词、歌词、屏上文字保留原语言原文。
        2. 结构固定，顺序不能变：
        """
        switch variant {
        case .ref2va:
            rules += """
            \n   subject_definitions → summary → retention_analysis → detailed_description → overall_soundscape → non_diegetic_music
            """
        case .t2va:
            rules += """
            \n   integrated_multimodal_description → overall_soundscape → non_diegetic_music
            """
        default:
            rules += """
            \n   先一句对齐说明，空一行，再写 integrated_multimodal_description → overall_soundscape → non_diegetic_music
            """
            if let line = instruction(variant, duration: duration, shots: shots) {
                rules += "\n   对齐说明必须原样使用这一句：" + line
            }
        }
        rules += """

        3. 总时长必须等于 \(total) 秒。第一个镜头不写时间；后续镜头在句首写切点，例如「[Shot 2] 在 00:00.700，镜头切到……」，切点必须严格递增且小于 \(total)。
        4. 只有信息变化（主体、空间、状态、视角、时间）才切镜；只是远近或角度变一点，用运镜，不要切。
        5. 每个镜头写清：景别与构图、主体外观与位置、环境与道具、动作与反应、镜头运动（类型＋幅度＋速度）、同步的声音。
        6. 运镜用具体术语：推近/拉远、摇左/摇右、横移、俯仰、升降、环绕、跟拍、固定机位；需要时补「小幅度」「大幅度」「慢速」「快速」。
        7. 说话人用 (S1)、(S2) 稳定编号，台词写进 <d>[Chinese]原文</d>，不要翻译或改写；画外音写「画外音」，并说明嘴不动。
        8. 屏上文字用英文双引号原样写出。
        9. overall_soundscape 用 1–4 句写环境声、动作声、非语言人声，不重复台词；完全静音写 N/A。
        10. non_diegetic_music 用 1–3 句写只有观众听得到的配乐：乐器、速度、节奏、强弱变化，不用抽象情绪词；没有写 N/A。
        11. 不写剧情梗概、不写无法对应的参考标签、不写超出 \(total) 秒的时间。
        12. 只输出提示词本身，不要解释、不要标题、不要代码围栏。
        """
        return rules
    }
}

/// A shot of the script the local model writes, and the renderer that turns it
/// back into one H3 prompt.
struct H3Shot: Identifiable, Equatable {
    var id = UUID()
    var index: Int
    var start: Double
    var duration: Double
    /// 景别 / 构图, e.g. "近景，居中构图".
    var size: String
    /// 运镜, e.g. "缓慢推近".
    var camera: String
    /// 画面内容：主体、环境、动作、光线.
    var picture: String
    /// 台词，可为空.
    var dialogue: String
    /// 这一镜的声音.
    var sound: String

    /// One line of `integrated_multimodal_description`.
    func render(index i: Int) -> String {
        var line = i == 0 ? "[Shot 1] " : "[Shot \(i + 1)] 在 \(H3Prompt.timestamp(start))，"
        if i > 0 { line += "镜头切到。" }
        var parts: [String] = []
        if !size.isEmpty { parts.append(size) }
        if !camera.isEmpty { parts.append("镜头" + camera) }
        if !picture.isEmpty { parts.append(picture) }
        line += parts.joined(separator: "，") + "。"
        if !dialogue.isEmpty { line += " " + dialogue }
        if !sound.isEmpty { line += " " + sound }
        return line
    }
}

struct H3Script: Equatable {
    var title: String = ""
    var logline: String = ""
    var shots: [H3Shot] = []
    var soundscape: String = ""
    var music: String = ""

    var totalSeconds: Double { shots.map(\.duration).reduce(0, +) }

    /// Rebuilds a prompt in the official structure from the parsed script, so the
    /// box gets the same shape the model was asked for, with our own timing.
    func render(variant: H3Prompt.Variant, duration: Double, references: Int,
                hasAudio: Bool, referenceNotes: [String] = []) -> String {
        var out = ""
        if let line = H3Prompt.instruction(variant, duration: duration, shots: shots.count) {
            out += line + "\n\n"
        }
        if variant == .ref2va {
            let count = max(1, min(6, max(references, 1)))
            out += "subject_definitions:\n"
            for n in 1...count {
                let note = n <= referenceNotes.count
                    ? referenceNotes[n - 1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if note.isEmpty {
                    out += "<Subject \(n)> 是 <Picture \(n)> 里的主体，描述发型、服装、颜色、材质、辨识特征。\n"
                } else {
                    out += "<Subject \(n)> 是 <Picture \(n)> 里的主体：\(note)。写清发型、服装、颜色、材质与不能变的辨识特征。\n"
                }
            }
            out += "\nsummary:\n" + (logline.isEmpty ? title : logline) + "\n"
            out += "\nretention_analysis:\n<Subject 1>（出现在 [Shot 1]）：fully_preserved —— 外观、服装与配色保持不变。\n"
            out += "\ndetailed_description:\n" + shots.enumerated().map { $0.element.render(index: $0.offset) }
                .joined(separator: "\n")
        } else {
            out += "integrated_multimodal_description: "
                + shots.enumerated().map { $0.element.render(index: $0.offset) }.joined(separator: " ")
        }
        out += "\n\noverall_soundscape: "
            + (soundscape.isEmpty ? "场景的环境声与动作本身的声音。" : soundscape)
        out += "\n\nnon_diegetic_music: " + (music.isEmpty ? "N/A" : music)
        return out
    }
}
