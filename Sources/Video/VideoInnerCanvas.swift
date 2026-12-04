// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Render the clip below the shape the user asked for, then grow the frames back
/// before anything downstream sees them.
///
/// This is the one trick from antirez's h3.c that fits here: cost scales with
/// pixels, and so does memory, so half the canvas is a quarter of both. h3.c runs
/// a 384-wide canvas and outputs 512 that way (DiT 33% cheaper, VAE 18%); the same
/// arithmetic on this engine is what turns 1344x768 from "asks for an 11 GB graph
/// buffer and aborts" into a run that fits.
///
/// What it is not: a quality knob. The extra pixels are interpolated, so the clip
/// looks softer than one sampled at the full shape — honest only when the
/// alternative is not getting the clip at all. The panel says so.
enum VideoInnerCanvas {
    struct Plan: Equatable {
        /// What the engine is asked for.
        let render: VideoGenSize
        /// What the frames become once decoded.
        let target: VideoGenSize

        var isActive: Bool { render != target }

        /// Log line for a run that used it.
        var note: String {
            "internal canvas: \(render.label) rendered, \(target.label) out"
        }
    }

    /// Offer: off, three quarters, half. Below half the picture stops reading as
    /// a picture at 480p.
    static let scales: [Double] = [1, 0.75, 0.5]

    static var scale: Double {
        let stored = UserDefaults.standard.object(forKey: SettingsKeys.videoInternalScale) as? Double ?? 0
        return scales.contains(stored) ? stored : 0
    }

    /// Sides land on multiples of 32, and they round up, because that is what the
    /// engine does on its own: `request.cpp` logs `align generation request up
    /// 1008x576 to 1024x576 (multiple=32)` and hands the padded shape to the model.
    /// Rounding by 16 here used to disagree with it — 480x272 came back as 480x288,
    /// 640x368 as 640x384 — and `grow` then stretched those frames back to a target
    /// whose aspect they no longer had. Asking for the aligned size ourselves keeps
    /// the render, the VAE tiles and the estimate looking at the real shape.
    static func renderSize(for target: VideoGenSize, scale: Double) -> VideoGenSize {
        guard scale > 0, scale < 0.999 else { return target }
        let step = 32.0
        let width = max(step, (Double(target.width) * scale / step).rounded(.up) * step)
        let height = max(step, (Double(target.height) * scale / step).rounded(.up) * step)
        return VideoGenSize(width: Int(width), height: Int(height))
    }

    /// Nil when the run is at full size — the common case, and the one that must
    /// stay byte-for-byte what it was before this existed.
    static func plan(target: VideoGenSize, scale: Double) -> Plan? {
        let render = renderSize(for: target, scale: scale)
        guard render != target else { return nil }
        return Plan(render: render, target: target)
    }

    /// Grows one PNG in place, returning false when the file could not be read or
    /// written. High-quality interpolation: the frames are already going to be
    /// soft, there is no reason to make the edges hard as well.
    static func grow(_ url: URL, to target: VideoGenSize) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { return false }
        if image.width == target.width, image.height == target.height { return true }
        guard let context = CGContext(data: nil, width: target.width, height: target.height,
                                      bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: target.width, height: target.height))
        guard let grown = context.makeImage() else { return false }
        // Write beside the original and swap, so an interrupted run never leaves a
        // truncated PNG where a frame used to be.
        let tmp = url.deletingLastPathComponent()
            .appendingPathComponent(url.lastPathComponent + ".grown")
        guard let destination = CGImageDestinationCreateWithURL(
            tmp as CFURL, UTType.png.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(destination, grown, nil)
        guard CGImageDestinationFinalize(destination) else { return false }
        do {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            return false
        }
    }

    /// Grows a whole segment; returns how many frames were rewritten.
    @discardableResult
    static func grow(_ urls: [URL], to target: VideoGenSize) -> Int {
        urls.reduce(0) { $0 + (grow($1, to: target) ? 1 : 0) }
    }
}
