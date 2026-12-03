// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Where the "Expand" button in the image and video tabs gets its writer from.
///
/// An empty choice means "same as chat": the server already has a model loaded
/// and answers with it, which costs nothing extra. A named model asks the router
/// for that one instead, so a small model can do the writing while a big one
/// stays out of the way.
///
/// The other half of the deal is `unload`: a 16 GB card cannot hold a chat model
/// and a diffusion graph at once, so the chat server is stopped right before a
/// generation starts. That is the "generation frees the GPU" behaviour, made
/// explicit instead of left to luck.
enum PromptExpander {
    /// `""` follows the chat; anything else is a model name the router knows.
    static let followChat = ""

    /// Sorted by size, smallest first: the point of this picker is picking the
    /// model that fits next to a generation, so the small ones come first.
    static func options(_ models: [LocalModel]) -> [LocalModel] {
        models.sorted { $0.sizeBytes < $1.sizeBytes }
    }

    /// The name the router answers to, for a picked model.
    ///
    /// A selection may be a file path (`/Users/…/Qwen3-14B-Q4_K_M.gguf`) or, from
    /// older builds, the bare file name. Neither is accepted as-is: the preset
    /// section — and therefore the `"model"` field — is the lowercased slug
    /// (`qwen3-14b-q4-k-m`), and sending the file name back is a HTTP 400. So the
    /// path is resolved first and the alias derived from it.
    static func routerAlias(for selection: String, in models: [LocalModel]) -> String? {
        let trimmed = selection.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let path: String
        if trimmed.contains("/") {
            path = trimmed
        } else {
            path = models.first { $0.name == trimmed || $0.url.lastPathComponent == trimmed }?.url.path
                ?? trimmed
        }
        return ServerSettings.routerAlias(for: path)
    }
}

extension ServerController {
    /// Stops the chat server so a generation gets the whole card. Safe to call
    /// when nothing is running, and safe to call twice.
    func releaseGPUForGeneration() {
        guard state == .running || state == .starting else { return }
        stop()
    }

    /// Starts the engine when nothing is running and waits until it answers.
    ///
    /// Prompt expansion is an engine call, and after a generation the engine has
    /// been stopped on purpose (`releaseGPUForGeneration`), so without this the
    /// Expand button only works mid-conversation — otherwise you had to walk back
    /// to the chat tab and press "Start server" first. Safe when already running
    /// or already starting.
    @MainActor
    @discardableResult
    func ensureRunningForPromptWork(timeout: TimeInterval = 300) async -> Bool {
        if state == .running { return true }
        if state == .stopped {
            start(.fromDefaults())
        } else if case .failed = state {
            start(.fromDefaults())
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if state == .running { return true }
            if case .failed = state { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return state == .running
    }
}
