// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// One-shot, non-streaming completion against the llama-server the chat tab runs.
/// Used by the "expand this prompt" buttons in the image and video tabs: the model
/// is already loaded, so this costs one request and no extra memory.
enum LocalLLM {
    enum Failure: LocalizedError {
        /// Nothing is listening: no model loaded, or the port moved.
        case serverDown
        /// The server answered with an error (context full, model missing…).
        case serverSaid(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .serverDown:
                return Localizer.text("本地模型没在运行：先到「聊天」里加载一个模型并启动服务，再回来扩写。",
                                      "The local model is not running: load one in Chat, start its server, then come back to expand.")
            case .serverSaid(let text):
                return Localizer.text("本地模型返回了错误：", "The local model returned an error: ") + text
            case .empty:
                return Localizer.text("本地模型没有写出内容，换个说法再试。",
                                      "The local model wrote nothing. Try wording it differently.")
            }
        }
    }

    /// `images` turns the user turn into OpenAI's multimodal content array: a
    /// vision model reads the picture, a text-only one ignores it.
    static func complete(system: String, user: String, images: [String] = [], port: Int,
                         maxTokens: Int, temperature: Double = 0.7, json: Bool = false,
                         model: String? = nil) async throws -> String {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 600
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // The video/image tabs must never trigger tool calls inside the local server.
        req.setValue("off", forHTTPHeaderField: "X-Tosh-Agent")
        if let key = ServerSettings.activeAPIKey() {
            req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        var userContent: Any = user
        if !images.isEmpty {
            var parts: [[String: Any]] = [["type": "text", "text": user]]
            for path in images {
                guard let url = ReferenceCaptioner.dataURL(path) else { continue }
                parts.append(["type": "image_url", "image_url": ["url": url]])
            }
            if parts.count > 1 { userContent = parts }
        }
        var body: [String: Any] = [
            "messages": [["role": "system", "content": system],
                         ["role": "user", "content": userContent]],
            "stream": false,
            "temperature": temperature,
            "max_tokens": maxTokens,
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        if json { body["response_format"] = ["type": "json_object"] }
        // An explicitly chosen expander model wins; otherwise the chat's router
        // alias, and failing that the server picks its own loaded model.
        if let model, !model.isEmpty {
            body["model"] = model
        } else if let model = ServerSettings.activeRouterModel() {
            body["model"] = model
        }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw Failure.serverDown
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.serverDown }
        guard http.statusCode == 200 else {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw Failure.serverSaid(ChatStore.describeServerError(status: http.statusCode, body: text))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { throw Failure.serverDown }
        // Reasoning models may prepend a  thinking block; only the body is the answer.
        let text = ChatMessage(role: "assistant", content: content).parts.body
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        return text
    }

    /// Drops a surrounding ``` block, keeping the text inside.
    static func stripFence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("```") else { return trimmed }
        var lines = trimmed.components(separatedBy: .newlines)
        lines.removeFirst()
        if let last = lines.last, last.trimmingCharacters(in: .whitespaces) == "```" { lines.removeLast() }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
