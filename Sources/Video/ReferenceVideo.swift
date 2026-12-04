// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// A reference clip, cut down to the frames the engine will actually look at.
///
/// `--ref-video` takes a *directory* of PNGs, not a container. The engine then
/// normalises that sequence to 24 fps, clamps it to the run's own frame count
/// and rounds it down to the 17n+5 grid H3 was trained on — so handing it a
/// 30-second 4K clip buys nothing except a long decode. What it wants is a short
/// strip of frames that shows the motion, the camera and the look.
///
/// So: sample a fixed number of frames spread evenly over the whole clip, drop
/// each one to at most 768 px on the long edge (the size the engine encodes
/// references at), and write them numbered into a folder under the run.
enum ReferenceVideo {
    /// InvokeAI's H3 panel offers three; the engine accepts any number, but past
    /// three the conditioning cost per step stops being worth it.
    static let maxVideos = 3
    /// 17n+5, the smallest grid step — a second of motion at 24 fps is enough
    /// for the model to read a gesture or a camera move.
    static let frameCount = 22
    /// Frames are re-sampled to at most this on the long edge before they reach
    /// the engine, which would otherwise hold the originals at full size.
    static let longEdge: CGFloat = 768

    enum Failure: LocalizedError {
        case unreadable(String)
        case empty(String)

        var errorDescription: String? {
            switch self {
            case .unreadable(let name):
                return "无法读取这个视频：\(name)"
            case .empty(let name):
                return "这个视频没有可用的画面：\(name)"
            }
        }
    }

    /// Where the frames for one clip live between runs. Keyed on the path, its
    /// modification date and the frame count, so re-picking the same clip — or
    /// resuming an interrupted run — costs nothing, while editing the clip in
    /// place produces a new key.
    static func cacheFolder(for path: String, frames: Int = frameCount) -> URL {
        let url = URL(fileURLWithPath: path)
        let stamp = (try? url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate?.timeIntervalSince1970) ?? 0
        let key = "\(path)|\(stamp)|\(frames)"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001b3
        }
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("ToshLLM/refvideo/\(String(hash, radix: 16))",
                                           isDirectory: true)
    }

    /// Writes `frame_%03d.png` into a cache folder and returns it, which is what
    /// `--ref-video` wants. The work is CPU-bound (a second or two per clip), so
    /// call it off the main thread.
    static func prepare(_ path: String, frames: Int = frameCount) throws -> URL {
        let url = URL(fileURLWithPath: path)
        let folder = cacheFolder(for: path, frames: frames)
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?
            .filter { $0.hasSuffix(".png") }.count ?? 0
        if existing >= frames { return folder }
        let asset = AVURLAsset(url: url)
        let duration = Self.seconds(asset)
        guard duration.isFinite, duration > 0 else {
            throw Failure.unreadable(url.lastPathComponent)
        }

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        generator.maximumSize = CGSize(width: longEdge, height: longEdge)

        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)

        var written = 0
        for index in 0..<frames {
            // Spread over the whole clip, stopping just short of the end so the
            // last sample is a real frame rather than the black tail.
            let second = duration * (Double(index) + 0.5) / Double(frames)
            let time = CMTime(seconds: second, preferredTimescale: 600)
            guard let cg = try? generator.copyCGImage(at: time, actualTime: nil) else { continue }
            let out = folder.appendingPathComponent(String(format: "frame_%03d.png", written))
            guard let destination = CGImageDestinationCreateWithURL(
                out as CFURL, UTType.png.identifier as CFString, 1, nil) else { continue }
            CGImageDestinationAddImage(destination, cg, nil)
            guard CGImageDestinationFinalize(destination) else { continue }
            written += 1
        }
        guard written >= 5 else { throw Failure.empty(url.lastPathComponent) }
        return folder
    }

    /// `AVURLAsset.duration` is synchronous-or-nothing on current SDKs: on an
    /// asset that has not been loaded yet it hands back an invalid time. Loading
    /// it properly is async, and the caller here is the run loop building one
    /// command line, so the wait is bridged rather than propagated through the
    /// whole call chain. The detached task keeps it off the main actor, which is
    /// what makes the semaphore safe.
    private static func seconds(_ asset: AVURLAsset) -> Double {
        var result = Double.nan
        let done = DispatchSemaphore(value: 0)
        Task.detached(priority: .userInitiated) {
            if let duration = try? await asset.load(.duration) {
                result = CMTimeGetSeconds(duration)
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + 15)
        return result
    }

    /// First frame of a prepared folder, for the card's thumbnail. Reads the
    /// directory rather than the source clip: the thumbnail then shows exactly
    /// what the engine saw.
    static func poster(in folder: URL) -> String? {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: folder.path) else { return nil }
        guard let first = names.filter({ $0.hasSuffix(".png") }).sorted().first else { return nil }
        return folder.appendingPathComponent(first).path
    }
}
