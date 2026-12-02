// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Turns one sentence into the structure MiniMax-H3 expects, using the local
/// model that is already loaded for the chat. Nothing leaves the machine: this is
/// the same `127.0.0.1:<port>/v1/chat/completions` the chat tab talks to.
enum VideoPromptExpander {
    enum Failure: LocalizedError {
        /// The local server is not answering: no model loaded, or the port moved.
        case serverDown
        /// The server answered but not with a prompt (context full, model error).
        case serverSaid(String)
        case empty

        var errorDescription: String? {
            switch self {
            case .serverDown:
                return "本地模型没在运行：先到「聊天」里加载一个模型并启动服务，再回来扩写。"
            case .serverSaid(let text):
                return "本地模型返回了错误：\(text)"
            case .empty:
                return "本地模型没有写出内容，换个说法再试。"
            }
        }
    }

    /// The system prompt: the H3 convention plus the live skeleton, so the reply
    /// can be pasted straight into the prompt box.
    static func systemPrompt(references: Int, soundtrack: Bool) -> String {
        VideoPromptTemplate.h3Guide + "\n\n请按这个骨架输出：\n\n"
            + VideoPromptTemplate.h3(references: references, soundtrack: soundtrack)
    }

    static func expand(_ sentence: String, port: Int, references: Int,
                       soundtrack: Bool) async throws -> String {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Never let the video tab trigger tool calls inside the local server.
        req.setValue("off", forHTTPHeaderField: "X-Tosh-Agent")
        if let key = ServerSettings.activeAPIKey() {
            req.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        }
        var body: [String: Any] = [
            "messages": [["role": "system", "content": systemPrompt(references: references,
                                                                    soundtrack: soundtrack)],
                         ["role": "user", "content": sentence]],
            "stream": false,
            "temperature": 0.7,
            "max_tokens": 900,
            "chat_template_kwargs": ["enable_thinking": false],
        ]
        if let model = ServerSettings.activeRouterModel() { body["model"] = model }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw Failure.serverDown
        }
        guard let http = response as? HTTPURLResponse else { throw Failure.serverDown }
        if http.statusCode != 200 {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw Failure.serverSaid(ChatStore.describeServerError(status: http.statusCode, body: text))
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = obj["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let content = message["content"] as? String else { throw Failure.serverDown }
        // Reasoning models may prepend a  thinking block; only the body is the prompt.
        let text = ChatMessage(role: "assistant",
                               content: content.trimmingCharacters(in: .whitespacesAndNewlines)).parts.body
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Failure.empty }
        // Models like to wrap the answer in a code fence, or to open with a bold
        // "**提示词：**" heading, even when told not to.
        return clean(stripFence(text))
    }

    /// Cuts anything before the first structural key: a heading, a preamble or
    /// "以下是提示词" would otherwise land in the prompt box verbatim.
    static func clean(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        if let start = lines.firstIndex(where: {
            let l = $0.trimmingCharacters(in: .whitespaces).lowercased()
            return l.hasPrefix("subject_definitions") || l.hasPrefix("summary:")
        }), start > 0 {
            return lines[start...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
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
