// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import ImageIO

/// Conditions every image the engine receives on the size the run actually asks
/// for.
///
/// A 4000x3000 phone photo handed to H3 as a first frame costs far more than it
/// buys: the engine re-encodes it at generation size anyway, but only after the
/// loader has held the full-resolution buffer, and on a 16 GB card that is the
/// difference between "runs" and "aborts". References are worse — each one adds
/// a block of rows to every denoising step (a 2048x2048 reference is roughly
/// 4096 rows), so an unscaled reference silently multiplies the sampling cost.
///
/// The rule matches what the cards can afford: crop to the run's aspect ratio,
/// then scale so the short edge lands on the generation size. Content outside
/// the target frame is cropped, never squashed.
enum VideoInputImage {
    /// Returns the path the engine should read. Unchanged when the file is
    /// already the target size, so a continuation frame from a previous segment
    /// is not re-encoded on every pass.
    /// - Parameter fitWhole: keep the whole picture instead of cropping to the
    ///   shot's aspect. Cropping is right for a face or a prop, where the subject
    ///   fills the frame; it is wrong for a wide landscape used as a reference,
    ///   where the crop silently deletes both ends. Off, the frame is letterboxed
    ///   in black instead.
    static func prepared(_ path: String, width: Int, height: Int,
                         into dir: URL, tag: String, fitWhole: Bool = false) -> String {
        guard !path.isEmpty, width > 0, height > 0 else { return path }
        let source = URL(fileURLWithPath: path)
        guard let image = NSImage(contentsOf: source), image.size.width > 0, image.size.height > 0 else {
            return path
        }
        let target = CGSize(width: width, height: height)
        if abs(image.size.width - target.width) < 1, abs(image.size.height - target.height) < 1 {
            return path
        }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                         pixelsWide: width, pixelsHigh: height,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return path }
        rep.size = target
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return path }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        NSColor.black.setFill()
        NSRect(origin: .zero, size: target).fill()
        // Aspect-fill covers the frame and centre-crops the overflow; aspect-fit
        // keeps everything and leaves black bars on the short side.
        let scale = fitWhole
            ? min(target.width / image.size.width, target.height / image.size.height)
            : max(target.width / image.size.width, target.height / image.size.height)
        let drawn = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let origin = CGPoint(x: (target.width - drawn.width) / 2,
                             y: (target.height - drawn.height) / 2)
        image.draw(in: CGRect(origin: origin, size: drawn), from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()

        guard let data = rep.representation(using: .png, properties: [:]) else { return path }
        let out = dir.appendingPathComponent("input_\(tag)_\(width)x\(height)\(fitWhole ? "_fit" : "").png")
        do {
            try data.write(to: out)
            return out.path
        } catch {
            return path
        }
    }

    /// Pixel size of a file as it sits on disk, for the panel: a 4000x3000 photo
    /// being cropped to 864x480 is worth saying out loud before a long run, not
    /// after it.
    static func pixelSize(_ path: String) -> CGSize? {
        guard !path.isEmpty else { return nil }
        let source = URL(fileURLWithPath: path) as CFURL
        // The header alone is enough; NSImage would decode the whole file just to
        // be asked for two numbers.
        guard let src = CGImageSourceCreateWithURL(source, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0 else { return nil }
        return CGSize(width: w, height: h)
    }

    /// One-line summary for the log: what the engine got and what it was scaled
    /// from, so a surprising result can be traced back to the input.
    static func note(_ original: String, prepared: String) -> String? {
        guard original != prepared else { return nil }
        return "scaled input \(URL(fileURLWithPath: original).lastPathComponent) -> "
            + "\(URL(fileURLWithPath: prepared).lastPathComponent)"
    }
}
