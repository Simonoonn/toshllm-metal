// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UniformTypeIdentifiers
import AVFoundation

private enum VideoSidebarMode: Hashable { case create, batch }

struct VideoControls: View {
    @ObservedObject var pool: VideoGenPool
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var models: ModelStore
    @EnvironmentObject var server: ServerController

    @AppStorage(SettingsKeys.videoModel) private var modelName = ""
    @AppStorage(SettingsKeys.videoFrames) private var frames = 33
    /// Continuation clips stitched into one: how a 2.5 s model makes 5-10 s.
    @AppStorage(SettingsKeys.videoSegments) private var segments = 1
    /// Split a length past the card's per-clip ceiling into stitched segments.
    /// Off: one run, however many frames — for a card that can take it, or as a
    /// deliberate experiment (the ceiling came from this 16 GB card).
    @AppStorage(SettingsKeys.videoAutoSplit) private var autoSplit = true
    /// The preset length the user actually asked for when it exceeded what one
    /// segment can carry. Kept only to explain the conversion under the picker.
    @State private var framesAsked: Int? = nil
    /// Port of the local llama-server the chat tab uses, for prompt expansion.
    @AppStorage(SettingsKeys.port) private var chatPort = 8080
    /// Empty follows the chat; otherwise the router is asked for this model.
    @AppStorage(SettingsKeys.promptExpanderModel) private var expanderModel = ""
    @State private var expanding = false
    /// The engine is being started so the expander can talk to it.
    @State private var bootingExpander = false
    @State private var expandError: String?
    /// The prompt as it was before expanding, for one-click undo.
    @State private var promptBeforeExpand: String?
    /// Script the local model wrote, shown in a sheet before touching the prompt.
    @State private var script: H3Script?
    @State private var scriptBusy = false
    @State private var scriptError: String?
    @State private var showScript = false
    /// How many shots to plan for; the clip is short, so 2–3 is the useful range.
    @State private var scriptShots = 2
    @AppStorage(SettingsKeys.videoSteps) private var steps = 30
    @AppStorage(SettingsKeys.videoRecipeVersion) private var recipeVersion = 0
    @AppStorage(SettingsKeys.videoSize) private var sizeLabel = ""
    @AppStorage(SettingsKeys.videoGPU) private var gpuIndex = -1
    @AppStorage(SettingsKeys.videoVAETiling) private var vaeTiling = true
    /// 0 = off; 0.75 / 0.5 render below the picked shape and grow the frames back.
    @AppStorage(SettingsKeys.videoInternalScale) private var canvasScale = 0.0
    @AppStorage(SettingsKeys.videoNegativePrompt) private var negativePrompt = ""
    @AppStorage(SettingsKeys.videoNegativeSeeded) private var negativeSeeded = false
    @AppStorage(SettingsKeys.videoTextEncoder) private var textEncoder = "auto"
    @AppStorage(SettingsKeys.videoLoRAs) private var lorasRaw = ""
    @AppStorage(SettingsKeys.videoOutputDirectory) private var outputDirectory = ""
    /// Ref2VA takes up to 6 references; the prompt addresses them as
    /// `<Picture 1>`, `<Picture 2>`, … in this order.
    @State private var refImages: [String] = []
    /// Ref2VA reference clips. The engine wants a folder of frames per clip, so
    /// these are the source videos and the frames are cut (and cached) on demand.
    @State private var refVideos: [String] = []
    @State private var videoCutting: Set<String> = []
    /// Per reference picture: true keeps the whole frame instead of cropping it
    /// to the shot's aspect. Absent means crop, which is what most references want.
    @State private var refFits: [String: Bool] = [:]
    /// What the vision model saw in each picture, by path. The cache in
    /// ReferenceCaptioner survives launches; this only refreshes the view.
    @State private var referenceCaptions: [String: String] = [:]
    @State private var captioning: Set<String> = []
    @State private var refAudio = ""
    /// Length of the picked soundtrack, for the "it will be cut" warning.
    @State private var refAudioSeconds: Double = 0
    @State private var prompt = ""
    @State private var seed = -1
    @State private var initImage = ""
    /// "Generate first frame": draws a still of the shot with the image engine.
    @State private var showingFirstFrame = false
    @State private var endImage = ""
    @State private var sidebarMode = VideoSidebarMode.create
    /// Set while "reuse and edit" loads a record, so the model's own reset does
    /// not wipe the size and frames that came with it.
    @State private var restoringModel: String?
    /// Bumped when the panel should jump back to the prompt.
    @State private var scrollTick = 0

    // Folds survive a relaunch: the rows you never touch stay out of the way.
    // The defaults live in VideoFoldDefaults so a test can pin them.
    @AppStorage(SettingsKeys.videoFoldKeyframes) private var keyframesOpen = VideoFoldDefaults.keyframes
    @AppStorage(SettingsKeys.videoFoldDimensions) private var dimensionsOpen = VideoFoldDefaults.dimensions
    @AppStorage(SettingsKeys.videoFoldRender) private var renderOpen = VideoFoldDefaults.render
    @AppStorage(SettingsKeys.videoFoldOutput) private var outputOpen = VideoFoldDefaults.output

    private var gen: VideoGenerator { pool.generator }
    /// Anchor for the jump back to the prompt after reusing a finished clip.
    private static let promptAnchor = "videoPromptAnchor"
    private var vram: Double { ImageControls.vram(of: gpuIndex) }
    private var model: VideoGenModel {
        VideoGenCatalog.all.first { $0.name == modelName }
            ?? VideoGenCatalog.recommended(vramGB: vram)
    }
    private var installed: Bool { VideoGenerator.installed(model, in: models) }
    private var size: VideoGenSize {
        model.sizes.first { $0.label == sizeLabel }
            ?? VideoGenLimits.defaultSize(for: model, vramGB: vram)
    }
    private var canSubmit: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && installed && VideoGenerator.engineInstalled && initImageExists && endImageExists
            && runFits(size)
            && refImageExists && refAudioExists && refAudioIssue == nil
    }

    /// H3's own limits on a reference track (2–15 s, and it needs a picture or a
    /// clip to belong to). Nil while there is no track or its length is still
    /// unknown.
    private var refAudioIssue: ReferenceAudio.Issue? {
        guard !refAudio.isEmpty else { return nil }
        return ReferenceAudio.issue(seconds: refAudioSeconds,
                                    hasPictureOrClip: !refImages.isEmpty || !refVideos.isEmpty)
    }

    /// Said once, next to the card and above the button, so the reason a run is
    /// refused is where the eye is.
    private var refAudioIssueText: String? {
        switch refAudioIssue {
        case .tooShort:
            return loc.t("El audio de referencia dura %@s: H3 trabaja con 2–15 s.",
                         "The reference audio is %@s long: H3 works with 2–15 s.",
                         String(format: "%.1f", refAudioSeconds))
        case .tooLong:
            return loc.t("El audio de referencia dura %@s: H3 trabaja con 2–15 s.",
                         "The reference audio is %@s long: H3 works with 2–15 s.",
                         String(format: "%.1f", refAudioSeconds))
        case .needsPictureOrClip:
            return loc.t("Un audio suelto no condiciona nada: añade al menos una imagen o un vídeo de referencia.",
                         "A standalone track conditions nothing: add at least one reference picture or clip.")
        case nil:
            return nil
        }
    }

    private var refImageExists: Bool {
        refImages.allSatisfy { FileManager.default.fileExists(atPath: $0) }
    }
    private var refAudioExists: Bool {
        refAudio.isEmpty || FileManager.default.fileExists(atPath: refAudio)
    }

    /// The picker keeps a path, not the image: if the file moved or was deleted the
    /// engine would fail halfway through loading instead of saying so here.
    private var initImageExists: Bool {
        initImage.isEmpty || FileManager.default.fileExists(atPath: initImage)
    }
    private var endImageExists: Bool {
        endImage.isEmpty || FileManager.default.fileExists(atPath: endImage)
    }
    /// What the engine really renders: the chosen shape, or its canvas reduction.
    private var renderSize: VideoGenSize { canvasRender?.render ?? size }

    private var vramFraction: Double {
        VideoGenLimits.vramFraction(width: renderSize.width, height: renderSize.height,
                                    frames: frames, vramGB: vram, model: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $sidebarMode) {
                Text(loc.t("Crear", "Create")).tag(VideoSidebarMode.create)
                Text(loc.t("Lotes", "Batch")).tag(VideoSidebarMode.batch)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .padding(.horizontal, 20).padding(.top, 18).padding(.bottom, 14)

            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        modelCard
                        promptCard.id(Self.promptAnchor)
                        if model.supportsI2V || model.supportsEndFrame || model.supportsReferences {
                            keyframesFold
                        }
                        dimensionsFold
                        renderFold
                        outputFold
                    }
                    .padding(.horizontal, 20).padding(.vertical, 18)
                }
                // Reusing a finished clip puts the cursor where the edit begins,
                // instead of leaving the window scrolled down at the output row.
                .onChange(of: scrollTick) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(Self.promptAnchor, anchor: .top)
                    }
                }
            }
            Divider()
            footer.padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(minWidth: 300)
        .buttonStyle(GlassPillButtonStyle())
        .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 420)
        .onAppear {
            models.refreshIfNeeded()
            pool.modelStore = models
            pool.loadHistoryIfNeeded()
            if modelName.isEmpty { modelName = VideoGenCatalog.recommended(vramGB: vram).name }
            if !negativeSeeded { negativePrompt = model.negativePrompt; negativeSeeded = true }
            // v2: steps follow the card, not only the model card (30 on 16 GB).
            // v3: a turbo LoRA sets the step count (4step → 4, 8step → 8).
            if recipeVersion < 3 {
                steps = VideoGenLimits.defaultSteps(for: model, vramGB: vram, loraSpec: lorasRaw)
                recipeVersion = 3
            }
            clampSizeToCard()
            clampFramesToCard()
            offerResumeIfAny()
        }
        // A picture added while the engine is already up gets read on its own;
        // nothing is started behind the user's back (see the manual button).
        .task(id: referenceSlots.map { "\($0.picture):\($0.path)" }.joined(separator: "|")) {
            guard server.state == .running else { return }
            for slot in referenceSlots where (slot.caption ?? "").isEmpty {
                await captionPicture(slot.path, quiet: true)
            }
        }
        .onChange(of: sidebarMode) { _, value in
            pool.section = value == .batch ? .queue : .videos
        }
        .sheet(isPresented: $showingFirstFrame) {
            FirstFrameSheet(title: loc.t("Generar primer fotograma", "Generate first frame"),
                            videoWidth: size.width, videoHeight: size.height,
                            initialPrompt: prompt, gpuIndex: gpuIndex) { path in
                initImage = path
            }
            .environmentObject(loc)
            .environmentObject(models)
            .environmentObject(server)
        }
        .sheet(isPresented: $showScript) {
            if let script {
                H3ScriptSheet(script: script, variant: h3Context.variant,
                              duration: h3Context.duration, references: h3Context.references,
                              hasAudio: h3Context.hasAudio) { text in
                    promptBeforeExpand = promptBeforeExpand ?? prompt
                    prompt = text
                }
                .environmentObject(loc)
            }
        }
        .onChange(of: pool.restoreRequest) { _, record in
            guard let record, record.modelIsAvailable else { return }
            let restore = VideoPanelRestore(record: record)
            // The model change would otherwise reset size, steps and the
            // keyframes right after they were restored (see `restoringModel`).
            restoringModel = restore.model
            promptBeforeExpand = nil
            expandError = nil
            scriptError = nil
            modelName = restore.model
            sizeLabel = restore.sizeLabel
            frames = restore.frames
            steps = restore.steps
            seed = restore.seed
            segments = restore.segments
            negativePrompt = restore.negativePrompt
            prompt = restore.prompt
            initImage = restore.initImage
            endImage = restore.endImage
            refImages = restore.refImages
            refFits = restore.refFits
            refVideos = restore.refVideos
            refAudio = restore.refAudio
            if let scale = restore.canvasScale { canvasScale = scale }
            // The adapters the run actually used, put back on top of whatever is
            // already ticked for other models: same names are replaced, the rest
            // are kept so switching back to H3 still finds its preset.
            if !restore.loras.isEmpty {
                let restored = VideoLoraLibrary.parse(restore.loras.joined(separator: ";"))
                let names = Set(restored.map(\.name))
                let kept = VideoLoraLibrary.parse(lorasRaw).filter { !names.contains($0.name) }
                lorasRaw = VideoLoraLibrary.serialize(restored + kept)
            }
            if restore.opensReferences { keyframesOpen = true }
            pool.restoreRequest = nil
            // Land on the prompt, where the edit starts.
            scrollTick += 1
        }
        .task(id: refAudio) {
            refAudioSeconds = 0
            guard !refAudio.isEmpty else { return }
            let asset = AVURLAsset(url: URL(fileURLWithPath: refAudio))
            if let duration = try? await asset.load(.duration) {
                refAudioSeconds = duration.seconds.isFinite ? duration.seconds : 0
            }
        }
        .onChange(of: modelName) { _, value in
            // Picking the model that a restore just loaded, with everything else
            // already in place: nothing to reset. Cleared here so the next manual
            // switch behaves normally.
            if restoringModel == value { restoringModel = nil; return }
            restoringModel = nil
            steps = VideoGenLimits.defaultSteps(for: model, vramGB: vram, loraSpec: lorasRaw)
            sizeLabel = ""
            // A reference-only checkpoint cannot take a keyframe at all: keeping
            // one in the panel would hand the engine an argument it rejects.
            if !model.supportsI2V { initImage = "" }
            if !model.supportsEndFrame { endImage = "" }
            if VideoGenCatalog.isDefaultNegative(negativePrompt) { negativePrompt = model.negativePrompt }
            clampSizeToCard()
            clampFramesToCard()
        }
    }

    private var modelCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label(loc.t("Instancia", "Instance"), systemImage: "cube")
                    .font(.headline)
                Spacer()
                Text(loc.t("Experimental", "Experimental"))
                    .font(.caption2.bold())
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.orange.opacity(0.18), in: Capsule())
                    .foregroundStyle(.orange)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(loc.t("Modelo", "Model")).font(.caption).foregroundStyle(.secondary)
                Picker("", selection: $modelName) {
                    ForEach(VideoGenCatalog.all) { Text($0.pickerLabel).tag($0.name) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                Text(loc.t(model.detailES, model.detailEN))
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !installed { installBox }
            if !model.fitsVRAMClass(vram) {
                Label(loc.t("Requiere %@ GB de VRAM; hay %@ GB disponibles.",
                            "Requires %@ GB of VRAM; %@ GB is available.",
                            "\(Int(model.minVRAMGB))", "\(Int(vram))"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
        }
    }

    /// Who writes the prompt. Empty means the chat's loaded model answers; a name
    /// asks the router for that one, so a small model can do the writing.
    private var expanderMenu: some View {
        PromptExpanderControl(selection: $expanderModel,
                              isBusy: expanding,
                              isScripting: scriptBusy,
                              showsScript: VideoPromptExpander.isH3(model.name),
                              canExpand: !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              busyText: bootingExpander
                                  ? loc.t("正在载入模型…", "Loading model…") : nil,
                              onExpand: { expandPrompt() },
                              onScript: { writeScript() })
    }

    /// nil = let `LocalLLM` fall back to the chat's router alias. The picker stores
    /// a path; the router only answers to the alias derived from it.
    private var expanderChoice: String? {
        PromptExpander.routerAlias(for: expanderModel, in: models.models)
    }

    private var promptCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(loc.t("Descripción", "Prompt")).font(.headline)
                    .fixedSize(horizontal: true, vertical: false)
                if VideoPromptExpander.isH3(model.name) {
                    // Which of H3's five modes this panel will run, read off the
                    // inputs. It changes the prompt structure, so it is worth
                    // showing instead of being inferred silently.
                    Text("\(referenceVariant.rawValue.uppercased()) · \(loc.t("Detectado", "Detected"))")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.appAccent)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.appAccent.opacity(0.12), in: Capsule())
                        .fixedSize()
                        .help(loc.t("Se deduce de las entradas: primer + último fotograma = FL2VA, solo el primero = I2VA, solo el último = L2VA, con referencias = Ref2VA, sin nada = T2VA.",
                                    "Inferred from the inputs: first + last frame = FL2VA, first only = I2VA, last only = L2VA, references = Ref2VA, none = T2VA."))
                }
                Spacer(minLength: 8)
                expanderMenu
                if let before = promptBeforeExpand, !expanding {
                    Button {
                        prompt = before
                        promptBeforeExpand = nil
                        expandError = nil
                    } label: {
                        Label(loc.t("Deshacer", "Undo"), systemImage: "arrow.uturn.backward")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                if VideoPromptExpander.isH3(model.name) {
                    Button { prompt = templateText() } label: {
                        Label(loc.t("Plantilla H3", "H3 template"), systemImage: "text.badge.plus")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(loc.t("Inserta el esqueleto del modo actual (T2VA/I2VA/FL2VA/L2VA/Ref2VA) con la duración real.",
                                "Inserts the skeleton of the current mode (T2VA/I2VA/FL2VA/L2VA/Ref2VA) with the real duration."))
                } else {
                    // Wan and friends take one plain paragraph: the H3 sections
                    // would be read by the text encoder as picture description.
                    Button { prompt = VideoPromptTemplate.wan(duration: stitchedSeconds(segments),
                                                             hasInit: !initImage.isEmpty) } label: {
                        Label(loc.t("Plantilla", "Template"), systemImage: "text.badge.plus")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .help(loc.t("Inserta un esqueleto de descripción para este modelo (sin secciones de H3 y sin audio).",
                                "Inserts a description skeleton for this model (no H3 sections, no audio)."))
                }
            }
            ZStack(alignment: .topLeading) {
                TextEditor(text: $prompt)
                    .font(.body).frame(minHeight: 96)
                    .scrollContentBackground(.hidden).padding(8)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                if prompt.isEmpty {
                    Text(loc.t("Describe el movimiento, la escena y la cámara…",
                               "Describe the motion, scene, and camera…"))
                        .font(.body).foregroundStyle(.tertiary)
                        .padding(.horizontal, 13).padding(.vertical, 15)
                        .allowsHitTesting(false)
                }
            }
            if let message = expandError ?? scriptError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            negativePromptRow
        }
    }

    /// Ref2VA has no keyframe input at all, so this section is not about a first
    /// and last frame there: it is the reference shelf, and calling it keyframes
    /// sent people looking for a slot that the checkpoint cannot take.
    private var keyframesIsReferences: Bool {
        model.supportsReferences && !model.supportsI2V && !model.supportsEndFrame
    }

    /// Keyframes and references: picked once per project, not per run.
    private var keyframesFold: some View {
        FoldSection(keyframesIsReferences
                    ? loc.t("Referencias", "References")
                    : loc.t("Primer y último fotograma", "First and last frame"),
                    systemImage: keyframesIsReferences ? "photo.stack" : "photo.on.rectangle.angled",
                    summary: keyframesSummary,
                    expanded: $keyframesOpen,
                    showsDivider: true) {
            if model.supportsI2V || model.supportsEndFrame {
                VStack(alignment: .leading, spacing: 6) {
                    // Ref2VA has no keyframe input at all, so those rows would
                    // only offer something the checkpoint cannot take.
                    if model.supportsI2V { initImageRow }
                    if model.supportsEndFrame { endImageRow }
                }
                .opacity(usesReferences ? 0.45 : 1)
                .disabled(usesReferences)
                .frame(height: model.supportsI2V || model.supportsEndFrame ? nil : 0)
                .opacity(model.supportsI2V || model.supportsEndFrame ? 1 : 0)
                if usesReferences {
                    // Not a UI choice: the engine refuses Ref2VA references and
                    // keyframes in the same call (video.cpp), so there is no
                    // hybrid to offer until that changes.
                    Label(loc.t("Ref2VA 与首/尾帧互斥：这是引擎的限制，不是这里的开关。想用首帧就把参考图清空。",
                                "Ref2VA and keyframes are exclusive in the engine, not just here. Clear the references to use a first frame."),
                          systemImage: "info.circle")
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.supportsReferences { referenceRows }
            if model.supportsReferences && !model.supportsI2V
                && refImages.isEmpty && refAudio.isEmpty && refVideos.isEmpty {
                Label(loc.t("Ref2VA 靠参考工作：先加一张脸、一个场景、一件道具或一段参考视频，提示词里用 <Picture 1> / <Video 1> 指代它。",
                            "Ref2VA works from references: add a face, a place, a prop or a reference clip first, then point at it in the prompt as <Picture 1> / <Video 1>."),
                      systemImage: "photo.badge.plus")
                    .font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var keyframesSummary: String {
        var parts: [String] = []
        if !initImage.isEmpty { parts.append(loc.t("首帧", "first")) }
        if !endImage.isEmpty { parts.append(loc.t("尾帧", "last")) }
        if !refImages.isEmpty {
            parts.append(loc.t("%@ 张参考", "%@ references", "\(refImages.count)"))
        }
        if !refVideos.isEmpty {
            parts.append(loc.t("%@ 段参考视频", "%@ reference clips", "\(refVideos.count)"))
        }
        // A soundtrack alone used to read as "none" in the fold's summary: the
        // material was there, the header said the shelf was empty.
        if !refAudio.isEmpty {
            parts.append(loc.t("参考音频", "soundtrack"))
        }
        return parts.isEmpty ? loc.t("未选择", "none") : parts.joined(separator: " · ")
    }

    private var negativePromptRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(loc.t("Prompt negativo", "Negative prompt")).font(.subheadline)
                Spacer()
                Button { negativePrompt = model.negativePrompt } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(GlassIconButtonStyle()).controlSize(.small)
                .disabled(negativePrompt == model.negativePrompt)
                .iconHelp(loc.t("Restaurar el prompt del modelo", "Restore the model prompt"))
            }
            TextEditor(text: $negativePrompt)
                .font(.callout).frame(minHeight: 44)
                .scrollContentBackground(.hidden).padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    if negativePrompt.isEmpty {
                        Text(loc.t("borroso, deforme, marca de agua, texto…",
                                   "blurry, deformed, watermark, text…"))
                            .font(.callout).foregroundStyle(.tertiary)
                            .padding(.horizontal, 13).padding(.vertical, 15)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    /// Whether this shape will run on this card, asked about the shape the
    /// engine will actually render. With a canvas on, the declared minimum of the
    /// full shape no longer applies: 1280x736 at 50% renders 640x384.
    private func runFits(_ option: VideoGenSize) -> Bool {
        guard model.graphNumbersMeasured else {
            return VideoGenLimits.fits(option, on: vram)
        }
        // Only the FL2VA numbers were measured per frame count. Ref2VA's shape
        // minimum is all there is, so with a canvas on it is scaled down by
        // pixels instead of being left at the full-shape figure.
        if model.id != VideoGenCatalog.minimaxH3FL2VA.id,
           let need = VideoGenLimits.canvasNeedGB(option, model: model, scale: canvasScale) {
            return vram <= 0 || need <= vram
        }
        let render = VideoInnerCanvas.renderSize(for: option, scale: canvasScale)
        return VideoGenLimits.fitsRun(model: model, width: render.width, height: render.height,
                                      frames: frames, on: vram)
    }

    /// Predicted peak for this shape as it will be rendered. Nil for models whose
    /// memory has not been measured here, so the panel keeps the declared number.
    private func estimatedNeed(_ option: VideoGenSize) -> Double? {
        guard model.graphNumbersMeasured else { return nil }
        if model.id != VideoGenCatalog.minimaxH3FL2VA.id {
            return VideoGenLimits.canvasNeedGB(option, model: model, scale: canvasScale)
        }
        let render = VideoInnerCanvas.renderSize(for: option, scale: canvasScale)
        return VideoGenLimits.needsGB(model: model, width: render.width, height: render.height,
                                      frames: frames)
    }

    /// The shape this card should open with. Recommendation stays about speed,
    /// not about what barely fits: 864x480 is where H3 was trained and it samples
    /// about 40% faster than the sizes this card can now reach with a canvas.
    private var recommendedSizeLabel: String {
        VideoGenLimits.recommendedSize(for: model, vramGB: vram).label
    }

    /// Label plus what it will cost: the predicted peak when the shape and canvas
    /// are known, the model's own declaration otherwise.
    private func sizeTag(_ option: VideoGenSize) -> String {
        var parts = [option.label]
        // The recommendation goes on its own line under the picker: three chips in
        // one menu label do not fit the row and get clipped instead of wrapping.
        if let need = estimatedNeed(option) {
            parts.append("\(Int(need.rounded(.up))) GB")
        } else if option.minimumVRAMGB > 0 {
            parts.append("\(Int(option.minimumVRAMGB))+ GB")
        }
        if option.isDraft { parts.append(loc.t("草图", "draft")) }
        return parts.joined(separator: " · ")
    }

    /// Shape and length: the two numbers that decide whether a run is possible.
    private var dimensionsFold: some View {
        FoldSection(loc.t("尺寸与时长", "Shape and length"),
                    systemImage: "rectangle.arrowtriangle.2.outward",
                    summary: dimensionsSummary,
                    expanded: $dimensionsOpen,
                    showsDivider: true) {
            VStack(alignment: .leading, spacing: 12) {
            settingRow(loc.t("Resolución", "Resolution"),
                       help: loc.t("Solo los tamaños que el modelo declara. Fuera de ellos la imagen sale blanda o el modelo ni acepta la forma.",
                                   "Only the sizes the model states. Outside them the picture comes back soft, or the model does not accept the shape at all.")) {
                // shows the size a run will use, which is the model's first while none is chosen
                Picker("", selection: Binding(get: { size.label }, set: { sizeLabel = $0 })) {
                    ForEach(model.sizes) { option in
                        // Measured: 1280x736 asks the engine for a 9 GB buffer and
                        // 1344x768 for 11 GB, both fatal on a 16 GB card.
                        Text(sizeTag(option))
                            .tag(option.label)
                            .disabled(!runFits(option))
                    }
                }
                .labelsHidden().frame(width: 205, alignment: .trailing)
            }
            if recommendedSizeLabel != size.label {
                Text(loc.t("推荐 %@：H3 的训练尺寸，采样快约 40%，先用它看构图。",
                           "Recommended %@: H3's training size, samples about 40% faster — start there.",
                           recommendedSizeLabel))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
            settingRow(loc.t("Lienzo interno", "Internal canvas"),
                       help: loc.t("Renderiza por debajo del tamaño elegido y amplía los fotogramas al final: cuesta la mitad del tiempo y de la memoria, pero el detalle es interpolado, no generado.",
                                   "Renders below the picked shape and grows the frames afterwards: half the time and half the memory, but the detail is interpolated, not generated.")) {
                Picker("", selection: $canvasScale) {
                    Text(loc.t("Completo", "Full")).tag(0.0)
                    Text("75%").tag(0.75)
                    Text("50%").tag(0.5)
                }
                .labelsHidden().frame(width: 140, alignment: .trailing)
            }
            if let inner = canvasRender {
                Label(loc.t("Se generará a %@ y se ampliará a %@. El detalle de la ampliación es interpolado: el encuadre se juzga igual, el detalle no.",
                            "Will render at %@ and grow to %@. The extra detail is interpolated — fine for judging framing, not for fine detail.",
                            inner.render.label, inner.target.label),
                      systemImage: "rectangle.expand.vertical")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !runFits(size), let need = estimatedNeed(size) {
                Label(loc.t("%@ necesita ~%@ GB aunque se renderice a %@: en esta tarjeta el motor no consigue memoria y se cae.",
                            "%@ needs ~%@ GB even when it renders at %@: on this card the engine cannot allocate and aborts.",
                            size.label, "\(Int(need.rounded(.up)))", renderSize.label),
                      systemImage: "exclamationmark.octagon")
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !runFits(size), size.minimumVRAMGB > 0 {
                Label(loc.t("%@ necesita ~%@ GB: en esta tarjeta el motor no consigue memoria y se cae.",
                            "%@ needs ~%@ GB: on this card the engine cannot allocate and aborts.",
                            size.label, "\(Int(size.minimumVRAMGB))"),
                      systemImage: "exclamationmark.octagon")
                    .font(.caption).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if size.isDraft {
                Label(loc.t("草图档：约快 35%，细节更少；先看构图，定稿再换成正式尺寸。",
                            "Draft shape: about 35% faster, fewer details. Check the composition, then switch back to a full size."),
                      systemImage: "scribble.variable")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let note = sizeBelowNative {
                Label(note, systemImage: "rectangle.compress.vertical")
                    .font(.caption).foregroundStyle(.orange)
            }
            settingRow(loc.t("Fotogramas", "Frames"),
                       help: loc.t("Los VAE temporales admitidos por el motor requieren cuentas 4n+1.",
                                   "The temporal VAEs supported by the engine require 4n+1 frame counts.")) {
                Picker("", selection: frameChoice) {
                    ForEach(model.framePresets, id: \.self) { count in
                        Text("\(count) · \(String(format: "%.1f", VideoGenLimits.seconds(frames: count, fps: model.fps)))s")
                            .tag(count)
                            // A length past the ceiling is reachable by stacking
                            // segments; a model with no continuation has no way
                            // to get there, so only that stays greyed out.
                            .disabled(count > frameCeiling && !canStackSegments && autoSplit)
                    }
                }
                .labelsHidden().frame(width: 140, alignment: .trailing)
            }
            // This card's per-clip ceiling came from measuring *this* GPU: 39
            // frames came out as purple noise and 56 tripped the watchdog. It is
            // not a property of the model, so it has to be turnable off.
            if frameCeiling < (model.framePresets.last ?? 0) {
                Toggle(isOn: Binding(get: { autoSplit }, set: { on in
                    autoSplit = on
                    if on {
                        // Keep the length already asked for by stacking segments.
                        clampFramesToCard()
                    } else if let asked = framesAsked {
                        // Single run: hand the whole length back to the frame box.
                        frames = asked
                        framesAsked = nil
                        segments = 1
                    }
                })) {
                    Text(loc.t("Repartir en tramos lo que no cabe en uno",
                               "Split lengths that do not fit one segment"))
                        .font(.caption)
                }
                .toggleStyle(.switch).controlSize(.mini)
            }
            if !autoSplit, frames > frameCeiling {
                Label(loc.t("Un tramo de %@ fotogramas (%@s) pasa del límite medido en esta tarjeta (%@): puede salir con ruido o agotar el tiempo de la GPU. En una tarjeta de 24 GB o más no hay límite.",
                            "One segment of %@ frames (%@s) is past the limit measured on this card (%@): it may come out with noise or trip the GPU watchdog. A 24 GB card or larger has no limit.",
                            "\(frames)",
                            String(format: "%.1f", VideoGenLimits.seconds(frames: frames, fps: model.fps)),
                            "\(frameCeiling)"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let asked = framesAsked {
                Label(loc.t("Pediste %@ fotogramas (%@s) y un tramo llega a %@: quedan %@ tramos de %@ fotogramas, unos %@s.",
                            "You asked for %@ frames (%@s) and one segment stops at %@: it is %@ segments of %@ frames, about %@s.",
                            "\(asked)",
                            String(format: "%.1f", VideoGenLimits.seconds(frames: asked, fps: model.fps)),
                            "\(frames)",
                            "\(segments)",
                            "\(frames)",
                            String(format: "%.1f", stitchedSeconds(segments))),
                      systemImage: "square.stack.3d.up")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if frameCeiling < (model.framePresets.last ?? 0) {
                Label(loc.t("En esta tarjeta un tramo llega como máximo a %@ fotogramas (%@s): por encima, el motor agota el tiempo de la GPU. Encadena tramos para clips más largos: unos %@ tramos hacen 10 segundos.",
                            "On this card one segment stops at %@ frames (%@s): past that the engine trips the GPU watchdog. Stack segments for longer clips — about %@ segments make 10 seconds.",
                            "\(frameCeiling)",
                            String(format: "%.1f", VideoGenLimits.seconds(frames: frameCeiling, fps: model.fps)),
                            "\(max(2, Int((10.0 / max(0.1, VideoGenLimits.seconds(frames: frameCeiling, fps: model.fps))).rounded(.up))))"),
                      systemImage: "timer")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.supportsI2V || model.supportsReferences {
                settingRow(loc.t("Duración", "Length"),
                           help: loc.t("El motor genera clips cortos. Con más de un tramo, cada uno continúa desde el último fotograma del anterior y se funden en la costura.",
                                       "The engine makes short clips. Beyond one segment, each continues from the previous last frame and the seams are cross-dissolved.")) {
                    Picker("", selection: Binding(get: { segments }, set: { count in
                        segments = count
                        framesAsked = nil
                    })) {
                        ForEach(1...12, id: \.self) { count in
                            Text("\(count) × · \(String(format: "%.1f", stitchedSeconds(count)))s")
                                .tag(count)
                        }
                    }
                    .labelsHidden().frame(width: 140, alignment: .trailing)
                    .disabled(singleLongRun)
                    .help(singleLongRun
                          ? loc.t("Un tramo largo ya va de una sola tirada: primero baja los fotogramas o vuelve a activar el reparto en tramos.",
                                  "That long clip already runs in one go: lower the frame count first, or turn split-lengths back on.")
                          : "")
                }
                if segments > 1 {
                    Label(model.supportsReferences
                          ? loc.t("Ref2VA 没有首帧入口：第 2 段起会自动把上一段的最后一帧当作 <Picture N> 参考图传进去，提示词里也会写明「从这张画面接着往下演」。",
                                  "Ref2VA has no first-frame input: from segment 2 on, the previous segment's last frame is passed in as an extra <Picture N> reference, and the prompt says to carry on from that picture.")
                          : loc.t("El audio de cada tramo se empalma con un fundido en cada costura.",
                                  "Each segment's soundtrack is joined with a cross-fade at every seam."),
                          systemImage: model.supportsReferences ? "photo.stack" : "speaker.wave.2")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if let fit = framesMatchingSoundtrack, fit != frames, fit <= frameCeiling {
                Button {
                    frames = fit
                } label: {
                    Label(loc.t("Ajustar a la música (%@ fotogramas · %@)",
                                "Match the music (%@ frames · %@)",
                                "\(fit)",
                                String(format: "%.1fs", VideoGenLimits.seconds(frames: fit, fps: model.fps))),
                          systemImage: "music.note.list")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.appAccent)
                .iconHelp(loc.t("Pone el número de fotogramas que cubre la música elegida.",
                                "Sets the frame count that covers the picked track."))
            }
            }
        }
    }

    /// Sampling knobs: right once, then never again.
    private var renderFold: some View {
        FoldSection(loc.t("渲染", "Render"),
                    systemImage: "slider.horizontal.3",
                    summary: renderSummary,
                    expanded: $renderOpen,
                    showsDivider: true) {
            VStack(alignment: .leading, spacing: 12) {
            if VideoPromptExpander.isH3(model.name) { qualityPresetRow }
            settingRow(loc.t("Pasos", "Steps"),
                       help: loc.t("Más pasos afinan el detalle y tardan proporcionalmente más. El modelo trae su propia recomendación.",
                                   "More steps refine the detail and take proportionally longer. The model ships its own recommendation.")) {
                Stepper("\(steps)", value: $steps, in: 8...60, step: 2).frame(width: 140, alignment: .trailing)
            }
            settingRow(loc.t("Semilla", "Seed"),
                       help: loc.t("Repite la misma semilla con el mismo prompt para reproducir un vídeo. Cámbiala para explorar variantes.",
                                   "Repeat the same seed with the same prompt to reproduce a video. Change it to explore variations.")) {
                TextField("", value: $seed, format: .number).workspaceTextField().frame(width: 140)
            }
            if !hardware.gpus.isEmpty {
                settingRow("GPU",
                           help: loc.t("Qué GPU genera el vídeo. Con varias tarjetas conviene dejar libre la que pinta la pantalla.",
                                       "Which GPU generates the video. With several cards, leave the one driving the display free.")) {
                    if hardware.gpus.count > 1 {
                        Picker("", selection: $gpuIndex) {
                            Text(loc.t("Automática", "Automatic")).tag(-1)
                            ForEach(Array(hardware.gpus.enumerated()), id: \.offset) { i, gpu in Text(gpu.name).tag(i) }
                        }
                        .labelsHidden().frame(width: 140, alignment: .trailing)
                    } else {
                        Text(hardware.gpus[0].name).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity, alignment: .trailing)
                    }
                }
            }
            settingRow(loc.t("Decodificar por bloques", "Decode in tiles"),
                       help: loc.t("Recomendado. Sin esto el decodificado aclara un fotograma de cada cuatro y el clip parpadea, y además pide hasta 16 GB en vez de 3.4. Cuesta un 26% del decodificado.",
                                   "Recommended. Without it the decode brightens every fourth frame and the clip flickers, and it asks for up to 16 GB instead of 3.4. It costs 26% of the decode.")) {
                Toggle("", isOn: $vaeTiling).labelsHidden().toggleStyle(.switch)
            }
            if model.components.contains(where: { $0.kind == .t5 }) {
                settingRow(loc.t("Codificador de texto", "Text encoder"),
                           help: loc.t("Q8_0 conserva mejor el prompt; Q4 ocupa 2 GB menos y carga antes. Automático usa el mejor que haya en la carpeta.",
                                       "Q8_0 follows the prompt better; Q4 is 2 GB smaller and loads sooner. Automatic uses the best one in the folder.")) {
                    Picker("", selection: $textEncoder) {
                        Text(loc.t("Automático", "Automatic")).tag("auto")
                        Text("Q8_0").tag("q8")
                        Text("Q4_K_M").tag("q4")
                    }
                    .labelsHidden().frame(width: 140, alignment: .trailing)
                }
            }
            loraBox
            if model.hasAudio {
                Label(loc.t("Este modelo genera también audio estéreo: el clip sale con su .wav junto a los fotogramas.",
                            "This model also generates stereo audio: the clip comes with a .wav next to the frames."),
                      systemImage: "waveform")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let warning = soundtrackWarning {
                Label(warning, systemImage: "music.note")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let warning = loraMismatchWarning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let warning = framesBeyondNative {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let recommended = VideoGenLimits.recommendedVRAMGB(model: model, frames: frames) {
                Label(loc.t("Esta configuración recomienda %@ GB de VRAM.",
                            "This configuration recommends %@ GB of VRAM.", "\(Int(recommended))"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else if vramFraction > 0.9 {
                Label(loc.t("Uso estimado: %@% de la VRAM.", "Estimated use: %@% of VRAM.",
                            "\(Int(vramFraction * 100))"), systemImage: "memorychip")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let perSegment = VideoGenLimits.estimatedSeconds(model: model, width: renderSize.width,
                                                               height: renderSize.height,
                                                               frames: frames, steps: steps) {
                let estimate = perSegment * segments
                Label(loc.t("Duración estimada: ~%@ en esta tarjeta (medido: %@ de muestreo y %@ de decodificado).",
                            "Estimated: ~%@ on this card (%@ sampling and %@ decoding, measured).",
                            VideoGenLimits.minutesText(estimate),
                            VideoGenLimits.minutesText(Int(VideoGenLimits.estimatedSamplingSeconds(model: model, width: renderSize.width, height: renderSize.height, frames: frames, steps: steps)) * segments),
                            VideoGenLimits.minutesText(Int(VideoGenLimits.decodeSeconds(for: model, width: renderSize.width, height: renderSize.height, frames: frames)) * segments)),
                      systemImage: "clock")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(modelNote).font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var dimensionsSummary: String {
        let seconds = String(format: "%.1f", clipSeconds * Double(max(1, segments)))
        var parts = [size.label,
                     loc.t("%@ 帧", "%@ frames", "\(frames)"),
                     "\(seconds) s"]
        if segments > 1 { parts.append("\(segments)×") }
        return parts.joined(separator: " · ")
    }

    private var renderSummary: String {
        var parts = [loc.t("%@ 步", "%@ steps", "\(steps)")]
        parts.append(seed >= 0 ? "\(loc.t("种子", "seed")) \(seed)" : loc.t("种子随机", "random seed"))
        if let name = loraSelection.keys.sorted().first {
            parts.append("\(loc.t("LoRA", "LoRA")) \(name)")
        }
        return parts.joined(separator: " · ")
    }

    /// Where the files land: set once, then folded away.
    private var outputFold: some View {
        FoldSection(loc.t("输出", "Output"),
                    systemImage: "folder",
                    summary: outputSummary,
                    expanded: $outputOpen,
                    showsDivider: true) {
            outputRow
        }
    }

    private var outputSummary: String {
        let trimmed = outputDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "~/toshllm/output" : (trimmed as NSString).abbreviatingWithTildeInPath
    }

    /// Ref2VA: reference pictures, clips and a soundtrack.
    ///
    /// One list and one "add" box. The box has two rows, like the usual: a menu
    /// that pulls from `~/toshllm/input` (everything the app has already
    /// adopted) and two upload buttons. Nothing is shown twice, no empty slots
    /// wait to be filled, and once every slot is full the box is gone.
    private var referenceRows: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(refImages.enumerated()), id: \.offset) { index, path in
                referenceCard(index: index, path: path)
            }
            ForEach(Array(refVideos.enumerated()), id: \.offset) { index, path in
                referenceVideoCard(index: index, path: path)
            }
            if !refAudio.isEmpty { referenceAudioCard }
            if let problem = refAudioIssueText {
                Label(problem, systemImage: "waveform.badge.exclamationmark")
                    .font(.caption2).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if referenceHasRoom { referencePicker }
            Text(loc.t("最多 %@ 张参考图、%@ 段参考视频和 1 段参考音频。提示词里按 <Picture 1>、<Video 1>、<Audio 1> 引用，编号就是这里的顺序；图片超过 6 张后每一步的显存会上涨。",
                        "Up to %@ references, %@ reference clips and one soundtrack. The prompt names them <Picture 1>, <Video 1>, <Audio 1> in the order listed here. Past 6 pictures the per-step memory grows.",
                        "\(VideoGenCatalog.maxReferences)", "\(ReferenceVideo.maxVideos)"))
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            if usesReferences {
                Label(loc.t("Con referencias, el primer y el último fotograma se ignoran: el motor no admite las dos cosas a la vez.",
                            "With references the first and last frame are ignored: the engine does not take both at once."),
                      systemImage: "info.circle")
                    .font(.caption2).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var referenceHasRoom: Bool {
        refImages.count < VideoGenCatalog.maxReferences
            || refVideos.count < ReferenceVideo.maxVideos
            || refAudio.isEmpty
    }

    /// One reference as a card: thumbnail, the <Picture N> the prompt uses, the
    /// size on disk, how it is fitted into the shot, the recognition line, and the
    /// order controls.
    private func referenceCard(index: Int, path: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ReferenceThumbnail(path: path)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    pictureBadge(path)
                    Text(URL(fileURLWithPath: path).lastPathComponent)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .contentShape(Rectangle())
                        .onTapGesture { pickRefImage(replacing: index) }
                        .help(loc.t("Cambiar esta imagen", "Replace this image"))
                    Spacer(minLength: 4)
                }
                HStack(spacing: 8) {
                    if let size = ReferenceProbe.pixels(path) {
                        Text("\(Int(size.width))×\(Int(size.height))")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.tertiary)
                    }
                    referenceFitMenu(path)
                }
                if let slot = referenceSlots.first(where: { $0.path == path && $0.kind == .reference }) {
                    captionRow(slot)
                }
            }
            orderControls(index: index, count: refImages.count) {
                refImages.remove(at: index)
            }
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 8).fill(WorkspaceStyle.surface))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WorkspaceStyle.border))
    }

    /// Crop or keep: a wide landscape cropped to a 16:9 shot loses both ends,
    /// while a portrait used for identity loses nothing to a crop. 同类产品 puts
    /// the same choice on the card ("Match generation size"); here it is two
    /// words instead of a dropdown of pixel counts.
    private func referenceFitMenu(_ path: String) -> some View {
        let whole = refFits[path] ?? false
        return Menu {
            Button {
                refFits[path] = false
            } label: {
                Label(loc.t("裁切到镜头比例", "Crop to the shot"),
                      systemImage: whole ? "" : "checkmark")
            }
            Button {
                refFits[path] = true
            } label: {
                Label(loc.t("保留完整画面（加黑边）", "Keep the whole picture (letterbox)"),
                      systemImage: whole ? "checkmark" : "")
            }
        } label: {
            HStack(spacing: 3) {
                Text(whole ? loc.t("完整画面", "whole") : loc.t("裁切到镜头", "cropped"))
                Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(loc.t("裁切：铺满镜头，多出来的部分切掉。完整：整张图缩进镜头，空的地方补黑边。",
                    "Crop: fill the shot and cut the overflow. Whole: fit the entire picture and letterbox the rest."))
    }

    private func orderControls(index: Int, count: Int, remove: @escaping () -> Void) -> some View {
        HStack(spacing: 5) {
            VStack(spacing: 4) {
                Button { moveReference(index, by: -1) } label: { Image(systemName: "chevron.up") }
                    .font(.system(size: 9, weight: .bold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .opacity(index == 0 ? 0.3 : 1)
                    .disabled(index == 0)
                    .help(loc.t("Subir: cambia el número <Picture N>.", "Move up: renumbers <Picture N>."))
                Button { moveReference(index, by: 1) } label: { Image(systemName: "chevron.down") }
                    .font(.system(size: 9, weight: .bold))
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .opacity(index == count - 1 ? 0.3 : 1)
                    .disabled(index == count - 1)
                    .help(loc.t("Bajar: cambia el número <Picture N>.", "Move down: renumbers <Picture N>."))
            }
            Button(action: remove) { Image(systemName: "xmark") }
                .font(.system(size: 9, weight: .bold))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(loc.t("Quitar", "Remove"))
        }
    }

    /// Reference clips: motion, camera and look, numbered `<Video 1..n>` after
    /// the pictures.
    private func referenceVideoCard(index: Int, path: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            if let poster = ReferenceVideo.poster(in: ReferenceVideo.cacheFolder(for: path)) {
                ReferenceThumbnail(path: poster)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.10))
                    if videoCutting.contains(path) {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "film").font(.system(size: 12)).foregroundStyle(.tertiary)
                    }
                }
                .frame(width: 46, height: 46)
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(WorkspaceStyle.border))
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("<Video \(index + 1)>")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.appAccent)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.appAccent.opacity(0.12), in: Capsule())
                        .fixedSize()
                    Text(URL(fileURLWithPath: path).lastPathComponent)
                        .font(.system(size: 11))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                }
                Text(videoCutting.contains(path)
                     ? loc.t("Cortando fotogramas…", "Cutting frames…")
                     : loc.t("%@ fotogramas del clip completo", "%@ frames from the whole clip", "\(ReferenceVideo.frameCount)"))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
            Button { refVideos.remove(at: index) } label: { Image(systemName: "xmark") }
                .font(.system(size: 9, weight: .bold))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(loc.t("Quitar vídeo", "Remove video"))
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 8).fill(WorkspaceStyle.surface))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WorkspaceStyle.border))
    }

    private var referenceAudioCard: some View {
        HStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(Color.secondary.opacity(0.10))
                Image(systemName: "waveform").font(.system(size: 13)).foregroundStyle(.tertiary)
            }
            .frame(width: 46, height: 46)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(WorkspaceStyle.border))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text("<Audio 1>")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.appAccent)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.appAccent.opacity(0.12), in: Capsule())
                        .fixedSize()
                    Text(URL(fileURLWithPath: refAudio).lastPathComponent)
                        .font(.system(size: 11))
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                }
                Text(loc.t("条件化节奏、氛围与生成的音频", "Conditions pacing, mood and the generated audio"))
                    .font(.system(size: 10)).foregroundStyle(.tertiary)
            }
            Button { refAudio = "" } label: { Image(systemName: "xmark") }
                .font(.system(size: 9, weight: .bold))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(loc.t("Quitar audio", "Remove audio"))
        }
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 8).fill(WorkspaceStyle.surface))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(WorkspaceStyle.border))
    }

    /// The dashed "add" box: a gallery menu on top, the two upload buttons under
    /// it, both rows inside one border so the panel reads as one control.
    private var referencePicker: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !refImages.isEmpty || !refVideos.isEmpty || !refAudio.isEmpty {
                Text(loc.t("Añadir referencia", "Add reference"))
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                galleryMenu
                Divider().padding(.vertical, 5)
                HStack(spacing: 0) {
                    Button { pickRefImage() } label: {
                        Label(loc.t("上传图片", "Upload image"), systemImage: "square.and.arrow.up")
                            .font(.system(size: 11))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(refImages.count >= VideoGenCatalog.maxReferences)
                    .help(loc.t("Quedan %@ huecos de imagen.", "%@ image slots left.",
                                "\(max(0, VideoGenCatalog.maxReferences - refImages.count))"))

                    Button { pickRefMedia() } label: {
                        Label(loc.t("上传视频或音频", "Upload video or audio"), systemImage: "square.and.arrow.up")
                            .font(.system(size: 11))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(refVideos.count >= ReferenceVideo.maxVideos && !refAudio.isEmpty)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(WorkspaceStyle.border, style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
        }
    }

    /// Files the app has already taken in, grouped by kind. A folder that exists
    /// but holds nothing is worth saying out loud; an empty menu looks broken.
    private var galleryMenu: some View {
        Menu {
            if refImages.count < VideoGenCatalog.maxReferences {
                Section(loc.t("图片", "Images")) {
                    let files = InputLibrary.files(kind: .image, limit: 12)
                    if files.isEmpty {
                        Text(loc.t("input/ 里还没有图片", "Nothing in input/ yet"))
                    }
                    ForEach(files, id: \.self) { url in
                        Button(url.lastPathComponent) { addRefImage(url) }
                    }
                }
            }
            if refVideos.count < ReferenceVideo.maxVideos {
                Section(loc.t("视频", "Videos")) {
                    let files = InputLibrary.files(kind: .video, limit: 12)
                    if files.isEmpty {
                        Text(loc.t("input/ 里还没有视频", "No videos in input/ yet"))
                    }
                    ForEach(files, id: \.self) { url in
                        Button(url.lastPathComponent) { addRefVideo(url) }
                    }
                }
            }
            if refAudio.isEmpty {
                Section(loc.t("音频", "Audio")) {
                    let files = InputLibrary.files(kind: .audio, limit: 12)
                    if files.isEmpty {
                        Text(loc.t("input/ 里还没有音频", "No audio in input/ yet"))
                    }
                    ForEach(files, id: \.self) { url in
                        Button(url.lastPathComponent) { refAudio = LibraryLayout.adoptInput(url.path) }
                    }
                }
            }
            Divider()
            Button(loc.t("打开 input 文件夹", "Open input folder")) {
                NSWorkspace.shared.activateFileViewerSelecting([LibraryLayout.input])
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "photo.stack")
                    .font(.system(size: 11))
                Text(loc.t("从图库选择…", "Choose from gallery…"))
                    .font(.system(size: 11))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7, weight: .bold))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .help(loc.t("Elige un archivo que ya esté en ~/toshllm/input。",
                    "Pick a file that is already in ~/toshllm/input."))
    }

    private func addRefImage(_ url: URL) {
        guard refImages.count < VideoGenCatalog.maxReferences else { return }
        let path = LibraryLayout.adoptInput(url.path)
        guard !refImages.contains(path) else { return }
        refImages.append(path)
    }

    private func addRefVideo(_ url: URL) {
        guard refVideos.count < ReferenceVideo.maxVideos else { return }
        let path = LibraryLayout.adoptInput(url.path)
        guard !refVideos.contains(path) else { return }
        refVideos.append(path)
        cutReferenceVideo(path)
    }

    /// One picker for both media kinds: the extension decides which slot the file
    /// lands in, so there is no third button that does nothing for most files.
    private func pickRefMedia() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .mpeg4Movie, .quickTimeMovie, .audio]
        panel.allowsMultipleSelection = true
        panel.directoryURL = LibraryLayout.input
        panel.prompt = loc.t("Usar", "Use")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            let ext = url.pathExtension.lowercased()
            if InputLibraryKind.video.extensions.contains(ext) {
                addRefVideo(url)
            } else if InputLibraryKind.audio.extensions.contains(ext), refAudio.isEmpty {
                refAudio = LibraryLayout.adoptInput(url.path)
            }
        }
    }

    /// Cutting is a second or two of AVFoundation work; doing it now means the
    /// card can show a poster (and a real error) before the run starts.
    private func cutReferenceVideo(_ path: String) {
        videoCutting.insert(path)
        Task {
            let prepared = await Task.detached(priority: .userInitiated) {
                try? ReferenceVideo.prepare(path)
            }.value
            videoCutting.remove(path)
            if prepared == nil {
                refVideos.removeAll { $0 == path }
            }
        }
    }

    private func moveReference(_ index: Int, by delta: Int) {
        let target = index + delta
        guard refImages.indices.contains(index), refImages.indices.contains(target) else { return }
        refImages.swapAt(index, target)
    }

    private var usesReferences: Bool {
        model.supportsReferences
            && (!refImages.isEmpty || !refAudio.isEmpty || !refVideos.isEmpty)
    }

    /// Where the clip lands. Empty keeps the default folder next to the models.
    private var outputRow: some View {
        // The path, not just the folder name: with two "video" folders on disk the
        // old label could not tell them apart.
        let path = outputDirectory.isEmpty
            ? "~/toshllm/video"
            : (outputDirectory as NSString).abbreviatingWithTildeInPath
        return VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(loc.t("Carpeta de salida", "Save to")).font(.caption)
                Spacer(minLength: 6)
                Button(loc.t("Elegir…", "Choose…")) { pickOutputDirectory() }
                    .font(.caption)
                if !outputDirectory.isEmpty {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: outputDirectory)]) } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(GlassIconButtonStyle())
                    .iconHelp(loc.t("Mostrar en Finder", "Reveal in Finder"))
                    Button { outputDirectory = "" } label: { Image(systemName: "arrow.uturn.backward.circle") }
                        .buttonStyle(GlassIconButtonStyle())
                        .iconHelp(loc.t("Volver a la carpeta predeterminada", "Back to the default folder"))
                }
            }
            Text(path)
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private var initImageRow: some View {
        VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
            // One slot for both "animate this still" and "this is what the scene
            // looks like": on H3 they are the same input, so two rows only made it
            // look like the model could pin a character's identity.
            Text(loc.t("Primer fotograma (imagen de referencia)",
                       "First frame (reference image)"))
                .font(.caption)
            pictureBadge(initImage)
                .help(loc.t("La imagen será el primer fotograma del vídeo. Se recorta al tamaño de generación antes de entrar en el motor.",
                            "The picture becomes the clip's first frame. It is cropped to the generation size before it reaches the engine."))
            Spacer(minLength: 6)
            // The clip itself is capped at the card's frame ceiling; this is the
            // only way to get real detail into the shot (see FirstFrameSheet).
            Button { showingFirstFrame = true } label: {
                Image(systemName: "photo.badge.plus")
            }
            .buttonStyle(GlassIconButtonStyle())
            .iconHelp(loc.t("Generar un fotograma con el motor de imagen y usarlo como primer fotograma.",
                            "Draw a still with the image engine and use it as the first frame."))
            Button(initImage.isEmpty ? loc.t("Elegir…", "Choose…")
                                     : URL(fileURLWithPath: initImage).lastPathComponent) { pickInitImage() }
                .font(.caption).lineLimit(1).truncationMode(.middle).frame(maxWidth: 150, alignment: .trailing)
            InputLibraryMenu(kind: .image) { initImage = $0.path }
            if !initImage.isEmpty {
                Button { initImage = "" } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(GlassIconButtonStyle())
                    .iconHelp(loc.t("Quitar imagen", "Remove image"))
            }
            if !initImageExists {
                Label(loc.t("Falta el archivo", "File is missing"), systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        if let note = scaledNote(initImage) { scalingCaption(note) }
        if let slot = referenceSlots.first(where: { $0.kind == .firstFrame }) {
            captionRow(slot)
        }
        }
    }

    /// H3 also takes the frame the clip must end on; with both frames set the
    /// model interpolates between them instead of inventing where to land.
    private var endImageRow: some View {
        VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
            Text(loc.t("Imagen final (flf2video)", "End image (flf2video)")).font(.caption)
            pictureBadge(endImage)
                .help(loc.t("Fotograma con el que debe terminar el clip. Si lo dejas vacío, el modelo lo inventa.",
                            "The frame the clip must end on. Left empty, the model makes one up."))
            Spacer(minLength: 6)
            Button(endImage.isEmpty ? loc.t("Elegir…", "Choose…")
                                    : URL(fileURLWithPath: endImage).lastPathComponent) { pickEndImage() }
                .font(.caption).lineLimit(1).truncationMode(.middle).frame(maxWidth: 150, alignment: .trailing)
            InputLibraryMenu(kind: .image) { endImage = $0.path }
            if !endImage.isEmpty {
                Button { endImage = "" } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(GlassIconButtonStyle())
                    .iconHelp(loc.t("Quitar imagen", "Remove image"))
            }
            if !endImageExists {
                Label(loc.t("Falta el archivo", "File is missing"), systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange)
            }
        }
        if let note = scaledNote(endImage) { scalingCaption(note) }
        if let slot = referenceSlots.first(where: { $0.kind == .lastFrame }) {
            captionRow(slot)
        }
        }
    }

    /// "4000×3000 → 864×480": the engine never sees the file as it sits on disk,
    /// so say what it will get. Nothing when the sizes already match, which is
    /// the common case for a continuation frame.
    private func scaledNote(_ path: String) -> String? {
        guard !path.isEmpty, size.width > 0, size.height > 0 else { return nil }
        guard let source = VideoInputImage.pixelSize(path) else { return nil }
        guard Int(source.width) != size.width || Int(source.height) != size.height else { return nil }
        return loc.t("输入 %@ → 生成 %@", "Input %@ → run %@",
                     "\(Int(source.width))×\(Int(source.height))",
                     "\(size.width)×\(size.height)")
    }

    private func scalingCaption(_ text: String) -> some View {
        Label(text, systemImage: "crop")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .labelStyle(.titleAndIcon)
    }

    private func settingRow<Content: View>(_ title: String, help: String = "",
                                           @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.callout)
            Spacer(minLength: 8)
            content()
        }
        .help(help)
    }

    @ViewBuilder private var footer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if gen.isBusy {
                Button(role: .cancel) { pool.cancelCurrent() } label: {
                    Label(loc.t("Cancelar", "Cancel"), systemImage: "stop.circle").frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            } else if sidebarMode == .create {
                Button {
                    server.releaseGPUForGeneration()
                    pool.generate(request)
                } label: {
                    Label(loc.t("Generar vídeo", "Generate video"), systemImage: "sparkles").frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true).controlSize(.large).disabled(!canSubmit)
            } else {
                Button { addToQueue() } label: {
                    Label(loc.t("Añadir a la cola", "Add to queue"), systemImage: "text.badge.plus").frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true).controlSize(.large).disabled(!canSubmit)
                HStack(spacing: 8) {
                    Text(loc.t("%@ pendientes", "%@ pending", "\(pool.queue.count)"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        if pool.queueActive {
                            pool.stopQueue()
                        } else {
                            // Rendering wants the whole card; the chat server restarts on demand.
                            server.releaseGPUForGeneration()
                            pool.startQueue()
                        }
                    } label: {
                        Label(pool.queueActive ? loc.t("Pausar", "Pause") : loc.t("Procesar", "Process"),
                              systemImage: pool.queueActive ? "pause.fill" : "play.fill")
                    }
                    .glassButton().disabled(pool.queue.isEmpty && !pool.queueActive)
                }
            }
            if let root = gen.resumable, gen.resumeTotal > gen.resumeCompleted {
                resumeRow(root)
            }
            if gen.fallbackAttempts > 0 {
                // The run only got going because it was narrowed: say so, and say
                // how, or the clip comes back at a different size than asked with
                // no explanation.
                Label(gen.fallbackOffloads
                      ? loc.t("Se quedó sin VRAM: se reintentó pasando los pesos a la memoria (%@).",
                              "Ran short of VRAM: retried with the weights streaming from memory (%@).",
                              gen.fallbackSize)
                      : loc.t("Se quedó sin VRAM: se reintentó más pequeño, a %@.",
                              "Ran short of VRAM: retried smaller, at %@.", gen.fallbackSize),
                      systemImage: "arrow.down.right.circle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .failed(let why) = gen.state, !why.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Label(failureText(why), systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.red)
                    if !gen.lastFailureLog.isEmpty {
                        ScrollView {
                            Text(gen.lastFailureLog)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 120)
                        .padding(6)
                        .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 6))
                        Button {
                            NSWorkspace.shared.open(gen.logURL)
                        } label: {
                            Label(loc.t("Ver el registro completo", "View the full log"),
                                  systemImage: "doc.text.magnifyingglass")
                                .font(.caption2)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
            } else if gen.decodeFellBack, case .done = gen.state {
                // The clip came out, but the engine needed smaller tiles: the card
                // is at its limit and the next bigger size or frame count may fail.
                Label(loc.t("El decodificado se quedó sin VRAM y el motor redujo los bloques. El vídeo es correcto, pero esta configuración está al límite de la tarjeta.",
                            "The decode ran out of VRAM and the engine reduced the tiles. The clip is fine, but this configuration is at the card's limit."),
                      systemImage: "memorychip")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(loc.t("La generación se ejecuta localmente. El tiempo depende del hardware.",
                       "Generation runs locally. Time depends on your hardware."))
                .font(.caption2).foregroundStyle(.tertiary)
            LibraryFootprintBar(folders: [
                (loc.t("Vídeo", "Video"), LibraryLayout.videos),
                (loc.t("Salida", "Output"), LibraryLayout.exports),
            ])
        }
    }

    private var request: VideoGenerationRequest {
        // Whatever the panel still holds, the engine only ever sees a size this
        // card can allocate and a frame count it can finish.
        let safeSize = VideoGenLimits.fits(size, on: vram)
            ? size : VideoGenLimits.defaultSize(for: model, vramGB: vram)
        return VideoGenerationRequest(modelName: model.name,
                               prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
                               negativePrompt: negativePrompt,
                               width: safeSize.width, height: safeSize.height,
                               frameCount: VideoGenLimits.runFrames(frames: frames, ceiling: frameCeiling,
                                                                    autoSplit: autoSplit),
                               steps: steps, seed: seed,
                               fps: model.fps, gpuIndex: gpuIndex, initImagePath: initImage,
                               endImagePath: endImage, refAudioPath: refAudio,
                               outputDirectory: outputDirectory, refImagePaths: refImages,
                               refVideoPaths: refVideos,
                               refImageFits: refImages.map { refFits[$0] ?? false },
                               segments: singleLongRun ? 1 : segments)
    }

    private func addToQueue() { guard canSubmit else { return }; pool.enqueue(request); prompt = "" }

    private var modelNote: String {
        let sizes = model.sizes.map(\.label).joined(separator: ", ")
        if model.nativeFrames > 0 {
            let seconds = String(format: "%.1f", VideoGenLimits.seconds(frames: model.nativeFrames, fps: model.fps))
            return loc.t("Resoluciones nativas: %@ · %@ fotogramas (%@ s) a %@ fps.",
                         "Native resolutions: %@ · %@ frames (%@ s) at %@ fps.",
                         sizes, "\(model.nativeFrames)", seconds, "\(model.fps)")
        }
        return loc.t("Resoluciones nativas: %@ · %@ fps.", "Native resolutions: %@ · %@ fps.", sizes, "\(model.fps)")
    }

    /// Which of H3's five modes the current inputs select.
    ///
    /// Kept separate from `h3Context` on purpose: the context asks for the roster,
    /// and the roster needs the mode. Letting one read the other made SwiftUI
    /// recurse until the stack guard fired (crash on opening the video tab).
    private var referenceVariant: H3Prompt.Variant {
        // A references-only checkpoint runs Ref2VA whether or not anything has
        // been attached yet: with an empty shelf it will refuse the run, so
        // calling that state T2VA described a mode this checkpoint cannot run.
        H3Prompt.variant(hasInit: !initImage.isEmpty,
                         hasEnd: !endImage.isEmpty,
                         hasRefs: !refImages.isEmpty || !refAudio.isEmpty || keyframesIsReferences)
    }

    /// Which of H3's five modes this panel is set up for, and how long the run
    /// will actually be — both go into the prompt so timing matches the clip.
    private var h3Context: VideoPromptExpander.Context {
        VideoPromptExpander.Context(variant: referenceVariant,
                                    duration: stitchedSeconds(segments),
                                    references: max(1, refImages.count),
                                    // A model without an audio track must not be
                                    // told to write sound into the prompt.
                                    hasAudio: model.hasAudio && !refAudio.isEmpty,
                                    model: model.name,
                                    roster: referenceSlots.map(\.rosterLine),
                                    referenceNotes: referenceNotes,
                                    // Hand the writer the actual pictures, not just
                                    // the one-line captions: the vision pass sees
                                    // the clothes, the light and the framing.
                                    pictures: referenceSlots.map(\.path))
    }

    private func templateText() -> String {
        let context = h3Context
        return H3Prompt.skeleton(context.variant, duration: context.duration,
                                 references: context.references, hasAudio: context.hasAudio,
                                 referenceNotes: referenceNotes)
    }

    /// The pictures this run will actually feed the engine, each with the
    /// `<Picture N>` the prompt has to use and, when known, what is in it.
    private var referenceSlots: [ReferenceSlot] {
        ReferenceRoster.slots(variant: referenceVariant, initImage: initImage,
                              endImage: endImage, refImages: refImages)
            .map { slot in
                var copy = slot
                copy.caption = referenceCaptions[slot.path] ?? ReferenceCaptioner.cached(slot.path)
                return copy
            }
    }

    /// Captions in reference order, for the skeleton's `<Subject N>` lines.
    private var referenceNotes: [String] {
        guard referenceVariant == .ref2va else { return [] }
        return referenceSlots.filter { $0.kind == .reference }.map { $0.caption ?? "" }
    }

    /// Which `<Picture N>` a path is, when it is one; keyframes and references
    /// share the numbering the prompt sees.
    private func pictureBadge(_ path: String) -> some View {
        Group {
            if let slot = referenceSlots.first(where: { $0.path == path }) {
                Text("<Picture \(slot.picture)>")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.appAccent)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Color.appAccent.opacity(0.12), in: Capsule())
                    .fixedSize()
                    .help(loc.t("Así se llama esta imagen en el prompt.",
                                "This is what the prompt calls this picture."))
            }
        }
    }

    /// "一位穿红风衣的女性" under the slot, or the button that asks the vision model.
    @ViewBuilder
    private func captionRow(_ slot: ReferenceSlot) -> some View {
        HStack(spacing: 6) {
            if captioning.contains(slot.path) {
                ProgressView().controlSize(.mini)
                Text(loc.t("正在识别画面…", "Reading the picture…"))
                    .font(.caption2).foregroundStyle(.secondary)
            } else if let caption = slot.caption, !caption.isEmpty {
                // Clicking the description writes "<Picture N>: <what it holds>"
                // into the prompt: the picture already told us what is in it, so
                // the sentence does not have to be typed again.
                Button { insertCaption(slot, caption) } label: {
                    Text(caption)
                        .font(.caption2).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.tail)
                }
                .buttonStyle(.plain)
                .help(loc.t("Es lo que leerá el que escribe el prompt: <Picture N> = esta imagen. Púlsalo para añadirlo a la descripción.",
                            "This is what the prompt writer is told: <Picture N> is this picture. Click to append it to the prompt."))
                Button { insertCaption(slot, caption) } label: {
                    Image(systemName: "text.append").font(.system(size: 9))
                }
                .buttonStyle(.plain).foregroundStyle(Color.appAccent)
                .iconHelp(loc.t("插入到提示词", "Append to prompt"))
                Button {
                    Task { await captionPicture(slot.path) }
                } label: {
                    Image(systemName: "arrow.clockwise").font(.system(size: 9))
                }
                .buttonStyle(.plain).foregroundStyle(.tertiary)
                .iconHelp(loc.t("Volver a reconocer", "Read it again"))
            } else {
                Button {
                    Task { await captionPicture(slot.path) }
                } label: {
                    Label(loc.t("识别画面", "Read picture"), systemImage: "eye")
                        .font(.caption2)
                }
                .buttonStyle(.plain).foregroundStyle(Color.appAccent)
                .help(loc.t("Con un modelo de visión local, para que el prompt sepa qué hay en <Picture N>.",
                            "With the local vision model, so the prompt knows what <Picture N> holds."))
            }
            Spacer(minLength: 0)
        }
    }

    /// Appends "<Picture N>: <what the picture holds>" to the prompt, once.
    /// A second click on the same picture does nothing, so the description does
    /// not grow a duplicate every time the row is clicked.
    private func insertCaption(_ slot: ReferenceSlot, _ caption: String) {
        prompt = PromptInsert.caption(caption, picture: slot.picture, into: prompt)
    }

    /// Asks the vision model what is in one picture and keeps the answer.
    private func captionPicture(_ path: String, quiet: Bool = false) async {
        guard !captioning.contains(path) else { return }
        captioning.insert(path)
        defer { captioning.remove(path) }
        let noModel = loc.t("没有视觉模型：装一个 Qwen3-VL 再试。",
                            "No vision model: install a Qwen3-VL first.")
        guard let alias = ReferenceCaptioner.visionModel(in: models.models) else {
            if !quiet { expandError = noModel }
            return
        }
        let ready = await server.ensureRunningForPromptWork()
        guard ready else {
            if !quiet {
                expandError = loc.t("本地服务器没启动起来，识别画面需要它。",
                                    "The local server would not start; reading pictures needs it.")
            }
            return
        }
        do {
            let text = try await ReferenceCaptioner.describe(path, port: chatPort, model: alias)
            referenceCaptions[path] = text
        } catch {
            if !quiet { expandError = error.localizedDescription }
        }
    }

    /// One sentence in, a full H3 prompt out, from the model the chat already has
    /// loaded. Runs off the main actor; the box is only replaced on success.
    private func expandPrompt() {
        let sentence = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, !expanding, !scriptBusy else { return }
        let context = h3Context
        let port = chatPort
        let noServer = loc.t("本地服务器没启动起来，扩写需要它来跑模型。",
                             "The local server would not start; expanding needs it to run the model.")
        expanding = true
        bootingExpander = true
        expandError = nil
        Task {
            let ready = await server.ensureRunningForPromptWork()
            await MainActor.run { bootingExpander = false }
            guard ready else {
                await MainActor.run {
                    expandError = noServer
                    expanding = false
                }
                return
            }
            do {
                let text = try await VideoPromptExpander.expand(sentence, port: port, context: context,
                                                               model: expanderChoice)
                await MainActor.run {
                    promptBeforeExpand = promptBeforeExpand ?? prompt
                    prompt = text
                    expanding = false
                }
            } catch {
                await MainActor.run {
                    expandError = error.localizedDescription
                    expanding = false
                }
            }
        }
    }

    /// Same sentence, but as a script: shots, timing, dialogue. Shown in a sheet so
    /// the user decides what reaches the prompt box.
    private func writeScript() {
        let sentence = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, !expanding, !scriptBusy else { return }
        let context = h3Context
        let port = chatPort
        let shots = max(1, min(6, scriptShots))
        let noServer = loc.t("本地服务器没启动起来，写剧本需要它来跑模型。",
                             "The local server would not start; writing a script needs it to run the model.")
        scriptBusy = true
        bootingExpander = true
        scriptError = nil
        Task {
            let ready = await server.ensureRunningForPromptWork()
            await MainActor.run { bootingExpander = false }
            guard ready else {
                await MainActor.run {
                    scriptError = noServer
                    scriptBusy = false
                }
                return
            }
            do {
                let made = try await VideoPromptExpander.script(sentence, port: port,
                                                               context: context, shots: shots,
                                                               model: expanderChoice)
                await MainActor.run {
                    script = made
                    showScript = true
                    scriptBusy = false
                }
            } catch {
                await MainActor.run {
                    scriptError = error.localizedDescription
                    scriptBusy = false
                }
            }
        }
    }

    private var loraNames: [String] { VideoLoraLibrary.all(in: models) }
    /// On, present on disk, and trained for the model that is selected: the
    /// stored setting keeps the others so switching back restores them.
    private var loraSelection: [String: Double] {
        // Drop entries whose file is gone (a converted LoRA renamed, an upstream
        // diffusers file moved into a subfolder): sd-cli would fail on load.
        let present = Set(loraNames)
        return Dictionary(VideoLoraLibrary.parse(lorasRaw)
                              .filter { present.contains($0.name) && VideoLoraLibrary.fits($0.name, model: model) }
                              .map { ($0.name, $0.weight) },
                          uniquingKeysWith: { first, _ in first })
    }

    /// On, on disk, but belonging to another base model.
    private var ignoredLoras: [String] {
        let present = Set(loraNames)
        return VideoLoraLibrary.parse(lorasRaw).map(\.name)
            .filter { present.contains($0) && !VideoLoraLibrary.fits($0, model: model) }
    }

    private func setLora(_ name: String, enabled: Bool) {
        var items = VideoLoraLibrary.parse(lorasRaw)
        items.removeAll { $0.name == name }
        if enabled { items.append((name, 1.0)) }
        lorasRaw = VideoLoraLibrary.serialize(items)
    }

    private func setWeight(_ name: String, _ weight: Double) {
        var items = VideoLoraLibrary.parse(lorasRaw)
        guard let index = items.firstIndex(where: { $0.name == name }) else { return }
        items[index] = (name, weight)
        lorasRaw = VideoLoraLibrary.serialize(items)
    }

    /// The preset the current LoRA, step count, size and canvas add up to, or
    /// nil once the user moves any of them.
    private var qualityPreset: VideoQualityPreset? {
        VideoQualityPreset.matching(loraNames: loraSelection.keys.sorted(),
                                    steps: steps, sizeLabel: sizeLabel, canvas: canvasScale)
    }

    private func apply(_ preset: VideoQualityPreset) {
        if preset.applies(loraNames) {
            lorasRaw = VideoLoraLibrary.serialize([(preset.lora, 1.0)])
        }
        steps = preset.steps
        canvasScale = preset.canvas
        if model.sizes.contains(where: { $0.label == preset.sizeLabel }) {
            sizeLabel = preset.sizeLabel
        }
    }

    /// Quality is set by three things that have to agree — the adapter, the step
    /// count it was trained for, and the size — so they are offered as one choice
    /// instead of three. Measured: 4 steps gives a soft blob, 8 steps at 1024x576
    /// the crisp frame, for 278 s a clip instead of 132 s.
    private var qualityPresetRow: some View {
        settingRow(loc.t("Calidad", "Quality"),
                   help: loc.t("Rápido: LoRA de 4 pasos a 864x480 (~132 s). Calidad: LoRA de 8 pasos a 1024x576 (~278 s), la misma idea mucho más nítida. Toca cualquier ajuste y pasa a Personalizado.",
                               "Fast: the 4-step LoRA at 864x480 (~132 s). Quality: the 8-step LoRA at 1024x576 (~278 s), the same idea far sharper. Touch any setting and it reads Custom.")) {
            Menu {
                ForEach(VideoQualityPreset.all) { preset in
                    Button {
                        apply(preset)
                    } label: {
                        Text(preset.title(loc.isSpanish))
                    }
                    .disabled(!preset.applies(loraNames))
                }
            } label: {
                HStack(spacing: 6) {
                    Text(qualityPreset?.title(loc.isSpanish) ?? loc.t("Personalizado", "Custom"))
                        .font(.caption)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                .frame(width: 140, alignment: .leading)
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
    }

    /// LoRAs live in their own folder; the app only tags the prompt and points
    /// the engine at the folder, so adding one is a file copy, not a reinstall.
    private var loraBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("LoRA", systemImage: "square.stack.3d.up")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    NSWorkspace.shared.open(VideoLoraLibrary.folder(in: models))
                } label: {
                    Label(loc.t("Abrir carpeta", "Open folder"), systemImage: "folder")
                        .font(.caption2)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
            }
            if loraNames.isEmpty {
                Text(loc.t("Deja archivos .safetensors en %@ y aparecerán aquí.",
                           "Drop .safetensors files into %@ and they show up here.",
                           VideoLoraLibrary.folder(in: models).path))
                    .font(.caption2).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                // A dropdown instead of a checkbox list: with a dozen adapters the
                // sidebar turned into a wall of switches.
                Menu {
                    ForEach(loraNames, id: \.self) { name in
                        // Shown but disabled: "why is it still there" is a fair
                        // question, and hiding it would look like a bug.
                        Toggle(isOn: Binding(get: { loraSelection[name] != nil },
                                             set: { setLora(name, enabled: $0) })) {
                            Text(VideoLoraLibrary.fits(name, model: model)
                                 ? name
                                 : name + loc.t(" (otro modelo)", " (other model)"))
                        }
                        .disabled(!VideoLoraLibrary.fits(name, model: model))
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(loraSelection.isEmpty
                             ? loc.t("Ninguno", "None")
                             : loraSelection.keys.sorted().joined(separator: ", "))
                            .font(.caption).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize(horizontal: false, vertical: true)

                ForEach(loraSelection.keys.sorted(), id: \.self) { name in
                    HStack(spacing: 6) {
                        Text(name).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 4)
                        Stepper(String(format: "%.1f", loraSelection[name] ?? 1),
                                value: Binding(get: { loraSelection[name] ?? 1 },
                                               set: { setWeight(name, $0) }),
                                in: 0...2, step: 0.1)
                            .font(.caption.monospacedDigit())
                    }
                }
            }
            if !ignoredLoras.isEmpty {
                // Kept in the setting on purpose: switching back to H3 should
                // find its adapter still ticked, without touching Wan's run.
                Text(loc.t("Ignorado por %@: %@. Un LoRA solo vale para el modelo con el que se entrenó.",
                           "Ignored by %@: %@. A LoRA only applies to the model it was trained on.",
                           model.name, ignoredLoras.joined(separator: ", ")))
                    .font(.caption2).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !loraSelection.isEmpty {
                // Measured on this card: 4 steps is where the picture turns to
                // mush, 8 is where it becomes a photograph. Say so instead of
                // leaving the step count to the LoRA's marketing name.
                Text(loc.t("Pasos del LoRA: 4 pasos son muy pocos aquí (imagen blanda). El de 8 pasos a 1024x576 es la opción nítida.",
                           "LoRA step count: 4 steps is too few here (soft image). The 8-step one at 1024x576 is the sharp option."))
                    .font(.caption2).foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .background(WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: 8))
    }

    /// The model only knows the resolution it was trained on; asking for less
    /// costs 60% of the pixels and gives back a soft picture that no step count
    /// recovers. Worth saying out loud instead of letting it read as a bad model.
    /// What the run will actually do with the canvas, for the note under the picker.
    private var canvasRender: VideoInnerCanvas.Plan? {
        VideoInnerCanvas.plan(target: size, scale: canvasScale)
    }

    private var sizeBelowNative: String? {
        let landscape = model.sizes.filter { !$0.isPortrait }
        guard let native = (landscape.isEmpty ? model.sizes : landscape).max(by: { $0.megapixels < $1.megapixels }),
              Double(size.megapixels) < Double(native.megapixels) * 0.85 else { return nil }
        return loc.t("Por debajo del tamaño nativo del modelo (%@): el detalle sale más blando.",
                     "Below the model's native size (%@): detail comes back softer.",
                     native.label)
    }

    /// Smallest preset that still covers the picked track; nil without one.
    private var framesMatchingSoundtrack: Int? {
        guard refAudioSeconds > 0 else { return nil }
        let wanted = Int((refAudioSeconds * Double(model.fps)).rounded())
        let presets = model.framePresets
        return presets.first { $0 >= wanted } ?? presets.last
    }

    /// The clip's own length, in seconds: frames / fps.
    /// The most frames one clip may carry here; Int.max when nothing binds.
    private var frameCeiling: Int { VideoGenLimits.frameCeiling(for: model, vramGB: vram) }

    /// A length past the card's ceiling with auto-split off: it goes to the
    /// engine as one run, so the segment count has to be 1 or the pool would
    /// launch N runs of that same long clip.
    private var singleLongRun: Bool {
        VideoGenLimits.isSingleLongRun(frames: frames, ceiling: frameCeiling, autoSplit: autoSplit)
    }

    /// Whether this model can continue a clip from the previous segment, which
    /// is the only way to go past the per-segment ceiling.
    private var canStackSegments: Bool { model.supportsI2V || model.supportsReferences }

    /// The frame picker speaks in the length the user wants, not in the length
    /// one segment can hold: picking 124 on a 22-frame ceiling keeps 124 as the
    /// goal and turns it into 7 segments of 22.
    private var frameChoice: Binding<Int> {
        Binding(get: { framesAsked ?? frames },
                set: { count in
                    guard count > frameCeiling, canStackSegments, autoSplit else {
                        framesAsked = nil
                        frames = count
                        segments = 1
                        return
                    }
                    let ceilingFrames = VideoGenLimits.defaultFrames(for: model, vramGB: vram)
                    let fade = VideoGenerator.seamFadeFrames(ceilingFrames)
                    let needed = VideoGenLimits.segmentsToReach(frames: count,
                                                               segmentFrames: ceilingFrames,
                                                               fade: fade)
                    frames = ceilingFrames
                    segments = min(12, max(1, needed))
                    framesAsked = count
                })
    }

    /// A stored size that does not fit this card (a 20 GB one picked on a
    /// bigger machine, or left over from before) must not reach the engine: it
    /// aborts asking for a 9-11 GB graph buffer.
    private func clampSizeToCard() {
        if !VideoGenLimits.fits(size, on: vram) {
            sizeLabel = VideoGenLimits.defaultSize(for: model, vramGB: vram).label
        }
    }

    /// A stored 56-frame choice from another model (or a bigger card) must not
    /// reach the engine on this one: it trips the Metal watchdog at step 2.
    ///
    /// It must not be thrown away either. Picking 124 frames on Wan and then
    /// switching to H3 used to silently become 22 frames — under one second,
    /// which reads as "the frame count did nothing". Since a segment cannot
    /// carry more than the ceiling, the asked-for length is kept by stacking
    /// segments instead: 124 frames becomes 7 × 22 with the seams overlapped.
    private func clampFramesToCard() {
        let ceiling = frameCeiling
        // Auto-split off: the length is the user's call, not the card's. Nothing
        // is rewritten, and `request` hands the engine those frames as they are.
        guard autoSplit, frames > ceiling else { return }
        let asked = frames
        frames = VideoGenLimits.defaultFrames(for: model, vramGB: vram)
        guard model.supportsI2V || model.supportsReferences else { return }
        let fade = VideoGenerator.seamFadeFrames(frames)
        let needed = VideoGenLimits.segmentsToReach(frames: asked, segmentFrames: frames, fade: fade)
        segments = min(12, max(1, needed))
        framesAsked = segments > 1 ? asked : nil
    }

    private var clipSeconds: Double { VideoGenLimits.seconds(frames: frames, fps: model.fps) }

    /// Length of a stitched run: every extra segment adds its frames minus the
    /// ones the seam dissolves into the previous clip.
    private func stitchedSeconds(_ count: Int) -> Double {
        let fade = VideoGenerator.seamFadeFrames(frames)
        let total = frames + (count - 1) * (frames - fade)
        return VideoGenLimits.seconds(frames: total, fps: model.fps)
    }

    /// Ref2VA takes the music as a conditioning signal, but the engine still emits
    /// exactly frames/fps of audio. Saying so avoids "my 30 s track came out as 2 s".
    private var soundtrackWarning: String? {
        guard !refAudio.isEmpty, refAudioSeconds > 0 else { return nil }
        let clip = clipSeconds
        let track = refAudioSeconds
        if track > clip * 1.15 {
            return loc.t("La música dura %@ y el clip %@: solo se usará el principio. Sube los fotogramas para igualarla.",
                         "The track is %@ but the clip is %@: only the beginning is used. Raise the frame count to match.",
                         String(format: "%.1fs", track), String(format: "%.1fs", clip))
        }
        if track < clip * 0.85 {
            return loc.t("La música dura %@ y el clip %@: el final sonará sin música.",
                         "The track is %@ but the clip is %@: the tail plays without music.",
                         String(format: "%.1fs", track), String(format: "%.1fs", clip))
        }
        return nil
    }

    /// A H3 Turbo adapter applied to Wan (or the reverse) loads without error and
    /// quietly ruins the clip; the names are the only signal available.
    private var loraMismatchWarning: String? {
        let picked = loraSelection.keys
        guard !picked.isEmpty else { return nil }
        let h3Model = model.supportsReferences || model.hasAudio
        let h3Loras = picked.filter { $0.lowercased().contains("h3") }
        if !h3Model && !h3Loras.isEmpty {
            return loc.t("Hay LoRAs de H3 seleccionadas pero el modelo no es H3.",
                         "H3 LoRAs are selected but the model is not H3.")
        }
        if h3Model && h3Loras.isEmpty {
            return loc.t("Este modelo es H3 y ninguna de las LoRAs seleccionadas lo es: el resultado puede salir mal.",
                         "This model is H3 and none of the selected LoRAs are: the result may come out wrong.")
        }
        return nil
    }

    /// Past what the model was trained on the motion drifts, which reads as an app bug.
    private var framesBeyondNative: String? {
        guard model.nativeFrames > 0, frames > model.nativeFrames else { return nil }
        return loc.t("Por encima de los %@ fotogramas que aprendió el modelo: el movimiento puede irse. Es límite del modelo, no de la app.",
                     "Past the %@ frames the model learned: the motion may drift. That is the model's limit, not the app's.",
                     "\(model.nativeFrames)")
    }

    private var installBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.components) { component in
                let present = componentPresent(component)
                HStack(spacing: 8) {
                    Image(systemName: present ? "checkmark.circle.fill" : "circle.dashed")
                        .foregroundStyle(present ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(component.label(loc.isSpanish)).font(.caption)
                        // The file the recipe will actually pass, not the catalog
                        // default: with two umt5 copies on disk they differ.
                        Text(models.componentPath(component).lastPathComponent)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if let item = models.imageDownload(fileName: component.fileName) {
                        InlineDownloadProgress(item: item)
                    } else if !present {
                        Text(String(format: "%.1f GB", component.sizeGB))
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            Button {
                for component in model.components where !componentPresent(component) {
                    models.downloadImageComponent(urlString: component.urlString, fileName: component.fileName)
                }
            } label: {
                Label(loc.t("Descargar componentes", "Download components"), systemImage: "arrow.down.circle")
                    .frame(maxWidth: .infinity)
            }
            .glassButton()
            .help(loc.t("Solo descarga lo que falte: el codificador de texto es común a los Wan, así que cambiar entre ellos no vuelve a bajarlo.",
                        "Downloads only what is missing: the Wan models share a text encoder, so switching between them does not fetch it again."))
        }
        .padding(10)
        .background(WorkspaceStyle.inset, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(WorkspaceStyle.border))
    }

    private func componentPresent(_ component: ImageGenComponent) -> Bool {
        models.hasComponent(component)
    }
    private func failureText(_ why: String) -> String {
        switch why {
        case "OOM": return loc.t("Sin VRAM. Reduce la resolución o los fotogramas.", "Out of VRAM. Lower the resolution or frame count.")
        case "TIMEOUT": return loc.t("La GPU agotó el tiempo. Reduce la resolución o los fotogramas.", "The GPU timed out. Lower the resolution or frame count.")
        case VideoGenerator.cancelledMessage: return loc.t("Cancelado", "Cancelled")
        case VideoGenerator.noFramesMessage:
            return loc.t("El motor no escribió ningún fotograma. Mira el registro para ver dónde se detuvo.",
                         "The engine wrote no frames at all. Check the log to see where it stopped.")
        default:
            if let path = VideoGenerator.unwritablePath(in: why) {
                return loc.t("No se puede escribir en %@.", "Cannot write to %@.", path)
            }
            return why
        }
    }
    private func pickInitImage() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.png, .jpeg]; panel.allowsMultipleSelection = false
        panel.directoryURL = LibraryLayout.input
        if panel.runModal() == .OK, let url = panel.url { initImage = LibraryLayout.adoptInput(url.path) }
    }

    private func pickEndImage() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.png, .jpeg]; panel.allowsMultipleSelection = false
        panel.directoryURL = LibraryLayout.input
        if panel.runModal() == .OK, let url = panel.url { endImage = LibraryLayout.adoptInput(url.path) }
    }

    /// Picking adds to the end of the list, or replaces one entry in place so its
    /// <Picture N> keeps its meaning in the prompt.
    private func pickRefImage(replacing index: Int? = nil) {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.png, .jpeg]
        panel.allowsMultipleSelection = index == nil
        panel.directoryURL = LibraryLayout.input
        panel.prompt = loc.t("Usar imagen", "Use image")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let paths = panel.urls.map { LibraryLayout.adoptInput($0.path) }
        if let index, index < refImages.count {
            refImages[index] = paths[0]
        } else {
            refImages.append(contentsOf: paths)
            refImages = Array(refImages.prefix(VideoGenCatalog.maxReferences))
        }
    }

    private func pickRefAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.wav, .mp3, .audio, .mpeg4Audio]
        panel.allowsMultipleSelection = false
        panel.directoryURL = LibraryLayout.input
        if panel.runModal() == .OK, let url = panel.url { refAudio = LibraryLayout.adoptInput(url.path) }
    }

    /// The finished segments are already sampled and paid for; only the missing
    /// ones are left, so the offer is one button and no confirmation.
    @ViewBuilder
    private func resumeRow(_ root: URL) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
            Text(loc.t("Esta tirada quedó a medias (%@ de %@ segmentos hechos).",
                       "This run stopped partway (%@ of %@ segments done).",
                       "\(gen.resumeCompleted)", "\(gen.resumeTotal)"))
                .font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Button {
                server.releaseGPUForGeneration()
                gen.resume(from: root, models: models)
            } label: {
                Label(loc.t("Continuar desde el segmento %@ de %@",
                            "Resume from segment %@ of %@",
                            "\(gen.resumeCompleted + 1)", "\(gen.resumeTotal)"),
                      systemImage: "play.circle")
                    .font(.caption)
            }
            .glassButton().controlSize(.small)
            Button {
                gen.resumable = nil
            } label: {
                Image(systemName: "xmark").font(.caption2)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }

    private func pickOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.canCreateDirectories = true; panel.prompt = loc.t("Usar esta carpeta", "Use this folder")
        if panel.runModal() == .OK, let url = panel.url { outputDirectory = url.path }
    }

    /// After a crash or a relaunch, the finished segments of an unfinished run are
    /// still on disk: offer to pick the newest one up instead of starting over.
    private func offerResumeIfAny() {
        guard gen.resumable == nil, !gen.isBusy else { return }
        var roots = [models.videoOutputDirectory]
        let custom = outputDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if !custom.isEmpty { roots.append(URL(fileURLWithPath: custom, isDirectory: true)) }
        guard let found = VideoResumeState.findResumable(in: roots) else { return }
        gen.resumable = found.root
        gen.resumeCompleted = found.state.completed
        gen.resumeTotal = found.state.segments
    }
}

// MARK: - Detail

struct VideoCanvas: View {
    @ObservedObject var pool: VideoGenPool
    @EnvironmentObject var loc: Localizer
    @AppStorage(SettingsKeys.videoGPU) private var gpuIndex = -1
    @AppStorage(SettingsKeys.videoUpscaleModel) private var upscaleModel = VideoUpscaler.Option.fast.rawValue
    @State private var selectedID: GeneratedVideo.ID?
    @StateObject private var upscaler = VideoUpscaler()

    private var selected: GeneratedVideo? {
        pool.gallery.first(where: { $0.id == selectedID }) ?? pool.gallery.first
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                detailTabPicker
                Spacer()
            }
            .frame(minHeight: 38)
            if pool.section == .videos { videos } else {
                VideoQueueView(pool: pool) { result in selectedID = result.id; pool.section = .videos }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .buttonStyle(GlassPillButtonStyle())
        .onAppear { selectedID = pool.gallery.first?.id }
        .onChange(of: pool.gallery.map(\.id)) { _, _ in selectedID = pool.gallery.first?.id }
    }

    private var detailTabPicker: some View {
        HStack(spacing: 3) {
            detailTabButton(.videos, title: loc.t("Vídeos", "Videos"),
                            systemImage: "play.rectangle.on.rectangle")
            detailTabButton(.queue,
                            title: pool.queue.isEmpty
                                ? loc.t("Cola", "Queue")
                                : loc.t("Cola %@", "Queue %@", "\(pool.queue.count)"),
                            systemImage: "list.bullet.rectangle")
        }
        .padding(3)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(0.08)))
        .fixedSize()
    }

    private func detailTabButton(_ section: VideoStudioSection, title: String,
                                 systemImage: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { pool.section = section }
        } label: {
            Label(title, systemImage: systemImage)
                .font(.callout.weight(pool.section == section ? .semibold : .medium))
                .foregroundStyle(pool.section == section ? Color.white : Color.secondary)
                .frame(width: 118, height: 30)
                .background(pool.section == section ? Color.appAccent : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(pool.section == section ? .isSelected : [])
    }

    @ViewBuilder private var videos: some View {
        if !VideoGenerator.engineInstalled {
            centeredState(icon: "exclamationmark.triangle", title: loc.t("Motor de vídeo no disponible", "Video engine unavailable"),
                          detail: loc.t("Instala o compila el motor de generación para crear vídeos.", "Install or build the generation engine to create videos."), color: .orange)
        } else if pool.gallery.isEmpty {
            if pool.generator.isBusy { generationCanvas } else {
                centeredState(icon: "play.rectangle.on.rectangle", title: loc.t("Crea tu primer vídeo", "Create your first video"),
                              detail: loc.t("Elige un modelo, describe la escena y pulsa Generar.", "Choose a model, describe the scene, and press Generate."))
            }
        } else {
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 16) {
                    hero
                    if geometry.size.width >= 760 { gallery.frame(width: min(300, max(230, geometry.size.width * 0.26))) }
                }
            }
        }
    }

    private var generationCanvas: some View {
        VStack(spacing: 18) {
            Image(systemName: "film.stack").font(.system(size: 42, weight: .light)).foregroundStyle(.tertiary)
            VideoGenerationProgressCard(gen: pool.generator, compact: false)
                .frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceStyle.canvas, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(WorkspaceStyle.border))
    }

    private var hero: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                if let selected { VideoPlaybackView(result: selected).id(selected.id).padding(12) }
                if pool.generator.isBusy { VideoGenerationProgressCard(gen: pool.generator, compact: true).padding(16) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity).background(WorkspaceStyle.canvas)
            if let selected { resultFooter(selected) }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(WorkspaceStyle.border))
    }

    private var gallery: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.flexible())], spacing: 10) {
                if pool.generator.isBusy { VideoGenerationThumbnail(gen: pool.generator) }
                ForEach(pool.gallery) { result in
                    VideoResultThumbnail(result: result, selected: result.id == selected?.id) { selectedID = result.id }
                }
            }
            .padding(2)
        }
    }

    private func resultFooter(_ result: GeneratedVideo) -> some View {
        HStack(spacing: 12) {
            Circle().fill(.green).frame(width: 9, height: 9)
            Text(loc.t("Generado en %@s", "Generated in %@s", "\(result.duration)"))
                .font(.caption.weight(.medium)).foregroundStyle(.green)
            Text("\(result.width) × \(result.height) · \(result.frameCount)f · \(result.fps) fps")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let record = result.record ?? result.folderURL.flatMap(VideoRunRecord.read(from:)),
               record.modelIsAvailable {
                Button { pool.rerun(record.request(gpuIndex: gpuIndex)) } label: {
                    Label(loc.t("Mismos ajustes", "Same settings"), systemImage: "arrow.clockwise")
                }
                .iconHelp(loc.t("Repite este vídeo con la misma semilla y ajustes.",
                                "Runs this clip again with the same seed and settings."))
                Button { pool.restore(record) } label: {
                    Label(loc.t("Reutilizar parámetros", "Reuse parameters"), systemImage: "square.and.pencil")
                }
                .iconHelp(loc.t("Devuelve al panel el prompt, las referencias y los ajustes de este vídeo, sin generar: cambia lo que quieras y vuelve a lanzarlo.",
                                "Puts this clip's prompt, references and settings back in the panel without generating, so you can change something and run it again."))
            }
            Button { exportMP4(result) } label: { Label(loc.t("Guardar", "Save"), systemImage: "square.and.arrow.down") }
            upscaleButton(result)
            Button { reveal(result) } label: { Label(loc.t("Mostrar en Finder", "Reveal in Finder"), systemImage: "folder") }
        }
        .controlSize(.small).padding(.horizontal, 16).padding(.vertical, 12)
        .overlay(alignment: .top) { Divider() }
    }

    /// ESRGAN over every frame, then the mp4 is remuxed with the same audio.
    /// Two models: a native 2x that is ~20% faster and a 4x-then-halved one that
    /// keeps a little more contrast.
    @ViewBuilder private func upscaleButton(_ result: GeneratedVideo) -> some View {
        if upscaler.isBusy && upscaler.clipID == result.id {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(loc.t("Ampliando %@/%@", "Upscaling %@/%@", "\(upscaler.done)", "\(upscaler.total)"))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                Button(loc.t("Cancelar", "Cancel")) { upscaler.cancel() }
                    .font(.caption)
            }
        } else {
            // Model on the left, action on the right: the old label-only menu hid
            // the choice, and "Upscale ×2" read as if it were the model name.
            Picker(loc.t("Modelo de ampliación", "Upscale model"), selection: $upscaleModel) {
                ForEach(VideoUpscaler.Option.allCases) { option in
                    Text(option.shortLabel(loc.isSpanish)).tag(option.rawValue)
                }
            }
            .labelsHidden().pickerStyle(.menu)
            .frame(width: 122)
            .disabled(upscaler.isBusy || pool.generator.isBusy)
            .iconHelp(loc.t("Modelo ESRGAN para ampliar cada fotograma.",
                            "ESRGAN model used for every frame."))
            Button { upscale(result, option: upscaleOption) } label: {
                Label(loc.t("Ampliar", "Upscale"), systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .disabled(upscaler.isBusy || pool.generator.isBusy)
            .iconHelp(loc.t("Reescala cada fotograma con ESRGAN y lo reempaqueta con el audio.",
                            "Runs ESRGAN on every frame and remuxes with the audio."))
            switch upscaler.state {
            case .done where upscaler.clipID == result.id:
                if let url = upscaler.outputURL {
                    Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                        Label(loc.t("Ver ampliado", "Open upscaled"), systemImage: "checkmark.circle")
                    }
                }
            case .failed(let why) where upscaler.clipID == result.id && !why.isEmpty:
                if let option = upscaler.missingOption {
                    Button(loc.t("Descargar modelo", "Download model")) {
                        guard let models = pool.modelStore else { return }
                        let component = option.component
                        models.downloadImageComponent(urlString: component.urlString,
                                                      fileName: component.fileName,
                                                      formerFileNames: component.formerFileNames)
                    }
                    .font(.caption)
                } else {
                    Text(why).font(.caption2).foregroundStyle(.orange).lineLimit(1)
                }
            default:
                EmptyView()
            }
        }
    }

    /// `upscaleModel` stores the raw value so an unknown one falls back to fast.
    private var upscaleOption: VideoUpscaler.Option {
        VideoUpscaler.Option(rawValue: upscaleModel) ?? .fast
    }

    private func upscale(_ result: GeneratedVideo, option: VideoUpscaler.Option) {
        guard let models = pool.modelStore else { return }
        upscaler.export(result, option: option, models: models, gpuIndex: gpuIndex)
    }

    private func centeredState(icon: String, title: String, detail: String, color: Color = .secondary) -> some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 42, weight: .light)).foregroundStyle(color)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(36).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceStyle.canvas, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(WorkspaceStyle.border))
    }
}

private struct VideoQueueView: View {
    @ObservedObject var pool: VideoGenPool
    @EnvironmentObject var loc: Localizer
    let select: (GeneratedVideo) -> Void
    @State private var grid = true

    var body: some View {
        VStack(spacing: 14) {
            queueToolbar
            if pool.queue.isEmpty && pool.gallery.isEmpty && !pool.generator.isBusy { emptyState } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if pool.generator.isBusy {
                            sectionTitle(loc.t("En curso", "In progress"), count: 1, icon: "gearshape.2")
                            VideoGenerationProgressCard(gen: pool.generator, compact: false)
                        }
                        if !pool.queue.isEmpty {
                            sectionTitle(loc.t("Pendientes", "Pending"), count: pool.queue.count, icon: "clock")
                            ForEach(Array(pool.queue.enumerated()), id: \.element.id) { index, request in pendingRow(request, number: index + 1) }
                        }
                        if !pool.gallery.isEmpty {
                            sectionTitle(loc.t("Resultados", "Results"), count: pool.gallery.count, icon: "play.rectangle.on.rectangle")
                            if grid {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 440), spacing: 12)], spacing: 12) {
                                    ForEach(pool.gallery) { resultCard($0) }
                                }
                            } else {
                                VStack(spacing: 10) { ForEach(pool.gallery) { resultRow($0) } }
                            }
                        }
                    }
                    .padding(2)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.stack.badge.plus").font(.system(size: 40, weight: .light)).foregroundStyle(.tertiary)
            Text(loc.t("Prepara un lote desde el sidebar", "Build a batch from the sidebar")).font(.title3.weight(.semibold))
            Text(loc.t("Añade descripciones con su configuración y procésalas en orden.", "Add prompts with their settings and process them in order."))
                .font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WorkspaceStyle.canvas, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(WorkspaceStyle.border))
    }

    private var queueToolbar: some View {
        HStack(spacing: 10) {
            Label(loc.t("%@ pendientes", "%@ pending", "\(pool.queue.count)"), systemImage: "list.number").font(.callout.weight(.medium))
            if pool.generator.isBusy { Text(loc.t("Procesando", "Processing")).font(.caption).foregroundStyle(.green) }
            Spacer()
            FeedLayoutPicker(grid: $grid)
            Button { pool.queueActive ? pool.stopQueue() : pool.startQueue() } label: {
                Label(pool.queueActive ? loc.t("Pausar", "Pause") : loc.t("Procesar", "Process"),
                      systemImage: pool.queueActive ? "pause.fill" : "play.fill")
            }
            .glassButton(prominent: true).disabled(pool.queue.isEmpty && !pool.queueActive)
            if pool.generator.isBusy {
                Button(role: .cancel) { pool.cancelCurrent() } label: { Label(loc.t("Cancelar actual", "Cancel current"), systemImage: "stop.circle") }
            }
        }
        .padding(12)
        .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WorkspaceStyle.border))
    }

    private func pendingRow(_ request: VideoGenerationRequest, number: Int) -> some View {
        HStack(spacing: 12) {
            Text("\(number)").font(.caption.weight(.bold)).foregroundStyle(Color.appAccent)
                .frame(width: 28, height: 28).background(Color.appAccent.opacity(0.13), in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(request.prompt).font(.callout.weight(.medium)).lineLimit(2)
                Text("\(request.modelName) · \(request.width) × \(request.height) · \(request.frameCount)f · \(request.fps) fps")
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            Button { pool.remove(request.id) } label: { Image(systemName: "xmark") }
                .buttonStyle(GlassIconButtonStyle()).iconHelp(loc.t("Quitar de la cola", "Remove from queue"))
        }
        .padding(12)
        .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WorkspaceStyle.border))
    }

    private func resultCard(_ result: GeneratedVideo) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button { select(result) } label: { resultPreview(result).frame(maxWidth: .infinity).aspectRatio(result.aspectRatio, contentMode: .fill).clipped() }
                .buttonStyle(.plain).clipShape(RoundedRectangle(cornerRadius: 10))
            Text(result.prompt).font(.callout.weight(.medium)).lineLimit(2)
            Text("\(result.width) × \(result.height) · \(result.frameCount)f · \(result.modelName) · \(result.duration)s")
                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            HStack {
                Button { exportMP4(result) } label: { Label(loc.t("Guardar", "Save"), systemImage: "square.and.arrow.down") }
                Button { reveal(result) } label: { Label("Finder", systemImage: "folder") }
            }
            .controlSize(.small)
        }
        .padding(10)
        .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WorkspaceStyle.border))
    }

    private func resultRow(_ result: GeneratedVideo) -> some View {
        HStack(spacing: 12) {
            Button { select(result) } label: {
                resultPreview(result).frame(width: 150, height: 150.0 / max(0.2, result.aspectRatio)).clipped()
            }
            .buttonStyle(.plain).clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 5) {
                Text(result.prompt).font(.callout.weight(.medium)).lineLimit(2)
                Text("\(result.modelName) · \(result.width) × \(result.height) · \(result.frameCount)f · \(result.duration)s")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Spacer()
            Button { exportMP4(result) } label: { Image(systemName: "square.and.arrow.down") }
                .buttonStyle(GlassIconButtonStyle())
                .iconHelp(loc.t("Guardar vídeo", "Save video"))
            Button { reveal(result) } label: { Image(systemName: "folder") }
                .buttonStyle(GlassIconButtonStyle())
                .iconHelp(loc.t("Mostrar en Finder", "Reveal in Finder"))
        }
        .padding(10)
        .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WorkspaceStyle.border))
    }

    @ViewBuilder private func resultPreview(_ result: GeneratedVideo) -> some View {
        if let preview = result.preview { Image(nsImage: preview).resizable().scaledToFill() }
        else { Image(systemName: "film").frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
    private func sectionTitle(_ title: String, count: Int, icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon).foregroundStyle(Color.appAccent)
            Text(title).font(.headline)
            Text("\(count)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
    }
}

private struct VideoGenerationProgressCard: View {
    @ObservedObject var gen: VideoGenerator
    @EnvironmentObject var loc: Localizer
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(stageTitle).font(.callout.weight(.semibold)).lineLimit(1)
                Spacer()
                Text("\(Int(gen.overallProgress * 100))%").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
            ProgressView(value: gen.overallProgress).tint(Color.appAccent)
            HStack {
                Text(gen.lastModelName).lineLimit(1); Spacer(); Text(timeText).monospacedDigit()
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(compact ? 12 : 16).frame(width: compact ? 270 : nil)
        .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(WorkspaceStyle.border))
    }
    private var stageTitle: String {
        let stage: String
        switch gen.stage {
        case .loading: stage = loc.t("Cargando modelos…", "Loading models…")
        case .sampling: stage = loc.t("Generando · paso %@", "Sampling · step %@", gen.stepText)
        case .decoding:
            let tiles = gen.decodeText
            stage = tiles.isEmpty
                ? loc.t("Decodificando fotogramas…", "Decoding frames…")
                : loc.t("Decodificando · bloque %@", "Decoding · tile %@", tiles)
        }
        // A stitched run restarts every segment at 0%, which reads like a hang
        // unless the segment counter says otherwise.
        guard gen.segmentTotal > 1 else { return stage }
        return loc.t("Segmento %@ de %@ · %@", "Segment %@/%@ · %@",
                     "\(gen.segmentNumber)", "\(gen.segmentTotal)", stage)
    }
    private var timeText: String {
        // Minutes instead of a five-digit second count once the run passes a
        // minute: "870s left" is true and unreadable.
        if let eta = gen.etaSeconds {
            return loc.t("%@s · quedan ~%@", "%@s · ~%@ left",
                         "\(gen.elapsed)", VideoEstimate.words(Double(eta)))
        }
        return loc.t("%@s transcurridos", "%@s elapsed", "\(gen.elapsed)")
    }
}

private struct VideoGenerationThumbnail: View {
    @ObservedObject var gen: VideoGenerator
    @EnvironmentObject var loc: Localizer
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                ProgressView().controlSize(.small)
                Text(loc.t("Generando vídeo", "Generating video")).font(.caption.weight(.semibold))
                Spacer(); Text("\(Int(gen.overallProgress * 100))%").font(.caption2.monospacedDigit())
            }
            ProgressView(value: gen.overallProgress).tint(Color.appAccent)
            Text(gen.lastModelName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            Text("\(gen.lastWidth) × \(gen.lastHeight) · \(gen.lastFrameCount)f")
                .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 126, alignment: .bottomLeading)
        .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.appAccent.opacity(0.8), lineWidth: 1.5))
    }
}

private struct VideoResultThumbnail: View {
    let result: GeneratedVideo
    let selected: Bool
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            GeometryReader { geometry in
                ZStack(alignment: .bottom) {
                    if let preview = result.preview {
                        Image(nsImage: preview).resizable().scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                    } else { Image(systemName: "film").frame(maxWidth: .infinity, maxHeight: .infinity) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.modelName).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                        HStack(spacing: 4) {
                            Text("\(result.width) × \(result.height) · \(result.frameCount)f").lineLimit(1).minimumScaleFactor(0.7)
                            Spacer(minLength: 2); Text("\(result.duration)s")
                        }
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                    }
                    .foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading).background(.black.opacity(0.64))
                }
            }
            .aspectRatio(result.aspectRatio, contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? Color.appAccent : Color.secondary.opacity(0.22), lineWidth: selected ? 2 : 1))
        }
        .buttonStyle(.plain).help(result.prompt)
    }
}

private struct VideoPlaybackView: View {
    let result: GeneratedVideo
    @EnvironmentObject var loc: Localizer
    @State private var playing = true
    /// Fractional frame position: what the scrubber shows and what the timer moves.
    @State private var playhead: Double = 0
    @State private var playbackFrames: [NSImage] = []
    /// H3 decodes a soundtrack next to the frames. Driving the clock from the
    /// audio player keeps picture and sound together and makes the clip audible
    /// here instead of only after exporting an mp4.
    @State private var audioPlayer: AVAudioPlayer?
    @State private var muted = false

    private var fps: Double { Double(max(1, result.fps)) }
    private var lastFrame: Double { Double(max(0, playbackFrames.count - 1)) }
    private var currentIndex: Int {
        min(max(0, Int(playhead.rounded(.down))), max(0, playbackFrames.count - 1))
    }

    var body: some View {
        VStack(spacing: 10) {
            Group {
                if !playbackFrames.isEmpty {
                    Image(nsImage: playbackFrames[currentIndex]).resizable().scaledToFit()
                } else if let preview = result.preview {
                    Image(nsImage: preview).resizable().scaledToFit()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 12))

            // The playhead stays visible while playing, not only when paused:
            // a clip plays as a frame sequence here, so without this row there
            // is no way to tell where you are or to jump to a moment.
            HStack(spacing: 10) {
                Button { playing.toggle() } label: { Image(systemName: playing ? "pause.fill" : "play.fill") }
                    .buttonStyle(GlassIconButtonStyle(active: playing))
                    .iconHelp(playing ? loc.t("Pausar", "Pause") : loc.t("Reproducir", "Play"))

                Slider(value: $playhead, in: 0...max(1, lastFrame)) { editing in
                    if editing {
                        playing = false
                    } else if let player = audioPlayer {
                        // Resume from where the scrubber was dropped.
                        player.currentTime = min(max(0, playhead / fps),
                                                 max(0, player.duration - 0.01))
                    }
                }
                .disabled(playbackFrames.count < 2)

                Text(timecode(playhead / fps) + " / " + timecode(Double(max(1, playbackFrames.count)) / fps))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .fixedSize()
            }

            if result.audioURL == nil, !result.modelName.uppercased().contains("H3") {
                // Wan and the other silent models never write audio.wav; saying so
                // stops a missing soundtrack from reading as a broken player.
                Label(loc.t("Este modelo no genera audio: el clip se exporta sin sonido.",
                            "This model does not generate audio: the clip is exported silent."),
                      systemImage: "speaker.slash")
                    .font(.caption2).foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                Text(result.prompt).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                Text(loc.t("Fotograma %@ de %@", "Frame %@ of %@",
                           "\(min(currentIndex + 1, playbackFrames.count))", "\(playbackFrames.count)"))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if result.audioURL != nil {
                    // Icon only: a Label put the word on the pill's text baseline
                    // and left the speaker sitting high next to the frame count.
                    Button {
                        muted.toggle()
                        audioPlayer?.volume = muted ? 0 : 1
                    } label: {
                        Image(systemName: muted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.caption)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(GlassIconButtonStyle())
                    .iconHelp(muted ? loc.t("Activar el sonido del clip", "Unmute the clip")
                                    : loc.t("Silenciar el clip", "Mute the clip"))
                }
            }
        }
        .task(id: result.id) {
            let urls = result.frameURLs
            let decoded: [NSImage] = await Task.detached(priority: .userInitiated) { () -> [NSImage] in
                urls.compactMap { VideoGenerator.displayFrame($0) }
            }.value
            guard !Task.isCancelled else { return }
            playbackFrames = decoded
            audioPlayer?.stop()
            audioPlayer = nil
            if let audio = result.audioURL, let player = try? AVAudioPlayer(contentsOf: audio) {
                player.prepareToPlay()
                player.volume = muted ? 0 : 1
                audioPlayer = player
            }
            playhead = 0
            playing = true
        }
        .task(id: replayKey) {
            if !playing { audioPlayer?.pause(); return }
            // With a soundtrack the audio is the clock: the picture follows the
            // sample position, so slides and pauses cannot drift apart.
            if let player = audioPlayer {
                player.currentTime = min(max(0, playhead / fps), max(0, player.duration - 0.01))
                player.play()
                while !Task.isCancelled {
                    playhead = player.currentTime * fps
                    if !player.isPlaying {
                        player.currentTime = 0
                        playhead = 0
                        player.play()
                    }
                    try? await Task.sleep(nanoseconds: 20_000_000)
                }
                player.pause()
                return
            }
            guard playbackFrames.count > 1 else { return }
            var last = Date()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 16_000_000)
                let now = Date()
                let delta = now.timeIntervalSince(last)
                last = now
                playhead = (playhead + delta * fps)
                    .truncatingRemainder(dividingBy: Double(playbackFrames.count))
            }
        }
    }

    /// Restarts the playback loop whenever play/pause is toggled.
    private var replayKey: String { playing ? "play-\(result.id)" : "pause-\(result.id)" }

    private func timecode(_ seconds: Double) -> String {
        let total = max(0, seconds)
        let minutes = Int(total) / 60
        return String(format: "%d:%04.1f", minutes, total - Double(minutes * 60))
    }
}

private func reveal(_ result: GeneratedVideo) {
    if let first = result.frameURLs.first { NSWorkspace.shared.activateFileViewerSelecting([first]) }
}

private func exportMP4(_ result: GeneratedVideo) {
    let panel = NSSavePanel(); panel.allowedContentTypes = [.mpeg4Movie]; panel.nameFieldStringValue = "toshllm-video.mp4"
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    let urls = result.frameURLs; let fps = result.fps
    Task.detached {
        do {
            let frames = urls.compactMap { NSImage(contentsOf: $0) }
            try VideoExporter.writeMP4(frames: frames, fps: fps, audio: result.audioURL, to: destination)
            await MainActor.run { NSWorkspace.shared.activateFileViewerSelecting([destination]) }
        } catch {
            await MainActor.run {
                let alert = NSAlert(); alert.messageText = AppInfo.name; alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning; alert.runModal()
            }
        }
    }
}
