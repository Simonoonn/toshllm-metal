// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import AVFoundation

/// Sound for a run stitched out of several segments.
///
/// Each segment comes back with its own `audio.wav`, and the picture side fuses
/// the seams with a `k`-frame cross-dissolve. If the soundtrack were simply
/// concatenated it would drift by `k` frames per seam and click at every cut,
/// so the same `k` frames are cross-faded here — the audio timeline then matches
/// the picture timeline frame for frame.
enum VideoAudio {
    struct Clip {
        /// One array per channel, at `rate`.
        var channels: [[Float]]
        var rate: Double
    }

    /// Joins one clip per segment, cross-fading `seams[i]` frames between clip
    /// `i` and clip `i + 1` the way the picture was fused. Returns the written
    /// file, or nil when a clip is missing or the formats do not line up.
    @discardableResult
    static func stitch(segments: [URL], seams: [Int], fps: Double, to out: URL) -> URL? {
        guard segments.count > 1, seams.count == segments.count - 1,
              let first = read(segments[0]) else { return nil }
        var channels = first.channels
        for index in 1..<segments.count {
            guard let next = read(segments[index]),
                  abs(next.rate - first.rate) < 0.5,
                  next.channels.count == channels.count else { return nil }
            let samples = overlapSamples(frames: seams[index - 1], fps: fps, rate: first.rate)
            append(next.channels, into: &channels, overlap: samples)
        }
        guard write(channels: channels, rate: first.rate, to: out) else { return nil }
        return out
    }

    /// How many audio samples a `frames`-long seam covers.
    nonisolated static func overlapSamples(frames: Int, fps: Double, rate: Double) -> Int {
        guard frames > 0, fps > 0, rate > 0 else { return 0 }
        return Int((Double(frames) / fps * rate).rounded())
    }

    /// Equal-power-ish cross-dissolve of the last `overlap` samples of `base`
    /// against the first `overlap` samples of `next`, then the rest of `next`.
    static func append(_ next: [[Float]], into base: inout [[Float]], overlap: Int) {
        guard let tail = base.first?.count else { return }
        let k = max(0, min(overlap, min(tail, next.first?.count ?? 0)))
        if k > 0 {
            let start = tail - k
            for channel in 0..<base.count {
                for i in 0..<k {
                    let t = Float(i + 1) / Float(k + 1)
                    base[channel][start + i] = base[channel][start + i] * (1 - t) + next[channel][i] * t
                }
            }
        }
        for channel in 0..<base.count {
            base[channel].append(contentsOf: next[channel][k...])
        }
    }

    static func read(_ url: URL) -> Clip? {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let frames = AVAudioFrameCount(file.length)
        guard frames > 0, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        do { try file.read(into: buffer) } catch { return nil }
        guard let data = buffer.floatChannelData else { return nil }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return nil }
        var channels: [[Float]] = []
        for channel in 0..<Int(format.channelCount) {
            channels.append(Array(UnsafeBufferPointer(start: data[channel], count: count)))
        }
        return Clip(channels: channels, rate: format.sampleRate)
    }

    static func write(channels: [[Float]], rate: Double, to out: URL) -> Bool {
        guard !channels.isEmpty, let first = channels.first, !first.isEmpty,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate,
                                        channels: AVAudioChannelCount(channels.count)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                            frameCapacity: AVAudioFrameCount(first.count)),
              let data = buffer.floatChannelData else { return false }
        buffer.frameLength = AVAudioFrameCount(first.count)
        for channel in 0..<channels.count {
            channels[channel].withUnsafeBufferPointer { source in
                guard let base = source.baseAddress else { return }
                data[channel].update(from: base, count: source.count)
            }
        }
        // 16-bit PCM in a .wav container: the same shape the engine writes, and
        // what the mp4 exporter and QuickTime expect.
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels.count,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        try? FileManager.default.removeItem(at: out)
        guard let file = try? AVAudioFile(forWriting: out, settings: settings),
              (try? file.write(from: buffer)) != nil else { return false }
        return true
    }
}
