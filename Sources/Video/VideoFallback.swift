// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Why a run stopped. Only the first two are worth trying again smaller: a
/// refused run is a bad argument, and retrying it just burns ten more minutes.
enum VideoFailureCause: Equatable {
    /// The graph did not fit: ggml aborted before it produced a single step.
    case outOfMemory
    /// The Metal command buffer was killed mid-run. Less work per buffer — or a
    /// smaller canvas — is the fix.
    case watchdogTimeout
    /// The engine said no: a bad flag, a missing file, an impossible combination.
    case engineRefused

    var isWorthRetrying: Bool {
        switch self {
        case .outOfMemory, .watchdogTimeout: return true
        case .engineRefused: return false
        }
    }

    /// Log line naming the cause, in the same language as the rest of the log.
    var note: String {
        switch self {
        case .outOfMemory: return "原因是显存不足（建图时 abort）"
        case .watchdogTimeout: return "原因是 Metal 命令缓冲超时"
        case .engineRefused: return "引擎直接拒绝，重试无意义"
        }
    }
}

/// What a run tried and what it falls back to. Doing this by hand is what the
/// card forced for months: pick a smaller size, run again, wait, find out. The
/// ladder is deliberately short — two shapes, then weight streaming — because each
/// extra rung costs a full sampling pass.
enum VideoFallback {
    /// Fallback shapes per failure, before the streaming rung.
    static let maxSteps = 2

    struct Step: Equatable {
        /// Nil keeps the shape that failed (only the flags change).
        let size: VideoGenSize?
        /// Extra engine flags for this step.
        let extraArgs: [String]

        /// Log line for the attempt.
        var label: String {
            let shape = size?.label ?? "原尺寸"
            let flags = extraArgs.isEmpty ? "" : " + " + extraArgs.joined(separator: " ")
            return "降档重试：\(shape)\(flags)"
        }
    }

    /// The order to try after `size` failed. Steps stay in the failed run's
    /// orientation (a portrait request must not come back landscape), get strictly
    /// smaller, and skip shapes the card already said it cannot build — 1280x736
    /// and 1344x768 both ask for more than 16 GB, so retrying them is pointless.
    /// The last rung streams the weights instead of shrinking the picture, which is
    /// the only move left once the shape is already small.
    static func ladder(for model: VideoGenModel, from size: VideoGenSize,
                       vramGB: Double, offloadToCPU alreadyOffloading: Bool) -> [Step] {
        let smaller = model.sizes
            .filter { $0.isPortrait == size.isPortrait
                      && $0.megapixels < size.megapixels
                      && $0.minimumVRAMGB <= vramGB }
            .sorted { $0.megapixels > $1.megapixels }
            .prefix(maxSteps)
            .map { Step(size: $0, extraArgs: []) }
        var steps = Array(smaller)
        if !alreadyOffloading && !model.extraArgs.contains("--offload-to-cpu") {
            // Streaming is orthogonal to the shape: keep the smallest one tried,
            // or the shape that failed when nothing smaller exists.
            steps.append(Step(size: steps.last?.size ?? size, extraArgs: ["--offload-to-cpu"]))
        }
        return steps
    }

    /// Reads a finished run. Status first (a cancellation is never a failure to
    /// retry), then the log, because the engine reports the same OOM in three
    /// different ways depending on which allocator noticed.
    static func cause(log: String, status: Int32) -> VideoFailureCause? {
        if status == 15 || status == 2 { return nil }
        let lower = log.lowercased()
        if lower.contains("failed to allocate")
            || lower.contains("out of memory")
            || lower.contains("cannot make enough memory")
            || lower.contains("ggml_abort")
            || lower.contains("aborted")
            || lower.contains("kern_protection_failure") {
            return .outOfMemory
        }
        if lower.contains("command buffer")
            || lower.contains("timeout")
            || lower.contains("status 5") {
            return .watchdogTimeout
        }
        if status != 0 { return .engineRefused }
        return nil
    }
}

/// Time left, from what has already been paid for. The progress bar knows how many
/// steps are done; dividing the elapsed time by that gives a per-step cost that
/// follows the machine instead of a table measured months ago.
enum VideoEstimate {
    /// Nil until at least one step has finished: before that there is nothing to
    /// extrapolate from and a guess is worse than a blank.
    static func remaining(done: Int, total: Int, elapsed: TimeInterval) -> TimeInterval? {
        guard done > 0, total > done, elapsed > 0 else { return nil }
        let perStep = elapsed / Double(done)
        return perStep * Double(total - done)
    }

    /// The decode has no per-step counter of its own on the engine side, so it is
    /// scaled from the sampling estimate: the decoder walks the latent frames one
    /// at a time in the same graph.
    static func decodeRemaining(latentFrames: Int, done: Int, elapsed: TimeInterval) -> TimeInterval? {
        remaining(done: done, total: latentFrames, elapsed: elapsed)
    }

    /// "40 s" / "1 min 20 s", rounded up: a countdown that says 0 s while work is
    /// still running reads as a hang.
    static func words(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded(.up))
        if total < 60 { return "\(total) s" }
        let minutes = total / 60
        let rest = total % 60
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }
}
