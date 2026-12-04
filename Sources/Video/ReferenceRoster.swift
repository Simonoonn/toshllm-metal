// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import Foundation

/// One picture the prompt has to call `<Picture N>`, with what is actually in it.
///
/// H3 numbers pictures by role, not by file order: in FL2VA the first frame is
/// `<Picture 1>` and the last frame is `<Picture 2>`; in Ref2VA the references are
/// `<Picture 1…n>` in the order they were picked. The prompt has to use those
/// numbers, so the panel shows them and the writer is told what each one holds.
struct ReferenceSlot: Identifiable, Equatable {
    enum Kind: String { case firstFrame, lastFrame, reference }

    var kind: Kind
    var path: String
    /// 1-based, as the prompt must write it.
    var picture: Int
    /// "首帧" / "尾帧" / "参考图 2"
    var label: String
    /// One line about the content, when the local vision model has looked at it.
    var caption: String?

    var id: String { "\(kind.rawValue)-\(picture)" }
    /// What the prompt writer is told about this slot.
    var rosterLine: String {
        var line = "<Picture \(picture)> = \(label)"
        if let caption, !caption.isEmpty { line += "（画面：\(caption)）" }
        return line
    }
}

enum ReferenceRoster {
    /// Slots for the mode this panel is set up for, in engine order.
    static func slots(variant: H3Prompt.Variant, initImage: String, endImage: String,
                      refImages: [String]) -> [ReferenceSlot] {
        var out: [ReferenceSlot] = []
        switch variant {
        case .t2va:
            break
        case .i2va:
            if !initImage.isEmpty {
                out.append(ReferenceSlot(kind: .firstFrame, path: initImage, picture: 1, label: "首帧"))
            }
        case .l2va:
            if !endImage.isEmpty {
                out.append(ReferenceSlot(kind: .lastFrame, path: endImage, picture: 1, label: "尾帧"))
            }
        case .fl2va:
            if !initImage.isEmpty {
                out.append(ReferenceSlot(kind: .firstFrame, path: initImage, picture: 1, label: "首帧"))
            }
            if !endImage.isEmpty {
                out.append(ReferenceSlot(kind: .lastFrame, path: endImage, picture: 2, label: "尾帧"))
            }
        case .ref2va:
            for (index, path) in refImages.enumerated() where !path.isEmpty {
                out.append(ReferenceSlot(kind: .reference, path: path, picture: index + 1,
                                         label: "参考图 \(index + 1)"))
            }
        }
        return out
    }

    /// Applies cached captions to the slots.
    static func withCaptions(_ slots: [ReferenceSlot]) -> [ReferenceSlot] {
        slots.map { slot in
            var copy = slot
            copy.caption = ReferenceCaptioner.cached(slot.path)
            return copy
        }
    }

    /// "参考图 1（一位穿红风衣的女性）" for a compact row label.
    static func rowText(_ slot: ReferenceSlot) -> String {
        guard let caption = slot.caption, !caption.isEmpty else { return slot.label }
        return "\(slot.label)（\(caption)）"
    }
}

/// One-line description of each picture, from the local vision model.
///
/// The point is the prompt: "把参考图 1 的人放进雨夜街头" only works if the writer
/// knows that `<Picture 1>` is a red-coated woman. Captions are cached by path and
/// modification date, so a picture is only looked at once.
enum ReferenceCaptioner {
    private static let cacheKey = "videoReferenceCaptions"

    static let system = """
    你是画面识别助手。用一句中文（不超过 20 字）说清这张图里最主要的主体：
    人物给性别年龄感、发型、服装颜色；物体给类别、材质、颜色；场景给地点与时间。
    只输出这一句，不要引号、不要前缀、不要解释。
    """

    static func cacheKey(for path: String) -> String {
        let stamp = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date)?
            .timeIntervalSince1970 ?? 0
        return "\(path)#\(Int(stamp))"
    }

    static func cached(_ path: String) -> String? {
        let all = UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String]
        return all?[cacheKey(for: path)]
    }

    static func remember(_ caption: String, for path: String) {
        var all = (UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String]) ?? [:]
        all[cacheKey(for: path)] = caption
        // Keep the cache from growing forever: pictures re-appear by path anyway.
        if all.count > 200 { all = [:] }
        UserDefaults.standard.set(all, forKey: cacheKey)
    }

    /// The router alias of a vision model, smallest first: this is a caption, not
    /// a reasoning task, so the 2B Qwen3-VL is plenty and loads fastest.
    static func visionModel(in models: [LocalModel]) -> String? {
        let candidates = models
            .filter { $0.name.lowercased().contains("vl") }
            .sorted { $0.sizeBytes < $1.sizeBytes }
        guard let pick = candidates.first else { return nil }
        return PromptExpander.routerAlias(for: pick.url.path, in: models)
    }

    /// Describes one picture; throws when the server, the model or the file lets it down.
    static func describe(_ path: String, port: Int, model: String? = nil) async throws -> String {
        let text = try await LocalLLM.complete(system: system,
                                               user: "这张图里最主要的主体是什么？",
                                               images: [path], port: port,
                                               maxTokens: 80, temperature: 0.2, model: model)
        let cleaned = clean(text)
        guard !cleaned.isEmpty else { throw LocalLLM.Failure.empty }
        remember(cleaned, for: path)
        return cleaned
    }

    /// Drops quotes, a label and any trailing explanation the model adds.
    static func clean(_ raw: String) -> String {
        var text = LocalLLM.stripFence(raw).trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["主体：", "主体:", "画面：", "画面:", "描述：", "描述:", "这张图里", "图片中"] {
            if text.hasPrefix(prefix) {
                text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        // One sentence first, so the closing quote is at the end afterwards.
        for stop in ["。", "\n"] {
            if let r = text.range(of: stop) { text = String(text[..<r.lowerBound]) }
        }
        for (open, close) in [("“", "”"), ("\"", "\""), ("「", "」")] where text.count > 2
            && text.hasPrefix(open) && text.hasSuffix(close) {
            text = String(text.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if text.count > 30 { text = String(text.prefix(30)) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// JPEG data URL for the chat API, downscaled: the text encoder only needs a
    /// small picture, and a 12 MP phone photo makes the request take seconds.
    static func dataURL(_ path: String, maxSide: CGFloat = 768) -> String? {
        guard let image = NSImage(contentsOfFile: path),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        let width = CGFloat(rep.pixelsWide), height = CGFloat(rep.pixelsHigh)
        let scale = min(1, maxSide / max(width, height))
        let target = NSSize(width: max(1, (width * scale).rounded()),
                            height: max(1, (height * scale).rounded()))
        let resized = NSImage(size: target)
        resized.lockFocus()
        image.draw(in: NSRect(origin: .zero, size: target),
                   from: NSRect(origin: .zero, size: image.size),
                   operation: .copy, fraction: 1)
        resized.unlockFocus()
        guard let outTiff = resized.tiffRepresentation,
              let outRep = NSBitmapImageRep(data: outTiff),
              let jpeg = outRep.representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return nil }
        return "data:image/jpeg;base64," + jpeg.base64EncodedString()
    }
}
