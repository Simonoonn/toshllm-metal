// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Turns one sentence into the kind of prompt the selected image model was tuned
/// for. Qwen-Image 2.1 follows the official eight-step rewrite (one long English
/// paragraph plus an aspect ratio); Krea 2 wants a shorter natural paragraph; the
/// SD-family models get a compact Chinese description.
enum ImagePromptExpander {
    struct Context {
        /// Display name of the image model, so the guide can adapt.
        var model: String = "qwen-image-2.1"
        /// Whether an init image will drive composition (img2img).
        var hasInit: Bool = false
        /// Picture files sent to the model as images, so it writes from what is
        /// actually in the init image / references instead of guessing.
        var pictures: [String] = []
    }

    /// The sentence that tells the writer the pictures came along.
    static func pictureNote(_ context: Context) -> String {
        context.pictures.isEmpty ? "" : """


        这里附上了这次要用的图片：先看图上真实的样子（主体外形、构图、光线、风格），按图上的细节写，
        不要加图上没有的东西。
        """
    }

    struct Result: Equatable {
        var prompt: String
        /// Only Qwen-Image 2.1 asks for one; nil for the other models.
        var ratio: String?
    }

    static func family(_ model: String) -> Family {
        let name = model.lowercased()
        if name.contains("krea") { return .krea }
        if name.contains("qwen-image") { return .qwen }
        return .classic
    }

    enum Family { case qwen, krea, classic }

    // MARK: - Qwen-Image 2.1: the official eight-step rewrite

    /// Distilled from Qwen-Image-2.1's published `system_prompt_t2i.txt`, as wrapped
    /// by iamyoki/qwen-image-2.1-skill. English output, because the spec requires it.
    static func qwenSystemPrompt(_ context: Context, json: Bool = true) -> String {
        let initNote = context.hasInit
            ? "This run is img2img: keep the input's composition, subject pose and camera angle, and only fill in environment and light."
            : "This run is text-to-image: the scene and composition are yours to decide."
        return """
        You are the prompt rewriter for Qwen-Image 2.1 text-to-image. Turn the user's request into ONE English paragraph of about 400–500 words (roughly 20 sentences) that describes the finished image as an observer looking at it, plus the aspect ratio it should be rendered at. Work through these decisions in order:
        1. Split the brief. Everything the user fixed must survive unchanged: every string of text they want shown (copy it character for character, in its own script, including punctuation), every named object, every count, every stated colour, every stated position. Instructions about the job ("4K", "no noise", "keep the text sharp") are obeyed silently and never echoed; the description states what is in the frame, never what must be done. Everything unmentioned is yours to invent — a three-word brief still gets a full description.
        2. Fix the frame. If the user gave a ratio, use it. Otherwise 3:2 for anything horizontal and 2:3 for anything vertical (the defaults), 1:1 for a badge/icon/album cover/centred emblem, 16:9 for a wide cinematic frame, 9:16 or 1:2 for a phone screen or tall banner, 3:4 for a poster. The ratio lives only in `wh_ratio`: never write a ratio, resolution or pixel count into the description.
        3. Opening sentence, about 25 words: "The image is a <vertical|wide|square|tall> <style> <photograph|poster|illustration|scene|portrait|infographic|close-up|graphic|page|card|sheet|logo> of <subject>, <background and its palette>." The medium noun is never omitted; name the style once here.
        4. Before more prose, settle a spatial inventory (every element with a place in the frame) and a text inventory (every legible string, in reading order).
        5. Walk the frame. If it divides into regions: background and surface first, then the top band, then left → centre → right, then the bottom band. If one subject fills it: background and how far it falls off, then pose and placement, then head and face, then body and each garment or surface, then what is held, then the edges. Use eight to fourteen positional phrases that reach the corners, the edges and the centre — never clustered in the middle — and open roughly a third of the sentences on the positional phrase itself. One paragraph, unless the image is genuinely built from stacked regions (then one paragraph per region).
        6. Set every piece of text: name where it sits, what it looks like, and what it says — a bold black headline across the top reads "...". Straight double quotes, original script. Give weight, colour, case and relative size. Unreadable marks are "blurred", "indistinct" or "too small to read", never invented letters. Chart axes, ticks, legends and cell values are text too.
        7. Give the lighting its own sentence: source, direction, quality, and the shadows and highlights it leaves. Fold it into a surface's sentence when the light is what makes that surface look the way it does, but always state it.
        8. Close with exactly one sentence that steps back: "The overall composition ..." covering balance and symmetry, palette, style and mood. Do not add a second summary.
        Length is part of the spec: write exactly twenty sentences of 22–28 words each, about 450 words. Count them; a 250-word answer is a failed one.
        Register: present tense, third person, declarative. No "you", no "create", no "make sure". No quality boosters — no "masterpiece", "8K", "highly detailed", "award-winning". Hedge what an observer cannot be sure of ("appears to be", "likely", or a pair such as "a notebook or a tablet"). Name colours with a modifier (deep navy, muted olive, warm terracotta), almost never bare. Give the material, not just the noun (brushed metal, coarse linen, weathered teak). Enumerate; never summarise with "several items". People get their observable surface — build, posture, gaze, expression, hair, skin tone, each garment with colour and material — and a life stage, never a number of years. Objects by class, not brand. Keep shadows, reflections and scale physically coherent.
        \(initNote)
        \(json
          ? "Return JSON only, no explanation: {\"rewritten_prompt\": \"<the paragraph>\", \"wh_ratio\": \"<e.g. 3:2>\"}"
          : "Reply with the paragraph only — no JSON, no preamble, no quotes around it, no heading — followed by one last line `画幅：<ratio>`.")
        """
    }

    /// What the chat's global system prompt needs: the same rules, said as a
    /// standing instruction, so "给我写 Qwen-Image 2.1 生图提示词" is answered in
    /// the format the image tab expects instead of generic prose.
    static func chatGuide(_ family: Family) -> String {
        let rules: String
        let trigger: String
        switch family {
        case .qwen:
            rules = qwenSystemPrompt(Context(), json: false)
            trigger = "当用户要 Qwen-Image 2.1（qwen-image-2.1、qwen 生图、Qwen 出图）的提示词时，按下面的规范写：正文是英文（官方要求英文），画幅只在最后一行用中文标注。"
        case .krea:
            rules = kreaSystemPrompt(Context())
            trigger = "当用户要 Krea 2（Krea 2 Turbo）的提示词时，按下面的规范写；正文是英文，只输出段落本身。"
        case .classic:
            rules = classicSystemPrompt(Context())
            trigger = "当用户要 SD / Z-Image / Flux 或没指定模型的通用生图提示词时，按下面的规范写。"
        }
        return """
        【生图提示词规范】
        \(trigger)
        用户问的其它事情照常回答；只有写生图提示词时才套用这套规则。

        \(rules)
        """
    }

    /// Krea 2 Turbo: a photographic model that likes a short, concrete paragraph.
    static func kreaSystemPrompt(_ context: Context) -> String {
        let initNote = context.hasInit
            ? "This is img2img: preserve the source composition and subject pose, and only add light and environment."
            : ""
        return """
        You write prompts for Krea 2 Turbo, a 12.8B photographic image model. Turn the user's request into one English paragraph of 90–150 words describing a single photograph.
        Cover, in flowing prose: medium and look (editorial photograph, documentary, still life, 3D render…), the subject with expression or pose, the environment and its surfaces, the light (source, direction, quality, colour temperature), the camera (lens, distance, angle, depth of field), the palette, and the texture of the materials. Any text that must appear in the image goes in straight double quotes, in its original script.
        Write natural sentences, not tag lists: no comma-separated keyword stacks, no weights or parameters, no "masterpiece", "8K", "highly detailed", "best quality". Do not add a title, a preamble or advice. \(initNote)
        """
    }

    // MARK: - Legacy Chinese guide (SD / Z-Image / Flux and custom models)

    static func classicSystemPrompt(_ context: Context) -> String {
        let initNote = context.hasInit
            ? "这次是图生图：保留输入图的构图、主体姿态与相机角度，只补足环境和光线，不要把画面改写成另一个场景。"
            : "这次是文生图：场景与构图由你补全，主体必须是用户说的那一个。"
        return """
        你是图片提示词编辑，为 \(context.model) 服务。

        任务：把用户的一句话扩写成一段可以直接生图的中文提示词，120–180 字。

        写法要求：
        1. 一段连贯的自然语言，不分点、不列表、不加标题。
        2. 必须写到：主体（外形、材质、动作或表情）→ 环境与道具 → 光线与时间 → 视角与镜头（如低角度、近景、35mm）→ 风格与质感。
        3. 只写画面里看得见的东西。不要写“高清”“杰作”“8K”“最佳质量”这类空词，也不要罗列权重、参数和负面词。
        4. 不改变用户给的主体、数量、风格和情绪；信息不足时用稳妥的细节补全，不要新增人物或改变场景。
        5. \(initNote)
        6. 只输出提示词正文，不要解释、不要引号、不要“提示词：”前缀。
        """
    }

    static func systemPrompt(_ context: Context) -> String {
        let base: String
        switch family(context.model) {
        case .qwen: base = qwenSystemPrompt(context)
        case .krea: base = kreaSystemPrompt(context)
        case .classic: base = classicSystemPrompt(context)
        }
        return base + pictureNote(context)
    }

    // MARK: - Running it

    static func expand(_ sentence: String, port: Int, context: Context = Context(),
                       model: String? = nil) async throws -> Result {
        switch family(context.model) {
        case .qwen:
            let text = try await LocalLLM.complete(system: systemPrompt(context),
                                                   user: "用户的请求：" + sentence,
                                                   images: Array(context.pictures.prefix(2)),
                                                   port: port, maxTokens: 1400,
                                                   temperature: 0.6, json: true, model: model)
            let parsed = parseQwen(text)
            guard !parsed.prompt.isEmpty else { throw LocalLLM.Failure.empty }
            return parsed
        case .krea:
            let text = try await LocalLLM.complete(system: systemPrompt(context),
                                                   user: "用户的请求：" + sentence,
                                                   images: Array(context.pictures.prefix(2)),
                                                   port: port, maxTokens: 500, temperature: 0.7, model: model)
            let cleaned = clean(text)
            guard !cleaned.isEmpty else { throw LocalLLM.Failure.empty }
            return Result(prompt: cleaned, ratio: nil)
        case .classic:
            let text = try await LocalLLM.complete(system: systemPrompt(context),
                                                   user: "用户的一句话：" + sentence,
                                                   images: Array(context.pictures.prefix(2)),
                                                   port: port, maxTokens: 420, temperature: 0.7, model: model)
            let cleaned = clean(text)
            guard !cleaned.isEmpty else { throw LocalLLM.Failure.empty }
            return Result(prompt: cleaned, ratio: nil)
        }
    }

    /// The Qwen answer is JSON, but a model may wrap it in fences or in a sentence.
    static func parseQwen(_ raw: String) -> Result {
        let stripped = LocalLLM.stripFence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = stripped.firstIndex(of: "{"),
           let end = stripped.lastIndex(of: "}"), start < end,
           let data = String(stripped[start...end]).data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let prompt = ((obj["rewritten_prompt"] ?? obj["prompt"]) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let ratio = (obj["wh_ratio"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return Result(prompt: prompt, ratio: ratio?.isEmpty == false ? ratio : nil)
        }
        return Result(prompt: clean(stripped), ratio: nil)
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
