// ToshLLM - run LLMs locally on Intel Macs with AMD GPUs
// Copyright (C) 2026 Engelbert Delgado <engeldlgado@gmail.com>
// SPDX-License-Identifier: GPL-3.0-or-later

import SwiftUI
import UniformTypeIdentifiers
import ImageIO


enum ImageStudioMode: String, CaseIterable { case create, upscale }

struct ImageControls: View {
    @ObservedObject var pool: ImageGenPool
    @ObservedObject var upscaler: ImageUpscaler
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var models: ModelStore
    @EnvironmentObject var server: ServerController

    @AppStorage(SettingsKeys.imageStudioMode) private var studioModeRaw = ImageStudioMode.create.rawValue
    @AppStorage(SettingsKeys.upscalerFlavor) private var upscalerFlavor = ImageUpscaler.Flavor.photo.rawValue
    @AppStorage(SettingsKeys.upscalerScale) private var upscalerScale = ImageUpscaler.Scale.x4.rawValue
    @AppStorage(SettingsKeys.upscalerCustomModel) private var upscalerCustom = ""

    private var scale: ImageUpscaler.Scale {
        ImageUpscaler.Scale(rawValue: upscalerScale) ?? .x4
    }

    private var flavor: ImageUpscaler.Flavor {
        ImageUpscaler.Flavor(rawValue: upscalerFlavor) ?? .photo
    }

    /// Downloads the model on first use, so the button never dead-ends.
    private func startUpscale(_ urls: [URL]) {
        guard ImageUpscaler.installed(flavor, customPath: upscalerCustom, in: models) else {
            if let c = flavor.component(customPath: upscalerCustom), !c.urlString.isEmpty {
                models.downloadImageComponent(urlString: c.urlString, fileName: c.fileName)
            }
            return
        }
        upscaler.upscale(sources: urls, flavor: flavor, customPath: upscalerCustom,
                         scale: scale, models: models, gpuIndex: -1)
    }

    private func pickCustomModel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["pth", "safetensors", "bin"]
            .compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { upscalerCustom = url.path }
    }

    /// Picking only queues. Starting a GPU run on a file chooser is a surprise,
    /// especially with a batch.
    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .heic]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        upscaler.queued = panel.urls
    }

    /// Collapsed accordions (default: expanded).
    @State private var collapsed: Set<UUID> = []
    @AppStorage(SettingsKeys.imagenCleanupOnClose) private var cleanupOnClose = false

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $studioModeRaw) {
                Text(loc.t("Crear", "Create")).tag(ImageStudioMode.create.rawValue)
                Text(loc.t("Escalar", "Upscale")).tag(ImageStudioMode.upscale.rawValue)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .controlSize(.large)
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider()

            ScrollView {
                Group {
                    if studioMode == .upscale { upscalePanel } else { createPanel }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 18)
            }

            Divider()
            Group {
                if studioMode == .create { createFooter } else { upscaleFooter }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(minWidth: 300)
        .buttonStyle(GlassPillButtonStyle())
        .navigationSplitViewColumnWidth(min: 300, ideal: 360, max: 420)
        .onAppear { models.refreshIfNeeded(); pool.loadHistoryIfNeeded() }
    }

    private var studioMode: ImageStudioMode {
        ImageStudioMode(rawValue: studioModeRaw) ?? .create
    }

    /// Upscaling is a one-shot job on a file: model choice, the file, and the result.
    private var upscalePanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            upscaleSection(title: loc.t("Modelo", "Model"), icon: "wand.and.stars") {
                Picker("", selection: $upscalerFlavor) {
                    ForEach(ImageUpscaler.Flavor.allCases) { f in
                        Text(f.label(loc.isSpanish)).tag(f.rawValue)
                    }
                }
                .pickerStyle(.segmented).labelsHidden()
                Text(flavor.detail(loc.isSpanish))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if flavor == .custom {
                    HStack(spacing: 6) {
                        Button(upscalerCustom.isEmpty
                               ? loc.t("Elegir modelo…", "Choose model…")
                               : (upscalerCustom as NSString).lastPathComponent) { pickCustomModel() }
                            .font(.caption).lineLimit(1).truncationMode(.middle)
                        if !upscalerCustom.isEmpty {
                            Button { upscalerCustom = "" } label: {
                                Label(loc.t("Quitar", "Clear"), systemImage: "xmark.circle")
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(GlassIconButtonStyle())
                            .iconHelp(loc.t("Quitar modelo personalizado", "Remove custom model"))
                        }
                    }
                    Text(loc.t("Debe ser ESRGAN ×4. Los modelos DAT y SwinIR no son compatibles con este motor.",
                               "Must be a 4x ESRGAN. DAT and SwinIR models are not compatible with this engine."))
                        .font(.caption2).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if let component = flavor.component(customPath: upscalerCustom),
                          !ImageUpscaler.installed(flavor, customPath: upscalerCustom, in: models) {
                    Label(loc.t("Se descargan %@ MB la primera vez", "Downloads %@ MB on first use",
                                "\(Int(component.sizeGB * 1000))"),
                          systemImage: "arrow.down.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text(loc.t("Escala", "Scale")).font(.caption).foregroundStyle(.secondary)
                    Picker("", selection: $upscalerScale) {
                        ForEach(ImageUpscaler.Scale.allCases) { scale in
                            Text(scale.label).tag(scale.rawValue)
                        }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    .help(loc.t("El motor solo carga modelos ×4, así que el ×2 escala y remuestrea a la mitad.",
                                "The engine only loads 4x models, so x2 upscales and resamples to half."))
                }
            }

            Divider()

            upscaleSection(title: loc.t("Imágenes", "Images"), icon: "photo.on.rectangle.angled") {
                Button {
                    pickImages()
                } label: {
                    Label(loc.t("Elegir imágenes…", "Choose images…"), systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .disabled(upscaler.isBusy)

                if !upscaler.queued.isEmpty {
                    Label(upscaler.queued.count == 1
                          ? upscaler.queued[0].lastPathComponent
                          : loc.t("%@ imágenes seleccionadas", "%@ images selected",
                                  "\(upscaler.queued.count)"),
                          systemImage: upscaler.queued.count == 1 ? "photo" : "photo.stack")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle)
                }
            }
        }
    }

    private func upscaleSection<Content: View>(title: String, icon: String,
                                                @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var createFooter: some View {
        VStack(alignment: .leading, spacing: 9) {
            generateButton
            Text(loc.t("La generación se ejecuta localmente. El tiempo depende del hardware.",
                       "Generation runs locally. Time depends on your hardware."))
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var upscaleFooter: some View {
        VStack(alignment: .leading, spacing: 9) {
            if upscaler.isBusy {
                ProgressView(value: upscaler.progress)
                HStack {
                    Text(upscaler.total > 1
                         ? loc.t("Imagen %@ de %@", "Image %@ of %@",
                                 "\(upscaler.index)", "\(upscaler.total)")
                         : loc.t("Escalando…", "Upscaling…"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Text("\(upscaler.elapsed)s")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                Button(role: .cancel) { upscaler.cancel() } label: {
                    Label(loc.t("Cancelar", "Cancel"), systemImage: "stop.circle")
                        .frame(maxWidth: .infinity)
                }
                .controlSize(.large)
            } else {
                Button { startUpscale(upscaler.queued) } label: {
                    Label(loc.t("Escalar %@", "Upscale %@", "\(scale.label)"),
                          systemImage: "arrow.up.left.and.arrow.down.right")
                        .frame(maxWidth: .infinity)
                }
                .glassButton(prominent: true)
                .controlSize(.large)
                .disabled(upscaler.queued.isEmpty || flavor.component(customPath: upscalerCustom) == nil)
                .help(loc.t("Escala todas las imágenes seleccionadas en orden.",
                            "Upscales every selected image in order."))
            }
            if case .failed(let reason) = upscaler.state, !reason.isEmpty {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red)
            }
            Text(loc.t("El proceso se ejecuta localmente. Para imágenes grandes puede convenir recortar primero.",
                       "Processing runs locally. Cropping first can help with very large images."))
                .font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var createPanel: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 10) {
                Label(loc.t("Instancia", "Instance"), systemImage: "cube")
                    .font(.headline)
                Spacer()
                experimentalBadge
                Button { pool.add() } label: {
                    Image(systemName: "plus")
                }
                .buttonStyle(GlassIconButtonStyle())
                .disabled(pool.anyBusy)
                .iconHelp(loc.t("Añadir instancia", "Add instance"))
            }

            if server.state == .running && serverGPUOverlap { serverBusyWarning }

            ForEach($pool.configs) { $cfg in
                if pool.configs.count == 1 {
                    ImageInstanceForm(cfg: $cfg,
                                      gen: pool.generator(for: cfg.id),
                                      isPrimary: true,
                                      canRemove: false,
                                      busy: pool.anyBusy,
                                      onRemove: {})
                } else {
                    instanceAccordion($cfg)
                }
            }

            if duplicatedGPU {
                Label(loc.t("Dos instancias comparten GPU: en Macs AMD puede colgar la tarjeta.",
                            "Two instances share a GPU: on AMD Macs this can hang the card."),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange)
            }

            DisclosureGroup(loc.t("Avanzado", "Advanced")) {
                Toggle(isOn: $cleanupOnClose) {
                    Text(loc.t("Borrar imágenes al cerrar la app", "Delete images on app close"))
                        .font(.caption)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .padding(.top, 8)
                .help(loc.t("Al salir de la app borra las imágenes generadas (toshllm_*) de la carpeta de salida, para no acumular cientos con los nombres por fecha.",
                            "On quitting the app, deletes the generated images (toshllm_*) from the output folder, so the date-named files don't pile up."))
            }
            .font(.callout)
        }
    }

    private var experimentalBadge: some View {
        Text(loc.t("Experimental", "Experimental"))
            .font(.caption2.bold())
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(.orange.opacity(0.18), in: Capsule())
            .foregroundStyle(.orange)
    }

    private var serverBusyWarning: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(loc.t("El chat comparte GPU con una instancia", "Chat shares a GPU with an instance"),
                  systemImage: "exclamationmark.triangle.fill")
                .font(.callout.weight(.medium)).foregroundStyle(.orange)
            Text(loc.t("Generar mientras el chat usa la misma GPU puede colgar la tarjeta en Macs AMD.",
                       "Generating while chat uses the same GPU can hang the card on AMD Macs."))
                .font(.caption).foregroundStyle(.secondary)
            Button { server.stop() } label: {
                Label(loc.t("Detener el chat", "Stop chat"), systemImage: "stop.circle")
            }
            .controlSize(.small)
            .help(loc.t("Libera la GPU deteniendo el servidor de chat.",
                        "Frees the GPU by stopping the chat server."))
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var serverGPUOverlap: Bool {
        guard !ServerSettings.isAppleSilicon else { return false }
        guard hardware.gpus.count > 1 else { return true }
        let s = server.effectiveSettings()
        if s.multiGPU || s.gpuIndex < 0 { return true }
        return pool.configs.contains {
            $0.gpuIndex == s.gpuIndex || $0.auxGPU(gpuCount: hardware.gpus.count) == s.gpuIndex
        }
    }

    private var duplicatedGPU: Bool {
        guard pool.configs.count > 1, !ServerSettings.isAppleSilicon else { return false }
        let all = pool.configs.flatMap { c -> [Int] in
            var g = [c.gpuIndex]
            if let aux = c.auxGPU(gpuCount: hardware.gpus.count) { g.append(aux) }
            return g
        }
        return Set(all).count < all.count
    }

    private func instanceAccordion(_ cfg: Binding<ImageInstanceConfig>) -> some View {
        let c = cfg.wrappedValue
        let n = (pool.configs.firstIndex { $0.id == c.id } ?? 0) + 1
        let model = c.resolvedModel(for: hardware)
        let gen = pool.generator(for: c.id)
        let expanded = Binding(get: { !collapsed.contains(c.id) },
                               set: { if $0 { collapsed.remove(c.id) } else { collapsed.insert(c.id) } })
        return DisclosureGroup(isExpanded: expanded) {
            ImageInstanceForm(cfg: cfg,
                              gen: gen,
                              isPrimary: pool.configs.first?.id == c.id,
                              canRemove: pool.configs.count > 1,
                              busy: pool.anyBusy,
                              onRemove: { collapsed.remove(c.id); pool.remove(c.id) })
                .padding(.top, 10)
        } label: {
            HStack(spacing: 6) {
                Text(loc.t("Instancia %@", "Instance %@", "\(n)")).font(.callout.weight(.medium))
                Text(model.name).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                if hardware.gpus.count > 1, c.gpuIndex < hardware.gpus.count {
                    Text(hardware.gpus[c.gpuIndex].name)
                        .font(.caption2).foregroundStyle(.tertiary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if gen.isBusy { ProgressView().controlSize(.mini) }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
    }

    /// An instance can run: model installed, an (own or inherited) prompt, and
    /// a frame that fits its GPU(s). The model's VRAM class only warns.
    private func runnable(_ c: ImageInstanceConfig) -> Bool {
        let model = c.resolvedModel(for: hardware)
        let v = ImageControls.vram(of: c.gpuIndex)
        let aux = c.auxGPU(gpuCount: hardware.gpus.count)
        let (w, h) = c.dimensions
        return ImageGenerator.installed(model, in: models)
            && !pool.effectivePrompt(for: c).isEmpty
            && model.auxHolds(aux.map { ImageControls.vram(of: $0) })
            && ImageGenLimits.fits(width: w, height: h, vramGB: v,
                                   residentGB: model.residentGB, attnVRAMSq: model.attnVRAMSq)
    }

    /// VRAM of a specific GPU slot, for per-instance fit checks.
    static func vram(of index: Int) -> Double {
        index >= 0 && index < hardware.gpus.count
            ? Double(hardware.gpus[index].vramMB) / 1024 : hardware.vramGB
    }

    @ViewBuilder private var generateButton: some View {
        if pool.anyBusy {
            Button(role: .cancel) { pool.cancelAll() } label: {
                Label(loc.t("Cancelar", "Cancel"), systemImage: "stop.circle").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .help(loc.t("Detiene las generaciones en curso.", "Stops the current runs."))
        } else {
            Button {
                // A 16 GB card cannot hold the chat model and the diffusion graph
                // at once; the chat server comes back when you chat.
                server.releaseGPUForGeneration()
                for c in pool.configs where runnable(c) {
                    pool.start(c)
                }
            } label: {
                Label(loc.t("Generar", "Generate"), systemImage: "sparkles").frame(maxWidth: .infinity)
            }
            .glassButton(prominent: true).controlSize(.large)
            .disabled(!pool.configs.contains { runnable($0) })
            .help(loc.t("Genera una imagen por instancia lista (modelo instalado y descripción escrita).",
                        "Generates one image per ready instance (model installed and prompt written)."))
        }
    }
}

enum ImageDetailTab { case instances, queue }

private enum ImageGalleryOrder: String, CaseIterable, Identifiable {
    case recent, oldest
    var id: String { rawValue }
}

/// Queue tab: a composer (prompt + seed) over a live feed that accumulates pending,
/// in-progress and finished renders so nothing is lost when instances move on.
struct QueueFeedView: View {
    @ObservedObject var pool: ImageGenPool
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var server: ServerController
    @State private var draft = ""
    @State private var draftSeed = -1
    /// nil = any free instance (default).
    @State private var draftTarget: UUID? = nil
    /// img2img source for queued prompts; empty = the instance's own init image.
    @State private var draftInitImage = ""
    @AppStorage(SettingsKeys.imagenQueueGrid) private var grid = false

    var body: some View {
        VStack(spacing: 14) {
            composer
            LibraryFootprintBar(folders: [
                (loc.t("Imagen", "Image"), LibraryLayout.images),
                (loc.t("Salida", "Output"), LibraryLayout.exports),
            ])
            if pool.queue.isEmpty && pool.gallery.isEmpty && !pool.anyBusy {
                emptyState
            } else {
                queueToolbar
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if !pool.queue.isEmpty {
                            queueSectionTitle(loc.t("Pendientes", "Pending"),
                                              count: pool.queue.count,
                                              icon: "clock")
                            ForEach(pool.queue) { pendingRow($0) }
                        }

                        let running = pool.configs.filter { pool.generator(for: $0.id).isBusy }
                        if !running.isEmpty {
                            queueSectionTitle(loc.t("En curso", "In progress"),
                                              count: running.count,
                                              icon: "gearshape.2")
                            ForEach(running) { c in
                                progressRow(pool.generator(for: c.id),
                                            instanceLabel: pool.instanceLabel(for: c.id))
                            }
                        }

                        if !pool.gallery.isEmpty {
                            queueSectionTitle(loc.t("Resultados", "Results"),
                                              count: pool.gallery.count,
                                              icon: "photo.stack")
                            if grid {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280, maximum: 460), spacing: 12)],
                                          alignment: .leading, spacing: 12) {
                                    ForEach(pool.gallery) { resultCard($0) }
                                }
                            } else {
                                ForEach(pool.gallery) { resultRow($0) }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    /// Prompt on top, send options (target, seed, image) and Add in one row,
    /// queue controls below.
    private var composer: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(loc.t("Añadir a la cola", "Add to queue"), systemImage: "text.badge.plus")
                    .font(.headline)
                Spacer()
                Text(loc.t("⌘↩ para añadir", "⌘↩ to add"))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Text(draft.isEmpty ? " " : draft + " ")
                .font(.body).lineLimit(8).hidden()
                .padding(.horizontal, 5).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .frame(minHeight: 44)
                .overlay {
                    TextEditor(text: $draft)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .padding(.vertical, 4)
                        .onKeyPress(.return, phases: .down) { press in
                            guard press.modifiers.contains(.command) else { return .ignored }
                            add()
                            return .handled
                        }
                }
                .overlay(alignment: .topLeading) {
                    if draft.isEmpty {
                        Text(loc.t("Prompt para la cola…", "Prompt for the queue…"))
                            .font(.body).foregroundStyle(.tertiary)
                            .padding(.horizontal, 9).padding(.vertical, 8)
                            .allowsHitTesting(false)
                    }
                }
                .workspaceFieldSurface(cornerRadius: 10)
            HStack(spacing: 12) {
                ImageLoraMenu(prompt: $draft)
                    .fixedSize()
                HStack(spacing: 4) {
                    Text(loc.t("Destino", "Target")).font(.caption).foregroundStyle(.secondary)
                    Picker("", selection: $draftTarget) {
                        Text(loc.t("Cualquiera", "Any")).tag(nil as UUID?)
                        ForEach(pool.configs) { c in
                            Text(pool.instanceLabel(for: c.id) ?? "").tag(c.id as UUID?)
                        }
                    }
                    .labelsHidden().fixedSize()
                    .help(loc.t("Instancia que debe generar este prompt. \"Cualquiera\" toma la siguiente libre; si eliges una y está ocupada, el prompt espera por ella sin bloquear a los demás.",
                                "Instance that must render this prompt. \"Any\" takes the next free one; if you pick one and it's busy, this prompt waits for it without blocking the others."))
                    .onChange(of: pool.configs.map(\.id)) {
                        if let t = draftTarget, !pool.configs.contains(where: { $0.id == t }) { draftTarget = nil }
                    }
                }
                HStack(spacing: 4) {
                    Text(loc.t("Semilla", "Seed")).font(.caption).foregroundStyle(.secondary)
                    TextField("-1", value: $draftSeed, format: .number.grouping(.never))
                        .workspaceTextField().frame(width: 68)
                }
                initImageChip
                Spacer()
                Button(action: add) { Label(loc.t("Añadir", "Add"), systemImage: "plus") }
                    .glassButton(prominent: true)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .cardSurface()
        .help(loc.t("Cada prompt (con su semilla) lo genera la siguiente instancia libre, una generación por GPU. Los resultados se acumulan abajo con nombre único.",
                    "Each prompt (with its seed) is rendered by the next free instance, one run per GPU. Results accumulate below, each with a unique name."))
    }

    private var queueToolbar: some View {
        HStack(spacing: 10) {
            if !pool.queue.isEmpty {
                Label(loc.t("%@ pendientes", "%@ pending", "\(pool.queue.count)"), systemImage: "clock")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            } else if pool.anyBusy {
                Label(loc.t("Procesando", "Processing"), systemImage: "gearshape.2")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.appAccent)
            } else {
                Label(loc.t("%@ resultados", "%@ results", "\(pool.gallery.count)"), systemImage: "photo.stack")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            FeedLayoutPicker(grid: $grid)
            if pool.gallery.count > 1 {
                Button { saveImagesToFolder(pool.gallery.map(\.url), loc: loc) } label: {
                    Label(loc.t("Guardar todas", "Save all"), systemImage: "square.and.arrow.down.on.square")
                }
                .glassButton()
                .help(loc.t("Copia todas las imágenes generadas a una carpeta que elijas.",
                            "Copies every generated image into a folder you choose."))
            }
            if !pool.queue.isEmpty || pool.queueActive {
                Button(action: toggle) {
                    Label(pool.queueActive ? loc.t("Detener", "Stop") : loc.t("Procesar", "Process"),
                          systemImage: pool.queueActive ? "stop.fill" : "play.fill")
                }
                .glassButton(prominent: true)
                .disabled(!pool.queueActive && pool.queue.isEmpty)
            }
        }
        .frame(minHeight: 32)
    }

    private func queueSectionTitle(_ title: String, count: Int, icon: String) -> some View {
        HStack(spacing: 7) {
            Image(systemName: icon)
                .foregroundStyle(Color.appAccent)
            Text(title).font(.callout.weight(.semibold))
            Text("\(count)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(WorkspaceStyle.inset, in: Capsule())
            Spacer()
        }
        .padding(.top, 2)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image(systemName: "tray")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(.tertiary)
            VStack(spacing: 5) {
                Text(loc.t("La cola está vacía", "The queue is empty"))
                    .font(.headline)
                Text(loc.t("Escribe una descripción arriba para preparar varias imágenes.",
                           "Type a prompt above to prepare several images."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: 420)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }

    private func pendingRow(_ q: QueuedPrompt) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "clock").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(q.text).font(.callout).lineLimit(2)
                if q.seed >= 0 {
                    Text("#\(q.seed)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            if let path = q.initImagePath {
                initImageThumb(path)
            }
            // A removed target falls back to "any", so only badge it while it still exists.
            if let target = q.targetInstanceID, let label = pool.instanceLabel(for: target) {
                instanceBadge(label)
            }
            Text(loc.t("En cola", "Queued")).font(.caption).foregroundStyle(.secondary)
            Button { pool.removeFromQueue(q.id) } label: { Label(loc.t("Quitar", "Clear"), systemImage: "xmark.circle") }
                .labelStyle(.iconOnly)
                .buttonStyle(GlassIconButtonStyle())
                .iconHelp(loc.t("Quitar de la cola", "Remove from the queue"))
        }
        .padding(12)
        .cardSurface()
    }

    private func progressRow(_ gen: ImageGenerator, instanceLabel: String?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(gen.lastPrompt.isEmpty ? loc.t("Generando…", "Generating…") : gen.lastPrompt)
                        .font(.callout).lineLimit(2)
                    if let instanceLabel { instanceBadge(instanceLabel) }
                }
                HStack(spacing: 8) {
                    if gen.lastSeed >= 0 {
                        Text("#\(gen.lastSeed)").font(.system(size: 10, design: .monospaced)).foregroundStyle(.tertiary)
                    }
                    Text("\(gen.elapsed)s").font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    if let eta = gen.etaSeconds {
                        Text(loc.t("~%@s", "~%@s", "\(eta)")).font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
                    }
                }
                ProgressView(value: gen.progress > 0 ? gen.progress : nil)
                    .progressViewStyle(.linear).frame(maxWidth: 240)
            }
            Spacer()
        }
        .padding(12)
        .cardSurface(tint: .appAccent)
    }

    private func resultRow(_ g: GeneratedImage) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: g.image).resizable().scaledToFit()
                .containerRelativeFrame(.horizontal) { w, _ in min(w * 0.55, 460) }
                .frame(maxHeight: 520)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(g.isHistory ? loc.t("来自 image 文件夹", "from the image folder") : (g.prompt.isEmpty ? loc.t("(sin prompt)", "(no prompt)") : g.prompt))
                        .font(.callout).lineLimit(3)
                    if let label = g.instanceLabel { instanceBadge(label) }
                }
                Text("\(g.width)×\(g.height)" + (g.duration > 0 ? " · \(g.duration)s" : "") + (g.seed >= 0 ? " · #\(g.seed)" : ""))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    Button { save(g) } label: { Label(loc.t("Guardar…", "Save…"), systemImage: "square.and.arrow.down") }
                        .glassButton()
                        .help(loc.t("Guarda una copia donde elijas.", "Save a copy wherever you choose."))
                    Button { NSWorkspace.shared.activateFileViewerSelecting([g.url]) } label: {
                        Label(loc.t("Finder", "Finder"), systemImage: "folder")
                    }
                    .glassButton()
                    .help(loc.t("Abre el archivo en el Finder.", "Reveal the file in Finder."))
                }
                .controlSize(.small)
            }
            Spacer()
        }
        .padding(12)
        .cardSurface()
    }

    /// Grid tile: image on top, prompt excerpt (hover = full text) and metadata below.
    private func resultCard(_ g: GeneratedImage) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(nsImage: g.image).resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            Text(g.isHistory ? loc.t("来自 image 文件夹", "from the image folder") : (g.prompt.isEmpty ? loc.t("(sin prompt)", "(no prompt)") : g.prompt))
                .font(.caption).lineLimit(2)
                .help(g.prompt)
            HStack(spacing: 6) {
                Text("\(g.width)×\(g.height)" + (g.duration > 0 ? " · \(g.duration)s" : "") + (g.seed >= 0 ? " · #\(g.seed)" : ""))
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let label = g.instanceLabel { instanceBadge(label) }
            }
            HStack(spacing: 10) {
                Button { save(g) } label: { Label(loc.t("Guardar…", "Save…"), systemImage: "square.and.arrow.down") }
                    .glassButton()
                    .help(loc.t("Guarda una copia donde elijas.", "Save a copy wherever you choose."))
                Button { NSWorkspace.shared.activateFileViewerSelecting([g.url]) } label: {
                    Label(loc.t("Finder", "Finder"), systemImage: "folder")
                }
                .glassButton()
                .help(loc.t("Abre el archivo en el Finder.", "Reveal the file in Finder."))
            }
            .controlSize(.small)
        }
        .padding(12)
        .cardSurface()
    }

    /// Optional img2img source for queued prompts; sticks across adds, like the
    /// seed and the target.
    @ViewBuilder private var initImageChip: some View {
        HStack(spacing: 4) {
            Text(loc.t("Imagen", "Image")).font(.caption).foregroundStyle(.secondary)
            Button(action: pickDraftImage) {
                Label(draftInitImage.isEmpty
                          ? loc.t("Elegir…", "Choose…")
                          : (draftInitImage as NSString).lastPathComponent,
                      systemImage: "photo")
            }
            .glassButton()
            .font(.caption).lineLimit(1).truncationMode(.middle).frame(maxWidth: 160)
            if !draftInitImage.isEmpty {
                Button { draftInitImage = "" } label: {
                    Label(loc.t("Quitar imagen", "Clear image"), systemImage: "xmark.circle")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(GlassIconButtonStyle())
                .help(loc.t("Quita la imagen; los siguientes prompts vuelven a usar la de cada instancia.",
                            "Clears the image; following prompts use each instance's own again."))
            }
        }
        .help(loc.t("Imagen inicial (img2img) solo para los prompts que añadas con ella; sin imagen se usa la de la instancia que lo genere, y la intensidad siempre es la de la instancia.",
                    "Init image (img2img) only for the prompts you add with it; without one, the rendering instance's own image applies, and strength always comes from the instance."))
    }

    private func pickDraftImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["png", "jpg", "jpeg", "webp"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        // Start where the inputs already picked last time live.
        panel.directoryURL = LibraryLayout.input
        if panel.runModal() == .OK, let url = panel.url {
            draftInitImage = LibraryLayout.adoptInput(url.path)
        }
    }

    private func add() {
        pool.enqueue(draft, seed: draftSeed, targetInstanceID: draftTarget,
                     initImagePath: draftInitImage.isEmpty ? nil : draftInitImage)
        draft = ""
    }

    /// Tiny preview of a queued prompt's own img2img source (hover = filename).
    @ViewBuilder private func initImageThumb(_ path: String) -> some View {
        if let img = NSImage(contentsOfFile: path) {
            Image(nsImage: img).resizable().scaledToFill()
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 5))
                .help((path as NSString).lastPathComponent)
                .accessibilityLabel(loc.t("Imagen inicial", "Init image"))
        } else {
            Label(loc.t("Imagen inicial", "Init image"), systemImage: "photo")
                .labelStyle(.iconOnly).foregroundStyle(.secondary)
                .help((path as NSString).lastPathComponent)
        }
    }

    /// Subtle capsule tag naming an instance, matching the experimental badge style.
    private func instanceBadge(_ label: String) -> some View {
        Text(label)
            .font(.caption2)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.secondary.opacity(0.15), in: Capsule())
            .foregroundStyle(.secondary)
    }

    private func toggle() {
        if pool.queueActive {
            pool.stopQueue()
        } else {
            // The queue runs one instance at a time and each one wants the whole
            // card, so the chat server goes first; it restarts when you chat.
            server.releaseGPUForGeneration()
            pool.startQueue()
        }
    }
    private func save(_ g: GeneratedImage) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = g.url.lastPathComponent
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: g.url, to: dest)
        }
    }
}

/// Segmented list/grid switch shared by the queue feed and the instances canvas.
struct FeedLayoutPicker: View {
    @Binding var grid: Bool
    @EnvironmentObject var loc: Localizer

    var body: some View {
        HStack(spacing: 5) {
            Button { grid = false } label: {
                Image(systemName: "list.bullet")
            }
            .buttonStyle(GlassIconButtonStyle(active: !grid))
            .iconHelp(loc.t("Lista", "List"))

            Button { grid = true } label: {
                Image(systemName: "square.grid.2x2")
            }
            .buttonStyle(GlassIconButtonStyle(active: grid))
            .iconHelp(loc.t("Cuadrícula", "Grid"))
        }
        .help(loc.t("Resultados en lista o en cuadrícula.", "Results as a list or a grid."))
    }
}

/// Full configuration form of one instance: model (with inline install), prompt,
/// img2img, size, GPU, steps, seed, format and offload.
struct ImageInstanceForm: View {
    @Binding var cfg: ImageInstanceConfig
    /// The runner for this instance: only used to read back what the engine said
    /// about the LoRA it bound.
    @ObservedObject var gen: ImageGenerator
    let isPrimary: Bool
    let canRemove: Bool
    let busy: Bool
    let onRemove: () -> Void

    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var models: ModelStore
    @EnvironmentObject var server: ServerController
    @State private var paintingMask = false
    /// Bumped after a LoRA is moved between lists so both pickers rebuild.
    @State private var loraKindRevision = 0
    @AppStorage(SettingsKeys.port) private var chatPort = 8080
    /// Empty follows the chat; otherwise the router is asked for this model.
    @AppStorage(SettingsKeys.promptExpanderModel) private var expanderModel = ""
    @State private var expanding = false
    /// The engine is being started so the expander can talk to it.
    @State private var bootingExpander = false
    @State private var expandError: String?
    @State private var promptBeforeExpand: String?
    /// "Read the picture": the vision model writes the prompt from an image.
    @State private var readingPrompt = false
    @State private var readError: String?
    /// Qwen-Image 2.1 also returns the aspect ratio it composed for.
    @State private var suggestedRatio: String?

    // Which sections stay open, kept across launches. Model and prompt are always
    // visible; only the size starts unfolded, because it is what a run turns on.
    @AppStorage(SettingsKeys.imagenFoldRefs) private var referencesOpen = ImagenFoldDefaults.references
    @AppStorage(SettingsKeys.imagenFoldShape) private var shapeOpen = ImagenFoldDefaults.shape
    @AppStorage(SettingsKeys.imagenFoldLoRA) private var loraOpen = ImagenFoldDefaults.lora
    @AppStorage(SettingsKeys.imagenFoldRender) private var renderOpen = ImagenFoldDefaults.render

    private var model: ImageGenModel { cfg.resolvedModel(for: hardware) }
    private var installed: Bool { ImageGenerator.installed(model, in: models) }
    private var targetVRAM: Double { ImageControls.vram(of: cfg.gpuIndex) }
    private var auxGPU: Int? { cfg.auxGPU(gpuCount: hardware.gpus.count) }
    private var modelFitsGPU: Bool {
        model.fitsGPU(mainVRAM: targetVRAM, auxVRAM: auxGPU.map { ImageControls.vram(of: $0) })
    }
    /// Sizes the model can produce at all. Whether the card can hold one is a
    /// separate question, answered by `sizeFits(_:)` and shown next to the entry:
    /// dropping the size instead made a 1920 selection silently become 1024.
    private var baseSizes: [Int] {
        let list = ImageGenLimits.sizeList(maxLongEdge: model.maxLongEdge(
            drivesDisplay: ImageGenLimits.drivesDisplay(gpuIndex: cfg.gpuIndex)))
        // Filtering by the estimate is what the picker used to do; now the
        // entries are all there and the unreachable ones are marked.
        let fitting = ImageGenLimits.baseSizes(vramGB: targetVRAM, residentGB: model.residentGB,
                                               attnVRAMSq: model.attnVRAMSq,
                                               maxLongEdge: model.maxLongEdge(drivesDisplay: ImageGenLimits.drivesDisplay(gpuIndex: cfg.gpuIndex)),
                                               streamedAttention: ImageGenLimits.streamsAttention(gpuIndex: cfg.gpuIndex))
        // Keep at least one step past what fits, so "why not bigger" has an answer
        // in the menu instead of an unexplained ceiling.
        let nextUp = list.first { $0 > (fitting.max() ?? 512) }
        var out = list.filter { fitting.contains($0) }
        if let nextUp { out.append(nextUp) }
        return out.isEmpty ? [512] : out
    }

    private func sizeFits(_ base: Int) -> Bool {
        let short = max(256, Int((Double(base) * 9 / 16 / 64).rounded()) * 64)
        return ImageGenLimits.fits(width: base, height: short, vramGB: targetVRAM,
                                   residentGB: model.residentGB, attnVRAMSq: model.attnVRAMSq,
                                   streamedAttention: ImageGenLimits.streamsAttention(gpuIndex: cfg.gpuIndex))
    }
    private var fitsVRAM: Bool {
        let (w, h) = cfg.dimensions
        return ImageGenLimits.fits(width: w, height: h, vramGB: targetVRAM,
                                   residentGB: model.residentGB, attnVRAMSq: model.attnVRAMSq,
                                   streamedAttention: ImageGenLimits.streamsAttention(gpuIndex: cfg.gpuIndex))
    }
    /// Past the size the model itself was trained at, where it starts repeating the
    /// composition. Nothing to do with the card, so the note says whose limit it is.
    private var pastNativeSize: Bool {
        guard !cfg.isCustom, model.nativeLongEdge > 0 else { return false }
        let (w, h) = cfg.dimensions
        // a square-trained model is off its shape as soon as the frame is not square,
        // which the long edge alone does not catch (512x288 has a long edge of 512)
        return w > model.nativeLongEdge || (model.trainedSquareOnly && w != h)
    }

    private var nativeSizeMessage: String {
        if model.trainedSquareOnly && cfg.dimensions.0 != cfg.dimensions.1 {
            return loc.t("Este modelo se entrenó solo en cuadrado (%@x%@): en otros formatos saca manchas de color por muchos pasos que le des. Es límite del modelo, no de la app.", "This model was trained on square frames only (%@x%@): any other shape comes back with colour blotches however many steps you give it. That is the model's limit, not the app's.", "\(model.nativeLongEdge)", "\(model.nativeLongEdge)")
        }
        return loc.t("Por encima de los %@ px con los que se entrenó este modelo: puede repetir la composición (dos horizontes, sujetos duplicados). Es límite del modelo, no de la app.", "Above the %@ px this model was trained at: it may repeat the composition (two horizons, duplicated subjects). That is the model's limit, not the app's.", "\(model.nativeLongEdge)")
    }

    private var nativeSizeNote: some View {
        Label(nativeSizeMessage, systemImage: "info.circle")
            .font(.caption2).foregroundStyle(.secondary)
    }

    /// Fits, but close enough to the VRAM ceiling that a freeze or crash is possible.
    private var nearVRAMLimit: Bool {
        let (w, h) = cfg.dimensions
        return fitsVRAM && ImageGenLimits.vramFraction(width: w, height: h, vramGB: targetVRAM,
                                                       residentGB: model.residentGB,
                                                       attnVRAMSq: model.attnVRAMSq,
                                                       streamedAttention: ImageGenLimits.streamsAttention(gpuIndex: cfg.gpuIndex)) >= 0.8
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            modelPicker
                .onChange(of: cfg.modelID) { _, _ in clearSuggestion() }
            if cfg.isCustom { customSetup }
            if !cfg.isCustom && !modelFitsGPU { vramClassNote }
            if !cfg.isCustom && !installed {
                installBox
            } else {
                Text(loc.t("Descripción", "Prompt")).font(.headline)
                promptEditor
                negativePromptSection
                referenceFold
                shapeFold
                if !fitsVRAM { vramWarning }
                else if nearVRAMLimit { nearLimitNote }
                if pastNativeSize { nativeSizeNote }
                // Only Krea 2 binds prompt-tag LoRAs; on any other model the tag
                // would be loaded and apply zero layers, so the section is not
                // offered at all rather than explained away.
                if model.supportsLoRA { loraFold }
                renderFold
            }
            if canRemove {
                Button(role: .destructive, action: onRemove) {
                    Label(loc.t("Quitar instancia", "Remove instance"), systemImage: "trash")
                }
                .glassButton().controlSize(.small)
                .foregroundStyle(.red)
                .disabled(busy)
                .help(loc.t("Elimina esta instancia.", "Removes this instance."))
            }
        }
        // Picking a LoRA leaves the prompt alone: the tag is added when the run
        // starts, so the box keeps only what the user wrote.
    }

    // MARK: folds

    /// Reference images and the img2img source: chosen per subject, not per run.
    private var referenceFold: some View {
        FoldSection(loc.t("参考图与图生图", "References and img2img"),
                    systemImage: "photo.on.rectangle.angled",
                    summary: referenceSummary,
                    expanded: $referencesOpen,
                    showsDivider: true) {
            if model.maxReferenceImages > 0 {
                referenceImagesSection(limit: model.maxReferenceImages)
            } else if model.referencesWithEditLoRA > 0 {
                if effectiveRefLimit > 0 {
                    referenceImagesSection(limit: effectiveRefLimit)
                } else {
                    Label(loc.t("Las imágenes de referencia necesitan un LoRA de edición: se elige en la sección LoRA, un poco más abajo. Sin él, usa la imagen inicial de aquí abajo.",
                                "Reference images need an edit LoRA: pick one in the LoRA section just below. Without one, use the init image below."),
                          systemImage: "info.circle")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            } else {
                Label(loc.t("Este modelo no acepta imágenes de referencia; usa la imagen inicial de abajo.",
                            "This model does not take reference images; use the init image below."),
                      systemImage: "info.circle")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            img2imgSection
        }
    }

    private var referenceSummary: String {
        var parts: [String] = []
        if !cfg.referenceImagePaths.isEmpty {
            parts.append(loc.t("%@ 张参考", "%@ references", "\(cfg.referenceImagePaths.count)"))
        }
        if !cfg.initImagePath.isEmpty { parts.append(loc.t("图生图", "img2img")) }
        return parts.isEmpty ? loc.t("未选择", "none") : parts.joined(separator: " · ")
    }

    /// The frame: ratio, base size, and the pixel count it works out to.
    private var shapeFold: some View {
        FoldSection(loc.t("尺寸", "Size"),
                    systemImage: "rectangle.arrowtriangle.2.outward",
                    summary: shapeSummary,
                    expanded: $shapeOpen,
                    showsDivider: true) {
            VStack(alignment: .leading, spacing: 12) {
                shapeGrid
                dimensionsFootnote
            }
        }
    }

    private var shapeSummary: String {
        let (w, h) = cfg.dimensions
        let ratio = cfg.aspectValue == .custom ? cfg.customAspect : cfg.aspectValue.rawValue
        return "\(w)×\(h) · \(ratio)"
    }

    /// LoRAs get their own fold: one is a look, the other unlocks references,
    /// and both are picked once per style rather than per run.
    private var loraFold: some View {
        FoldSection(loc.t("LoRA", "LoRA"),
                    systemImage: "puzzlepiece.extension",
                    summary: loraSummary,
                    expanded: $loraOpen,
                    showsDivider: true) {
            VStack(alignment: .leading, spacing: 14) {
                styleLoRARow
                if model.referencesWithEditLoRA > 0 {
                    editLoRARow
                }
                // What actually reaches sd-cli, so "it had no effect" can be
                // checked before spending a render.
                Text(loraTagPreview)
                    .font(.caption2).monospaced()
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if let bound = gen.loraBinding {
                    if bound.applied == 0 {
                        Label(loc.t("El motor no ha enlazado ninguna capa de este LoRA (0/%@): no es de Krea 2 y no cambia nada. Prueba con otro archivo.",
                                    "The engine bound none of this LoRA's layers (0/%@): it is not a Krea 2 LoRA, so it changes nothing. Try another file.")
                                    .replacingOccurrences(of: "%@", with: "\(bound.total)"),
                              systemImage: "exclamationmark.triangle")
                            .font(.caption2).foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Text(loc.t("El motor ha enlazado %@ capas del LoRA.",
                                   "The engine bound %@ of the LoRA's layers.")
                                .replacingOccurrences(of: "%@", with: "\(bound.applied)/\(bound.total)"))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                }
                let triggers = ImageGenerator.triggerWords(forLoRA: cfg.styleLoRAPath)
                if !triggers.isEmpty {
                    Text(loc.t("Palabras de activación: %@. Añádelas a la descripción si quieres el estilo más marcado.",
                               "Trigger words: %@. Add them to the prompt to push the style harder.")
                             .replacingOccurrences(of: "%@", with: triggers.joined(separator: "、")))
                        .font(.caption2).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            // Rebuild both pickers after a file is moved between the two lists:
            // they read the folder on every pass, but nothing else would tell
            // SwiftUI that the answer changed.
            .id(loraKindRevision)
        }
    }

    private var loraTagPreview: String {
        let edit = URL(fileURLWithPath: cfg.editLoRAPath).deletingPathExtension().lastPathComponent
        let style = URL(fileURLWithPath: cfg.styleLoRAPath).deletingPathExtension().lastPathComponent
        let tags = ImageGenerator.loraTags(edit: edit, style: style, styleWeight: cfg.styleLoRAWeight,
                                           hasEdit: !cfg.editLoRAPath.isEmpty,
                                           hasStyle: !cfg.styleLoRAPath.isEmpty)
        return tags.isEmpty
            ? loc.t("提示词里不附加 LoRA", "No LoRA tag in the prompt")
            : loc.t("提示词附加：", "Prompt gets: ") + tags.joined(separator: " ")
    }

    private var loraSummary: String {
        var parts: [String] = []
        if cfg.styleLoRAPath.isEmpty {
            parts.append(loc.t("风格：无", "style: none"))
        } else {
            let name = URL(fileURLWithPath: cfg.styleLoRAPath).deletingPathExtension().lastPathComponent
            // Built by hand: the summary is a one-liner, and a %.2f left inside a
            // localized string only gets filled when the translation keeps it.
            let weight = String(format: "%.2f", cfg.styleLoRAWeight)
            parts.append(loc.t("风格：%@ ×", "style: %@ ×", name) + weight)
        }
        if !cfg.editLoRAPath.isEmpty {
            let name = URL(fileURLWithPath: cfg.editLoRAPath).deletingPathExtension().lastPathComponent
            parts.append(loc.t("编辑：%@", "edit: %@", name))
        }
        return parts.joined(separator: " · ")
    }

    /// Steps, seed, format, speed knobs: tuned once, then out of the way.
    private var renderFold: some View {
        FoldSection(loc.t("渲染", "Render"),
                    systemImage: "slider.horizontal.3",
                    summary: renderSummary,
                    expanded: $renderOpen,
                    showsDivider: true) {
            renderGrid
        }
    }

    private var renderSummary: String {
        var parts = [loc.t("%@ 步", "%@ steps", "\(model.steps(cfg.steps))")]
        parts.append(cfg.seed >= 0 ? "\(loc.t("种子", "seed")) \(cfg.seed)" : loc.t("种子随机", "random seed"))
        parts.append(cfg.format.uppercased())
        if cfg.fastMode != ImageFastMode.off.rawValue,
           let mode = ImageFastMode(rawValue: cfg.fastMode) {
            parts.append(fastModeLabel(mode))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: model

    /// Model chooser: every catalog model, with a note on ones too big for this
    /// GPU. Switching resets the step count to the new model's tuned default.
    private var modelPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(loc.t("Modelo", "Model")).font(.caption).foregroundStyle(.secondary)
            Picker("", selection: $cfg.modelID) {
                ForEach(ImageGenCatalog.models) { m in
                    let fits = m.fitsVRAMClass(targetVRAM)
                    Text(fits ? m.name : "\(m.name) · \(Int(m.minVRAMGB)) GB+").tag(m.id)
                }
                Divider()
                Text(loc.t("Personalizado…", "Custom…")).tag(ImageGenCatalog.customID)
            }
            .labelsHidden()
            .onChange(of: cfg.modelID) {
                if !cfg.isCustom { cfg.steps = model.defaultSteps }
                if !cfg.fastModeValue.supports(model) { cfg.fastMode = ImageFastMode.off.rawValue }
                // a square-trained model renders any other shape with colour blotches, so
                // land on the one it knows instead of keeping the previous model's framing
                if model.trainedSquareOnly { cfg.aspect = ImageAspect.square.rawValue }
                clampBaseSize()
            }
            .onChange(of: cfg.gpuIndex) { clampBaseSize() }
            .onAppear {
                if ImageGenCatalog.model(id: cfg.modelID) == nil && !cfg.isCustom {
                    cfg.modelID = model.id
                }
                // a framing saved under another model can be one this one no longer offers,
                // which would leave the picker showing nothing at all
                if !offeredAspects.contains(where: { $0.rawValue == cfg.aspect }) {
                    cfg.aspect = (offeredAspects.first ?? .square).rawValue
                }
                clampBaseSize()
            }
            Text(model.detail(loc.isSpanish)).font(.caption2).foregroundStyle(.secondary)
        }
    }

    /// Keep the base size within what the target GPU can hold (a smaller card,
    /// or a GPU switch, can drop the previously chosen size).
    /// A suggested ratio belongs to the model that suggested it.
    private func clearSuggestion() { suggestedRatio = nil }

    private func clampBaseSize() {
        guard !baseSizes.contains(cfg.baseSize) else { return }
        // Switching to a smaller card or a smaller model can leave a size that no
        // longer exists: fall back to the largest one the card can actually hold.
        cfg.baseSize = baseSizes.last(where: { sizeFits($0) }) ?? 512
    }

    /// Inline install: the missing components with their sizes/progress and one
    /// download action, right where the model was picked.
    private var installBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.components) { componentRow($0) }
            Button {
                for comp in model.components {
                    models.downloadImageComponent(urlString: comp.urlString, fileName: comp.fileName,
                                                  formerFileNames: comp.formerFileNames)
                }
            } label: {
                Label(loc.t("Descargar todo (%.1f GB)", "Download all (%.1f GB)")
                        .replacingOccurrences(of: "%.1f", with: String(format: "%.1f", model.totalGB)),
                      systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .glassButton(prominent: true)
            .help(loc.t("Descarga los componentes del modelo.", "Download the model's components."))
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
    }

    private func componentRow(_ comp: ImageGenComponent) -> some View {
        let present = models.hasComponent(comp)
        return HStack(spacing: 8) {
            Image(systemName: present ? "checkmark.circle.fill" : "circle.dashed")
                .foregroundStyle(present ? .green : .secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(comp.label(loc.isSpanish)).font(.caption)
                Text(comp.fileName).font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if let item = models.imageDownload(fileName: comp.fileName) {
                InlineDownloadProgress(item: item)
            } else if !present {
                Text(String(format: "%.1f GB", comp.sizeGB))
                    .font(.system(size: 10, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
    }

    private var customSetup: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(loc.t("Tipo", "Kind"), selection: $cfg.customIsDiffusion) {
                Text(loc.t("Checkpoint completo", "Full checkpoint")).tag(false)
                Text(loc.t("Modelo de difusión", "Diffusion model")).tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .help(loc.t("Un checkpoint (SD, SDXL) lleva dentro el VAE y el codificador. Un modelo de difusión suelto (Z-Image, Flux 2, Qwen-Image) necesita además su VAE y su codificador de texto.",
                        "A checkpoint (SD, SDXL) bundles its VAE and encoder. A bare diffusion model (Z-Image, Flux 2, Qwen-Image) also needs its VAE and text encoder."))
            filePickRow(loc.t("Archivo del modelo", "Model file"), path: $cfg.customModelPath,
                        types: ["safetensors", "gguf", "ckpt"])
            filePickRow(cfg.customIsDiffusion ? "VAE" : loc.t("VAE (opcional)", "VAE (optional)"),
                        path: $cfg.customVAEPath, types: ["safetensors", "gguf"])
            if cfg.customIsDiffusion {
                filePickRow(loc.t("Codificador de texto", "Text encoder"),
                            path: $cfg.customTextEncoderPath, types: ["safetensors", "gguf"])
                if cfg.customVAEPath.isEmpty || cfg.customTextEncoderPath.isEmpty {
                    Label(loc.t("Un modelo de difusión no genera nada sin su VAE y su codificador de texto.",
                                "A diffusion model renders nothing without its VAE and text encoder."),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            HStack(spacing: 6) {
                Text("CFG").font(.callout)
                Spacer(minLength: 8)
                TextField("", value: $cfg.customCfg, format: .number)
                    .workspaceTextField().frame(width: 70)
                    .help(loc.t("Guía. Modelos turbo ~1, normales ~7. Según la ficha del modelo.",
                                "Guidance. Turbo models ~1, normal ~7. Per the model's card."))
            }
            Text(loc.t("Formatos: .safetensors / .gguf. Ajusta pasos y CFG según tu modelo (los turbo suelen querer CFG 1).",
                       "Formats: .safetensors / .gguf. Set steps and CFG to match your model (turbo ones usually want CFG 1)."))
                .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: prompt & settings

    /// Who writes the prompt. Empty means the chat's loaded model; a name asks the
    /// router for that one, so a small model can do the writing.
    private var expanderMenu: some View {
        PromptExpanderControl(selection: $expanderModel,
                              isBusy: expanding,
                              canExpand: !cfg.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                              busyText: bootingExpander
                                  ? loc.t("正在载入模型…", "Loading model…") : nil,
                              onExpand: { expandPrompt() })
    }

    /// nil = let `LocalLLM` fall back to the chat's router alias; a picked model is
    /// stored as a path and sent as the alias the router knows.
    private var expanderChoice: String? {
        PromptExpander.routerAlias(for: expanderModel, in: models.models)
    }

    /// Every picture this instance would send to the engine, in prompt order.
    private var sourcePictures: [String] {
        ([cfg.initImagePath ?? ""] + cfg.referenceImagePaths).filter { !$0.isEmpty }
    }

    /// "Read the picture": fills the prompt from what the vision model sees, which
    /// is the only way an uploaded photo becomes a prompt without the user typing it.
    private var readPictureButton: some View {
        Button { readPromptFromPicture() } label: {
            Label(readingPrompt
                  ? loc.t("Leyendo la imagen…", "Reading the picture…")
                  : loc.t("Leer la imagen", "Read the picture"),
                  systemImage: "text.viewfinder")
                .font(.caption2)
        }
        .buttonStyle(.plain)
        .foregroundStyle(sourcePictures.isEmpty ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
        .disabled(sourcePictures.isEmpty || readingPrompt)
        .help(sourcePictures.isEmpty
              ? loc.t("Primero elige una imagen de inicio o una referencia: se escribe desde la que hay.",
                      "Pick an init image or a reference first: the prompt is written from it.")
              : loc.t("Un modelo de visión mira la imagen y escribe el prompt en inglés.",
                      "A vision model looks at the picture and writes the prompt in English."))
    }

    private func readPromptFromPicture() {
        guard let path = sourcePictures.first, !readingPrompt else { return }
        readingPrompt = true
        readError = nil
        let port = chatPort
        let family = ImagePromptExpander.family(model.name)
        // A caption is a read, not a reason: the smallest installed VL is enough.
        let alias = ReferenceCaptioner.visionModel(in: models.models)
        let noServer = loc.t("El servidor local no arrancó; leer la imagen lo necesita.",
                             "The local server would not start; reading pictures needs it.")
        Task {
            let ready = await server.ensureRunningForPromptWork()
            guard ready else {
                await MainActor.run {
                    readError = noServer
                    readingPrompt = false
                }
                return
            }
            do {
                let text = try await ImagePromptReader.read(path: path, port: port,
                                                            model: alias, family: family)
                await MainActor.run {
                    if promptBeforeExpand == nil, !cfg.prompt.isEmpty { promptBeforeExpand = cfg.prompt }
                    cfg.prompt = text
                    suggestedRatio = nil
                    readingPrompt = false
                }
            } catch {
                await MainActor.run {
                    readError = error.localizedDescription
                    readingPrompt = false
                }
            }
        }
    }

    private var promptEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                expanderMenu
                readPictureButton
                if let before = promptBeforeExpand, !expanding {
                    Button {
                        cfg.prompt = before
                        promptBeforeExpand = nil
                        expandError = nil
                    } label: {
                        Label(loc.t("Deshacer", "Undo"), systemImage: "arrow.uturn.backward")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Spacer()
            }
            TextEditor(text: $cfg.prompt)
                .font(.body).frame(minHeight: 96)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    if cfg.prompt.isEmpty {
                        Text(isPrimary
                             ? loc.t("Un zorro fotorrealista en un bosque nevado al atardecer…",
                                     "A photorealistic fox in a snowy forest at golden hour…")
                             : loc.t("Vacío: usa la descripción de la Instancia 1. Escribe aquí para personalizarla…",
                                     "Empty: uses Instance 1's prompt. Type here to customize it…"))
                            .font(.body).foregroundStyle(.tertiary)
                            .padding(.horizontal, 13).padding(.vertical, 16).allowsHitTesting(false)
                    }
                }
            if let expandError {
                Label(expandError, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let readError {
                Label(readError, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let ratio = suggestedRatio {
                HStack(spacing: 8) {
                    Text(loc.t("画幅建议", "Suggested ratio") + " " + ratio)
                        .font(.caption).foregroundStyle(.secondary)
                    Button(loc.t("应用", "Apply")) {
                        cfg.aspect = ImageAspect.custom.rawValue
                        cfg.customAspect = ratio
                        suggestedRatio = nil
                    }
                    .buttonStyle(.link).font(.caption)
                    Spacer()
                }
            }
        }
    }

    /// One sentence in, a full image prompt out, from the model the chat has loaded.
    private func expandPrompt() {
        let sentence = cfg.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sentence.isEmpty, !expanding else { return }
        let context = ImagePromptExpander.Context(model: model.name,
                                                  hasInit: !(cfg.initImagePath ?? "").isEmpty,
                                                  // The init image and the references
                                                  // go to the writer, so it describes
                                                  // what is really there.
                                                  pictures: ([cfg.initImagePath ?? ""] + cfg.referenceImagePaths)
                                                      .filter { !$0.isEmpty })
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
                let result = try await ImagePromptExpander.expand(sentence, port: port,
                                                                 context: context,
                                                                 model: expanderChoice)
                await MainActor.run {
                    promptBeforeExpand = promptBeforeExpand ?? cfg.prompt
                    cfg.prompt = result.prompt
                    suggestedRatio = result.ratio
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

    /// img2img: optionally seed generation from an existing image. Strength shows
    /// only once an image is chosen (how much to transform it).
    private var negativePromptSection: some View {
        let tip = loc.t("Lo que NO debe aparecer. Solo surte efecto por encima de CFG 1: a CFG 1 el motor no calcula esa rama.",
                        "What must NOT appear. It only takes effect above CFG 1: at CFG 1 the engine does not compute that branch.")
        return VStack(alignment: .leading, spacing: 6) {
            Text(loc.t("Prompt negativo", "Negative prompt")).font(.subheadline).help(tip)
            TextEditor(text: $cfg.negativePrompt)
                .font(.callout).frame(minHeight: 44)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                .overlay(alignment: .topLeading) {
                    if cfg.negativePrompt.isEmpty {
                        Text(loc.t("borroso, deforme, marca de agua, texto…",
                                   "blurry, deformed, watermark, text…"))
                            .font(.callout).foregroundStyle(.tertiary)
                            .padding(.horizontal, 13).padding(.vertical, 15).allowsHitTesting(false)
                    }
                }
                .help(tip)
            if model.cfgScale <= 1, !cfg.negativePrompt.isEmpty {
                Label(loc.t("Este modelo va a CFG %@ y no usa el prompt negativo. Necesita un modelo con CFG mayor que 1 (SD 1.5, Qwen-Image) o subir el CFG en un modelo propio.", "This model runs at CFG %@ and ignores the negative prompt. It needs a model with CFG above 1 (SD 1.5, Qwen-Image), or a higher CFG on your own model.", "\(String(format: "%.1f", model.cfgScale))"),
                      systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.yellow)
            }
        }
    }

    /// Reference images (edit mode): the model reads them and keeps what they show,
    /// which is a different thing from img2img seeding the noise with one.
    private func referenceImagesSection(limit: Int) -> some View {
        let tip = loc.t("Imágenes que el modelo mira para editar: describe el cambio en la descripción y menciona cada una como <image1>, <image2>… El motor las escala a \(model.referenceResolution) px de lado.",
                        "Images the model looks at to edit: describe the change in the prompt and refer to each one as <image1>, <image2>… The engine scales them to \(model.referenceResolution) px a side.")
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(loc.t("Imágenes de referencia", "Reference images"))
                    .font(.subheadline).lineLimit(1).help(tip)
                Spacer(minLength: 6)
                Text("\(cfg.referenceImagePaths.count)/\(limit)")
                    .font(.caption).foregroundStyle(.secondary).fixedSize().help(tip)
            }
            // One line per reference, never wider than the column: the file name
            // shrinks with the panel instead of pushing the rest of the row out.
            ForEach(Array(cfg.referenceImagePaths.enumerated()), id: \.offset) { index, path in
                HStack(spacing: 7) {
                    ReferenceThumbnail(path: path, side: 30)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text("<image\(index + 1)>")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                            Text((path as NSString).lastPathComponent)
                                .font(.caption).lineLimit(1).truncationMode(.middle)
                        }
                        if let size = ReferenceProbe.pixels(path) {
                            Text("\(Int(size.width))×\(Int(size.height))")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        cfg.referenceImagePaths.remove(at: index)
                    } label: { Label(loc.t("Quitar", "Remove"), systemImage: "xmark.circle") }
                        .labelStyle(.iconOnly)
                        .buttonStyle(GlassIconButtonStyle())
                        .iconHelp(loc.t("Quitar esta referencia", "Remove this reference"))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if cfg.referenceImagePaths.count < limit {
                Button {
                    pickFile(types: ["png", "jpg", "jpeg", "webp"]) { cfg.referenceImagePaths.append($0) }
                } label: { Label(loc.t("Añadir referencia…", "Add reference…"), systemImage: "photo.badge.plus") }
                    .font(.caption).help(tip)
            }
        }
    }

    /// References a model only takes once its edit LoRA is loaded (Krea 2).
    private var effectiveRefLimit: Int {
        model.maxReferenceImages > 0
            ? model.maxReferenceImages
            : (cfg.editLoRAPath.isEmpty ? 0 : model.referencesWithEditLoRA)
    }

    /// Edit LoRAs are the ones the engine knows a reference preset for; a style
    /// LoRA dropped in here only produces noise, so the list is filtered by name.
    private var editLoRAFiles: [URL] {
        guard let dir = ImageGenPool.loraDirectory() else { return [] }
        return ImageGenPool.loraFiles(in: dir).filter { f in
            !f.lastPathComponent.lowercased().hasPrefix("h3_") && ImageGenPool.kind(ofLoRA: f.path) == .edit
        }
    }

    /// The user knows better than the file name whether a LoRA is an edit one,
    /// so a click moves it to the other list for good (`lora-kinds.json`). The
    /// selection is cleared first: keeping a file selected in a list it no
    /// longer belongs to is how the two lists drift apart.
    private func reclassify(_ path: String, as kind: ImageLoRAKind) {
        guard !path.isEmpty else { return }
        ImageGenPool.setKind(kind, forLoRA: path)
        if kind == .style, cfg.editLoRAPath == path {
            cfg.editLoRAPath = ""
            cfg.referenceImagePaths = []
        } else if kind == .edit, cfg.styleLoRAPath == path {
            cfg.styleLoRAPath = ""
        }
        loraKindRevision += 1
    }

    /// Picks the edit LoRA. The engine takes LoRAs by prompt tag, so the file's
    /// folder is handed to sd-cli and the stem goes into the prompt.
    private var editLoRARow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(loc.t("LoRA de edición", "Edit LoRA")).font(.callout)
            HStack(spacing: 8) {
                Picker("", selection: $cfg.editLoRAPath) {
                    Text(loc.t("无", "None")).tag("")
                    ForEach(editLoRAFiles, id: \.path) { f in
                        Text(f.deletingPathExtension().lastPathComponent).tag(f.path)
                    }
                    if !cfg.editLoRAPath.isEmpty && !editLoRAFiles.contains(where: { $0.path == cfg.editLoRAPath }) {
                        Text(URL(fileURLWithPath: cfg.editLoRAPath).deletingPathExtension().lastPathComponent)
                            .tag(cfg.editLoRAPath)
                    }
                }.labelsHidden().frame(maxWidth: 260, alignment: .leading)
                Button {
                    pickLoRA { cfg.editLoRAPath = $0 }
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help(loc.t("选择其他文件…", "Choose another file…"))
                if !cfg.editLoRAPath.isEmpty {
                    Button {
                        reclassify(cfg.editLoRAPath, as: .style)
                    } label: { Image(systemName: "arrow.left.arrow.right") }
                        .buttonStyle(.borderless)
                        .help(loc.t("Marcar como LoRA de estilo", "Mark as style LoRA"))
                    Button {
                        cfg.editLoRAPath = ""
                        cfg.referenceImagePaths = []
                    } label: { Label(loc.t("Quitar", "Remove"), systemImage: "xmark.circle") }
                        .labelStyle(.iconOnly)
                        .buttonStyle(GlassIconButtonStyle())
                        .iconHelp(loc.t("Quitar el LoRA y las referencias", "Drop the LoRA and the references"))
                }
                Spacer(minLength: 0)
            }
            Text(loc.t("Activa las imágenes de referencia de Krea 2. La lista solo muestra LoRAs de edición: uno de estilo aquí no hace nada.",
                       "Turns Krea 2's reference images on. The list only shows edit LoRAs: a style one here does nothing."))
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var img2imgSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            filePickRow(loc.t("Imagen inicial (img2img)", "Init image (img2img)"),
                        path: $cfg.initImagePath, types: ["png", "jpg", "jpeg", "webp"])
            if !cfg.initImagePath.isEmpty {
                let strengthTip = loc.t("Cuánto cambia la imagen inicial. Bajo (~0.3) conserva la composición; alto (~0.8) la reinventa.",
                                        "How much the init image changes. Low (~0.3) keeps the composition; high (~0.8) reinvents it.")
                HStack(spacing: 6) {
                    Text(loc.t("Intensidad", "Strength")).font(.caption).help(strengthTip)
                    Slider(value: $cfg.strength, in: 0.1...1.0).help(strengthTip)
                    Text(String(format: "%.2f", cfg.strength))
                        .font(.system(size: 11, design: .monospaced)).frame(width: 34).help(strengthTip)
                }
                if initImageRatioMismatch {
                    Label(loc.t("La imagen inicial tiene otra proporción que el marco elegido; puede recortar o deformar (p. ej. cabezas cortadas). Usa una referencia con la misma proporción.",
                                "The init image has a different ratio than the chosen frame; it may crop or distort (e.g. cut-off heads). Use a reference with the same ratio."),
                          systemImage: "aspectratio")
                        .font(.caption2).foregroundStyle(.yellow)
                }
                maskRow
            }
        }
    }

    private var maskRow: some View {
        let tip = loc.t("Retoca solo una zona (inpainting). Blanco = repinta, negro = conserva. Del tamaño de la imagen inicial. Sin máscara se repinta todo.",
                        "Repaints one area only (inpainting). White = repaint, black = keep. Same size as the init image. Without one, everything is repainted.")
        return VStack(alignment: .leading, spacing: 4) {
            filePickRow(loc.t("Máscara (inpainting, opcional)", "Mask (inpainting, optional)"),
                        path: $cfg.maskPath, types: ["png", "jpg", "jpeg", "webp"])
                .help(tip)
            Button { paintingMask = true } label: {
                Label(cfg.maskPath.isEmpty
                      ? loc.t("Pintar la zona", "Paint the area")
                      : loc.t("Volver a pintarla", "Paint it again"),
                      systemImage: "paintbrush.pointed")
                    .frame(maxWidth: .infinity)
            }
            .glassButton().controlSize(.small)
            .disabled(cfg.initImagePath.isEmpty)
            .help(loc.t("Pinta la máscara sobre la imagen inicial en vez de preparar un PNG aparte.",
                        "Paint the mask over the init image instead of preparing a separate PNG."))
            .sheet(isPresented: $paintingMask) {
                MaskEditorView(initImagePath: cfg.initImagePath,
                               outputDirectory: models.inputDirectory,
                               maskPath: $cfg.maskPath)
                    .environmentObject(loc)
            }
            if !cfg.maskPath.isEmpty {
                Text(tip).font(.caption2).foregroundStyle(.secondary)
                if maskSizeMismatch {
                    Label(loc.t("La máscara no tiene el mismo tamaño en píxeles que la imagen inicial; la zona retocada saldrá desplazada.",
                                "The mask is not the same pixel size as the init image; the repainted area will land off-target."),
                          systemImage: "exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(.yellow)
                }
            }
        }
    }

    private var maskSizeMismatch: Bool {
        guard !cfg.maskPath.isEmpty, !cfg.initImagePath.isEmpty,
              let a = Self.pixelSize(cfg.initImagePath), let b = Self.pixelSize(cfg.maskPath)
        else { return false }
        return a != b
    }

    private static func pixelSize(_ path: String) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double,
              let h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
        return CGSize(width: w, height: h)
    }

    /// The init image's pixel ratio vs the chosen frame's; a big gap warns about
    /// img2img cropping (cut-off subjects). Reads only the header, not the pixels.
    private var initImageRatioMismatch: Bool {
        guard !cfg.initImagePath.isEmpty,
              let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: cfg.initImagePath) as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? Double,
              let ph = props[kCGImagePropertyPixelHeight] as? Double, pw > 0, ph > 0 else { return false }
        let (w, h) = cfg.dimensions
        let target = Double(w) / Double(h)
        return abs(target - pw / ph) / target > 0.08
    }

    /// Framings this model is worth offering: a square-trained one gets only the square,
    /// since the rest come back blotchy no matter the step count.
    private var offeredAspects: [ImageAspect] {
        guard !cfg.isCustom, model.trainedSquareOnly else { return ImageAspect.allCases }
        return [.square]
    }

    /// Shape and ratio: the two numbers that decide whether a frame is possible.
    private var shapeGrid: some View {
        VStack(spacing: 12) {
            row(loc.t("Proporción", "Aspect ratio"),
                loc.t("Marco de la imagen. Se ajusta a múltiplos de 64 px.",
                      "Image framing. Snapped to multiples of 64 px.")) {
                Picker("", selection: $cfg.aspect) {
                    ForEach(offeredAspects) { a in
                        Text(a == .custom ? loc.t("Personalizado", "Custom") : a.rawValue).tag(a.rawValue)
                    }
                }.labelsHidden().frame(width: 96, alignment: .trailing)
            }
            if cfg.aspectValue == .custom {
                row(loc.t("Proporción W:H", "Ratio W:H"),
                    loc.t("Proporción libre como 21:9 (cine) o 3:2. El lado largo respeta el Tamaño base y la VRAM: no fija píxeles arbitrarios, así no cuelga la GPU.",
                          "Free ratio like 21:9 (cinema) or 3:2. The long edge respects the Base size and VRAM: it sets no arbitrary pixel count, so the GPU can't hang.")) {
                    TextField("21:9", text: $cfg.customAspect)
                        .workspaceTextField().frame(width: 96)
                }
            }
            row(loc.t("Tamaño base", "Base size"),
                loc.t("Lado largo en píxeles. El máximo se ajusta a la VRAM de la GPU.",
                      "Long edge in pixels. The maximum adapts to the GPU's VRAM.")) {
                Picker("", selection: $cfg.baseSize) {
                    ForEach(baseSizes, id: \.self) { size in
                        Text(sizeFits(size) ? "\(size) px" : "\(size) px · " + loc.t("显存不足", "over VRAM"))
                            .tag(size)
                    }
                }.labelsHidden().frame(width: 130, alignment: .trailing)
            }
        }
    }

    /// Everything that decides how the frame is sampled: which GPU, how many
    /// steps, which seed, what file. Set once per model and then folded away.
    private var renderGrid: some View {
        VStack(spacing: 12) {
            if !hardware.gpus.isEmpty {
                row("GPU",
                    loc.t("GPU que hará la generación de esta instancia.",
                          "GPU that runs this instance's generation.")) {
                    if hardware.gpus.count > 1 {
                        Picker("", selection: $cfg.gpuIndex) {
                            ForEach(Array(hardware.gpus.enumerated()), id: \.offset) { i, g in
                                Text(g.name).tag(i)
                            }
                        }.labelsHidden().frame(width: 140, alignment: .trailing)
                    } else {
                        // A single GPU: show which one, without a redundant picker.
                        Text(hardware.gpus[0].name)
                            .font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.tail).frame(width: 140, alignment: .trailing)
                    }
                }
            }
            if hardware.gpus.count > 1 {
                row(loc.t("Encoder/VAE en GPU", "Encoder/VAE on GPU"),
                    loc.t("Manda el text-encoder y el VAE a otra GPU y deja esta libre para el modelo de difusión: caben modelos más grandes o imágenes mayores.",
                          "Moves the text encoder and VAE to another GPU, leaving this one to the diffusion model: bigger models or larger frames fit.")) {
                    Picker("", selection: $cfg.auxGPUIndex) {
                        Text(loc.t("Misma GPU", "Same GPU")).tag(-1)
                        ForEach(Array(hardware.gpus.enumerated()), id: \.offset) { i, g in
                            if i != cfg.gpuIndex { Text(g.name).tag(i) }
                        }
                    }.labelsHidden().frame(width: 140, alignment: .trailing)
                    .onChange(of: cfg.gpuIndex) {
                        if cfg.auxGPUIndex == cfg.gpuIndex { cfg.auxGPUIndex = -1 }
                    }
                }
            }
            row(loc.t("Pasos", "Steps"),
                model.sigmas.isEmpty
                    ? loc.t("Iteraciones de muestreo. Los modelos turbo/distilled están afinados para pocos pasos.",
                            "Sampling iterations. Turbo/distilled models are tuned for few steps.")
                    : loc.t("Este modelo va a %@ pasos fijos: trae su propio calendario de ruido y con otro la imagen sale mal.",
                            "This model runs a fixed %@ steps: it ships its own noise schedule, and any other one spoils the image.",
                            "\(model.steps(cfg.steps))")) {
                Stepper(value: $cfg.steps, in: 4...30) { Text("\(model.steps(cfg.steps))").monospacedDigit() }.frame(width: 96, alignment: .trailing)
                    .disabled(!model.sigmas.isEmpty)
            }
            row(loc.t("Semilla", "Seed"),
                loc.t("-1 = aleatoria. Fija un número para reproducir la misma imagen; distinta semilla = variación.",
                      "-1 = random. Set a number to reproduce the same image; a different seed = a variation.")) {
                TextField("", value: $cfg.seed, format: .number).workspaceTextField().frame(width: 96)
            }
            row(loc.t("Formato", "Format"),
                loc.t("JPG pesa mucho menos; PNG es sin pérdida.",
                      "JPG is far lighter; PNG is lossless.")) {
                Picker("", selection: $cfg.format) {
                    ForEach(ImageFormat.allCases) { Text($0.rawValue.uppercased()).tag($0.rawValue) }
                }.labelsHidden().frame(width: 96, alignment: .trailing)
            }
            row(loc.t("Modo rápido", "Fast mode"),
                loc.t("Reutiliza pasos del muestreo en vez de recalcularlos. Más rápido, pero cambia el detalle de la imagen. En Qwen-Image 2.1 a 25 pasos, aproximadamente: cache-dit 1.46x, spectrum 1.91x, easycache 2.06x.",
                      "Reuses sampling steps instead of computing them again. Faster, but it changes the image's detail. On Qwen-Image 2.1 at 25 steps, roughly: cache-dit 1.46x, spectrum 1.91x, easycache 2.06x.")) {
                Picker("", selection: $cfg.fastMode) {
                    ForEach(ImageFastMode.allCases.filter { $0.supports(model) }) { mode in
                        Text(fastModeLabel(mode)).tag(mode.rawValue)
                            .help(fastModeHelp(mode))
                    }
                }.labelsHidden().frame(width: 150, alignment: .trailing)
            }
            row(loc.t("采样器", "Sampler"),
                loc.t("Automático usa el del modelo. Euler a suele dar más variedad; DPM++ 2M, más estabilidad.",
                      "Auto keeps the model's own. Euler a tends to vary more; DPM++ 2M is steadier.")) {
                Picker("", selection: $cfg.sampler) {
                    Text(loc.t("Automático", "Auto")).tag("auto")
                    Text("euler").tag("euler")
                    Text("euler a").tag("euler_a")
                    Text("dpm++ 2m").tag("dpm++2m")
                }.labelsHidden().frame(width: 130, alignment: .trailing)
            }
            row(loc.t("调度器", "Scheduler"),
                loc.t("Automático usa el del modelo. Beta con alfa/beta ajustados es la receta de muchos modelos comunitarios de Krea 2.",
                      "Auto keeps the model's own. Beta with tuned alpha/beta is the recipe of many Krea 2 community models.")) {
                Picker("", selection: $cfg.scheduler) {
                    Text(loc.t("Automático", "Auto")).tag("auto")
                    Text("simple").tag("simple")
                    Text("beta").tag("beta")
                    Text("karras").tag("karras")
                    Text("exponential").tag("exponential")
                }.labelsHidden().frame(width: 130, alignment: .trailing)
            }
            row(loc.t("高清二采", "Two-pass hi-res"),
                loc.t("Primero genera a 2/3 del tamaño y luego repasa hasta el tamaño pedido: la composición del primer pase se mantiene y la textura queda más firme. Medido en 1024x576: unos 58 s en dos pases frente a 66 s de una sola pasada.",
                      "Renders at 2/3 of the size first, then refines up to the size you asked for: the first pass's composition holds and the texture comes out firmer. Measured at 1024x576: about 58 s in two passes against 66 s in one.")) {
                Toggle("", isOn: $cfg.highResPass).labelsHidden().toggleStyle(.switch)
            }
            row(loc.t("Descargar a CPU", "Offload to CPU"),
                loc.t("Mantiene los pesos en RAM y los sube a VRAM por etapas. Más lento; solo si falta VRAM.",
                      "Keeps weights in RAM and streams them to VRAM per stage. Slower; only if VRAM is tight.")) {
                Toggle("", isOn: $cfg.offloadCPU).labelsHidden().toggleStyle(.switch)
            }
        }
    }

    /// Style LoRAs are ordinary look adapters: they ride along in the prompt tag,
    /// so they work on text-to-image and do not unlock anything else.
    private var styleLoRAFiles: [URL] {
        guard let dir = ImageGenPool.loraDirectory() else { return [] }
        // h3_* are the video module's step LoRAs: they are not image adapters and
        // listing them here only invites a failed run. Edit LoRAs are excluded
        // too: they belong to the reference images and have their own list.
        return ImageGenPool.loraFiles(in: dir).filter { f in
            !f.lastPathComponent.lowercased().hasPrefix("h3_") && ImageGenPool.kind(ofLoRA: f.path) == .style
        }
    }

    private var styleLoRARow: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(loc.t("风格 LoRA", "Style LoRA")).font(.callout)
            HStack(spacing: 8) {
                Picker("", selection: $cfg.styleLoRAPath) {
                    Text(loc.t("无", "None")).tag("")
                    ForEach(styleLoRAFiles, id: \.path) { f in
                        Text(f.deletingPathExtension().lastPathComponent).tag(f.path)
                    }
                    if !cfg.styleLoRAPath.isEmpty && !styleLoRAFiles.contains(where: { $0.path == cfg.styleLoRAPath }) {
                        Text(URL(fileURLWithPath: cfg.styleLoRAPath).deletingPathExtension().lastPathComponent)
                            .tag(cfg.styleLoRAPath)
                    }
                }.labelsHidden().frame(maxWidth: 260, alignment: .leading)
                Button {
                    pickLoRA { cfg.styleLoRAPath = $0 }
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help(loc.t("选择其他文件…", "Choose another file…"))
                if !cfg.styleLoRAPath.isEmpty {
                    Button {
                        reclassify(cfg.styleLoRAPath, as: .edit)
                    } label: { Image(systemName: "arrow.left.arrow.right") }
                        .buttonStyle(.borderless)
                        .help(loc.t("Marcar como LoRA de edición", "Mark as edit LoRA"))
                    Stepper(value: $cfg.styleLoRAWeight, in: 0.1...2.0, step: 0.05) {
                        Text(String(format: "×%.2f", cfg.styleLoRAWeight)).monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
            }
            Text(loc.t("Solo cambia el estilo: el peso va dentro del prompt y no toca los pesos del modelo. 1.2–1.5 para que se note, 0.8 apenas se ve. Es independiente del LoRA de edición de las imágenes de referencia.",
                       "Only changes the look: the weight goes into the prompt and the model's own weights stay untouched. 1.2–1.5 to make it show, 0.8 barely does. Independent of the edit LoRA used for reference images."))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(loc.t("Los archivos van en models/imagen/lora; el botón de carpeta busca en otra parte.",
                       "Files live in models/imagen/lora; the folder button looks elsewhere."))
                .font(.caption2).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The frame fits but sits near the VRAM ceiling; nudge the user to step down
    /// if the GPU freezes or the run crashes.
    private var nearLimitNote: some View {
        Label(loc.t("Cerca del límite de VRAM. Si hay tirones o un crash, baja el tamaño.",
                    "Near the VRAM limit. If it freezes or crashes, lower the size."),
              systemImage: "gauge.with.dots.needle.67percent")
            .font(.caption).foregroundStyle(.yellow)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.yellow.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
    }

    /// The catalog class keeps headroom; what blocks a run is the frame estimate.
    private var vramClassNote: some View {
        Label(loc.t("Pensado para %@ GB de VRAM; esta GPU tiene %@ GB. Puede ir justo: si se cuelga o falla, baja el tamaño.",
                    "Sized for %@ GB of VRAM; this GPU has %@ GB. It may be tight: if it freezes or fails, lower the size.",
                    "\(Int(model.minVRAMGB))", "\(Int(targetVRAM.rounded()))"),
              systemImage: "exclamationmark.triangle")
            .font(.caption).foregroundStyle(.orange)
    }

    /// A square at a large base can exceed VRAM even when the engine is ready.
    private var vramWarning: some View {
        Label(loc.t("Ese tamaño no cabe en la VRAM de esta GPU. Usa un formato no cuadrado o un tamaño menor.",
                    "That size does not fit this GPU's VRAM. Use a non-square ratio or a smaller size."),
              systemImage: "exclamationmark.triangle.fill")
            .font(.caption).foregroundStyle(.orange)
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }

    private var dimensionsFootnote: some View {
        let (w, h) = cfg.dimensions
        return Text("\(w) × \(h) px")
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
    }

    private func row<Content: View>(_ title: String, _ help: String,
                                    @ViewBuilder _ content: () -> Content) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.callout)
            Spacer(minLength: 8)
            content().help(help)
        }
    }

    private func fastModeLabel(_ mode: ImageFastMode) -> String {
        switch mode {
        case .off:       return loc.t("Apagado", "Off")
        case .cacheDit:  return "cache-dit"
        case .spectrum:  return "spectrum"
        case .easycache: return "easycache"
        }
    }

    private func fastModeHelp(_ mode: ImageFastMode) -> String {
        switch mode {
        case .off:
            return loc.t("Calcula todos los pasos: la imagen de referencia.",
                         "Computes every step: the reference image.")
        case .cacheDit:
            return loc.t("El que menos acelera (alrededor de 1.46x en Qwen-Image 2.1).",
                         "The smallest speedup (about 1.46x on Qwen-Image 2.1).")
        case .spectrum:
            return loc.t("Equilibrio: alrededor de 1.91x en Qwen-Image 2.1, misma composición con cambios de detalle.",
                         "Balanced: about 1.91x on Qwen-Image 2.1, same composition with changes in detail.")
        case .easycache:
            return loc.t("El más rápido (alrededor de 2.06x en Qwen-Image 2.1), con la imagen algo más suave.",
                         "The fastest (about 2.06x on Qwen-Image 2.1), with a slightly softer image.")
        }
    }

    private func filePickRow(_ title: String, path: Binding<String>, types: [String]) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption)
            Spacer(minLength: 6)
            Button(path.wrappedValue.isEmpty
                   ? loc.t("Elegir…", "Choose…")
                   : (path.wrappedValue as NSString).lastPathComponent) {
                pickFile(types: types) { path.wrappedValue = $0 }
            }
            .font(.caption).lineLimit(1).truncationMode(.middle).frame(maxWidth: 150, alignment: .trailing)
            InputLibraryMenu(kind: types.contains("wav") ? .audio : .image) { url in
                path.wrappedValue = url.path
            }
            if !path.wrappedValue.isEmpty {
                Button { path.wrappedValue = "" } label: { Label(loc.t("Quitar", "Clear"), systemImage: "xmark.circle") }
                    .labelStyle(.iconOnly)
                    .buttonStyle(GlassIconButtonStyle())
                    .iconHelp(loc.t("Quitar el archivo", "Clear the file"))
            }
        }
    }

    /// LoRAs stay where they are: sd-cli is handed their folder, and copying a
    /// few hundred MB into the input folder would only waste disk.
    private func pickLoRA(onPick: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["safetensors", "gguf", "ckpt"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.directoryURL = ImageGenPool.loraDirectory() ?? LibraryLayout.input
        if panel.runModal() == .OK, let url = panel.url { onPick(url.path) }
    }

    private func pickFile(types: [String], onPick: @escaping (String) -> Void) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types.compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.directoryURL = LibraryLayout.input
        // Picked references are copied into `toshllm/input` so a render never
        // depends on a Downloads folder that gets emptied.
        if panel.runModal() == .OK, let url = panel.url { onPick(LibraryLayout.adoptInput(url.path)) }
    }
}

/// Copies finished images into one folder the user picks. Output names are
/// unique (timestamp + token), so nothing clobbers inside the destination.
@MainActor private func saveImagesToFolder(_ urls: [URL], loc: Localizer) {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.allowsMultipleSelection = false
    panel.prompt = loc.t("Guardar aquí", "Save here")
    guard panel.runModal() == .OK, let dir = panel.url else { return }
    for src in urls {
        try? FileManager.default.copyItem(at: src, to: dir.appendingPathComponent(src.lastPathComponent))
    }
}

/// Turn the engine's failure sentinel into a bilingual, actionable message.
private func imageFailureText(_ raw: String, _ loc: Localizer) -> String {
    switch raw {
    case "OOM":
        return loc.t("No hay VRAM suficiente para ese tamaño. Usa un formato no cuadrado o un tamaño menor.",
                     "Not enough VRAM for that size. Use a non-square ratio or a smaller size.")
    case "TIMEOUT":
        return loc.t("La GPU agotó el tiempo: la imagen es muy grande. Reduce el tamaño base.",
                     "The GPU timed out: the image is too large. Lower the base size.")
    case "MISSING_REF":
        return loc.t("Falta una imagen de referencia (se movió o se borró). Quítala o vuelve a elegirla.",
                     "A reference image is missing (moved or deleted). Remove it or pick it again.")
    default:
        return loc.t("La generación falló (%@).", "Generation failed (%@).", "\(raw)")
    }
}

/// Observes one generator directly so each latent preview repaints immediately.
private struct ImageGenerationThumbnail: View {
    @ObservedObject var generator: ImageGenerator
    let label: String
    @EnvironmentObject private var loc: Localizer

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ZStack {
                    if let preview = generator.previewImage {
                        Image(nsImage: preview)
                            .resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .clipped()
                            .transition(.opacity)
                    } else {
                        WorkspaceStyle.surface
                        Image(systemName: "photo.badge.clock")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(.tertiary)
                    }
                }
            }
            .aspectRatio(4.0 / 3.0, contentMode: .fit)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(stageTitle)
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(Int(generator.progress * 100))%")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: generator.progress)
                    .progressViewStyle(.linear)
                    .tint(.appAccent)
                HStack(spacing: 5) {
                    Text(label).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(generator.elapsed)s")
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(9)
        }
        .background(WorkspaceStyle.surface, in: RoundedRectangle(cornerRadius: 10))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .stroke(Color.appAccent.opacity(0.8), lineWidth: 1.5))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(loc.t("Generación en curso", "Generation in progress"))
    }

    private var stageTitle: String {
        switch generator.stage {
        case .loading:  return loc.t("Cargando modelos…", "Loading models…")
        case .sampling: return loc.t("Generando · paso %@", "Sampling · step %@", generator.stepText)
        case .decoding: return loc.t("Decodificando…", "Decoding…")
        }
    }
}

/// Detail column: single canvas for one instance, a tile grid for several.
struct ImageCanvas: View {
    @ObservedObject var pool: ImageGenPool
    @ObservedObject var upscaler: ImageUpscaler
    @EnvironmentObject var loc: Localizer
    @EnvironmentObject var models: ModelStore
    @EnvironmentObject var server: ServerController
    @AppStorage(SettingsKeys.port) private var chatPort = 8080
    /// Result whose prompt is being read off the picture right now.
    @State private var readingResult: GeneratedImage.ID?
    @State private var reuseError: String?
    @Environment(\.colorScheme) private var interfaceColorScheme
    @State private var detailTab: ImageDetailTab = .instances
    @State private var selectedResultID: GeneratedImage.ID?
    @State private var galleryOrder = ImageGalleryOrder.recent
    @State private var presentsFullscreenImage = false
    @AppStorage(SettingsKeys.imageStudioMode) private var studioModeRaw = ImageStudioMode.create.rawValue
    @AppStorage(SettingsKeys.imagenCanvasGrid) private var canvasGrid = false

    var body: some View {
        ZStack {
            Group {
                if !ImageGenerator.engineInstalled {
                    centered { engineMissingCard }
                } else if studioMode == .upscale {
                    upscaleCanvas
                } else {
                    studio
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(16)

            if presentsFullscreenImage, let result = selectedResult {
                expandedImage(result)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
        }
        .buttonStyle(GlassPillButtonStyle())
        .animation(.easeOut(duration: 0.16), value: presentsFullscreenImage)
        .onChange(of: pool.gallery.map(\.id)) {
            selectedResultID = orderedGallery.first?.id
        }
        .onExitCommand { presentsFullscreenImage = false }
    }

    private func expandedImage(_ result: GeneratedImage) -> some View {
        ZStack {
            Color.black.opacity(0.72)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { presentsFullscreenImage = false }

            Image(nsImage: result.image)
                .resizable()
                .scaledToFit()
                .padding(36)
                .contentShape(Rectangle())
                .onTapGesture { }

            Button { presentsFullscreenImage = false } label: {
                Image(systemName: "xmark")
                    .font(.callout.weight(.semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(GlassIconButtonStyle())
            .keyboardShortcut(.cancelAction)
            .iconHelp(loc.t("Cerrar", "Close"))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .padding(18)
        }
        .zIndex(10)
    }

    private var studio: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                detailTabPicker
                Spacer()
                if detailTab == .instances, !pool.gallery.isEmpty {
                    Picker("", selection: $galleryOrder) {
                        Text(loc.t("Recientes", "Recent")).tag(ImageGalleryOrder.recent)
                        Text(loc.t("Más antiguas", "Oldest")).tag(ImageGalleryOrder.oldest)
                    }
                    .labelsHidden()
                    .frame(width: 150)
                    FeedLayoutPicker(grid: $canvasGrid)
                }
            }
            .frame(minHeight: 38)

            if detailTab == .instances {
                instancesCanvas
            } else {
                QueueFeedView(pool: pool)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var detailTabPicker: some View {
        HStack(spacing: 3) {
            detailTabButton(.instances,
                            title: loc.t("Instancias", "Instances"),
                            systemImage: "square.stack.3d.up")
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

    private func detailTabButton(_ tab: ImageDetailTab, title: String,
                                 systemImage: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.16)) { detailTab = tab }
        } label: {
            Label(title, systemImage: systemImage)
                .font(.callout.weight(detailTab == tab ? .semibold : .medium))
                .foregroundStyle(detailTab == tab ? Color.white : Color.secondary)
                .frame(width: 118, height: 30)
                .background(detailTab == tab ? Color.appAccent : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(detailTab == tab ? .isSelected : [])
    }

    @ViewBuilder private var instancesCanvas: some View {
        if pool.gallery.isEmpty {
            activeInstanceCanvas
        } else {
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 16) {
                    heroPanel(showGenerationOverlay: geometry.size.width < 760)
                    if geometry.size.width >= 760 {
                        galleryPanel
                            .frame(width: min(300, max(230, geometry.size.width * 0.26)))
                    }
                }
            }
        }
    }

    @ViewBuilder private var activeInstanceCanvas: some View {
        if pool.configs.count == 1, let cfg = pool.configs.first {
            singleCanvas(cfg)
        } else {
            multiCanvas
        }
    }

    private var orderedGallery: [GeneratedImage] {
        galleryOrder == .recent ? pool.gallery : pool.gallery.reversed()
    }

    private var selectedResult: GeneratedImage? {
        orderedGallery.first(where: { $0.id == selectedResultID }) ?? orderedGallery.first
    }

    private func heroPanel(showGenerationOverlay: Bool) -> some View {
        VStack(spacing: 0) {
            ZStack {
                if let result = selectedResult {
                    Image(nsImage: result.image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(12)

                    HStack {
                        navigationButton(systemImage: "chevron.left", delta: -1)
                        Spacer()
                        navigationButton(systemImage: "chevron.right", delta: 1)
                    }
                    .padding(.horizontal, 14)

                    HStack(spacing: 8) {
                        Button { presentsFullscreenImage = true } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                        }
                        .iconHelp(loc.t("Ver a pantalla completa", "View fullscreen"))
                        Menu {
                            Button { save(result) } label: {
                                Label(loc.t("Guardar como…", "Save as…"), systemImage: "square.and.arrow.down")
                            }
                            Button { NSWorkspace.shared.activateFileViewerSelecting([result.url]) } label: {
                                Label(loc.t("Mostrar en Finder", "Reveal in Finder"), systemImage: "folder")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .iconHelp(loc.t("Más acciones", "More actions"))
                    }
                    .buttonStyle(GlassIconButtonStyle())
                    .controlSize(.large)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(16)

                    if showGenerationOverlay, !busyGenerators.isEmpty {
                        generationOverlay
                            .frame(maxWidth: .infinity, maxHeight: .infinity,
                                   alignment: .topLeading)
                            .padding(16)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 14))

            if let result = selectedResult {
                resultFooter(result)
            }
        }
        .background(.quaternary.opacity(0.12), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }

    private var busyGenerators: [(id: UUID, label: String, generator: ImageGenerator)] {
        pool.configs.compactMap { config in
            let generator = pool.generator(for: config.id)
            guard generator.isBusy else { return nil }
            return (config.id,
                    pool.instanceLabel(for: config.id) ?? loc.t("Instancia", "Instance"),
                    generator)
        }
    }

    @ViewBuilder private var generationOverlay: some View {
        if let active = busyGenerators.first {
            generationStatus(active.generator,
                             label: active.label,
                             title: busyGenerators.count > 1
                                ? loc.t("Generando %@ imágenes", "Generating %@ images", "\(busyGenerators.count)")
                                : loc.t("Generando otra imagen", "Generating another image"),
                             width: 230)
        }
    }

    private func generationStatus(_ generator: ImageGenerator, label: String,
                                  title: String, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if generator.progress > 0 {
                    Text("\(Int(generator.progress * 100))%")
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            ProgressView(value: generator.progress)
                .progressViewStyle(.linear)
                .tint(.appAccent)
            HStack(spacing: 6) {
                Text(label).lineLimit(1)
                Spacer(minLength: 8)
                Text("\(generator.elapsed)s")
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: width)
        .background(generationCardColor, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.22)))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(loc.t("Generación en curso", "Generation in progress"))
    }

    private var generationCardColor: Color {
        interfaceColorScheme == .dark
            ? Color(red: 0.105, green: 0.105, blue: 0.115).opacity(0.98)
            : Color(red: 0.955, green: 0.955, blue: 0.965).opacity(0.98)
    }

    private var galleryPanel: some View {
        ScrollView {
            LazyVGrid(columns: canvasGrid
                      ? [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                      : [GridItem(.flexible())], spacing: 10) {
                ForEach(busyGenerators, id: \.id) { active in
                    generationThumbnail(active.generator, label: active.label)
                }
                ForEach(orderedGallery) { result in
                    galleryThumbnail(result)
                }
            }
            .padding(2)
        }
    }

    private func generationThumbnail(_ generator: ImageGenerator, label: String) -> some View {
        ImageGenerationThumbnail(generator: generator, label: label)
    }

    private func galleryThumbnail(_ result: GeneratedImage) -> some View {
        Button { selectedResultID = result.id } label: {
            GeometryReader { geometry in
                ZStack(alignment: .bottom) {
                    Image(nsImage: result.image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    VStack(alignment: .leading, spacing: 2) {
                        Text(result.instanceLabel ?? loc.t("Imagen generada", "Generated image"))
                            .font(.system(size: 10, weight: .semibold))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        HStack(spacing: 5) {
                            Text("\(result.width) × \(result.height)")
                                .lineLimit(1)
                                .minimumScaleFactor(0.72)
                            Spacer(minLength: 2)
                            Text("\(result.duration)s")
                                .fixedSize()
                        }
                        .font(.system(size: 10, weight: .medium, design: .rounded))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.black.opacity(0.62))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .stroke(result.id == selectedResult?.id ? Color.appAccent : Color.secondary.opacity(0.22),
                            lineWidth: result.id == selectedResult?.id ? 2 : 1)
            }
        }
        .buttonStyle(.plain)
        .help(result.prompt)
    }

    private func navigationButton(systemImage: String, delta: Int) -> some View {
        Button { moveSelection(delta) } label: {
            Image(systemName: systemImage)
                .font(.title3.weight(.semibold))
                .frame(width: 30, height: 30)
        }
        .buttonStyle(GlassIconButtonStyle())
        .controlSize(.large)
        .disabled(orderedGallery.count < 2)
        .iconHelp(delta < 0 ? loc.t("Imagen anterior", "Previous image")
                            : loc.t("Imagen siguiente", "Next image"))
    }

    private func moveSelection(_ delta: Int) {
        guard !orderedGallery.isEmpty else { return }
        let current = orderedGallery.firstIndex(where: { $0.id == selectedResult?.id }) ?? 0
        let next = (current + delta + orderedGallery.count) % orderedGallery.count
        selectedResultID = orderedGallery[next].id
    }

    private func resultFooter(_ result: GeneratedImage) -> some View {
        VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 12) {
            Circle().fill(.green).frame(width: 9, height: 9)
            Text(loc.t("Generada en %@s", "Generated in %@s", "\(result.duration)"))
                .font(.caption.weight(.medium)).foregroundStyle(.green)
            Text("\(result.width) × \(result.height) · \(result.url.pathExtension.uppercased())"
                 + (result.seed >= 0 ? " · #\(result.seed)" : ""))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if readingResult == result.id {
                ProgressView().controlSize(.mini)
                Text(loc.t("Leyendo la imagen…", "Reading the picture…"))
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Button { reusePrompt(result) } label: {
                Label(loc.t("Reutilizar prompt", "Reuse prompt"), systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(readingResult != nil)
            .help(result.prompt.isEmpty
                  ? loc.t("Esta imagen no guarda prompt: se escribe leyéndola con el modelo de visión.",
                          "This picture stores no prompt: it is written by reading the image with the vision model.")
                  : loc.t("Copia el prompt de esta imagen a su instancia.",
                          "Copies this picture's prompt into its instance."))
            Button { save(result) } label: {
                Label(loc.t("Guardar", "Save"), systemImage: "square.and.arrow.down")
            }
            Button { NSWorkspace.shared.activateFileViewerSelecting([result.url]) } label: {
                Label(loc.t("Mostrar en Finder", "Reveal in Finder"), systemImage: "folder")
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .overlay(alignment: .top) { Divider() }
        if let reuseError {
            Label(reuseError, systemImage: "exclamationmark.triangle")
                .font(.caption2).foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.bottom, 10)
        }
        }
    }

    /// The instance a result came from: `instanceLabel` is "1 · Model", so the
    /// number is 1-based. A removed instance or a picture restored from history
    /// has no label and falls back to the first one.
    private func instanceIndex(for result: GeneratedImage) -> Int {
        guard let label = result.instanceLabel,
              let first = label.split(separator: " ").first,
              let number = Int(first) else { return 0 }
        let index = number - 1
        return pool.configs.indices.contains(index) ? index : 0
    }

    private func reusePrompt(_ result: GeneratedImage) {
        let index = instanceIndex(for: result)
        guard pool.configs.indices.contains(index) else { return }
        let prompt = result.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        reuseError = nil
        if !prompt.isEmpty {
            pool.configs[index].prompt = prompt
            return
        }
        // Restored from disk: the PNG keeps no prompt (see `ImageHistory`), so
        // reusing one used to write an empty string and look like a dead button.
        // Reading the picture is the only honest way to get one back.
        guard readingResult == nil else { return }
        readingResult = result.id
        let port = chatPort
        let path = result.url.path
        let family = ImagePromptExpander.family(pool.configs[index].resolvedModel(for: hardware).name)
        let alias = ReferenceCaptioner.visionModel(in: models.models)
        let noServer = loc.t("El servidor local no arrancó; leer la imagen lo necesita.",
                             "The local server would not start; reading pictures needs it.")
        Task {
            let ready = await server.ensureRunningForPromptWork()
            guard ready else {
                await MainActor.run {
                    reuseError = noServer
                    readingResult = nil
                }
                return
            }
            do {
                let text = try await ImagePromptReader.read(path: path, port: port,
                                                            model: alias, family: family)
                await MainActor.run {
                    if pool.configs.indices.contains(index) { pool.configs[index].prompt = text }
                    readingResult = nil
                }
            } catch {
                await MainActor.run {
                    reuseError = error.localizedDescription
                    readingResult = nil
                }
            }
        }
    }

    private func save(_ result: GeneratedImage) {
        let format = ImageFormat(rawValue: result.url.pathExtension.lowercased()) ?? .png
        saveAs(result.url, format: format)
    }

    // MARK: single instance

    @ViewBuilder private func singleCanvas(_ cfg: ImageInstanceConfig) -> some View {
        let gen = pool.generator(for: cfg.id)
        if let img = gen.resultImage, !gen.isBusy {
            resultCanvas(img, gen: gen, format: cfg.formatValue)
        } else if gen.isBusy {
            progressCanvas(gen)
        } else {
            idleCanvas(gen)
        }
    }

    private func idleCanvas(_ gen: ImageGenerator) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 42, weight: .light)).foregroundStyle(.tertiary)
            VStack(spacing: 5) {
                Text(loc.t("Crea tu primera imagen", "Create your first image"))
                    .font(.title3.weight(.semibold))
                Text(loc.t("Elige un modelo, escribe una descripción y pulsa Generar.",
                           "Choose a model, write a prompt, and press Generate."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if case .failed(let msg) = gen.state, !msg.isEmpty {
                Label(imageFailureText(msg, loc), systemImage: "exclamationmark.triangle")
                    .font(.callout).foregroundStyle(.red).frame(maxWidth: 380)
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }

    private func progressCanvas(_ gen: ImageGenerator) -> some View {
        ZStack {
            if let preview = gen.previewImage {
                Image(nsImage: preview)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(12)
                    .transition(.opacity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: "photo.badge.clock")
                        .font(.system(size: 42, weight: .light))
                        .foregroundStyle(.tertiary)
                    Text(loc.t("Preparando el lienzo…", "Preparing the canvas…"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }

            generationStatus(gen,
                             label: progressDetail(gen),
                             title: stageLabel(gen),
                             width: 260)
                .frame(maxWidth: .infinity, maxHeight: .infinity,
                       alignment: gen.previewImage == nil ? .center : .topLeading)
                .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.18), in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(.quaternary))
    }

    private func progressDetail(_ gen: ImageGenerator) -> String {
        if let eta = gen.etaSeconds {
            return loc.t("%@s · ~%@s restantes", "%@s · ~%@s left", "\(gen.elapsed)", "\(eta)")
        }
        return loc.t("%@s transcurridos", "%@s elapsed", "\(gen.elapsed)")
    }

    private func stageLabel(_ gen: ImageGenerator) -> String {
        switch gen.stage {
        case .loading:  return loc.t("Cargando modelos…", "Loading models…")
        case .sampling: return loc.t("Generando · paso %@", "Sampling · step %@", "\(gen.stepText)")
        case .decoding: return loc.t("Decodificando imagen…", "Decoding image…")
        }
    }

    private func resultCanvas(_ img: NSImage, gen: ImageGenerator, format: ImageFormat) -> some View {
        VStack(spacing: 12) {
            Image(nsImage: img)
                .resizable().scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            VStack(alignment: .leading, spacing: 6) {
                if !gen.lastPrompt.isEmpty {
                    Text(gen.lastPrompt)
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(2).help(gen.lastPrompt)
                }
                HStack(spacing: 14) {
                    if gen.lastDuration > 0 {
                        Label(loc.t("Generado en %@s", "Generated in %@s", "\(gen.lastDuration)"),
                              systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
                    }
                    Text("\(gen.lastWidth) × \(gen.lastHeight) · \(format.rawValue.uppercased())"
                         + (gen.lastSeed >= 0 ? " · #\(gen.lastSeed)" : ""))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    Spacer()
                    Button { if let url = gen.resultURL { saveAs(url, format: format) } } label: {
                        Label(loc.t("Guardar como…", "Save as…"), systemImage: "square.and.arrow.down")
                    }
                    .help(loc.t("Guarda una copia donde elijas.", "Save a copy wherever you choose."))
                    if let url = gen.resultURL {
                        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                            Label(loc.t("Mostrar en Finder", "Reveal in Finder"), systemImage: "folder")
                        }
                        .help(loc.t("Abre el archivo en el Finder.", "Reveal the file in Finder."))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: several instances

    /// Canvas with one tile per instance: full-width rows (image left, info
    /// right) or an adaptive grid whose column count follows the window width.
    private var multiCanvas: some View {
        VStack(spacing: 12) {
            let savable = pool.configs.compactMap { pool.generator(for: $0.id).resultURL }
            HStack(spacing: 12) {
                Spacer()
                FeedLayoutPicker(grid: $canvasGrid)
                if savable.count > 1 {
                    Button { saveImagesToFolder(savable, loc: loc) } label: {
                        Label(loc.t("Guardar todas…", "Save all…"), systemImage: "square.and.arrow.down.on.square")
                    }
                    .help(loc.t("Copia todas las imágenes generadas a una carpeta que elijas.",
                                "Copies every generated image into a folder you choose."))
                }
            }
            ScrollView {
                if canvasGrid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 340), spacing: 14)],
                              alignment: .leading, spacing: 14) {
                        ForEach(pool.configs) { instanceTile($0, grid: true) }
                    }
                    .padding(4)
                } else {
                    VStack(spacing: 14) {
                        ForEach(pool.configs) { instanceTile($0, grid: false) }
                    }
                    .padding(4)
                }
            }
        }
    }

    private func instanceTile(_ cfg: ImageInstanceConfig, grid: Bool) -> some View {
        ImageInstanceRow(gen: pool.generator(for: cfg.id), title: tileTitle(cfg),
                         dims: cfg.dimensions, format: cfg.formatValue, grid: grid,
                         onSave: { saveAs($0, format: cfg.formatValue) })
    }

    /// Instance number, model and GPU; seed and size live in the tile's metadata line.
    private func tileTitle(_ cfg: ImageInstanceConfig) -> String {
        let n = (pool.configs.firstIndex { $0.id == cfg.id } ?? 0) + 1
        var parts = ["\(n) · \(cfg.resolvedModel(for: hardware).name)"]
        if hardware.gpus.count > 1, cfg.gpuIndex < hardware.gpus.count {
            parts.append(hardware.gpus[cfg.gpuIndex].name)
        }
        return parts.joined(separator: " · ")
    }

    // MARK: gates & helpers

    private var engineMissingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(loc.t("Motor de imagen no incluido en esta build",
                        "Image engine not in this build"), systemImage: "exclamationmark.triangle")
                .font(.headline).foregroundStyle(.orange)
            Text(loc.t("Compila los motores (`./scripts/build-engines.sh`) para incluir la generación de imágenes.",
                       "Build the engines (`./scripts/build-engines.sh`) to include image generation."))
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 16))
    }

    private func centered<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack { content() }.frame(maxWidth: 560)
    }

    private func saveAs(_ source: URL, format: ImageFormat) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "toshllm.\(format.ext)"
        panel.allowedContentTypes = [format == .jpg ? .jpeg : .png]
        if panel.runModal() == .OK, let dest = panel.url {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.copyItem(at: source, to: dest)
        }
    }

    private var studioMode: ImageStudioMode {
        ImageStudioMode(rawValue: studioModeRaw) ?? .create
    }

    /// Before and after side by side: the point of a 4x upscale is the comparison,
    /// and both are shown at the same on-screen size so the difference is the detail.
    private var upscaleCanvas: some View {
        VStack(spacing: 14) {
            if let entry = shownResult {
                UpscaleCompare(pair: entry)
                    .id(entry.id)
                HStack(spacing: 12) {
                    Text(loc.t("Arrastra la línea para comparar", "Drag the line to compare"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let a = Self.pixelSize(entry.source), let b = Self.pixelSize(entry.output) {
                        Text("\(Int(a.width))×\(Int(a.height))  →  \(Int(b.width))×\(Int(b.height))")
                            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        NSWorkspace.shared.activateFileViewerSelecting([entry.output])
                    } label: {
                        Label(loc.t("Mostrar en Finder", "Reveal in Finder"), systemImage: "folder")
                    }
                }
                .frame(maxWidth: 700)
                if upscaler.done.count > 1 { resultStrip }
            } else if upscaler.isBusy, let source = upscaler.sourceImage {
                VStack(spacing: 12) {
                    Image(nsImage: source)
                        .resizable().scaledToFit()
                        .frame(maxWidth: 520, maxHeight: 420)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
                    ProgressView().controlSize(.small)
                    Text(loc.t("Escalando ×4…", "Upscaling x4…"))
                        .font(.callout).foregroundStyle(.secondary)
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 42)).foregroundStyle(.tertiary)
                    Text(loc.t("Elige una imagen para ampliarla ×4.",
                               "Pick an image to enlarge it 4x."))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }

    /// The pair being compared: whatever the user clicked, else the newest.
    private var shownResult: UpscaleResult? {
        upscaler.done.first { $0.id == upscaler.selected } ?? upscaler.done.last
    }

    /// A batch would otherwise show only its last result; this keeps every finished
    /// pair one click away.
    private var resultStrip: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 8) {
                ForEach(upscaler.done) { entry in
                    Button { upscaler.selected = entry.id } label: {
                        VStack(spacing: 3) {
                            AsyncThumbnail(url: entry.output)
                            Text(entry.source.lastPathComponent)
                                .font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                                .frame(width: 78)
                        }
                        .padding(4)
                        .background(entry.id == shownResult?.id ? Color.appAccent.opacity(0.22) : .clear,
                                    in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
        }
        .frame(height: 96)
    }

    /// Pixel size from the file, not from NSImage.size, which reports points.
    private static func pixelSize(_ url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int,
              let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }
}

/// One tile on the multi-instance canvas: as a list row the image fills the
/// width with the info panel on the right; as a grid card the info sits below.
struct ImageInstanceRow: View {
    @ObservedObject var gen: ImageGenerator
    let title: String
    let dims: (Int, Int)
    let format: ImageFormat
    let grid: Bool
    let onSave: (URL) -> Void
    @EnvironmentObject var loc: Localizer

    var body: some View {
        Group {
            if grid {
                VStack(alignment: .leading, spacing: 10) {
                    Text(title).font(.callout.weight(.medium))
                        .lineLimit(1).truncationMode(.middle)
                    imageArea
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 180, maxHeight: 320)
                    infoPanel
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    imageArea
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: 240, maxHeight: 460)
                    sidePanel
                        .frame(width: 220, alignment: .leading)
                }
            }
        }
        .padding(14)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var imageArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.3))
            if let img = gen.resultImage, !gen.isBusy {
                Image(nsImage: img).resizable().scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            } else if gen.isBusy {
                VStack(spacing: 10) {
                    ProgressView(value: gen.progress > 0 ? gen.progress : nil)
                        .progressViewStyle(.linear).frame(width: 180)
                    Text(gen.stepText.isEmpty ? "…" : gen.stepText)
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
            } else if case .failed(let msg) = gen.state, !msg.isEmpty {
                Label(imageFailureText(msg, loc), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.red).padding(10)
            } else {
                Image(systemName: "photo").font(.largeTitle).foregroundStyle(.tertiary)
            }
        }
    }

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.callout.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            infoPanel
            Spacer(minLength: 0)
        }
    }

    /// Prompt, dimensions, seed and timing of the last run, plus save/reveal.
    @ViewBuilder private var infoPanel: some View {
        if gen.isBusy {
            Label("\(gen.elapsed)s", systemImage: "clock")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            if let eta = gen.etaSeconds {
                Label(loc.t("~%@s restantes", "~%@s left", "\(eta)"), systemImage: "hourglass")
                    .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        } else if let url = gen.resultURL, gen.resultImage != nil {
            if !gen.lastPrompt.isEmpty {
                Text(gen.lastPrompt)
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(grid ? 2 : 4)
                    .help(gen.lastPrompt)
            }
            Text(metaLine)
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            if gen.lastDuration > 0 {
                Label(loc.t("Generado en %@s", "Generated in %@s", "\(gen.lastDuration)"),
                      systemImage: "checkmark.seal.fill").font(.caption).foregroundStyle(.green)
            }
            if grid {
                HStack(spacing: 10) {
                    saveButton(url)
                    revealButton(url)
                }
                .controlSize(.small)
            } else {
                saveButton(url)
                revealButton(url)
            }
        } else if case .failed = gen.state {
            EmptyView()
        } else {
            Text(loc.t("En espera", "Idle")).font(.caption).foregroundStyle(.tertiary)
        }
    }

    /// Real output size when the run recorded one, the configured size otherwise.
    private var metaLine: String {
        let w = gen.lastWidth > 0 ? gen.lastWidth : dims.0
        let h = gen.lastHeight > 0 ? gen.lastHeight : dims.1
        var s = "\(w) × \(h) · \(format.rawValue.uppercased())"
        if gen.lastSeed >= 0 { s += " · #\(gen.lastSeed)" }
        return s
    }

    private func saveButton(_ url: URL) -> some View {
        Button { onSave(url) } label: {
            Label(loc.t("Guardar como…", "Save as…"), systemImage: "square.and.arrow.down")
        }
        .help(loc.t("Guarda una copia donde elijas.", "Save a copy wherever you choose."))
    }

    private func revealButton(_ url: URL) -> some View {
        Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
            Label(loc.t("Mostrar en Finder", "Reveal in Finder"), systemImage: "folder")
        }
        .help(loc.t("Abre el archivo en el Finder.", "Reveal the file in Finder."))
    }
}

private struct UpscaleCompare: View {
    let pair: UpscaleResult
    @State private var fraction: CGFloat = 0.5
    @State private var source: NSImage?
    @State private var result: NSImage?

    var body: some View {
        Group {
            if let source, let result {
                wipe(source: source, result: result)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: pair.id) {
            // decoding a 4x PNG is far too slow for the main actor
            let (s, r) = await Task.detached(priority: .userInitiated) { [pair] in
                (NSImage(contentsOf: pair.source), NSImage(contentsOf: pair.output))
            }.value
            source = s
            result = r
        }
    }

    private func wipe(source: NSImage, result: NSImage) -> some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                Image(nsImage: result)
                    .resizable().scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                Image(nsImage: source)
                    .resizable().scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: geo.size.width * fraction)
                    }
                Rectangle()
                    .fill(.white.opacity(0.9))
                    .frame(width: 2)
                    .offset(x: geo.size.width * fraction - 1)
                    .shadow(radius: 2)
            }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        fraction = min(1, max(0, value.location.x / max(1, geo.size.width)))
                    }
            )
            // the wipe is drag-only, which is unreachable without a pointer
            .accessibilityElement()
            .accessibilityLabel(Text("Before and after comparison"))
            .accessibilityValue(Text("\(Int(fraction * 100))%"))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: fraction = min(1, fraction + 0.1)
                case .decrement: fraction = max(0, fraction - 0.1)
                @unknown default: break
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.quaternary))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Thumbnail loaded off the main actor and downsampled by ImageIO, so a strip of
/// 4x results does not decode full-size images just to draw 78 points.
private struct AsyncThumbnail: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: 78, height: 60)
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .task(id: url) {
            image = await Task.detached(priority: .utility) { [url] in
                let opts: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 160,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                ]
                guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
                else { return nil }
                return NSImage(cgImage: cg, size: .zero)
            }.value
        }
    }
}
