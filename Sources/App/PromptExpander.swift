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
}

extension ServerController {
    /// Stops the chat server so a generation gets the whole card. Safe to call
    /// when nothing is running, and safe to call twice.
    func releaseGPUForGeneration() {
        guard state == .running || state == .starting else { return }
        stop()
    }
}
