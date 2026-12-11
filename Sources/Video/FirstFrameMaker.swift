// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UniformTypeIdentifiers

/// Rules for the still the video page hands the engine as a first frame.
///
/// The video models cap out at 864x480 on this card (see docs/local-changes.md,
/// section 30), and every extra pixel of the *run* costs a denoising step. The
/// first frame is the one place detail can be bought without that price: it is
/// encoded once by the VAE, and the clip inherits its look for the whole shot.
enum FirstFrame {
    /// Long edges offered for the still. Past 1536 the image engine alone starts
    /// to time out on 16 GB, and the frame is cropped down to the run anyway.
    static let edges = [768, 1024, 1280, 1536]

    /// The still's size: the shot's own aspect so the engine does not have to
    /// crop it, with `edge` as the long side.
    static func dimensions(videoWidth: Int, videoHeight: Int, edge: Int) -> (Int, Int) {
        guard videoWidth > 0, videoHeight > 0, edge > 0 else { return (edge, edge) }
        return ImageAspect.customDimensions(ratio: "\(videoWidth):\(videoHeight)", base: edge)
    }

    /// Image models that are fully downloaded. Ordered the way the image page
    /// orders them, so the picker reads the same.
    @MainActor static func installed(in models: ModelStore) -> [ImageGenModel] {
        ImageGenCatalog.models.filter { ImageGenerator.installed($0, in: models) }
    }

    /// The pick the sheet starts on: the fastest installed model that the card
    /// can take at this size, else whatever is installed at all.
    @MainActor static func preferred(from installed: [ImageGenModel], vramGB: Double) -> ImageGenModel? {
        let fits = installed.filter { $0.fitsVRAMClass(vramGB) }
        return fits.min { $0.minVRAMGB < $1.minVRAMGB } ?? installed.first
    }
}

/// Makes a still with the image engine and hands it back as the clip's first
/// frame. Runs its own engine process, so it must not start while a video run
/// or another image run is holding the card.
struct FirstFrameSheet: View {
    let title: String
    let videoWidth: Int
    let videoHeight: Int
    let initialPrompt: String
    /// GPU the frame is drawn on, matching the video page's pick.
    let gpuIndex: Int
    let onUse: (String) -> Void

    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var models: ModelStore
    @EnvironmentObject var server: ServerController
    @Environment(\.dismiss) private var dismiss

    @StateObject private var gen = ImageGenerator()
    @State private var modelID = ""
    @State private var edge = 1024
    @State private var prompt = ""
    @State private var useWholePrompt = true

    private var installed: [ImageGenModel] { FirstFrame.installed(in: models) }
    private var model: ImageGenModel? {
        installed.first { $0.id == modelID } ?? FirstFrame.preferred(from: installed, vramGB: hardware.vramGB)
    }
    private var ready: Bool { model != nil && !gen.isBusy }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.headline)
            Text(loc.t("El vídeo sale a 864×480 como mucho. Un primer fotograma de más resolución entra una sola vez por el VAE y la toma hereda su detalle.",
                       "The clip tops out at 864×480. A higher-resolution first frame crosses the VAE once and the shot inherits its detail."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if installed.isEmpty {
                Label(loc.t("No hay ningún modelo de imagen instalado. Descarga uno en la pestaña Imagen.",
                            "No image model is installed. Download one in the Image tab."),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
            } else {
                HStack(spacing: 8) {
                    Picker(loc.t("Modelo", "Model"), selection: $modelID) {
                        ForEach(installed) { m in
                            Text(m.name).tag(m.id)
                        }
                    }
                    .labelsHidden().frame(maxWidth: 240)
                    Picker(loc.t("Lado largo", "Long edge"), selection: $edge) {
                        ForEach(FirstFrame.edges, id: \.self) { e in
                            Text("\(e)").tag(e)
                        }
                    }
                    .labelsHidden().frame(maxWidth: 110)
                    Spacer()
                    if model != nil {
                        let (w, h) = FirstFrame.dimensions(videoWidth: videoWidth,
                                                          videoHeight: videoHeight, edge: edge)
                        Text("\(w)×\(h)")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }

                Toggle(loc.t("Usar el texto del vídeo", "Use the clip's prompt"), isOn: $useWholePrompt)
                    .font(.caption)
                TextEditor(text: $prompt)
                    .font(.callout)
                    .frame(minHeight: 76, maxHeight: 130)
                    .disabled(useWholePrompt)
                    .opacity(useWholePrompt ? 0.6 : 1)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            }

            if gen.isBusy || gen.resultImage != nil || failureText != nil {
                runStatus
            }

            HStack {
                Button(loc.t("Cerrar", "Close")) { gen.cancel(); dismiss() }
                Spacer()
                if gen.isBusy {
                    Button(role: .cancel) { gen.cancel() } label: {
                        Label(loc.t("Cancelar", "Cancel"), systemImage: "stop.circle")
                    }
                } else if gen.resultURL != nil {
                    Button {
                        if let url = gen.resultURL { onUse(url.path) }
                        dismiss()
                    } label: {
                        Label(loc.t("Usar como primer fotograma", "Use as first frame"), systemImage: "checkmark")
                    }
                    .glassButton(prominent: true)
                    Spacer()
                    Button(loc.t("Otra vez", "Again")) { start() }
                } else {
                    Button { start() } label: {
                        Label(loc.t("Generar fotograma", "Generate frame"), systemImage: "photo.badge.plus")
                    }
                    .glassButton(prominent: true).disabled(!ready)
                }
            }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear {
            if prompt.isEmpty { prompt = initialPrompt }
            if modelID.isEmpty { modelID = model?.id ?? "" }
        }
    }

    @ViewBuilder private var runStatus: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(.quaternary)
                if let img = gen.resultImage {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                } else if let p = gen.previewImage {
                    Image(nsImage: p).resizable().aspectRatio(contentMode: .fit).opacity(0.85)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 132, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 3) {
                if let why = failureText {
                    Text(why).font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(gen.isBusy
                         ? loc.t("Dibujando… %@%%", "Drawing… %@%%", "\(Int(gen.progress * 100))")
                         : loc.t("Listo en %@ s", "Done in %@ s", "\(gen.lastDuration)"))
                        .font(.caption).monospacedDigit()
                    if gen.isBusy {
                        ProgressView(value: gen.progress).frame(width: 160)
                    }
                    Text(gen.stepText).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
        }
    }

    private var failureText: String? {
        guard case .failed(let why) = gen.state else { return nil }
        if why.isEmpty { return loc.t("Cancelado.", "Cancelled.") }
        if why == "OOM" {
            return loc.t("Sin memoria de vídeo. Prueba un lado largo menor o un modelo más ligero.",
                         "Out of video memory. Try a shorter long edge or a lighter model.")
        }
        if why == "TIMEOUT" {
            return loc.t("El paso superó el límite de la GPU. Baja el lado largo.",
                         "The step hit the GPU watchdog. Lower the long edge.")
        }
        return loc.t("Falló el motor: %@", "The engine failed: %@", why)
    }

    private func start() {
        guard let m = model, !gen.isBusy else { return }
        let text = useWholePrompt ? initialPrompt : prompt
        let (w, h) = FirstFrame.dimensions(videoWidth: videoWidth, videoHeight: videoHeight, edge: edge)
        // The LLM server holds several GB of the same card; the video page frees
        // it before its own runs, and an image run needs it freed too.
        server.releaseGPUForGeneration()
        gen.generate(model: m, models: models, prompt: text.trimmingCharacters(in: .whitespacesAndNewlines),
                     width: w, height: h, steps: m.defaultSteps, seed: -1, format: .png,
                     offloadToCPU: false, gpuIndex: gpuIndex)
    }
}