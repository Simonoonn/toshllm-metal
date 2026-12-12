// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Reads a picture and writes the prompt that would generate it again.
///
/// The image tab's history is made of PNGs, and a PNG carries no prompt, seed or
/// model (see `ImageHistory`): "Reuse prompt" on yesterday's picture has nothing
/// to restore. This asks the local vision model what is actually in the frame, so
/// the button still lands somewhere useful instead of writing an empty string.
enum ImagePromptReader {
    /// What the writer is told. The output is English because every image model
    /// in this app was trained on English captions; the UI note says so.
    static func systemPrompt(family: ImagePromptExpander.Family = .classic) -> String {
        let shape: String
        switch family {
        case .qwen:
            shape = """
            Write ONE English paragraph of 120–180 words: the subject first, then pose and placement, \
            then each garment or surface with its colour and material, then the light (source, direction, \
            quality), then the background and how far it falls off, and close with one sentence on \
            composition, palette and mood.
            """
        case .krea, .classic:
            shape = """
            Write ONE English paragraph of 80–140 words, starting with the subject and the shot type, \
            then what surrounds it, then the light and the colour palette, then the lens or rendering \
            look (photograph or illustration, and its quality).
            """
        }
        return """
        You are a prompt writer for a text-to-image model. Look at the attached picture and describe it \
        so that the description alone would produce the same image again.
        Only state what is visible: never invent a brand, a name, a place or a fact you cannot see. \
        People get an age range, build, hair, expression and each garment with colour and material — \
        never a named individual. Text in the picture is quoted only if it is legible; otherwise call \
        it blurred.
        \(shape)
        Output the paragraph only: no heading, no bullet points, no quotes, no preamble, no notes about \
        the task itself.
        """
    }

    static let userTurn = "这张图该用什么提示词才能再生成一次？"

    /// Describes `path` into a usable prompt. Throws `LocalLLM.Failure` and the
    /// caller decides how to say it.
    static func read(path: String, port: Int, model: String?,
                     family: ImagePromptExpander.Family = .classic) async throws -> String {
        let raw = try await LocalLLM.complete(system: systemPrompt(family: family),
                                              user: userTurn, images: [path], port: port,
                                              maxTokens: 420, temperature: 0.4, model: model)
        let text = clean(raw)
        guard !text.isEmpty else { throw LocalLLM.Failure.empty }
        return text
    }

    /// Strips a fence, a language tag and the "Prompt:" style prefixes a small
    /// model likes to add, and keeps the prose in one piece.
    static func clean(_ raw: String) -> String {
        var text = LocalLLM.stripFence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixes = ["提示词：", "提示词:", "Prompt:", "prompt:", "英文提示词：", "描述：", "描述:"]
        var stripped = true
        while stripped {
            stripped = false
            for prefix in prefixes where text.lowercased().hasPrefix(prefix.lowercased()) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                stripped = true
            }
        }
        for (open, close) in [("\"", "\""), ("“", "”"), ("「", "」")] where text.count > 2
            && text.hasPrefix(open) && text.hasSuffix(close) {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Collapse the blank lines a chat model leaves between sentences; a
        // prompt box with one paragraph is what the engine expects.
        let joined = text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return dedupe(joined)
    }

    /// A small vision model runs out of things to say and starts again from the
    /// top: "… a shallow depth of field, the lighting is golden hour, the palette
    /// is warm … the lighting is golden hour, the palette is warm …". Cut at the
    /// first clause it has already written and cap the length, so a loop never
    /// fills the prompt box. Clause, not sentence: the 2B model runs the whole
    /// description into one comma-separated sentence.
    static func dedupe(_ text: String, limit: Int = 1400) -> String {
        var seen = Set<String>()
        var finished: [String] = []
        var clauses: [String] = []
        var total = 0

        func flush(_ terminator: String) {
            let sentence = clauses.joined(separator: ", ")
            if !sentence.isEmpty { finished.append(sentence + terminator) }
            clauses = []
        }

        for piece in pieces(text) {
            if piece.isTerminator {
                flush(piece.text.isEmpty ? "." : piece.text)
                continue
            }
            let clause = piece.text
            let key = clause.lowercased().filter { $0.isLetter || $0.isNumber }
            if key.count >= 18, seen.contains(key) { flush("."); break }
            if key.count >= 18 { seen.insert(key) }
            clauses.append(clause)
            total += clause.count + 2
            if total >= limit { flush("."); break }
        }
        if !clauses.isEmpty { flush("") }
        let out = finished.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return out.isEmpty ? String(text.prefix(limit)) : out
    }

    /// One clause, or the terminator that ends a sentence. Splitting on both keeps
    /// the original punctuation when the pieces are put back together.
    private static func pieces(_ text: String) -> [(text: String, isTerminator: Bool)] {
        var out: [(String, Bool)] = []
        var buffer = ""
        for character in text {
            switch character {
            case ",", ";":
                let clause = buffer.trimmingCharacters(in: .whitespaces)
                if !clause.isEmpty { out.append((clause, false)) }
                buffer = ""
            case ".", "!", "?":
                let clause = buffer.trimmingCharacters(in: .whitespaces)
                if !clause.isEmpty { out.append((clause, false)) }
                out.append((String(character), true))
                buffer = ""
            default:
                buffer.append(character)
            }
        }
        let tail = buffer.trimmingCharacters(in: .whitespaces)
        if !tail.isEmpty { out.append((tail, false)) }
        return out
    }

}