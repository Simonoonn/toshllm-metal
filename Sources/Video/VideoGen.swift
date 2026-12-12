import Foundation
import SwiftUI
import Metal
import Combine
import AVFoundation
import ImageIO

/// A model-supported video size.
struct VideoGenSize: Identifiable, Hashable {
    let width: Int
    let height: Int
    var id: String { label }
    var label: String { "\(width)x\(height)" }
    var isPortrait: Bool { height > width }
    /// Width over height, for previews that must not stretch a portrait clip.
    var aspectRatio: CGFloat { CGFloat(width) / CGFloat(max(1, height)) }
    var megapixels: Int { width * height }
    /// A cheap shape for checking composition before paying for the real one.
    var isDraft: Bool = false
    /// Below this much VRAM the engine cannot even build the sampling graph for
    /// this shape. Measured on H3: 1152x640 runs in 16 GB, 1280x736 asks for a
    /// 9 GB buffer and 1344x768 for 11 GB, both fatal there. 0 means "any card".
    var minimumVRAMGB: Double = 0
}

struct VideoGenModel: Identifiable {
    let name: String
    let detailES: String
    let detailEN: String
    let components: [ImageGenComponent]
    let defaultSteps: Int
    let cfgScale: Double
    let flowShift: Double
    let minVRAMGB: Double
    let sizes: [VideoGenSize]
    let fps: Int
    var maxLongEdge: Int { sizes.map(\.width).max() ?? 0 }
    /// Frame counts the picker offers. Each model's VAE has its own grid: Wan is
    /// 4n+1, MiniMax-H3 is 17n+5.
    var framePresets: [Int] = VideoGenLimits.frameCounts
    /// Native frame count, or zero when the model does not state one.
    var nativeFrames: Int = 81
    /// The clip comes with a generated audio track (a .wav next to the frames).
    var hasAudio: Bool = false
    /// False when the model carries its own encoder assignment (H3 sends its
    /// text encoder with a separate flag and streams the rest itself).
    var textEncoderOnCPU: Bool = true
    /// Accepts an init image as the first frame (`-i`).
    var supportsI2V: Bool = false
    /// Accepts a closing frame as well (`--end-img`): first-to-last interpolation.
    var supportsEndFrame: Bool = false
    /// Conditions on reference images / audio (`-r`, `--ref-audio`) instead of
    /// keyframes. The engine refuses to mix references with --init-img/--end-img.
    var supportsReferences: Bool = false
    var recommendable: Bool = true
    var extraArgs: [String] = []
    var negativePrompt: String = ""
    /// Measured decoding cost, in seconds per megapixel-frame (H3: 26 s for
    /// 864x480 x 22 frames). Wan uses the fitted formula instead.
    var decodeSecondsPerMPxFrame: Double? = nil
    /// Measured share of a run spent sampling (H3: 155 s of 181 s). The Wan split
    /// is derived from the estimate, which does not apply to a packed transformer.
    var samplingShareOverride: Double? = nil
    var samplingWorkspaceBaseMB: Double = 8
    var samplingWorkspaceCoefficient: Double = 1.84e-4
    var decodeWorkspaceAdjustmentGB: Double = 0
    /// Tile overlap to pass with --vae-tiling. The CLI default is 0.5, which
    /// blends H3's video VAE into a flat colour (1152x640 comes out as one brown
    /// rectangle); 0.25 decodes correctly. Wan is fine at the default.
    var vaeTileOverlap: String? = nil
    /// True when `VideoGenLimits`' graph-buffer and streaming numbers were
    /// measured on this checkpoint's graph. Both H3 cards share the transformer
    /// size, the VAE and the size list, so one set of measurements answers for
    /// either — and the internal canvas only reads as "it fits now" where those
    /// numbers are what the panel is reasoning about. Wan's packed transformer
    /// asks for a different buffer, so its declared minimum stays the answer.
    var graphNumbersMeasured: Bool = false

    var id: String { name }
    var totalGB: Double { components.reduce(0) { $0 + $1.sizeGB } }

    /// GPU-resident weights during sampling.
    var diffusionResidentGB: Double {
        components.reduce(0) { total, component in
            switch component.kind {
            case .checkpoint, .diffusion: return total + component.sizeGB
            default: return total
            }
        }
    }

    var decodeResidentGB: Double {
        components.reduce(0) { total, component in
            switch component.kind {
            case .vae, .audioVAE: return total + component.sizeGB
            default: return total
            }
        }
    }

    var vramResidentGB: Double {
        diffusionResidentGB + decodeResidentGB
    }

    func fitsVRAMClass(_ vramGB: Double) -> Bool { vramGB >= minVRAMGB * 0.9 }

    func detail(_ spanish: Bool) -> String { spanish ? detailES : detailEN }

    /// The trunk file the picker shows under the friendly name, so a Q4 / Q8
    /// copy or a different checkpoint on disk is identifiable at a glance.
    var trunkFile: String {
        let trunk = components.first { $0.kind == .diffusion || $0.kind == .checkpoint }
        return (trunk ?? components.first)?.fileName ?? ""
    }

    /// "MiniMax-H3 FL2VA · minimax_h3_fl2va_pruned-Q4_K_M.gguf", without the
    /// extension: the menu is narrow and the quantisation is the part that matters.
    var pickerLabel: String {
        let stem = (trunkFile as NSString).deletingPathExtension
        return stem.isEmpty ? name : "\(name) · \(stem)"
    }

    /// The declared size that best matches a requested shape, so a size from an
    /// older build, a restored queue or another card never reaches the engine.
    func size(nearestTo width: Int, _ height: Int) -> VideoGenSize {
        if let exact = sizes.first(where: { $0.width == width && $0.height == height }) { return exact }
        let sameOrientation = sizes.filter { $0.isPortrait == (height > width) }
        let candidates = sameOrientation.isEmpty ? sizes : sameOrientation
        let pixels = width * height
        return candidates.min { abs($0.megapixels - pixels) < abs($1.megapixels - pixels) } ?? sizes[0]
    }
}

enum VideoGenCatalog {
    /// Shared by every Wan model, so switching between them is a free download.
    /// Q8_0 rather than Q4_K_M: the text encoder runs once per run on the CPU
    /// (`te=cpu`), so the extra 2 GB costs a few seconds of load and nothing of
    /// the card, while 4-bit umt5 loses prompt adherence — the clip drifts away
    /// from what was asked far more than a couple of extra sampling steps fix.
    /// The Q4 file still counts as installed, so nobody re-downloads 5.6 GB.
    private static let umt5 = ImageGenComponent(kind: .t5,
        urlString: "https://huggingface.co/city96/umt5-xxl-encoder-gguf/resolve/main/umt5-xxl-encoder-Q8_0.gguf",
        fileName: "umt5-xxl-encoder-Q8_0.gguf", sizeGB: 5.62,
        formerFileNames: ["umt5-xxl-encoder-Q4_K_M.gguf"])

    private static let wan21VAE = ImageGenComponent(kind: .vae,
        urlString: "https://huggingface.co/Comfy-Org/Wan_2.1_ComfyUI_repackaged/resolve/main/split_files/vae/wan_2.1_vae.safetensors",
        fileName: "wan_2.1_vae.safetensors", sizeGB: 0.25)

    private static let wan22VAE = ImageGenComponent(kind: .vae,
        urlString: "https://huggingface.co/Comfy-Org/Wan_2.2_ComfyUI_Repackaged/resolve/main/split_files/vae/wan2.2_vae.safetensors",
        fileName: "wan2.2_vae.safetensors", sizeGB: 1.41)

    /// Wan's recommended negative prompt.
    static let defaultNegative =
        "色调艳丽，过曝，静态，细节模糊不清，字幕，风格，作品，画作，画面，静止，整体发灰，最差质量，低质量，"
        + "JPEG压缩残留，丑陋的，残缺的，多余的手指，画得不好的手部，画得不好的脸部，畸形的，毁容的，"
        + "形态畸形的肢体，手指融合，静止不动的画面，杂乱的背景，三条腿，背景人很多，倒着走"

    static let wan21T2V13B = VideoGenModel(
        name: "Wan 2.1 T2V 1.3B",
        detailES: "1.3B, texto a vídeo a 480p y 16 fps. Receta oficial: 50 pasos, CFG 5 y shift 5. El más ligero y rápido.",
        detailEN: "1.3B text-to-video at 480p and 16 fps. Official recipe: 50 steps, CFG 5 and shift 5. The lightest and fastest.",
        components: [
            ImageGenComponent(kind: .diffusion,
                urlString: "https://huggingface.co/Comfy-Org/Wan_2.1_ComfyUI_repackaged/resolve/main/split_files/diffusion_models/wan2.1_t2v_1.3B_fp16.safetensors",
                fileName: "wan2.1_t2v_1.3B_fp16.safetensors", sizeGB: 2.84),
            wan21VAE, umt5,
        ],
        defaultSteps: 50, cfgScale: 5.0, flowShift: 5.0, minVRAMGB: 8,
        sizes: [VideoGenSize(width: 832, height: 480), VideoGenSize(width: 480, height: 832)],
        fps: 16,
        negativePrompt: defaultNegative)

    /// MiniMax-H3: one packed transformer that makes picture and stereo audio in
    /// the same pass. The engine already ships it (vendor/stable-diffusion.cpp),
    /// so the app only has to hand over four files and the right flags.
    static let minimaxH3FL2VA = VideoGenModel(
        name: "MiniMax-H3 FL2VA",
        detailES: "H3 pruned Q4, 768p, 24 fps, con audio estéreo nativo y primer/último fotograma. Muy lento en 16 GB.",
        detailEN: "Pruned Q4 H3 at 768p, 24 fps, with native stereo audio and first/last frame. Very slow on 16 GB.",
        components: [
            ImageGenComponent(kind: .diffusion,
                urlString: "https://huggingface.co/leejet/MiniMax-H3-GGUF/resolve/main/minimax_h3_fl2va_pruned-Q4_K_M.gguf",
                fileName: "minimax_h3_fl2va_pruned-Q4_K_M.gguf", sizeGB: 11.42),
            ImageGenComponent(kind: .vae,
                urlString: "https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/vae/minimax_h3_video_vae_fp16.safetensors",
                fileName: "minimax_h3_video_vae_fp16.safetensors", sizeGB: 5.21),
            ImageGenComponent(kind: .audioVAE,
                urlString: "https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/vae/minimax_h3_audio_vae_fp32.safetensors",
                fileName: "minimax_h3_audio_vae_fp32.safetensors", sizeGB: 0.61),
            // Q2_K_M, not Q4: this is a 32B encoder and the machine has 32 GB of
            // RAM to hold it next to the 11.4 GB transformer.
            ImageGenComponent(kind: .textEncoder,
                urlString: "https://huggingface.co/leejet/MiniMax-H3-GGUF/resolve/main/qwen3vl_32b_minimax_h3-Q2_K_M.gguf",
                fileName: "qwen3vl_32b_minimax_h3-Q2_K_M.gguf", sizeGB: 13.10),
        ],
        defaultSteps: 12, cfgScale: 1.0, flowShift: 12.0, minVRAMGB: 16,
        // 864x480 is the size H3 is trained at and the one a 16 GB card finishes
        // fastest; 1024x576 (0.59 MP) is the largest that survives a long clip.
        // 1152x640 decodes to a uniform brown for anything past a handful of
        // frames, and 1280x736 / 1344x768 ask for a 9-11 GB graph buffer and
        // abort. Keep 0.6 MP as the ceiling for 16 GB.
        sizes: [VideoGenSize(width: 640, height: 384, isDraft: true),
                VideoGenSize(width: 384, height: 640, isDraft: true),
                VideoGenSize(width: 864, height: 480), VideoGenSize(width: 480, height: 864),
                // 544p (960x544, 0.52 MP) sits between the 480p default and 576p:
                // the documented H3 tier, and still under the 0.6 MP ceiling this
                // card finishes.
                VideoGenSize(width: 960, height: 544), VideoGenSize(width: 544, height: 960),
                VideoGenSize(width: 1024, height: 576), VideoGenSize(width: 576, height: 1024),
                VideoGenSize(width: 1280, height: 736, minimumVRAMGB: 20),
                VideoGenSize(width: 736, height: 1280, minimumVRAMGB: 20),
                VideoGenSize(width: 1344, height: 768, minimumVRAMGB: 20),
                VideoGenSize(width: 768, height: 1344, minimumVRAMGB: 20)],
        fps: 24,
        framePresets: [5, 22, 39, 56, 73, 90, 107, 124],
        nativeFrames: 56, hasAudio: true, textEncoderOnCPU: false,
        supportsI2V: true, supportsEndFrame: true,
        // FL2VA has no reference path: references are conditioned by the Ref2VA
        // transformer's AdaLN projections, a different 11 GB checkpoint we do not
        // ship. Offering the slot here only promised something the engine would
        // ignore, so this checkpoint says no and the panel hides it.
        supportsReferences: false, recommendable: false,
        // No --offload-to-cpu: measured 12% faster overall on 16 GB (197 s → 174 s
        // for 864x480x22 at 6 steps) with identical frames; the engine streams the
        // 29 GB of weights itself.
        extraArgs: ["--rng", "cpu"],
        negativePrompt: "",
        // measured: 864x480 x 22 frames = 155 s sampling + 26 s decode
        decodeSecondsPerMPxFrame: 2.85,
        samplingShareOverride: 0.86,
        samplingWorkspaceBaseMB: 128,
        samplingWorkspaceCoefficient: 2.4e-4,
        decodeWorkspaceAdjustmentGB: 0.5,
        // H3's video VAE cannot blend tiles at the CLI's 0.5 default: the whole
        // clip decodes to a flat brown frame. 0.25 reproduces the untiled image.
        vaeTileOverlap: "0.25", graphNumbersMeasured: true)

    /// MiniMax-H3 Ref2VA: the same packed transformer trained to condition on
    /// reference pictures (a face, a place, a prop) and a reference soundtrack
    /// instead of keyframes. It is a separate 11.4 GB checkpoint, so it shows up
    /// as its own entry; the engine adds the reference latents through AdaLN and
    /// refuses to mix them with --init-img/--end-img, which is why this card
    /// declares no keyframes at all.
    static let minimaxH3Ref2VA = VideoGenModel(
        name: "MiniMax-H3 Ref2VA",
        detailES: "H3 pruned Q4 para referencias: hasta 6 imágenes y una pista de audio guían el clip. Sin primer/último fotograma.",
        detailEN: "Pruned Q4 H3 for references: up to 6 images and one soundtrack steer the clip. No first/last frame.",
        components: [
            ImageGenComponent(kind: .diffusion,
                urlString: "https://huggingface.co/leejet/MiniMax-H3-GGUF/resolve/main/minimax_h3_ref2va_pruned-Q4_K_M.gguf",
                fileName: "minimax_h3_ref2va_pruned-Q4_K_M.gguf", sizeGB: 11.42),
            ImageGenComponent(kind: .vae,
                urlString: "https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/vae/minimax_h3_video_vae_fp16.safetensors",
                fileName: "minimax_h3_video_vae_fp16.safetensors", sizeGB: 5.21),
            ImageGenComponent(kind: .audioVAE,
                urlString: "https://huggingface.co/Comfy-Org/MiniMax-H3/resolve/main/vae/minimax_h3_audio_vae_fp32.safetensors",
                fileName: "minimax_h3_audio_vae_fp32.safetensors", sizeGB: 0.61),
            ImageGenComponent(kind: .textEncoder,
                urlString: "https://huggingface.co/leejet/MiniMax-H3-GGUF/resolve/main/qwen3vl_32b_minimax_h3-Q2_K_M.gguf",
                fileName: "qwen3vl_32b_minimax_h3-Q2_K_M.gguf", sizeGB: 13.10),
        ],
        defaultSteps: 12, cfgScale: 1.0, flowShift: 12.0, minVRAMGB: 16,
        // Same trained shapes as FL2VA: one shared list keeps the two H3 cards
        // from drifting apart when a size is added.
        sizes: minimaxH3FL2VA.sizes,
        fps: 24,
        framePresets: [5, 22, 39, 56, 73, 90, 107, 124],
        nativeFrames: 56, hasAudio: true, textEncoderOnCPU: false,
        supportsI2V: false, supportsEndFrame: false,
        supportsReferences: true, recommendable: false,
        extraArgs: ["--rng", "cpu"],
        negativePrompt: "",
        decodeSecondsPerMPxFrame: 2.85,
        samplingShareOverride: 0.86,
        samplingWorkspaceBaseMB: 128,
        samplingWorkspaceCoefficient: 2.4e-4,
        decodeWorkspaceAdjustmentGB: 0.5,
        vaeTileOverlap: "0.25", graphNumbersMeasured: true)

    /// Wan 2.2 TI2V in its supported safetensors format.
    static let wan22TI2V5B = VideoGenModel(
        name: "Wan 2.2 TI2V 5B",
        detailES: "5B, texto o imagen a vídeo, 1280×704 a 24 fps. Alta calidad, pero lento y con VAE pesado.",
        detailEN: "5B text- or image-to-video, 1280×704 at 24 fps. High quality, but slow with a heavy VAE.",
        components: [
            ImageGenComponent(kind: .diffusion,
                urlString: "https://huggingface.co/Comfy-Org/Wan_2.2_ComfyUI_Repackaged/resolve/main/split_files/diffusion_models/wan2.2_ti2v_5B_fp16.safetensors",
                fileName: "wan2.2_ti2v_5B_fp16.safetensors", sizeGB: 10.0),
            wan22VAE, umt5,
        ],
        defaultSteps: 50, cfgScale: 5.0, flowShift: 5.0, minVRAMGB: 12,
        sizes: [VideoGenSize(width: 1280, height: 704), VideoGenSize(width: 704, height: 1280),
        VideoGenSize(width: 832, height: 480), VideoGenSize(width: 480, height: 832)],
        fps: 24,
        nativeFrames: 121, supportsI2V: true, recommendable: true,
        // tile size in image pixels: 256 is the 16-latent tile of this x16 VAE.
        // No --vae-conv-direct: measured on an 16 GB A 卡 with this engine, the direct
        // 3D convolution path decodes 8-15x slower (79 s vs 10.3 s per tile at
        // 832x480, 152 s at 1280x704), which turns the decode that closes a run
        // into half an hour or more and reads as a failure at the end.
        extraArgs: ["--vae-tile-size", "256", "--scheduler", "smoothstep"],
        negativePrompt: defaultNegative,
        samplingWorkspaceBaseMB: 64,
        samplingWorkspaceCoefficient: 8.2e-5,
        decodeWorkspaceAdjustmentGB: 0.3)

    static let wan21I2V14B = VideoGenModel(
        name: "Wan 2.1 I2V 14B",
        detailES: "14B, imagen a vídeo a 480p y 16 fps. Receta oficial 480p: 40 pasos, CFG 5 y shift 3. Checkpoint FP8 grande.",
        detailEN: "14B image-to-video at 480p and 16 fps. Official 480p recipe: 40 steps, CFG 5 and shift 3. Large FP8 checkpoint.",
        components: [
            ImageGenComponent(kind: .diffusion,
                urlString: "https://huggingface.co/Comfy-Org/Wan_2.1_ComfyUI_repackaged/resolve/main/split_files/diffusion_models/wan2.1_i2v_480p_14B_fp8_scaled.safetensors",
                fileName: "wan2.1_i2v_480p_14B_fp8_scaled.safetensors", sizeGB: 16.40),
            wan21VAE, umt5,
        ],
        defaultSteps: 40, cfgScale: 5.0, flowShift: 3.0, minVRAMGB: 24,
        sizes: [VideoGenSize(width: 832, height: 480), VideoGenSize(width: 480, height: 832)],
        fps: 16, supportsI2V: true,
        extraArgs: ["--vae-conv-direct"],
        negativePrompt: defaultNegative)

    /// LTX-2.3 distilled video model.
    static let ltx23Distilled = VideoGenModel(
        name: "LTX-2.3 distilled",
        detailES: "22B destilado, 8 pasos. Los tamaños son menores que los del modelo porque por encima de ellos los primeros fotogramas salen corruptos. Incluye audio sincronizado; esta vista exporta solo vídeo.",
        detailEN: "22B distilled, 8 steps. The sizes are smaller than the model allows because past them the opening frames come back corrupted. It includes synchronized audio; this view exports video only.",
        components: [
            ImageGenComponent(kind: .diffusion,
                urlString: "https://huggingface.co/unsloth/LTX-2.3-GGUF/resolve/main/distilled/ltx-2.3-22b-distilled-Q4_K_M.gguf",
                fileName: "ltx-2.3-22b-distilled-Q4_K_M.gguf", sizeGB: 14.33),
            ImageGenComponent(kind: .vae,
                urlString: "https://huggingface.co/unsloth/LTX-2.3-GGUF/resolve/main/vae/ltx-2.3-22b-distilled_video_vae.safetensors",
                fileName: "ltx-2.3-22b-distilled_video_vae.safetensors", sizeGB: 1.45),
            ImageGenComponent(kind: .audioVAE,
                urlString: "https://huggingface.co/unsloth/LTX-2.3-GGUF/resolve/main/vae/ltx-2.3-22b-distilled_audio_vae.safetensors",
                fileName: "ltx-2.3-22b-distilled_audio_vae.safetensors", sizeGB: 0.36),
            ImageGenComponent(kind: .connectors,
                urlString: "https://huggingface.co/unsloth/LTX-2.3-GGUF/resolve/main/text_encoders/ltx-2.3-22b-distilled_embeddings_connectors.safetensors",
                fileName: "ltx-2.3-22b-distilled_embeddings_connectors.safetensors", sizeGB: 2.31),
            ImageGenComponent(kind: .textEncoder,
                urlString: "https://huggingface.co/unsloth/gemma-3-12b-it-GGUF/resolve/main/gemma-3-12b-it-Q4_K_M.gguf",
                fileName: "gemma-3-12b-it-Q4_K_M.gguf", sizeGB: 7.30),
        ],
        // 2.37 is the engine's own default for LTX; 3.0 is the generic one for a
        // different prediction branch. Steps and CFG follow the model card.
        defaultSteps: 8, cfgScale: 1.0, flowShift: 2.37, minVRAMGB: 24,
        sizes: [VideoGenSize(width: 704, height: 384), VideoGenSize(width: 640, height: 352),
                VideoGenSize(width: 512, height: 288), VideoGenSize(width: 384, height: 704)],
        fps: 24,
        nativeFrames: 0, supportsI2V: true, recommendable: false,
        extraArgs: ["--offload-to-cpu"],
        negativePrompt: "worst quality, low quality, blurry, distorted, artifacts")

    /// HunyuanVideo 1.5, 720p. Qwen2.5-VL 7B does the conditioning, so it is heavy.
    static let hunyuanVideo15 = VideoGenModel(
        name: "HunyuanVideo 1.5",
        detailES: "8.3B, texto a vídeo a 720p y 24 fps. Receta oficial: 50 pasos, CFG 6 y shift 7; 24 GB de descarga.",
        detailEN: "8.3B text-to-video at 720p and 24 fps. Official recipe: 50 steps, CFG 6 and shift 7; a 24 GB download.",
        components: [
            ImageGenComponent(kind: .diffusion,
                urlString: "https://huggingface.co/Comfy-Org/HunyuanVideo_1.5_repackaged/resolve/main/split_files/diffusion_models/hunyuanvideo1.5_720p_t2v_fp16.safetensors",
                fileName: "hunyuanvideo1.5_720p_t2v_fp16.safetensors", sizeGB: 16.65),
            ImageGenComponent(kind: .vae,
                urlString: "https://huggingface.co/Comfy-Org/HunyuanVideo_1.5_repackaged/resolve/main/split_files/vae/hunyuanvideo15_vae_fp16.safetensors",
                fileName: "hunyuanvideo15_vae_fp16.safetensors", sizeGB: 2.52),
            ImageGenComponent(kind: .textEncoder,
                urlString: "https://huggingface.co/mradermacher/Qwen2.5-VL-7B-Instruct-GGUF/resolve/main/Qwen2.5-VL-7B-Instruct.Q4_K_M.gguf",
                fileName: "Qwen2.5-VL-7B-Instruct.Q4_K_M.gguf", sizeGB: 4.68),
            ImageGenComponent(kind: .t5,
                urlString: "https://huggingface.co/Comfy-Org/HunyuanVideo_1.5_repackaged/resolve/main/split_files/text_encoders/byt5_small_glyphxl_fp16.safetensors",
                fileName: "byt5_small_glyphxl_fp16.safetensors", sizeGB: 0.439),
        ],
        defaultSteps: 50, cfgScale: 6.0, flowShift: 7.0, minVRAMGB: 24,
        sizes: [VideoGenSize(width: 1280, height: 720), VideoGenSize(width: 960, height: 960),
                VideoGenSize(width: 720, height: 1280)],
        fps: 24,
        nativeFrames: 121, recommendable: false,
        extraArgs: ["--offload-to-cpu", "--vae-tiling"])

    /// How many reference pictures a Ref2VA run may carry. The checkpoint was
    /// trained with up to 9 (plus 3 reference videos); past 6 the per-step
    /// conditioning activations grow enough to matter on a 16 GB card.
    static let maxReferences = 9

    static let all: [VideoGenModel] = [wan22TI2V5B, minimaxH3FL2VA, minimaxH3Ref2VA,
                                       wan21T2V13B, wan21I2V14B, ltx23Distilled, hunyuanVideo15]

    /// Still some model's untouched default, so a model switch may reseed it.
    /// An emptied field is a deliberate choice and does not count.
    static func isDefaultNegative(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && all.contains { $0.negativePrompt == t }
    }

    /// Largest model the card can hold, falling back to the lightest.
    static func recommended(vramGB: Double) -> VideoGenModel {
        all.filter { $0.recommendable && $0.fitsVRAMClass(vramGB) }
            .max(by: { $0.minVRAMGB < $1.minVRAMGB }) ?? wan21T2V13B
    }
}

/// Which sections a fresh install shows open. A run needs the model, the prompt
/// and the shape; keyframes, sampling knobs and the output folder are set once and
/// then folded away (their values stay visible in the header summary).
enum VideoFoldDefaults {
    static let keyframes = false
    static let dimensions = true
    static let render = false
    static let output = false
}

enum VideoGenLimits {
    /// Wan's VAE compresses time 4x, so the frame count has to be 4n+1 or the
    /// last chunk is dropped.
    static let frameCounts = [17, 33, 49, 65, 81]

    static func nearestFrameCount(_ n: Int, presets: [Int]? = nil) -> Int {
        let list = presets ?? frameCounts
        return list.min(by: { abs($0 - n) < abs($1 - n) }) ?? list.first ?? 33
    }

    /// The most frames one clip may carry on this card. Measured on the 16 GB
    /// 16 GB A 卡, 864x480, same prompt, 4-step LoRA:
    ///
    ///     22 frames  -> a real dawn over the temple steps, 22/22 saved
    ///     39 frames  -> 39/39 saved, every frame flat purple noise
    ///     56 frames  -> noise too, and a Metal timeout at NCB=32
    ///     90 frames  -> Metal command buffer timeout at NCB=32 and at 64
    ///
    /// Raising the command-buffer split to 64 lets 56 frames finish (180 s
    /// sampling, 81 s decode) but the frames are still garbage, so the wall is
    /// not the watchdog and not VRAM: past ~22 frames this engine's H3 path
    /// corrupts the sample. H3's own grid is 17n+5, which leaves 22 as the only
    /// honest per-clip count on this card.
    static func frameCeiling(for model: VideoGenModel, vramGB: Double) -> Int {
        guard vramGB > 0, vramGB < 24 else { return Int.max }
        if model.id == VideoGenCatalog.minimaxH3FL2VA.id {
            // Streaming the weights is what unlocks the long clip: every frame
            // past `h3StreamingThreshold` moves them to RAM, and on the 16 GB A 卡
            // 16 GB that held for a 124-frame run in one piece (864×480, 8
            // steps, 1089 s sampling + 174 s decode, no noise, no watchdog —
            // measured 2026-12-12). Below 16 GB there is no measurement, so the
            // old 22 stays there.
            return vramGB >= 16 ? h3StreamedFrames : h3StreamingThreshold
        }
        return Int.max
    }

    /// The largest preset that still clears the card's per-clip ceiling.
    static func defaultFrames(for model: VideoGenModel, vramGB: Double) -> Int {
        let ceiling = frameCeiling(for: model, vramGB: vramGB)
        // The ceiling is what a card can carry, not what it should open with: an
        // H3 clip past this threshold streams the weights and takes twenty
        // minutes, so the panel still starts at a length you can wait for.
        let streams = vramGB > 0 && vramGB < 24
        let comfort = model.id == VideoGenCatalog.minimaxH3FL2VA.id && streams
            ? min(ceiling, h3StreamingThreshold) : ceiling
        let allowed = model.framePresets.filter { $0 <= comfort }
        return allowed.last ?? model.framePresets.first ?? 33
    }

    /// Frames one engine run gets. With auto-split on, a length past the card's
    /// ceiling is trimmed to the ceiling (the pool then stitches segments); with
    /// it off the run keeps the whole length, which only makes sense on a card
    /// that can carry it — or as an experiment.
    static func runFrames(frames: Int, ceiling: Int, autoSplit: Bool) -> Int {
        autoSplit ? min(frames, ceiling) : frames
    }

    /// True when this run is a whole clip longer than the measured ceiling, so
    /// the segment count must collapse to one.
    static func isSingleLongRun(frames: Int, ceiling: Int, autoSplit: Bool) -> Bool {
        !autoSplit && frames > ceiling
    }

    /// Frames past which H3 has to stream its weights instead of keeping them
    /// resident. Up to this length the resident layout is what the 22-frame
    /// clip was measured with; past it the weights go to RAM, which is also
    /// where the long clip became possible (124 frames on 16 GB).
    static let h3StreamingThreshold = 22

    /// Longest H3 clip measured on a card that streams the weights: 864×480, 8
    /// steps, one run, 124 frames in 21.7 minutes. Frames past the threshold cost
    /// time, not correctness.
    static let h3StreamedFrames = 124

    static func needsWeightStreaming(model: VideoGenModel, frames: Int) -> Bool {
        // Both H3 checkpoints are the same 11.4 GB transformer and stream the
        // weights the same way past the measured frame count.
        model.graphNumbersMeasured && frames > h3StreamingThreshold
    }

    /// Segments needed to reach an asked-for length once one segment cannot
    /// carry more than `segmentFrames`. Each extra segment adds `segmentFrames`
    /// minus the frames the seam dissolves (see `VideoGenerator.seamFadeFrames`),
    /// so 124 frames on a 22-frame ceiling is 7 segments, not 6.
    static func segmentsToReach(frames asked: Int, segmentFrames: Int, fade: Int) -> Int {
        guard asked > segmentFrames, segmentFrames > 0 else { return 1 }
        let perExtra = max(1, segmentFrames - fade)
        return max(1, Int(((Double(asked - segmentFrames) / Double(perExtra)).rounded(.up))) + 1)
    }

    /// Above this many image pixels a run is no longer "one clip while you wait"
    /// on a card under 24 GB: measured here, 1280x704 costs ~24 s per step, so
    /// 480p is what a 16 GB card opens with.
    static let modestMegapixels = 420_000

    /// On a card under 24 GB, open at the largest size at or below this many
    /// pixels. H3 measured 08-14: 1024x576 (0.59 MP) sampled but a 56-frame run
    /// there died on the Metal watchdog, and 864x480 is the size H3 was trained
    /// at and samples ~40% faster, so that is what a 16 GB card opens with.
    static let h3ModestMegapixels = 450_000

    /// The size this machine should open with: the largest one that fits the card
    /// and stays under the model's measured ceiling, landscape first.
    static func recommendedSize(for model: VideoGenModel, vramGB: Double) -> VideoGenSize {
        let usable = model.sizes.filter { fits($0, on: vramGB) }
        let pool = usable.isEmpty ? model.sizes : usable
        let landscapes = pool.filter { !$0.isPortrait }
        let candidates = landscapes.isEmpty ? pool : landscapes
        let ceiling = model.id == VideoGenCatalog.minimaxH3FL2VA.id
            ? h3ModestMegapixels : modestMegapixels
        if vramGB <= 0 || vramGB >= 24 { return candidates.max { $0.megapixels < $1.megapixels } ?? pool[0] }
        return candidates.filter { $0.megapixels <= ceiling }.max { $0.megapixels < $1.megapixels }
            ?? candidates.min { $0.megapixels < $1.megapixels } ?? pool[0]
    }

    /// On a card that is not a 24 GB one, open at ~480p of the declared sizes.
    /// Above that, open at the model's largest landscape size: the 5B declares
    /// 832x480 first, but a 24 GB card should start at its native 1280x704.
    static func defaultSize(for model: VideoGenModel, vramGB: Double) -> VideoGenSize {
        recommendedSize(for: model, vramGB: vramGB)
    }

    /// The model's own recipe, with the step count lowered where the card cannot
    /// pay for it: the 5B at 480p looks finished around 30, and the remaining
    /// steps of its 50 are mostly GPU time on a 16 GB card.
    static func defaultSteps(for model: VideoGenModel, vramGB: Double, loraSpec: String = "") -> Int {
        if model.id == VideoGenCatalog.minimaxH3FL2VA.id {
            if loraSpec.contains("4step") { return 4 }
            if loraSpec.contains("8step") { return 8 }
        }
        if model.id == VideoGenCatalog.wan22TI2V5B.id, vramGB > 0, vramGB < 24 {
            return min(model.defaultSteps, 30)
        }
        return model.defaultSteps
    }

    /// Seconds per step, measured on an 16 GB A 卡 across 17/33 frames and both
    /// 480p and 704p: ~2.95 s per megapixel-latent-frame-step.
    static let samplingSecondsPerStep = 2.95

    /// Sampling stage of a run, from the same measurements.
    static func samplingSeconds(width: Int, height: Int, frames: Int, steps: Int) -> Double {
        let mpx = Double(width * height) / 1_000_000
        return samplingSecondsPerStep * mpx * Double(latentFrames(frames)) * Double(steps)
    }

    /// Decoding stage: tiles scale with area faster than with frame count, so the
    /// 832x480 / 33 frame run (105 s) anchors the fit and 1280x704 lands on its
    /// measured 383 s.
    static func decodeSeconds(width: Int, height: Int, frames: Int) -> Double {
        let mpx = max(0.05, Double(width * height) / 1_000_000)
        return 105 * pow(mpx / 0.399, 1.55) * (Double(latentFrames(frames)) / 9)
    }

    /// Decode cost for a model that was measured directly, falling back to the
    /// Wan fit when it was not.
    static func decodeSeconds(for model: VideoGenModel, width: Int, height: Int, frames: Int) -> Double {
        if let k = model.decodeSecondsPerMPxFrame {
            // H3 measured: 2.85 s per Mpx-frame at 0.41 MP, 4.48 at 0.74 MP —
            // the VAE decode grows faster than area once the tiles get big.
            let mpx = Double(width * height) / 1_000_000
            return k * (mpx > 0.6 ? 1.57 : 1) * mpx * Double(frames)
        }
        return decodeSeconds(width: width, height: height, frames: frames)
    }

    /// False when the card is known and too small for this shape.
    static func fits(_ size: VideoGenSize, on vramGB: Double) -> Bool {
        size.minimumVRAMGB <= 0 || vramGB <= 0 || vramGB >= size.minimumVRAMGB
    }

    /// GB the Metal graph buffer asks for. Measured on the 16 GB A 卡 with H3:
    /// 1344x768 and 1280x736 wanted 9–11 GB, 672x384 wanted under 3. Linear in
    /// pixels x latent frames lands on all of them, which is why this is worth
    /// having at all: the declared minimum is a per-shape note, not physics, and
    /// it says nothing about a smaller internal canvas.
    static let graphGBPerMPxLatent = 0.345

    /// The ~1 GB of scratch that goes with the buffer in the streamed case.
    static let graphOverheadGB = 1.0

    static func graphBufferGB(width: Int, height: Int, frames: Int) -> Double {
        let megapixels = Double(width) * Double(height) / 1_000_000
        return graphGBPerMPxLatent * megapixels * Double(latentFrames(frames))
    }

    /// What the engine will ask this card for, in the two regimes it actually has:
    /// up to the streaming threshold the diffusion weights sit on the card and the
    /// graph buffer is allocated beside them, past it the weights stream through
    /// and only the buffer has to fit. Measured: 1344x768 at 22 frames ran with
    /// weights resident, at 56 and at 124 frames it ran with them streamed.
    static func needsGB(model: VideoGenModel, width: Int, height: Int, frames: Int) -> Double {
        let graph = graphBufferGB(width: width, height: height, frames: frames)
        if needsWeightStreaming(model: model, frames: frames) {
            return graph + graphOverheadGB
        }
        return model.diffusionResidentGB + graph
    }

    /// The same question as `fits(_:on:)` but asked about the shape the engine
    /// will really render, which is what an internal canvas changes.
    static func fitsRun(model: VideoGenModel, width: Int, height: Int, frames: Int,
                        on vramGB: Double) -> Bool {
        vramGB <= 0 || needsGB(model: model, width: width, height: height, frames: frames) <= vramGB
    }

    /// The declared minimum with its graph-buffer share scaled by pixel count.
    ///
    /// Ref2VA's numbers were only ever declared per shape, not measured per frame
    /// count, so the estimate above is not available there — but its abort at
    /// 1280x736 is a graph buffer too, and that buffer is pixel-bound. A half
    /// canvas is a quarter of the pixels, hence a quarter of the buffer; the
    /// weights are resident or streamed either way and do not scale. Nil when
    /// there is nothing to scale (no declared minimum, or the canvas is off).
    static func canvasNeedGB(_ size: VideoGenSize, model: VideoGenModel,
                             scale: Double) -> Double? {
        guard size.minimumVRAMGB > 0, scale > 0, scale < 0.999 else { return nil }
        let weights = min(model.diffusionResidentGB, size.minimumVRAMGB)
        let buffer = size.minimumVRAMGB - weights
        return weights + buffer * scale * scale
    }

    /// "6 min 50 s" / "19 min", for the estimates shown before a run.
    static func minutesText(_ seconds: Int) -> String {
        if seconds < 90 { return "\(seconds) s" }
        let minutes = seconds / 60
        let rest = seconds % 60
        return rest < 10 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }

    /// What a run of these settings should take end to end. Nil for models whose
    /// cost has not been measured here, so the UI stays quiet instead of guessing.
    static func estimatedSeconds(model: VideoGenModel, width: Int, height: Int,
                                 frames: Int, steps: Int) -> Int? {
        guard model.graphNumbersMeasured
            || model.id == VideoGenCatalog.wan22TI2V5B.id else { return nil }
        let total = estimatedSamplingSeconds(model: model, width: width, height: height,
                                             frames: frames, steps: steps)
            + decodeSeconds(for: model, width: width, height: height, frames: frames)
        return Int(total.rounded())
    }

    /// Sampling half of the estimate, from whichever model was measured.
    static func estimatedSamplingSeconds(model: VideoGenModel, width: Int, height: Int,
                                         frames: Int, steps: Int) -> Double {
        if model.id == VideoGenCatalog.minimaxH3FL2VA.id {
            return h3SamplingSeconds(width: width, height: height, frames: frames, steps: steps)
        }
        return samplingSeconds(width: width, height: height, frames: frames, steps: steps)
    }

    /// H3 sampling is nearly linear in steps and much flatter in resolution: the
    /// packed transformer pays for its 6 latent frames either way. Fit on the RX
    /// 6800: 4 steps / 22 frames = 155 s, 8 steps / 22 frames = 342 s, 8 steps /
    /// 5 frames = 181 s → ~(13.5 + 4.54 · latentFrames) s per step.
    static func h3SamplingSeconds(width: Int, height: Int, frames: Int, steps: Int) -> Double {
        let latents = Double(latentFrames(frames))
        let mpx = Double(width * height) / 1_000_000
        let resFactor = pow(max(0.2, mpx) / 0.41, 0.25)
        return Double(steps) * (13.5 + 4.54 * latents) * resFactor
    }

    /// The size a request will actually run, after snapping to what the model
    /// declares and to what the card has shown it can finish.
    static func effectiveSize(for model: VideoGenModel, width: Int, height: Int) -> VideoGenSize {
        model.size(nearestTo: width, height)
    }

    /// Recommended capacity when the measured fit leaves little system headroom.
    /// 81 frames of the 5B outgrow a 16 GB card in the sampling workspace, so it
    /// asks for more there instead of only warning from 49 up.
    static func recommendedVRAMGB(model: VideoGenModel, frames: Int) -> Double? {
        guard model.id == VideoGenCatalog.wan22TI2V5B.id else { return nil }
        if frames >= 81 { return 24 }
        if frames >= 49 { return 16 }
        return nil
    }

    static func seconds(frames: Int, fps: Int) -> Double {
        Double(frames) / Double(max(1, fps))
    }

    /// Peak VRAM is the larger of the non-overlapping sampling and decode stages.
    static func estVRAMGB(px: Int, frames: Int, samplingResidentGB: Double,
                          decodeResidentGB: Double,
                          decodeWorkspaceAdjustmentGB: Double = 0,
                          samplingWorkspaceBaseMB: Double = 8,
                          samplingWorkspaceCoefficient: Double = 1.84e-4,
                          tiledDecode: Bool = true) -> Double {
        let lat = Double(latentFrames(frames))
        let samplingMB = samplingWorkspaceBaseMB
            + samplingWorkspaceCoefficient * Double(px) * lat
        let decodeMB = tiledDecode ? 3320 + 10 * lat : 6700 + 3.35e-2 * Double(px)
        let samplingPeak = samplingResidentGB + samplingMB / 1024
        let decodePeak = decodeResidentGB + decodeMB / 1024 + decodeWorkspaceAdjustmentGB
        return max(samplingPeak, decodePeak)
    }

    static func vramFraction(width: Int, height: Int, frames: Int,
                             vramGB: Double, model: VideoGenModel) -> Double {
        estVRAMGB(px: width * height, frames: frames,
                  samplingResidentGB: model.diffusionResidentGB,
                  decodeResidentGB: model.decodeResidentGB,
                  decodeWorkspaceAdjustmentGB: model.decodeWorkspaceAdjustmentGB,
                  samplingWorkspaceBaseMB: model.samplingWorkspaceBaseMB,
                  samplingWorkspaceCoefficient: model.samplingWorkspaceCoefficient,
                  tiledDecode: vaeTilingEnabled) / max(0.1, vramGB)
    }

    /// Latent frames: Wan's VAE compresses time 4x and the decoder walks them one
    /// at a time, so this is how many times the decode graph repeats itself.
    static func latentFrames(_ frames: Int) -> Int { max(1, (frames - 1) / 4 + 1) }

    static let nCB = 32

    /// Tiling flags for a run: `--vae-tiling` when wanted, plus the overlap that
    /// suits the canvas. MiniMax-H3 must decode well under the CLI's 0.5 default —
    /// at 0.5 the whole clip comes out as one flat brown frame — but 0.25 is not
    /// right for every shape either, so the overlap follows the tile size (see
    /// `VideoVAETiles`). `size: nil` keeps whatever the model declares.
    static func tilingArgs(for model: VideoGenModel, enabled: Bool,
                           size: VideoGenSize? = nil) -> [String] {
        var out: [String] = []
        let alreadyOn = model.extraArgs.contains("--vae-tiling")
        if enabled && !alreadyOn { out.append("--vae-tiling") }
        if (enabled || alreadyOn),
           let overlap = VideoVAETiles.overlap(for: model, size: size),
           !model.extraArgs.contains("--vae-tile-overlap") {
            out += ["--vae-tile-overlap", overlap]
        }
        return out
    }

    static var vaeTilingEnabled: Bool {
        UserDefaults.standard.object(forKey: SettingsKeys.videoVAETiling) as? Bool ?? true
    }
}

/// The engine prints "N/M - x s/it" during the sampling and again during the VAE
/// decode, and only "sampling completed" tells the two apart. Reading them as one
/// stream made the bar drop back to "step 1/36" for the whole decode.
struct VideoLogProgress: Equatable {
    enum Phase { case sampling, decoding }
    private(set) var phase: Phase = .sampling
    private(set) var done = 0
    private(set) var total = 0

    /// Feeds a chunk of engine output; true when this chunk ended the sampling.
    mutating func feed(_ chunk: String) -> Bool {
        var finishedSampling = false
        if phase == .sampling, chunk.contains("sampling completed") {
            phase = .decoding
            done = 0
            total = 0
            finishedSampling = true
        }
        for raw in chunk.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard line.contains("s/it"),
                  let r = line.range(of: #"(\d+)/(\d+)"#, options: .regularExpression) else { continue }
            let parts = line[r].split(separator: "/")
            guard parts.count == 2, let a = Int(parts[0]), let b = Int(parts[1]), b > 0 else { continue }
            done = a
            total = b
        }
        return finishedSampling
    }
}

@MainActor
final class VideoGenerator: ObservableObject {
    enum State: Equatable { case idle, generating, done, failed(String) }
    enum Stage { case loading, sampling, decoding }

    @Published var state: State = .idle {
        didSet { keepAwake = KeepAwake.update(keepAwake, active: state == .generating, reason: "Generating a video") }
    }
    private var keepAwake: KeepAwake?
    @Published var stage: Stage = .loading
    @Published var progress: Double = 0
    @Published var stepText: String = ""
    /// Which continuation segment is running, out of how many. A stitched run
    /// looks like a run that restarts from 0% otherwise.
    @Published var segmentNumber = 1
    @Published var segmentTotal = 1
    /// `progress` belongs to the segment in flight; a stitched run should still
    /// move forward across the whole clip instead of restarting at 0%.
    var overallProgress: Double {
        guard segmentTotal > 1 else { return progress }
        return (Double(segmentNumber - 1) + progress) / Double(segmentTotal)
    }
    /// Decoded frames in order, ready for the player.
    @Published var frames: [NSImage] = []
    @Published var frameURLs: [URL] = []
    @Published var lastDuration: Int = 0
    /// Last lines of the engine log when a run fails, so the error says what
    /// happened instead of only the exit code.
    @Published var lastFailureLog = ""
    @Published var lastEndImagePath = ""
    /// Soundtrack the engine wrote next to the frames, when the model makes one.
    @Published var audioURL: URL?
    /// Log file the current run writes; the failure message points at it.
    var logURL: URL { fileLog.fileURL }
    /// The engine hit its memory fit during the decode and fell back to smaller
    /// tiles instead of failing. The clip is fine, but the run is at the card's
    /// edge and the next frame count or size may not fit.
    @Published var decodeFellBack = false
    /// How many automatic retries this run has already spent, and what the last
    /// one changed. Empty until a run actually fell back, so the panel has nothing
    /// to show on a clean run.
    @Published var fallbackNote = ""
    @Published var fallbackAttempts = 0
    /// The shape the retry is running at, and whether the retry bought its room by
    /// streaming the weights. Kept apart from `fallbackNote` because that one is a
    /// log line in the log's language, while the panel has to translate its own.
    @Published var fallbackSize = ""
    @Published var fallbackOffloads = false
    /// Folder of a stitched run that stopped before the last segment. Set on a
    /// failure that left finished segments behind, and by `findResumable` when the
    /// app was not even running anymore. Nil whenever there is nothing to resume.
    @Published var resumable: URL?
    /// How much of that run is already done, for the button's label.
    @Published var resumeCompleted = 0
    @Published var resumeTotal = 0

    private(set) var lastPrompt = ""
    private(set) var lastSeed = -1
    private(set) var lastFPS = 16
    private(set) var lastWidth = 0
    private(set) var lastHeight = 0
    private(set) var lastFrameCount = 0
    private(set) var lastModelName = ""
    private(set) var lastSteps = 0
    private(set) var lastNegativePrompt = ""
    private(set) var lastInitImagePath = ""
    /// Ref2VA takes several reference images at once (sd.cpp repeats `-r`), which
    /// is how one prompt can name a person, a place and a prop separately.
    private(set) var lastRefImagePaths: [String] = []
    private(set) var lastRefAudioPath = ""
    /// Ref2VA reference clips, in `<Video 1..n>` order. Sources, not folders: the
    /// frames are cut on demand and cached, so a resumed run reuses the cache.
    private(set) var lastRefVideoPaths: [String] = []
    /// Per-reference crop decision, parallel to `lastRefImagePaths`: true keeps
    /// the whole picture (letterboxed) instead of cropping it to the shot.
    private(set) var lastRefImageFits: [Bool] = []
    private(set) var lastOutputDirectory = ""
    private(set) var lastGPUIndex = -1
    /// True when the run conditioned on references and the engine therefore
    /// ignored the keyframes: run.json must not claim otherwise.
    private(set) var lastUsedReferences = false
    /// The internal canvas this run sampled at (0 = full size). Written to
    /// run.json so "reuse parameters" hands the same rendering back instead of
    /// re-running at whatever the setting happens to be now.
    private(set) var lastCanvasScale: Double = 0
    /// The adapters this run actually passed (`name=weight`). Steps are useless
    /// without them: an 8-step LoRA run reused as 8 plain steps is a different,
    /// much softer picture.
    private(set) var lastLoras: [String] = []
    /// Last run's parameters, for the run.json written next to the frames.
    private(set) var lastRecord: VideoRunRecord?
    var onFinish: (() -> Void)?

    /// Continuation runs: one clip per segment, each seeded with the previous
    /// segment's last frame, then fused at the seams into one sequence.
    private var plannedSegments = 1
    /// Kept so a continuation segment can be started from `finish`.
    private var runModel: VideoGenModel?
    private var runModels: ModelStore?
    private var segmentIndex = 0
    private var segmentRootDir: URL?
    private var stitchedURLs: [URL] = []
    /// One `audio.wav` per finished segment, in order, plus how many frames each
    /// seam overlapped — the soundtrack is fused with the same overlaps.
    private(set) var segmentAudioURLs: [URL] = []
    private(set) var seamFrames: [Int] = []

    private var process: Process?
    /// Rungs left after a failure, and the flags the current attempt adds on top
    /// of the model's own. Both are cleared when a new run starts.
    private var fallbackSteps: [VideoFallback.Step] = []
    private var attemptExtraArgs: [String] = []
    /// Keyframes this attempt launched with. Segment 2+ continues from the
    /// previous segment's last frame rather than the user's picture, so a retry
    /// has to reuse what was actually passed, not what was asked for.
    private var attemptInitPath = ""
    private var attemptEndPath = ""
    /// Set when the run renders below the requested shape and grows the frames
    /// back after the decode. Nil keeps the old behaviour byte for byte.
    private var canvasPlan: VideoInnerCanvas.Plan?
    /// Identifies the run whose decode may still land; a clip finished decoding
    /// after a new run started must not overwrite the new run's state.
    private var runToken = UUID()
    private var startedAt: Date?
    private var firstStepAt: Date?
    private var decodeStartedAt: Date?
    private var logTail = ""
    /// Sampling owns the bar up to here; the decode that closes the run fills the
    /// rest, so the last minutes stop looking like a hang. The split comes from the
    /// measured cost of this run: a 1280x704 job is 12 min + 6 min, and forcing
    /// 85% onto it made the bar jump and then crawl.
    private var samplingShare: Double {
        if let shareOverride { return min(0.95, max(0.5, shareOverride)) }
        let total = Double(plannedSampling + plannedDecode)
        guard total > 0 else { return 0.85 }
        return min(0.95, max(0.5, Double(plannedSampling) / total))
    }
    private var stepDone = 0
    private var stepTotal = 0
    private var decodeDone = 0
    private var decodeTotal = 0
    private var plannedSampling = 0
    private var plannedDecode = 0
    private var shareOverride: Double?
    private var tracker = VideoLogProgress()
    private let fileLog = RotatingFileLog(name: "videogen")

    /// Newest video-gen log file, for the Logs tab to read (this generator lives in
    /// another window, so the file is the shared handoff).
    static var latestLogURL: URL? {
        let dir = AppSupport.directory.appendingPathComponent("logs", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files.filter { $0.lastPathComponent.hasPrefix("videogen") }
            .max { a, b in (mtime(a) ?? .distantPast) < (mtime(b) ?? .distantPast) }
    }
    private static func mtime(_ u: URL) -> Date? {
        try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    var isBusy: Bool { if case .generating = state { return true }; return false }
    var elapsed: Int { startedAt.map { Int(-$0.timeIntervalSinceNow) } ?? 0 }

    /// What is left, stage by stage: measured step time while sampling, measured
    /// tile time while decoding. The decode is a much bigger share of a video run
    /// than of an image one, so it is tracked instead of being a fixed allowance.
    var etaSeconds: Int? {
        guard isBusy else { return nil }
        switch stage {
        case .loading:
            return nil
        case .sampling:
            guard let first = firstStepAt, stepDone > 0,
                  let samplingLeft = VideoEstimate.remaining(done: stepDone, total: stepTotal,
                                                             elapsed: -first.timeIntervalSinceNow)
            else { return nil }
            // Whatever is left of the sampling, plus the decode that follows it.
            return max(0, Int((samplingLeft + Double(plannedDecode)).rounded(.up)))
        case .decoding:
            guard let started = decodeStartedAt else { return nil }
            if decodeTotal > 0, decodeDone > 0,
               let left = VideoEstimate.decodeRemaining(latentFrames: decodeTotal, done: decodeDone,
                                                        elapsed: -started.timeIntervalSinceNow) {
                return max(0, Int(left.rounded(.up)))
            }
            return max(0, Int(Double(plannedDecode) + started.timeIntervalSinceNow))
        }
    }

    /// Tile counter for the decoding stage ("12/36"); empty while sampling.
    var decodeText: String { decodeTotal > 0 ? "\(decodeDone)/\(decodeTotal)" : "" }

    /// "auto" (whichever umt5 is on disk, Q8 first), "q8" or "q4". Q8 costs
    /// ~2 GB more memory and a couple of seconds of load; Q4 is the fallback for
    /// cards short on RAM, at a visible cost in prompt adherence.
    static var textEncoderPreference: String {
        UserDefaults.standard.string(forKey: SettingsKeys.videoTextEncoder) ?? "auto"
    }

    static let q4EncoderName = "umt5-xxl-encoder-Q4_K_M.gguf"
    static let q8EncoderName = "umt5-xxl-encoder-Q8_0.gguf"

    /// Swaps the resolved umt5 path for the variant the user asked for, when that
    /// file is actually next to it. Anything else falls through untouched.
    static func textEncoder(path: URL, preference: String) -> URL {
        let want: String?
        switch preference {
        case "q4": want = q4EncoderName
        case "q8": want = q8EncoderName
        default: want = nil
        }
        guard let want, path.lastPathComponent != want else { return path }
        let candidate = path.deletingLastPathComponent().appendingPathComponent(want)
        return FileManager.default.fileExists(atPath: candidate.path) ? candidate : path
    }

    static var binary: String { ImageGenerator.binary }
    static var engineInstalled: Bool { ImageGenerator.engineInstalled }

    static func installed(_ model: VideoGenModel, in models: ModelStore) -> Bool {
        model.components.allSatisfy { models.hasComponent($0) }
    }

    func generate(model: VideoGenModel, models: ModelStore, prompt: String,
                  negativePrompt: String,
                  width: Int, height: Int, frames frameCount: Int, steps: Int,
                  seed: Int, fps: Int, gpuIndex: Int,
                  initImagePath: String = "", endImagePath: String = "",
                  refImagePaths: [String] = [], refAudioPath: String = "",
                  refVideoPaths: [String] = [], refImageFits: [Bool] = [],
                  outputDirectory: String = "", segments: Int = 1) {
        guard !isBusy else { return }
        lastPrompt = prompt; lastSeed = seed; lastFPS = fps
        // The internal canvas comes first: everything below — reference scaling,
        // graph estimates, the VAE tile plan — has to see the size the engine
        // actually works at, while the frames come back at the asked-for size.
        canvasPlan = VideoInnerCanvas.plan(target: VideoGenSize(width: width, height: height),
                                      scale: VideoInnerCanvas.scale)
        lastCanvasScale = canvasPlan?.isActive == true ? VideoInnerCanvas.scale : 0
        lastLoras = VideoLoraLibrary.selection(in: models, for: model)
            .map { "\($0.name)=\(String(format: "%.2f", $0.weight))" }
        lastWidth = canvasPlan?.render.width ?? width
        lastHeight = canvasPlan?.render.height ?? height
        lastFrameCount = frameCount
        fallbackSteps = []
        attemptExtraArgs = []
        fallbackNote = ""
        fallbackAttempts = 0
        fallbackSize = ""
        fallbackOffloads = false
        lastModelName = model.name
        lastSteps = steps
        lastNegativePrompt = negativePrompt
        lastInitImagePath = initImagePath
        lastEndImagePath = endImagePath
        lastRefImagePaths = refImagePaths.filter { !$0.isEmpty }
        lastRefAudioPath = refAudioPath
        lastRefVideoPaths = refVideoPaths.filter { !$0.isEmpty }
        lastRefImageFits = refImageFits
        lastGPUIndex = gpuIndex
        lastOutputDirectory = outputDirectory
        // Segment k+1 normally continues from segment k's last frame, which
        // needs a keyframe input. Ref2VA has none, so it continues from that
        // frame as one extra reference picture instead (see `ref2vaContinuity`).
        plannedSegments = max(1, segments)
        segmentIndex = 0
        segmentNumber = 1
        segmentTotal = plannedSegments
        stitchedURLs = []
        segmentAudioURLs = []
        seamFrames = []
        runModel = model
        runModels = models
        lastUsedReferences = model.supportsReferences
            && (!lastRefImagePaths.isEmpty || !refAudioPath.isEmpty || !lastRefVideoPaths.isEmpty)
        audioURL = nil
        // A chosen folder wins; otherwise the clip lands next to the models.
        let dir = outputDirectory.isEmpty ? models.videoOutputDirectory
                                          : URL(fileURLWithPath: outputDirectory, isDirectory: true)

        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HH.mm.ss"
        let token = String(UUID().uuidString.prefix(4)).lowercased()
        let root = dir
        // A folder the user picked may be gone, on a read-only volume or owned by
        // another account: say so now instead of after 10 minutes of sampling when
        // the engine fails to write its first PNG.
        var runDir = root.appendingPathComponent("toshllm_\(fmt.string(from: Date()))_\(token)",
                                                 isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: runDir, withIntermediateDirectories: true)
        } catch {
            state = .failed(VideoGenerator.unwritableFolder(root))
            onFinish?()
            return
        }
        runDir = runDir.resolvingSymlinksInPath()

        segmentRootDir = runDir
        resumable = nil
        resumeCompleted = 0
        resumeTotal = plannedSegments
        if plannedSegments > 1 {
            // A checkpoint from the first second, so even a crash during segment 1
            // leaves the parameters behind.
            saveCheckpoint(into: runDir, completed: 0)
        }
        let runID = UUID()
        runToken = runID
        frames = []
        state = .generating
        spawnSegment(model: model, models: models, dir: segmentDir(runDir, index: 0),
                     initPath: initImagePath, endPath: endImagePath, token: runID)
    }

    /// Picks a stitched run back up where it stopped: the finished segments stay
    /// exactly as they were sampled, only the missing ones are rendered.
    func resume(from root: URL, models: ModelStore) {
        guard !isBusy, let saved = VideoResumeState.read(from: root), saved.hasWorkLeft,
              let model = VideoGenCatalog.all.first(where: { $0.name == saved.model })
        else { return }
        lastPrompt = saved.prompt
        lastSeed = saved.seed
        lastFPS = saved.fps
        // Old checkpoints stored the *render* width when a canvas was on and no
        // scale at all; re-applying the current setting to that number shrank it
        // a second time (640x384 became 320x192). No stored scale means the
        // saved shape is the shape to render.
        canvasPlan = VideoInnerCanvas.plan(
            target: VideoGenSize(width: saved.width, height: saved.height),
            scale: saved.canvasScale ?? 0)
        lastCanvasScale = canvasPlan?.isActive == true ? (saved.canvasScale ?? 0) : 0
        lastWidth = canvasPlan?.render.width ?? saved.width
        lastHeight = canvasPlan?.render.height ?? saved.height
        lastLoras = VideoLoraLibrary.selection(in: models, for: model)
            .map { "\($0.name)=\(String(format: "%.2f", $0.weight))" }
        fallbackSteps = []
        attemptExtraArgs = []
        fallbackNote = ""
        fallbackAttempts = 0
        fallbackSize = ""
        fallbackOffloads = false
        lastFrameCount = saved.frameCount
        lastModelName = saved.model
        lastSteps = saved.steps
        lastNegativePrompt = saved.negativePrompt
        lastInitImagePath = saved.initImage
        lastEndImagePath = saved.endImage
        lastRefImagePaths = saved.refImages
        lastRefAudioPath = saved.refAudio
        lastRefVideoPaths = (saved.refVideos ?? []).filter { FileManager.default.fileExists(atPath: $0) }
        lastRefImageFits = saved.refImageFits ?? []
        lastOutputDirectory = saved.outputDirectory
        lastGPUIndex = saved.gpuIndex
        lastUsedReferences = model.supportsReferences
            && (!saved.refImages.isEmpty || !saved.refAudio.isEmpty || !lastRefVideoPaths.isEmpty)
        plannedSegments = saved.segments
        segmentIndex = saved.completed
        segmentNumber = segmentIndex + 1
        segmentTotal = plannedSegments
        segmentRootDir = root
        runModel = model
        runModels = models
        stitchedURLs = []
        segmentAudioURLs = []
        seamFrames = []
        audioURL = nil
        resumable = nil
        // Rebuild the fused sequence from the segment folders: the blends are
        // cheap (four frames per seam) and always match what is on disk.
        stitchedURLs = rebuildStitch(root: root, done: segmentIndex)
        guard !stitchedURLs.isEmpty, let lastFrame = stitchedURLs.last else {
            state = .failed(VideoGenerator.unresumable(root))
            onFinish?()
            return
        }
        if segmentIndex == 0 { fileLog.startSession() }
        fileLog.append("\n\n--- resuming at segment \(segmentIndex + 1)/\(plannedSegments) ---\n\n")
        frames = []
        lastFailureLog = ""
        lastRecord = nil
        decodeFellBack = false
        progress = 0
        stepText = ""
        let token = UUID()
        runToken = token
        state = .generating
        spawnSegment(model: model, models: models,
                     dir: segmentDir(root, index: segmentIndex),
                     initPath: lastFrame.path,
                     endPath: segmentIndex + 1 == plannedSegments ? lastEndImagePath : "",
                     token: token)
    }

    nonisolated static func unresumable(_ root: URL) -> String {
        Localizer.text("续渲失败：%@ 里找不到可用的分段画面",
                       "Cannot resume: no usable segment frames in %@",
                       root.lastPathComponent)
    }

    /// Frames of one finished segment, in order.
    nonisolated static func pngs(in dir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { isFrameName($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Exactly `frame_%03d.png`. The engine draws helper pictures next to the
    /// frames — `input_init_864x480.png` for a scaled keyframe, `ref1_*`,
    /// `end_*` — and they sort after `frame_*`, so treating every PNG as a frame
    /// put the clip's opening picture at the end of segment 1: the seam blended
    /// a still of frame 0 into the middle of the clip, the sequence came out one
    /// frame too long, and a resumed Ref2VA run picked that still as "the last
    /// frame of the previous segment".
    nonisolated static func isFrameName(_ name: String) -> Bool {
        guard name.hasPrefix("frame_"), name.hasSuffix(".png") else { return false }
        let digits = name.dropFirst("frame_".count).dropLast(".png".count)
        return !digits.isEmpty && digits.count <= 6 && digits.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Replays the seam fusions over the finished segments so the resumed run
    /// continues from the same blended sequence it would have had.
    private func rebuildStitch(root: URL, done: Int) -> [URL] {
        var stitched: [URL] = []
        for index in 0..<done {
            let dir = segmentDir(root, index: index)
            let frames = Self.pngs(in: dir)
            guard !frames.isEmpty else { return [] }
            if stitched.isEmpty {
                stitched = frames
            } else {
                let fade = VideoGenerator.seamFadeFrames(frames.count)
                seamFrames.append(VideoGenerator.seamOverlap(previous: stitched.count,
                                                             next: frames.count, fade: fade))
                stitched = VideoGenerator.fuse(previous: stitched, next: frames, fade: fade, into: root)
            }
            let wav = dir.appendingPathComponent("audio.wav")
            if FileManager.default.fileExists(atPath: wav.path) { segmentAudioURLs.append(wav) }
        }
        return stitched
    }

    /// Records how far a stitched run got, so it can be resumed later.
    private func saveCheckpoint(into root: URL, completed: Int) {
        // The target shape, not the render shape: the canvas scale travels next to
        // it so a resumed run renders the same pixels it started with.
        let target = canvasPlan?.target ?? VideoGenSize(width: lastWidth, height: lastHeight)
        VideoResumeState(model: lastModelName, prompt: lastPrompt,
                         negativePrompt: lastNegativePrompt,
                         width: target.width, height: target.height, frameCount: lastFrameCount,
                         steps: lastSteps, seed: lastSeed, fps: lastFPS, gpuIndex: lastGPUIndex,
                         initImage: lastInitImagePath, endImage: lastEndImagePath,
                         refImages: lastRefImagePaths, refAudio: lastRefAudioPath,
                         refVideos: lastRefVideoPaths.isEmpty ? nil : lastRefVideoPaths,
                         refImageFits: lastRefImageFits.contains(true) ? lastRefImageFits : nil,
                         outputDirectory: lastOutputDirectory,
                         canvasScale: lastCanvasScale > 0 ? lastCanvasScale : nil,
                         segments: plannedSegments, completed: completed, updated: Date())
            .write(into: root)
    }

    /// Starts one segment: builds its argument list and launches the engine.
    /// Later segments get `initPath` = the previous segment's last frame, which is
    /// how a 22-frame model produces a 10 s clip.
    /// The frame the previous segment ended on, handed to the next Ref2VA
    /// segment as one more `<Picture N>` reference. This card has no keyframe
    /// input, so there is no way to pin the frame itself; naming it in the
    /// prompt is what keeps the second segment on the first one's track.
    private func ref2vaContinuity(dir: URL, model: VideoGenModel)
        -> (path: String, note: String)? {
        guard model.supportsReferences, segmentIndex > 0 else { return nil }
        let previous = dir.deletingLastPathComponent()
            .appendingPathComponent(String(format: "seg_%02d", segmentIndex), isDirectory: true)
        guard let last = Self.pngs(in: previous).last else { return nil }
        // Numbered after every user reference so the `<Picture 1..n>` the user
        // wrote keeps pointing at the same pictures.
        return (last.path, Ref2VAContinuity.note(picture: Ref2VAContinuity.picture(userReferences: lastRefImagePaths.count)))
    }

    private func spawnSegment(model: VideoGenModel, models: ModelStore, dir: URL,
                              initPath: String, endPath: String, token: UUID) {
        attemptInitPath = initPath
        attemptEndPath = endPath
        // Only the adapters trained for this model: an H3 turbo LoRA on Wan is
        // a delta on tensors that do not exist there.
        let loraTags = VideoLoraLibrary.promptTags(in: models, for: model)
        // Ref2VA takes no keyframe, so continuity between segments arrives as
        // one more reference picture plus a sentence naming it in the prompt.
        let continuity = ref2vaContinuity(dir: dir, model: model)
        var promptText = lastPrompt
        if !loraTags.isEmpty { promptText += (promptText.isEmpty ? "" : " ") + loraTags }
        if let continuity { promptText = (promptText.isEmpty ? continuity.note : continuity.note + "\n" + promptText) }
        var args: [String] = ["-M", "vid_gen"]
        for comp in model.components {
            var path = models.componentPath(comp)
            if comp.kind == .t5 {
                path = VideoGenerator.textEncoder(path: path, preference: VideoGenerator.textEncoderPreference)
            }
            args += [comp.flag, path.path]
        }
        if !loraTags.isEmpty {
            args += ["--lora-model-dir", VideoLoraLibrary.folder(in: models).path]
        }
        args += [
            "-p", promptText,
            "--cfg-scale", String(format: "%.1f", model.cfgScale),
            "--flow-shift", String(format: "%.1f", model.flowShift),
            "--sampling-method", "euler",
            "--steps", String(lastSteps),
            "-W", String(lastWidth), "-H", String(lastHeight),
            "--video-frames", String(lastFrameCount),
            "--fps", String(lastFPS),
            "--seed", String(lastSeed),
            // measured 6% faster sampling on RDNA2 with byte-identical output
            "--diffusion-fa",
            // a PNG sequence, not a container: the app animates the frames
            "-o", dir.appendingPathComponent("frame_%03d.png").path,
        ]
        // umt5 is 6.66 GB and does nothing after the first 20 s; in RAM it costs 12 s
        // of encode once and frees the VRAM that caps resolution. H3 brings its own
        // encoder flag and relies on --offload-to-cpu, so it opts out.
        if model.textEncoderOnCPU {
            args += ["--params-backend", "te=cpu"]
        }
        let negative = lastNegativePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !negative.isEmpty { args += ["-n", negative] }
        // Ref2VA conditions on reference material; the engine refuses to mix that
        // with keyframes, so a reference silently takes precedence over them.
        // Each image is its own `-r`, in the order the user listed them: the
        // prompt's <Picture 1..N> refers to that order.
        let usesReferences = model.supportsReferences
            && (!lastRefImagePaths.isEmpty || !lastRefAudioPath.isEmpty
                || !lastRefVideoPaths.isEmpty || continuity != nil)
        // Everything the engine reads is conditioned on this run's size first: an
        // unscaled photo or reference costs VRAM for detail the model cannot use.
        if usesReferences {
            for (index, path) in lastRefImagePaths.enumerated() {
                let whole = index < lastRefImageFits.count && lastRefImageFits[index]
                let scaled = VideoInputImage.prepared(path, width: lastWidth, height: lastHeight,
                                                      into: dir, tag: "ref\(index + 1)",
                                                      fitWhole: whole)
                if let note = VideoInputImage.note(path, prepared: scaled) { fileLog.append("\(note)\n") }
                args += ["-r", scaled]
            }
            // The previous segment's last frame is already at the generation
            // size, so it goes in untouched instead of being cropped like a photo.
            if let continuity { args += ["-r", continuity.path] }
            // Reference clips come after the pictures, so their numbering in the
            // prompt is <Video 1..n> no matter how many images were picked.
            var refFolders: [URL] = []
            for (index, path) in lastRefVideoPaths.enumerated() {
                if let folder = try? ReferenceVideo.prepare(path) {
                    args += ["--ref-video", folder.path]
                    refFolders.append(folder)
                } else {
                    fileLog.append("参考视频抽帧失败，跳过：\(path)\n")
                }
                _ = index
            }
            // Each clip's own soundtrack, paired back by index: `--ref-video` only
            // carries the picture. All or nothing — a partial list would shift the
            // pairing onto the wrong clip.
            if !refFolders.isEmpty {
                let pairing = ReferenceAudio.videoAudioArgs(folders: refFolders)
                args += pairing
                fileLog.append(pairing.isEmpty
                               ? "参考视频没有音轨（或有缺失），这次不带 --ref-video-audio\n"
                               : "参考视频音轨已配对：\(refFolders.count) 段\n")
            }
            if !lastRefAudioPath.isEmpty { args += ["--ref-audio", lastRefAudioPath] }
        }
        if !initPath.isEmpty && model.supportsI2V && !usesReferences {
            let scaled = VideoInputImage.prepared(initPath, width: lastWidth, height: lastHeight,
                                                  into: dir, tag: "init")
            if let note = VideoInputImage.note(initPath, prepared: scaled) { fileLog.append("\(note)\n") }
            args += ["-i", scaled]
        }
        // H3 takes a closing frame too: with both, the clip interpolates between them.
        if !endPath.isEmpty && model.supportsEndFrame && !usesReferences {
            let scaled = VideoInputImage.prepared(endPath, width: lastWidth, height: lastHeight,
                                                  into: dir, tag: "end")
            if let note = VideoInputImage.note(endPath, prepared: scaled) { fileLog.append("\(note)\n") }
            args += ["--end-img", scaled]
        }
        let canvas = VideoGenSize(width: lastWidth, height: lastHeight)
        args += VideoGenLimits.tilingArgs(for: model, enabled: VideoGenLimits.vaeTilingEnabled,
                                          size: canvas)
        if VideoGenLimits.vaeTilingEnabled { fileLog.append(VideoVAETiles.note(for: canvas) + "\n") }
        // Past the frame count one clip fits in 16 GB, streaming the weights is
        // what makes the run possible at all (measured 12% slower, not fatal).
        if VideoGenLimits.needsWeightStreaming(model: model, frames: lastFrameCount),
           !attemptExtraArgs.contains("--offload-to-cpu") {
            args += ["--offload-to-cpu"]
        }
        args += model.extraArgs
        // A fallback rung's own flags, minus anything the model already carries.
        args += attemptExtraArgs.filter { !model.extraArgs.contains($0) }

        var env = ProcessInfo.processInfo.environment
        // The wide matmul tile is tuned for LLM prefill shapes; on diffusion it costs
        // 1.7% on SDXL and 3% on Wan, with byte-identical output. Measured 08-14.
        env["TOSH_MM_WIDE_DISABLE"] = "1"
        // Split each graph into enough command buffers to clear the GPU watchdog.
        env["GGML_METAL_NCB"] = String(VideoGenLimits.nCB)
        env["TOSH_VAE_TILE_YIELD_MS"] = "100"
        env["TOSH_FA_AMD"] = "1"
        let devices = MTLCopyAllDevices()
        let gpu = lastGPUIndex
        if gpu >= 0 && devices.count > 1 {
            env["GGML_METAL_DEVICE_INDEX"] = String(gpu)
        }
        let external = gpu >= 0 && gpu < devices.count && devices[gpu].location == .external
        if UserDefaults.standard.bool(forKey: SettingsKeys.forcePrivateBuffers) || external {
            env["GGML_METAL_SHARED_BUFFERS_DISABLE"] = "1"
        }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: Self.binary)
        p.arguments = args
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { [weak self] h in
            let data = h.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self?.consume(text) }
        }
        p.terminationHandler = { [weak self] proc in
            Task { @MainActor in self?.finish(status: proc.terminationStatus, runDir: dir, token: token) }
        }

        if segmentIndex == 0 {
            fileLog.startSession()
        } else {
            fileLog.append("\n\n--- segment \(segmentIndex + 1)/\(plannedSegments) ---\n\n")
        }
        fileLog.append("$ sd-cli " + args.joined(separator: " ") + "\n\n")

        frameURLs = []
        lastFailureLog = ""
        lastRecord = nil
        decodeFellBack = false
        progress = 0
        stepText = ""
        stepDone = 0
        stepTotal = lastSteps
        decodeDone = 0
        decodeTotal = 0
        tracker = VideoLogProgress()
        // The bar runs over the whole job: the preview only shows the remaining
        // segments, so the estimate is scaled by how many are left.
        let remaining = Double(plannedSegments - segmentIndex)
        plannedSampling = Int((VideoGenLimits.estimatedSamplingSeconds(model: model, width: lastWidth,
                                                                      height: lastHeight,
                                                                      frames: lastFrameCount,
                                                                      steps: lastSteps) * remaining).rounded())
        plannedDecode = Int((VideoGenLimits.decodeSeconds(for: model, width: lastWidth, height: lastHeight,
                                                          frames: lastFrameCount) * remaining).rounded())
        shareOverride = model.samplingShareOverride
        stage = .loading
        state = .generating
        if startedAt == nil { startedAt = Date() }
        firstStepAt = nil
        decodeStartedAt = nil
        do {
            try p.run()
            process = p
        } catch {
            state = .failed(error.localizedDescription)
            onFinish?()
        }
    }

    /// Where one segment writes its frames. A single-segment run keeps writing
    /// straight into the run folder, exactly as before continuation existed.
    private func segmentDir(_ root: URL, index: Int) -> URL {
        guard plannedSegments > 1 else { return root }
        let dir = root.appendingPathComponent(String(format: "seg_%02d", index + 1), isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// Frames blended at a seam: long enough to hide the cut, short enough not to
    /// eat into the clip (4 of 22 at 16 fps is a quarter second).
    nonisolated static func seamFadeFrames(_ count: Int) -> Int { max(1, min(4, count / 5)) }

    /// Frames actually cross-dissolved at a seam: `fade` clamped so neither clip
    /// is eaten. The audio seam uses the same number, so picture and sound stay
    /// on the same clock.
    nonisolated static func seamOverlap(previous: Int, next: Int, fade: Int) -> Int {
        max(1, min(fade, min(previous, next) / 2))
    }

    /// Glues `next` onto `previous`, cross-dissolving the last `fade` frames of one
    /// into the first `fade` of the other, so a continuation does not jump at the
    /// point where it was re-seeded.
    nonisolated static func fuse(previous: [URL], next: [URL], fade: Int, into root: URL) -> [URL] {
        let k = seamOverlap(previous: previous.count, next: next.count, fade: fade)
        // A fresh folder per seam: later seams must not overwrite earlier blends.
        let dir = root.appendingPathComponent("seam_" + UUID().uuidString.prefix(6).lowercased())
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var blended: [URL] = []
        for i in 0..<k {
            let a = previous[previous.count - k + i]
            let b = next[i]
            let out = dir.appendingPathComponent(String(format: "seam_%03d.png", i))
            if blend(a, b, alpha: Double(i + 1) / Double(k + 1), to: out) { blended.append(out) }
        }
        guard blended.count == k else { return previous + next }
        return Array(previous.dropLast(k)) + blended + Array(next.dropFirst(k))
    }

    /// Draws `second` over `first` at `alpha`, writing a PNG.
    nonisolated static func blend(_ first: URL, _ second: URL, alpha: Double, to out: URL) -> Bool {
        guard let srcA = CGImageSourceCreateWithURL(first as CFURL, nil),
              let srcB = CGImageSourceCreateWithURL(second as CFURL, nil),
              let a = CGImageSourceCreateImageAtIndex(srcA, 0, nil),
              let b = CGImageSourceCreateImageAtIndex(srcB, 0, nil),
              let ctx = CGContext(data: nil, width: a.width, height: a.height, bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        let rect = CGRect(x: 0, y: 0, width: a.width, height: a.height)
        ctx.draw(a, in: rect)
        ctx.setAlpha(alpha)
        ctx.draw(b, in: rect)
        ctx.setAlpha(1)
        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    /// Renames a stitched sequence into the run folder as frame_%03d.png, which is
    /// what the history reader and the exporter expect of a single clip.
    nonisolated static func writeSequence(_ urls: [URL], into root: URL) -> [URL] {
        var out: [URL] = []
        for (i, url) in urls.enumerated() {
            let dst = root.appendingPathComponent(String(format: "frame_%03d.png", i))
            try? FileManager.default.removeItem(at: dst)
            if (try? FileManager.default.copyItem(at: url, to: dst)) != nil { out.append(dst) }
        }
        return out
    }

    func cancel() { process?.terminate() }

    /// Pixel size of a frame, for history entries whose run.json is missing.
    nonisolated static func pixelSize(_ url: URL) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0
        else { return nil }
        return (w, h)
    }

    /// Playback copy: full frames are only needed for the mp4, which reads the PNGs.
    nonisolated static func displayFrame(_ url: URL) -> NSImage? {
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 960,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
        else { return NSImage(contentsOf: url) }
        return NSImage(cgImage: cg, size: .zero)
    }

    private func consume(_ text: String) {
        logTail = String((logTail + text).suffix(4000))
        fileLog.append(text)
        if text.contains("ran out of memory") || text.contains("Reducing VAE decode tiles") {
            decodeFellBack = true
        }
        let finishedSampling = tracker.feed(text)
        if finishedSampling, stage != .decoding {
            stage = .decoding
            decodeStartedAt = Date()
            progress = max(progress, samplingShare)
        }
        guard tracker.total > 0 else { return }
        if tracker.phase == .decoding {
            stage = .decoding
            decodeDone = tracker.done
            decodeTotal = tracker.total
            progress = samplingShare + (1 - samplingShare) * Double(tracker.done) / Double(tracker.total)
        } else {
            if firstStepAt == nil { firstStepAt = Date() }
            stage = .sampling
            stepDone = tracker.done
            stepTotal = tracker.total
            stepText = "\(tracker.done)/\(tracker.total)"
            progress = samplingShare * Double(tracker.done) / Double(tracker.total)
        }
    }

    private func finish(status: Int32, runDir: URL, token: UUID) {
        process = nil
        var urls = ((try? FileManager.default.contentsOfDirectory(at: runDir,
                                                                  includingPropertiesForKeys: nil)) ?? [])
            .filter { VideoGenerator.isFrameName($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard status == 0, !urls.isEmpty else {
            // A cancellation is final; everything else is classified first, so a
            // run that only ran out of room gets one more try smaller instead of
            // handing the user a size to re-enter by hand.
            guard let cause = VideoFallback.cause(log: logTail, status: status) else {
                fail(VideoGenerator.cancelledMessage)
                return
            }
            fileLog.append("\n\(cause.note)\n")
            if cause.isWorthRetrying, retrySmaller(cause: cause, runDir: runDir, token: token) {
                return
            }
            if cause == .outOfMemory {
                fail(VideoGenerator.oomMessage(model: runModel, width: lastWidth, height: lastHeight))
                return
            }
            // Exit 0 with no PNGs means the engine wrote nothing at all, which
            // used to surface as "exit 0".
            if status == 0 { fail(VideoGenerator.noFramesMessage); return }
            fail(cause == .watchdogTimeout ? "TIMEOUT" : "exit \(status)")
            return
        }
        // Internal canvas: the engine worked at the smaller shape, so the frames
        // grow back here — before the seam blend, the mp4 and the history record,
        // which all assume one size per clip.
        if let plan = canvasPlan, plan.isActive {
            let grown = VideoInnerCanvas.grow(urls, to: plan.target)
            fileLog.append("\(plan.note) — \(grown)/\(urls.count) frames grown\n")
            urls = VideoGenerator.pngs(in: runDir)
        }
        // Several segments: fuse this one onto what is already stitched, then
        // launch the next from its last frame. The last segment lays the whole
        // sequence out as frame_%03d.png so history and the exporter see one clip.
        if plannedSegments > 1 {
            let root = segmentRootDir ?? runDir
            var overlap = 0
            if stitchedURLs.isEmpty {
                stitchedURLs = urls
            } else {
                overlap = VideoGenerator.seamOverlap(previous: stitchedURLs.count, next: urls.count,
                                                     fade: VideoGenerator.seamFadeFrames(urls.count))
                stitchedURLs = VideoGenerator.fuse(previous: stitchedURLs, next: urls,
                                                   fade: VideoGenerator.seamFadeFrames(urls.count),
                                                   into: root)
                seamFrames.append(overlap)
            }
            // Every segment brings its own `audio.wav`; collecting them lets the
            // whole clip come back with sound instead of going silent.
            let segmentWav = runDir.appendingPathComponent("audio.wav")
            if FileManager.default.fileExists(atPath: segmentWav.path) {
                segmentAudioURLs.append(segmentWav)
            }
            if segmentIndex + 1 < plannedSegments, let root = segmentRootDir,
               let model = runModel, let models = runModels, let lastFrame = urls.last {
                // This segment is done and on disk: record it before starting the
                // next one, so a crash here costs one segment instead of all of them.
                saveCheckpoint(into: root, completed: segmentIndex + 1)
                segmentIndex += 1
                segmentNumber = segmentIndex + 1
                spawnSegment(model: model, models: models, dir: segmentDir(root, index: segmentIndex),
                             initPath: lastFrame.path,
                             endPath: segmentIndex + 1 == plannedSegments ? lastEndImagePath : "",
                             token: token)
                return
            }
            let out = VideoGenerator.writeSequence(stitchedURLs, into: root)
            if !out.isEmpty { stitchedURLs = out }
            // Fuse the soundtrack over the same seams. A seam that could not be
            // blended by hand (fuse fell back to a plain join) leaves overlap 0,
            // which is exactly a hard cut in the audio too.
            if segmentAudioURLs.count == plannedSegments,
               let joined = VideoAudio.stitch(segments: segmentAudioURLs, seams: seamFrames,
                                              fps: Double(lastFPS),
                                              to: root.appendingPathComponent("audio.wav")) {
                audioURL = joined
                fileLog.append("audio: joined \(segmentAudioURLs.count) segments\n")
            } else {
                audioURL = nil
                fileLog.append("audio: could not join the segment soundtracks, clip stays silent\n")
            }
        }
        let finalURLs = stitchedURLs.isEmpty ? urls : stitchedURLs
        frameURLs = finalURLs
        if plannedSegments == 1 {
            // Single run: the engine's own wav, untouched. A stitched run already
            // wrote its joined track into the root folder above — `runDir` here is
            // only the last segment, so reading it would keep one segment's sound.
            let wav = runDir.appendingPathComponent("audio.wav")
            audioURL = FileManager.default.fileExists(atPath: wav.path) ? wav : nil
        }
        progress = 1
        lastDuration = elapsed
        // Every run leaves its parameters next to the frames; without them the clip
        // can be watched again but never reproduced.
        // References win over keyframes in the engine, so that is what the record
        // says: rerunning from run.json must reproduce the run that actually ran.
        // The record keeps the shape the user asked for, not the canvas the engine
        // was pushed down to: rerunning from history must reproduce the settings
        // in the panel, and the panel will apply the same canvas decision again.
        let recorded = canvasPlan?.target ?? VideoGenSize(width: lastWidth, height: lastHeight)
        lastRecord = VideoRunRecord(model: lastModelName, prompt: lastPrompt,
                                    negativePrompt: lastNegativePrompt,
                                    width: recorded.width, height: recorded.height,
                                    frameCount: lastFrameCount, steps: lastSteps,
                                    seed: lastSeed, fps: lastFPS,
                                    initImage: lastUsedReferences ? "" : lastInitImagePath,
                                    endImage: (!lastUsedReferences && !lastEndImagePath.isEmpty)
                                        ? lastEndImagePath : nil,
                                    refImage: lastRefImagePaths.first,
                                    refImages: lastRefImagePaths.count > 1 ? lastRefImagePaths : nil,
                                    refAudio: lastRefAudioPath.isEmpty ? nil : lastRefAudioPath,
                                    refVideos: lastRefVideoPaths.isEmpty ? nil : lastRefVideoPaths,
                                    refImageFits: lastRefImageFits.contains(true) ? lastRefImageFits : nil,
                                    outputDirectory: lastOutputDirectory.isEmpty ? nil : lastOutputDirectory,
                                    samplingSeconds: Self.seconds(inLog: logTail, marker: "sampling completed"),
                                    decodeSeconds: Self.seconds(inLog: logTail, marker: "decode_first_stage completed"),
                                    totalSeconds: Double(elapsed),
                                    logPath: fileLog.fileURL.path,
                                    segments: plannedSegments > 1 ? plannedSegments : nil,
                                    canvasScale: lastCanvasScale > 0 ? lastCanvasScale : nil,
                                    loras: lastLoras.isEmpty ? nil : lastLoras)
        lastRecord?.write(to: segmentRootDir ?? runDir)
        // The whole sequence is on disk: the checkpoint has nothing left to offer.
        try? FileManager.default.removeItem(at: VideoResumeState.file(in: segmentRootDir ?? runDir))
        resumable = nil
        resumeCompleted = 0
        let finishedToken = token
        Task.detached(priority: .userInitiated) {
            let decoded = finalURLs.compactMap { Self.displayFrame($0) }
            await MainActor.run {
                // Decoding 56 frames takes a few seconds; if another run started in
                // the meantime its frames and state must stay.
                guard self.runToken == finishedToken else { return }
                self.frames = decoded
                self.state = .done
                self.onFinish?()
            }
        }
    }

    nonisolated static let cancelledMessage = "已取消"
    nonisolated static let noFramesMessage = "引擎没有写出任何画面"
    /// OOM is almost always a shape that is too big, not a frame count that is too
    /// long — measured on the 16 GB A 卡. Say which size to come back to instead of
    /// only "out of memory".
    nonisolated static func oomMessage(model: VideoGenModel?, width: Int, height: Int) -> String {
        let card = ImageControls.vram(of: 0)
        let fitted = model.map { VideoGenLimits.recommendedSize(for: $0, vramGB: card) }
        let advice = fitted.map {
            Localizer.text("先降分辨率（不是降帧数）——这张卡上 %@ 能跑完。",
                           "Lower the resolution (not the frame count) — %@ finishes on this card.",
                           $0.label)
        } ?? Localizer.text("先降分辨率再试。", "Lower the resolution and try again.")
        return Localizer.text("显存不够：%@×%@ 建不出采样图。",
                              "Out of VRAM: no sampling graph fits %@×%@. ",
                              "\(width)", "\(height)") + advice
    }
    nonisolated static func unwritableFolder(_ url: URL) -> String {
        Localizer.text("无法写入文件夹：%@", "Cannot write to %@", url.path)
    }
    /// The path inside an `unwritableFolder` reason, whichever language the
    /// message was built in. Used to re-say it in the UI's language.
    nonisolated static func unwritablePath(in reason: String) -> String? {
        for prefix in ["无法写入文件夹：", "Cannot write to "] where reason.hasPrefix(prefix) {
            return String(reason.dropFirst(prefix.count))
        }
        return nil
    }

    /// One rung of the fallback ladder, or false when there is nothing left to
    /// try. Each rung is a full sampling pass, so the ladder is built once from the
    /// shape the user asked for and then spent from the top; the last rung keeps
    /// the shape and only streams the weights.
    private func retrySmaller(cause: VideoFailureCause, runDir: URL, token: UUID) -> Bool {
        guard let model = runModel, let models = runModels else { return false }
        if fallbackSteps.isEmpty {
            let failed = VideoGenSize(width: lastWidth, height: lastHeight)
            let alreadyStreaming = attemptExtraArgs.contains("--offload-to-cpu")
                || VideoGenLimits.needsWeightStreaming(model: model, frames: lastFrameCount)
            fallbackSteps = VideoFallback.ladder(for: model, from: failed,
                                                 vramGB: ImageControls.vram(of: lastGPUIndex),
                                                 offloadToCPU: alreadyStreaming)
        }
        guard let step = fallbackSteps.first else { return false }
        fallbackSteps.removeFirst()
        if let size = step.size {
            lastWidth = size.width
            lastHeight = size.height
        }
        attemptExtraArgs = step.extraArgs
        fallbackAttempts += 1
        // The log line names the shape and the flag, so a retried run reads as
        // five minutes of the same prompt at a smaller size, not as a restart.
        fileLog.append("\n\(step.label)（第 \(fallbackAttempts) 次）\n")
        fallbackNote = step.label
        fallbackSize = step.size?.label ?? ""
        fallbackOffloads = step.extraArgs.contains("--offload-to-cpu")
        // A rung that came back empty must not leave the half-written frames of
        // the failed attempt behind: the panel counts PNGs in this folder.
        for leftover in VideoGenerator.pngs(in: runDir) {
            try? FileManager.default.removeItem(at: leftover)
        }
        spawnSegment(model: model, models: models, dir: runDir,
                     initPath: attemptInitPath, endPath: attemptEndPath, token: token)
        return true
    }

    private func fail(_ why: String) {
        lastFailureLog = Self.logExcerpt(logTail)
        state = .failed(why)
        // A stitched run that dies at segment 7 of 12 has six finished segments
        // sitting on disk; they are worth keeping, and resuming is a click.
        if plannedSegments > 1, segmentIndex > 0, let root = segmentRootDir {
            resumable = root
            resumeCompleted = segmentIndex
            resumeTotal = plannedSegments
        }
        onFinish?()
    }

    /// "sampling completed, taking 740.70s" read back out of the log tail.
    nonisolated static func seconds(inLog text: String, marker: String) -> Double? {
        guard let m = text.range(of: marker) else { return nil }
        let tail = text[m.upperBound...]
        guard let r = tail.range(of: #"taking ([\d.]+)s"#, options: .regularExpression) else { return nil }
        return Double(tail[r].dropFirst("taking ".count).dropLast())
    }

    /// The end of the engine log without the progress bars, which is the only
    /// part that says why the run stopped.
    nonisolated static func logExcerpt(_ tail: String, lines: Int = 20, limit: Int = 2400) -> String {
        let picked = tail.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("|") }
            .suffix(lines)
            .joined(separator: "\n")
        return String(picked.suffix(limit))
    }
}

// MARK: - Video studio session and batch queue

struct VideoGenerationRequest: Identifiable {
    let id: UUID
    var modelName: String
    var prompt: String
    var negativePrompt: String
    var width: Int
    var height: Int
    var frameCount: Int
    var steps: Int
    var seed: Int
    var fps: Int
    var gpuIndex: Int
    var initImagePath: String
    var endImagePath: String
    var refAudioPath: String
    /// Ref2VA with several references: order is part of the prompt (`<Picture 1..N>`).
    var refImagePaths: [String]
    /// Ref2VA reference clips, numbered `<Video 1..n>` after the pictures.
    var refVideoPaths: [String]
    /// Parallel to `refImagePaths`: true keeps the whole picture instead of
    /// cropping it to the shot's aspect.
    var refImageFits: [Bool]
    /// The first reference, for the older single-reference callers and run.json.
    var refImagePath: String { refImagePaths.first ?? "" }
    /// Empty means "the default folder next to the models".
    var outputDirectory: String
    /// 1 = one engine run; more = continuation clips stitched into one sequence.
    var segments: Int

    init(id: UUID = UUID(), modelName: String, prompt: String, negativePrompt: String,
         width: Int, height: Int, frameCount: Int, steps: Int, seed: Int,
         fps: Int, gpuIndex: Int, initImagePath: String, endImagePath: String = "",
         refImagePath: String = "", refAudioPath: String = "", outputDirectory: String = "",
         refImagePaths: [String] = [], refVideoPaths: [String] = [], refImageFits: [Bool] = [],
         segments: Int = 1) {
        self.id = id
        self.modelName = modelName
        self.prompt = prompt
        self.negativePrompt = negativePrompt
        // Normalized once, here, so no caller can hand the engine a shape the
        // model does not declare or a frame count its VAE would drop.
        let model = VideoGenCatalog.all.first { $0.name == modelName }
        let size = model.map { VideoGenLimits.effectiveSize(for: $0, width: width, height: height) }
            ?? VideoGenSize(width: width, height: height)
        self.width = size.width
        self.height = size.height
        self.frameCount = VideoGenLimits.nearestFrameCount(frameCount, presets: model?.framePresets)
        self.steps = steps
        self.seed = seed
        self.fps = fps
        self.gpuIndex = gpuIndex
        self.initImagePath = initImagePath
        self.endImagePath = endImagePath
        self.refImagePaths = refImagePaths.isEmpty
            ? (refImagePath.isEmpty ? [] : [refImagePath]) : refImagePaths
        self.refAudioPath = refAudioPath
        self.refVideoPaths = refVideoPaths
        self.refImageFits = refImageFits
        self.outputDirectory = outputDirectory
        self.segments = max(1, min(12, segments))
    }

    var model: VideoGenModel {
        VideoGenCatalog.all.first { $0.name == modelName } ?? VideoGenCatalog.all[0]
    }
}

/// What a finished run used, written next to the frames as run.json so the clip
/// can be reproduced later instead of only watched.
/// LoRAs dropped into `models/imagen/lora`. sd.cpp takes them as
/// `<lora:name:weight>` tags at the end of the prompt plus `--lora-model-dir`,
/// so the app only has to scan the folder and remember which ones are on.
enum VideoLoraLibrary {
    @MainActor
    static func folder(in models: ModelStore) -> URL {
        models.imagenDirectory.appendingPathComponent("lora", isDirectory: true)
    }

    @MainActor
    static func all(in models: ModelStore) -> [String] {
        let url = folder(in: models)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        return names
            .filter { name in [".safetensors", ".gguf", ".pt"].contains { name.hasSuffix($0) } }
            .map { name in
                for ext in [".safetensors", ".gguf", ".pt"] where name.hasSuffix(ext) {
                    return String(name.dropLast(ext.count))
                }
                return name
            }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// "name=0.80;other=1.00", the persisted selection.
    static func parse(_ raw: String) -> [(name: String, weight: Double)] {
        raw.split(separator: ";").compactMap { entry in
            let parts = entry.split(separator: "=", maxSplits: 1)
            guard let name = parts.first, !name.isEmpty else { return nil }
            let weight = parts.count > 1 ? (Double(parts[1]) ?? 1.0) : 1.0
            return (String(name), weight)
        }
    }

    static func serialize(_ items: [(name: String, weight: Double)]) -> String {
        items.map { "\($0.name)=\(String(format: "%.2f", $0.weight))" }.joined(separator: ";")
    }

    /// Which base model a LoRA was trained for. An adapter is a delta on one
    /// network's tensors: H3's turbo LoRA on Wan either fails to load or is
    /// silently ignored, and neither is a result anyone asked for.
    ///
    /// Names carry the family (`h3_fl2v_turbo_8step`, `wan2.2_...`), so the file
    /// name is enough. A name with no recognisable prefix is treated as generic
    /// and left alone — a style LoRA may well apply to more than one model.
    enum Family: String { case h3, wan }

    static func family(of model: VideoGenModel) -> Family? {
        let name = model.name.lowercased()
        if name.contains("minimax") || name.contains("h3") { return .h3 }
        if name.contains("wan") { return .wan }
        return nil
    }

    static func family(ofLora name: String) -> Family? {
        let lower = name.lowercased()
        if lower.hasPrefix("h3_") || lower.hasPrefix("minimax_h3") || lower.contains("h3_fl2v") { return .h3 }
        if lower.hasPrefix("wan") { return .wan }
        return nil
    }

    /// True when the adapter can be handed to this model, or when nothing is
    /// known about either side.
    static func fits(_ lora: String, model: VideoGenModel) -> Bool {
        guard let loraFamily = family(ofLora: lora),
              let modelFamily = family(of: model) else { return true }
        return loraFamily == modelFamily
    }

    /// Adapters that are on but belong to another model: kept in the setting so
    /// switching back restores them, ignored for this run, and said out loud in
    /// the panel instead of being passed to an engine that cannot use them.
    @MainActor
    static func ignored(in models: ModelStore, for model: VideoGenModel) -> [String] {
        let raw = UserDefaults.standard.string(forKey: SettingsKeys.videoLoRAs) ?? ""
        let present = Set(all(in: models))
        return parse(raw).map(\.name).filter { present.contains($0) && !fits($0, model: model) }
    }

    /// Only LoRAs whose file is still in the folder and that belong to this
    /// model: a deleted or foreign one must not keep its tag in the prompt.
    @MainActor
    static func selection(in models: ModelStore,
                          for model: VideoGenModel? = nil) -> [(name: String, weight: Double)] {
        let raw = UserDefaults.standard.string(forKey: SettingsKeys.videoLoRAs) ?? ""
        let present = Set(all(in: models))
        return parse(raw).filter { entry in
            present.contains(entry.name) && (model.map { fits(entry.name, model: $0) } ?? true)
        }
    }

    @MainActor
    static func promptTags(in models: ModelStore, for model: VideoGenModel? = nil) -> String {
        selection(in: models, for: model)
            .map { "<lora:\($0.name):\(String(format: "%.2f", $0.weight))>" }
            .joined(separator: " ")
    }
}

/// H3 answers best to a fixed prompt skeleton: subjects defined once, then a
/// shot-by-shot description that reuses the `<Subject N>` / `<Picture N>` names.
/// Typing that by hand from scratch is the step people skip.
enum VideoPromptTemplate {
    /// The skeleton of the current mode, with the real clip length in it.
    static func h3(references: Int, soundtrack: Bool = false, duration: Double = 2.5,
                   hasInit: Bool = true, hasEnd: Bool = false) -> String {
        let variant = H3Prompt.variant(hasInit: hasInit, hasEnd: hasEnd, hasRefs: references > 0)
        return H3Prompt.skeleton(variant, duration: duration, references: max(1, references),
                                 hasAudio: soundtrack)
    }

    /// Wan and the other paragraph models take no sections at all: the text
    /// encoder reads one description, so H3's `integrated_multimodal_description`
    /// / `overall_soundscape` headings are noise that dilutes the picture.
    ///
    /// This is the skeleton to fill in, mirroring what `genericSystemPrompt`
    /// teaches the local writer, so typing it by hand and expanding it end up
    /// with prompts of the same shape.
    static func wan(duration: Double = 2.5, hasInit: Bool = false) -> String {
        let length = H3Prompt.seconds(duration)
        let opening = hasInit
            ? "首帧已给定：只写这一段里接下来发生的事，不要重复首帧里的长相、服装和场景。"
            : "主体：……（是谁或是什么：外形、服装、材质、状态）"
        return """
        \(opening)
        动作：……（这 \(length) 秒里的一个连续动作，不要塞进多件事）
        环境：……（地点、背景、前景、关键道具）
        镜头：……（景别 + 运镜 + 速度，例如「中景，缓慢推近」）
        光线：……（时间、光源方向、明暗与色彩）
        风格：……（写实或动画、胶片或数码、质感）

        写的时候注意：这个模型不出声音，不要写对白、环境声或配乐；参考图只会被当成首帧，不要按编号引用。
        """
    }

    /// The rules pasted into the chat's system prompt so the local model writes
    /// prompts H3 accepts. Ref2VA is the strictest shape, so it is the one taught;
    /// the shorter modes are the same rules minus the three reference sections.
    static var h3Guide: String {
        H3Prompt.guide(.ref2va, duration: 3, shots: 2)
            + """


            其他四种模式用同一套规则，只是结构更短：
            - T2VA / I2VA / FL2VA / L2VA 用 integrated_multimodal_description → overall_soundscape → non_diegetic_music；
            - I2VA/FL2VA/L2VA 开头要固定写一句对齐说明（用户会给时长和帧的位置）。
            """
    }
}
struct VideoRunRecord: Codable, Equatable {
    var model: String
    var prompt: String
    var negativePrompt: String
    var width: Int
    var height: Int
    var frameCount: Int
    var steps: Int
    var seed: Int
    var fps: Int
    var initImage: String
    /// Optional so run.json files written before last-frame support still decode.
    var endImage: String?
    /// Ref2VA material; the engine ignores keyframes when these are set.
    var refImage: String?
    /// Every reference of a multi-reference run, in prompt order. Old files only
    /// carry `refImage`, so `request` falls back to it.
    var refImages: [String]?
    var refAudio: String?
    /// Reference clips, numbered `<Video 1..n>` after the pictures.
    var refVideos: [String]?
    /// Parallel to `refImages`: true = keep the whole picture, no crop.
    var refImageFits: [Bool]?
    /// Where the clip was written, when it was not the default video/ folder.
    var outputDirectory: String?
    var samplingSeconds: Double?
    var decodeSeconds: Double?
    var totalSeconds: Double?
    var logPath: String
    /// How many clips the run was stitched from; nil for a single one.
    var segments: Int?
    /// Internal canvas the run sampled at: nil for a full-size render.
    var canvasScale: Double?
    /// Adapters the run passed, `name=weight`; nil when none was on.
    var loras: [String]?

    static let fileName = "run.json"

    /// A clip made by a model that is no longer in the catalog can be watched but
    /// not rerun: `request` would silently fall back to another model.
    var modelIsAvailable: Bool { VideoGenCatalog.all.contains { $0.name == model } }

    func write(to dir: URL) {
        let url = dir.appendingPathComponent(Self.fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) { try? data.write(to: url) }
    }

    static func read(from dir: URL) -> VideoRunRecord? {
        let url = dir.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(VideoRunRecord.self, from: data)
    }

    /// The request these parameters describe, for "run it again".
    func request(gpuIndex: Int) -> VideoGenerationRequest {
        // A reference deleted since the run must not be handed to the engine, but
        // the surviving ones keep their original order.
        let refs = (refImages ?? (refImage.map { [$0] } ?? []))
            .filter { FileManager.default.fileExists(atPath: $0) }
        return VideoGenerationRequest(modelName: model, prompt: prompt, negativePrompt: negativePrompt,
                               width: width, height: height, frameCount: frameCount,
                               steps: steps, seed: seed, fps: fps, gpuIndex: gpuIndex,
                               initImagePath: FileManager.default.fileExists(atPath: initImage)
                                   ? initImage : "",
                               endImagePath: (endImage.map { FileManager.default.fileExists(atPath: $0) } ?? false)
                                   ? (endImage ?? "") : "",
                               refAudioPath: (refAudio.map { FileManager.default.fileExists(atPath: $0) } ?? false)
                                   ? (refAudio ?? "") : "",
                               outputDirectory: outputDirectory ?? "",
                               refImagePaths: refs,
                               refVideoPaths: (refVideos ?? [])
                                   .filter { FileManager.default.fileExists(atPath: $0) },
                               refImageFits: refImageFits ?? [],
                               segments: segments ?? 1)
    }
}

/// Where a stitched run stands, written after every finished segment.
///
/// A 12-segment clip is half an hour of sampling; before this, a crash at segment
/// nine — or simply pressing cancel — threw away eight finished segments. The
/// frames are already on disk in `seg_01…`, so the file only has to remember the
/// parameters and how many segments are complete.
/// How a Ref2VA run carries on past its first segment.
///
/// The card takes no keyframe, and the engine refuses to mix references with
/// `--init-img`, so the previous segment's last frame cannot be pinned as a
/// frame. It is passed as one extra reference picture instead, and the prompt
/// says which `<Picture N>` it is and what to do with it.
enum Ref2VAContinuity {
    /// The number the continuation frame gets: after every user reference, so
    /// `<Picture 1..n>` in the user's prompt keeps its meaning.
    static func picture(userReferences: Int) -> Int { userReferences + 1 }

    static func note(picture: Int) -> String {
        "<Picture \(picture)>：上一段的最后一帧，也是本段的第一帧。"
            + "请从这张画面接着往下演，人物、场景、光线和镜头方向都保持一致，不要重新开始。"
    }
}

struct VideoResumeState: Codable, Equatable {
    var model: String
    var prompt: String
    var negativePrompt: String
    var width: Int
    var height: Int
    var frameCount: Int
    var steps: Int
    var seed: Int
    var fps: Int
    var gpuIndex: Int
    var initImage: String
    var endImage: String
    var refImages: [String]
    var refAudio: String
    /// Optional so checkpoints written before reference clips still decode.
    var refVideos: [String]?
    /// Optional for the same reason; parallel to `refImages`.
    var refImageFits: [Bool]?
    var outputDirectory: String
    /// Optional: checkpoints written before the canvas was recorded have none,
    /// and their `width`/`height` are already the shape that was rendered.
    var canvasScale: Double?
    var segments: Int
    /// Segments already finished, in order: `seg_01` … `seg_NN`.
    var completed: Int
    var updated: Date

    static let fileName = "resume.json"

    static func file(in root: URL) -> URL { root.appendingPathComponent(fileName) }

    static func read(from root: URL) -> VideoResumeState? {
        guard let data = try? Data(contentsOf: file(in: root)) else { return nil }
        return try? JSONDecoder().decode(VideoResumeState.self, from: data)
    }

    func write(into root: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) { try? data.write(to: VideoResumeState.file(in: root)) }
    }

    /// Only worth offering when a segment is done and another one is not.
    var hasWorkLeft: Bool { segments > 1 && completed > 0 && completed < segments }

    /// Newest unfinished run in these folders, for the tab to offer after a crash.
    struct Candidate {
        let root: URL
        let state: VideoResumeState
    }

    nonisolated static func findResumable(in roots: [URL]) -> Candidate? {
        var best: Candidate?
        for root in roots {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
            for entry in entries where entry.lastPathComponent.hasPrefix("toshllm_") {
                guard let state = read(from: entry), state.hasWorkLeft else { continue }
                if best == nil || state.updated > best!.state.updated {
                    best = Candidate(root: entry, state: state)
                }
            }
        }
        return best
    }
}

struct GeneratedVideo: Identifiable {
    let id = UUID()
    let frameURLs: [URL]
    let preview: NSImage?
    let prompt: String
    let modelName: String
    let width: Int
    let height: Int
    let frameCount: Int
    let fps: Int
    let seed: Int
    let duration: Int
    /// The parameters this clip was made with, when its folder still has run.json.
    var record: VideoRunRecord?

    var folderURL: URL? { frameURLs.first?.deletingLastPathComponent() }
    /// H3 decodes a soundtrack next to the frames; older runs and silent models have none.
    var audioURL: URL? {
        guard let folder = folderURL else { return nil }
        let wav = folder.appendingPathComponent("audio.wav")
        return FileManager.default.fileExists(atPath: wav.path) ? wav : nil
    }
    /// The clip's own shape, so a portrait or square run is not shown in a 16:9 box.
    var aspectRatio: CGFloat { CGFloat(width) / CGFloat(max(1, height)) }
}

/// Reads finished runs back off disk. Kept free of view state so the parsing
/// and ordering can be tested without a running model store.
enum VideoHistory {
    nonisolated static func clips(in roots: [URL], limit: Int = 30,
                                  existing: Set<String> = []) -> [GeneratedVideo] {
        let fm = FileManager.default
        var found: [GeneratedVideo] = []
        for root in roots {
            let entries = (try? fm.contentsOfDirectory(at: root,
                                                       includingPropertiesForKeys: [.contentModificationDateKey],
                                                       options: [.skipsHiddenFiles])) ?? []
            let clips = entries
                .filter { $0.lastPathComponent.hasPrefix("toshllm_") }
                .sorted { a, b in
                    let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    return da > db
                }
                .prefix(limit)
            for folder in clips {
                guard !existing.contains(folder.resolvingSymlinksInPath().path) else { continue }
                let pngs = ((try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
                    .filter { VideoGenerator.isFrameName($0.lastPathComponent) }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
                guard let first = pngs.first else { continue }
                let record = VideoRunRecord.read(from: folder)
                let size = VideoGenerator.pixelSize(first)
                found.append(GeneratedVideo(frameURLs: pngs,
                                            preview: VideoGenerator.displayFrame(first),
                                            prompt: record?.prompt ?? folder.lastPathComponent,
                                            modelName: record?.model ?? "",
                                            width: record?.width ?? size?.width ?? 0,
                                            height: record?.height ?? size?.height ?? 0,
                                            frameCount: record?.frameCount ?? pngs.count,
                                            fps: record?.fps ?? 24,
                                            seed: record?.seed ?? -1,
                                            duration: Int(record?.totalSeconds ?? 0),
                                            record: record))
            }
        }
        return found
    }
}

enum VideoStudioSection { case videos, queue }

@MainActor
final class VideoGenPool: ObservableObject {
    let generator = VideoGenerator()
    @Published var queue: [VideoGenerationRequest] = []
    @Published var gallery: [GeneratedVideo] = []
    @Published var queueActive = false
    @Published var section: VideoStudioSection = .videos
    /// Set from the gallery ("use these settings"); the controls panel watches it
    /// and copies the values into its own fields.
    @Published var restoreRequest: VideoRunRecord?

    weak var modelStore: ModelStore?
    /// A folder the user picked for output; history is scanned there too.
    var extraHistoryFolder: String { UserDefaults.standard.string(forKey: SettingsKeys.videoOutputDirectory) ?? "" }
    private var currentRequest: VideoGenerationRequest?
    private var forward: AnyCancellable?

    init() {
        forward = generator.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        generator.onFinish = { [weak self] in self?.finishedCurrentRun() }
    }

    var isBusy: Bool { generator.isBusy }

    func generate(_ request: VideoGenerationRequest) {
        guard !generator.isBusy, let models = modelStore else { return }
        currentRequest = request
        generator.generate(model: request.model, models: models, prompt: request.prompt,
                           negativePrompt: request.negativePrompt,
                           width: request.width, height: request.height,
                           frames: request.frameCount, steps: request.steps,
                           seed: request.seed, fps: request.fps,
                           gpuIndex: request.gpuIndex,
                           initImagePath: request.initImagePath,
                           endImagePath: request.endImagePath,
                           refImagePaths: request.refImagePaths,
                           refAudioPath: request.refAudioPath,
                           refVideoPaths: request.refVideoPaths,
                           refImageFits: request.refImageFits,
                           outputDirectory: request.outputDirectory,
                           segments: request.segments)
    }

    /// The gallery used to be session-only: quitting the app hid every clip the
    /// user had made, even though the frames were still on disk. On first entry
    /// the newest folders are read back (thumbnails only) and merged in.
    func loadHistoryIfNeeded() {
        // Safe to call again: clips already in the gallery are skipped by path, so
        // picking a new output folder just scans that folder as well.
        guard let models = modelStore else { return }
        let roots = [models.videoOutputDirectory]
            + (extraHistoryFolder.isEmpty ? [] : [URL(fileURLWithPath: extraHistoryFolder, isDirectory: true)])
        let existing = Set(gallery.compactMap { $0.folderURL?.resolvingSymlinksInPath().path })
        Task.detached(priority: .utility) {
            let found = VideoHistory.clips(in: roots, existing: existing)
            await MainActor.run {
                self.gallery = Array((found + self.gallery).prefix(30))
            }
        }
    }

    /// Newest first and capped: the window only ever shows a few, and decoding
    /// thumbnails for a hundred clips would stall the panel.
    func enqueue(_ request: VideoGenerationRequest) {
        queue.append(request)
        section = .queue
        if queueActive { pump() }
    }

    func remove(_ id: UUID) { queue.removeAll { $0.id == id } }

    func startQueue() {
        queueActive = true
        section = .queue
        pump()
    }

    func stopQueue() { queueActive = false }

    func cancelCurrent() { generator.cancel() }

    /// "Same settings": runs at once when nothing else is generating, otherwise
    /// queues behind what is already there. The queue is switched on in that case,
    /// or the request would sit there waiting for a Process press.
    /// Loads a clip's parameters into the controls without starting a run.
    func restore(_ record: VideoRunRecord) { restoreRequest = record }

    func rerun(_ request: VideoGenerationRequest) {
        if generator.isBusy || queueActive {
            queueActive = true
            enqueue(request)
        } else {
            generate(request)
        }
    }

    private func pump() {
        guard queueActive, modelStore != nil, !generator.isBusy, !queue.isEmpty else {
            if queue.isEmpty && !generator.isBusy { queueActive = false }
            return
        }
        generate(queue.removeFirst())
    }

    private func finishedCurrentRun() {
        defer {
            currentRequest = nil
            pump()
        }
        guard case .done = generator.state,
              !generator.frameURLs.isEmpty,
              let request = currentRequest else { return }
        gallery.insert(GeneratedVideo(frameURLs: generator.frameURLs,
                                      preview: generator.frames.first
                                          ?? generator.frameURLs.first.flatMap(VideoGenerator.displayFrame),
                                      prompt: request.prompt,
                                      modelName: request.modelName,
                                      width: request.width,
                                      height: request.height,
                                      // A stitched run has more frames than one segment asked for.
                                      frameCount: generator.frameURLs.count,
                                      fps: request.fps,
                                      seed: request.seed,
                                      duration: generator.lastDuration,
                                      record: generator.lastRecord), at: 0)
        if gallery.count > 30 { gallery.removeLast() }
    }
}

/// Writes the frame sequence as an H.264 mp4. AVFoundation can encode it natively,
/// which is the whole reason the engine's own .webm is not what we hand the user.
enum VideoExporter {
    enum ExportError: Error { case noFrames, writerFailed(String) }

    /// `audio` is muxed as an AAC track; the engine's wav is 32 kHz stereo PCM.
    static func writeMP4(frames: [NSImage], fps: Int, audio: URL? = nil, to url: URL) throws {
        guard let first = frames.first else { throw ExportError.noFrames }
        // H.264 needs even dimensions.
        let w = Int(first.size.width) & ~1
        let h = Int(first.size.height) & ~1
        guard w > 0, h > 0 else { throw ExportError.noFrames }

        try? FileManager.default.removeItem(at: url)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: w,
            AVVideoHeightKey: h,
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: w,
                kCVPixelBufferHeightKey as String: h,
            ])
        writer.add(input)

        // H3 clips carry their own soundtrack; the reader hands it over as PCM and the
        // writer re-encodes it to AAC inside the mp4.
        var audioInput: AVAssetWriterInput?
        var audioReader: AVAssetReader?
        var audioOutput: AVAssetReaderTrackOutput?
        if let audio {
            let asset = AVURLAsset(url: audio)
            if let track = asset.tracks(withMediaType: .audio).first {
                let ai = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC,
                    AVSampleRateKey: 32000,
                    AVNumberOfChannelsKey: 2,
                    AVEncoderBitRateKey: 128_000,
                ])
                ai.expectsMediaDataInRealTime = false
                if writer.canAdd(ai) {
                    writer.add(ai)
                    let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                        AVFormatIDKey: kAudioFormatLinearPCM,
                        AVLinearPCMBitDepthKey: 16,
                        AVLinearPCMIsFloatKey: false,
                        AVLinearPCMIsBigEndianKey: false,
                        AVLinearPCMIsNonInterleaved: false,
                    ])
                    if let reader = try? AVAssetReader(asset: asset), reader.canAdd(out) {
                        reader.add(out)
                        reader.startReading()
                        audioInput = ai; audioReader = reader; audioOutput = out
                    }
                }
            }
        }

        writer.startWriting()
        writer.startSession(atSourceTime: .zero)

        for (i, image) in frames.enumerated() {
            guard let buffer = pixelBuffer(from: image, width: w, height: h) else { continue }
            // the input drains asynchronously; spin instead of dropping frames
            while !input.isReadyForMoreMediaData { usleep(2000) }
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i),
                                                                timescale: CMTimeScale(max(1, fps))))
        }
        input.markAsFinished()

        if let ai = audioInput, let reader = audioReader, let out = audioOutput {
            while let sample = out.copyNextSampleBuffer() {
                while !ai.isReadyForMoreMediaData { usleep(2000) }
                ai.append(sample)
            }
            ai.markAsFinished()
            if reader.status == .reading { reader.cancelReading() }
        }

        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        if writer.status != .completed {
            throw ExportError.writerFailed(writer.error?.localizedDescription ?? "unknown")
        }
    }

    private static func pixelBuffer(from image: NSImage, width: Int, height: Int) -> CVPixelBuffer? {
        var pb: CVPixelBuffer?
        let attrs = [kCVPixelBufferCGImageCompatibilityKey: true,
                     kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary
        guard CVPixelBufferCreate(kCFAllocatorDefault, width, height,
                                  kCVPixelFormatType_32BGRA, attrs, &pb) == kCVReturnSuccess,
              let buffer = pb else { return nil }

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(buffer),
                                  width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
                                      | CGBitmapInfo.byteOrder32Little.rawValue),
              let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}

/// Exports a finished clip at 2x by running ESRGAN over every frame, then muxing
/// the frames back with the same soundtrack.
///
/// Two models, measured on an 16 GB A 卡, 864x480 frame, tile 512:
/// - native 2x (NMKD DeGIF, conv_up1 only): 5.6 s, no second pass;
/// - 4x UltraSharp then halved: 7.0 s, slightly crisper metal and contrast.
/// The 4x-then-halve route is not 4x the work: an RRDB body runs at the input
/// resolution, so the upsampling stages are a small share of the cost — which is
/// why the native 2x model is ~20% faster and not ~4x.
@MainActor
final class VideoUpscaler: ObservableObject {
    enum State: Equatable { case idle, running, done, failed(String) }

    /// Where the frames come from. Both end up at 2x.
    enum Option: String, CaseIterable, Identifiable {
        case fast, sharp
        var id: String { rawValue }

        var component: ImageGenComponent {
            switch self {
            case .fast:
                return ImageGenComponent(kind: .checkpoint,
                    urlString: "https://hf-mirror.com/gemasai/2x_NMKD-DeGIF_210000_G/resolve/main/2x_NMKD-DeGIF_210000_G.pth",
                    fileName: "2x_NMKD-DeGIF_210000_G.pth", sizeGB: 0.067)
            case .sharp:
                return ImageGenComponent(kind: .checkpoint,
                    urlString: "https://huggingface.co/uwg/upscaler/resolve/main/ESRGAN/4x-UltraSharp.pth",
                    fileName: "4x-UltraSharp.pth", sizeGB: 0.064)
            }
        }

        /// Native 2x writes 2x itself; the 4x model has to be halved afterwards.
        var halveAfter: Bool { self == .sharp }

        func label(_ spanish: Bool) -> String {
            switch self {
            case .fast:  return spanish ? "×2 rápida (5,6 s/fotograma)" : "×2 fast (5.6 s/frame)"
            case .sharp: return spanish ? "×2 nítida (7 s/fotograma)" : "×2 sharp (7 s/frame)"
            }
        }

        /// Short tag for the picker; `label` carries the timings for the menu.
        func shortLabel(_ spanish: Bool) -> String {
            switch self {
            case .fast:  return "×2 · " + (spanish ? "rápida" : "fast")
            case .sharp: return "×2 · " + (spanish ? "nítida" : "sharp")
            }
        }

        func detail(_ spanish: Bool) -> String {
            switch self {
            case .fast:
                return spanish ? "Modelo 2× nativo (NMKD). Sin segundo paso; un poco más suave en el metal."
                                : "Native 2x model (NMKD). One pass; a touch softer on metal."
            case .sharp:
                return spanish ? "4× UltraSharp reducido a la mitad. Más contraste y microdetalle."
                                : "4x UltraSharp halved. More contrast and micro-detail."
            }
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var outputURL: URL?
    /// Which clip is being enlarged, so the footer can show progress on it only.
    @Published private(set) var clipID: GeneratedVideo.ID?
    /// The model a run failed for, so the footer can offer its download.
    @Published private(set) var missingOption: Option?

    private var process: Process?
    private var cancelled = false

    var isBusy: Bool { state == .running }

    nonisolated static var missingModel: String {
        Localizer.text("缺少放大模型", "The upscale model is missing")
    }
    nonisolated static var cancelledMessage: String {
        Localizer.text("已取消", "Cancelled")
    }
    nonisolated static var unwritableFolder: String {
        Localizer.text("无法写入文件夹", "Cannot write to that folder")
    }
    /// Measured: 45 tiles at 128 s, 6 at 512; fewer tiles also means fewer seams.
    nonisolated static let tileSize = "512"

    func cancel() {
        cancelled = true
        process?.terminate()
    }

    func export(_ clip: GeneratedVideo, option: Option, models: ModelStore, gpuIndex: Int) {
        guard !isBusy, let folder = clip.folderURL, !clip.frameURLs.isEmpty else { return }
        let modelPath = models.componentPath(option.component).path
        guard FileManager.default.fileExists(atPath: modelPath) else {
            missingOption = option
            state = .failed(Self.missingModel); return
        }
        missingOption = nil
        let frames = clip.frameURLs
        let fps = clip.fps
        let audio = clip.audioURL
        let binary = ImageGenerator.binary
        // The enlarged frames are scratch: they live in the temp folder and are
        // gone once the mp4 is written. The mp4 is a deliverable, so it goes to
        // ~/toshllm/output with the clip's own name instead of piling a
        // frames_x2 folder inside every video run.
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("toshllm-upscale-\(UUID().uuidString)", isDirectory: true)
        let dst = scratch
        let out = LibraryLayout.exports
            .appendingPathComponent("\(folder.lastPathComponent)_x2.mp4")

        cancelled = false
        process = nil
        clipID = clip.id
        outputURL = nil
        done = 0
        total = frames.count
        state = .running

        Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            defer { try? fm.removeItem(at: scratch) }
            try? fm.removeItem(at: dst)
            do {
                try fm.createDirectory(at: dst, withIntermediateDirectories: true)
            } catch {
                await MainActor.run { self.state = .failed(Self.unwritableFolder) }
                return
            }
            for (index, frame) in frames.enumerated() {
                if await MainActor.run(body: { self.cancelled }) { break }
                let target = dst.appendingPathComponent(frame.lastPathComponent)
                let ok = Self.run(binary: binary, model: modelPath, source: frame,
                                  destination: target, gpuIndex: gpuIndex) { proc in
                    Task { @MainActor in self.process = proc }
                }
                if !ok {
                    if await MainActor.run(body: { self.cancelled }) { break }
                    await MainActor.run {
                        self.state = .failed(Localizer.text("放大失败：", "Upscale failed on ") + frame.lastPathComponent)
                    }
                    return
                }
                if option.halveAfter { ImageUpscaler.halve(target) }
                let step = index + 1
                await MainActor.run { self.done = step }
            }
            let wasCancelled = await MainActor.run { self.cancelled }
            if wasCancelled {
                await MainActor.run { self.state = .failed(Self.cancelledMessage) }
                return
            }
            // Re-read the folder instead of trusting the loop: the writer needs the
            // frames in name order and a missing one must fail here, not silently
            // shorten the clip.
            let names = ((try? fm.contentsOfDirectory(atPath: dst.path)) ?? [])
                .filter { $0.hasSuffix(".png") }
                .sorted()
            let images = names.compactMap { NSImage(contentsOf: dst.appendingPathComponent($0)) }
            guard images.count == frames.count else {
                await MainActor.run {
                    self.state = .failed(Localizer.text("放大的帧数不对（", "Upscaled the wrong number of frames (")
                                            + "\(images.count)/\(frames.count))")
                }
                return
            }
            do {
                try VideoExporter.writeMP4(frames: images, fps: fps, audio: audio, to: out)
                await MainActor.run {
                    self.outputURL = out
                    self.state = .done
                }
            } catch {
                await MainActor.run { self.state = .failed(error.localizedDescription) }
            }
        }
    }

    /// One ESRGAN pass. Tiled so a single Metal dispatch stays under the watchdog.
    private nonisolated static func run(binary: String, model: String, source: URL,
                                        destination: URL, gpuIndex: Int,
                                        register: @escaping (Process) -> Void) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = ["-M", "upscale",
                       "--upscale-model", model,
                       "--upscale-tile-size", tileSize,
                       "-i", source.path,
                       "-o", destination.path]
        var env = ProcessInfo.processInfo.environment
        let devices = MTLCopyAllDevices()
        if gpuIndex >= 0 && devices.count > 1 {
            env["GGML_METAL_DEVICE_INDEX"] = String(gpuIndex)
        }
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return false }
        register(p)
        p.waitUntilExit()
        return p.terminationStatus == 0
            && FileManager.default.fileExists(atPath: destination.path)
    }
}
