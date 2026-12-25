import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor
final class VideoViewModel: ObservableObject {
    @Published var analysis: VideoAnalysis?
    @Published var thumbnail: NSImage?
    @Published var codec: VideoCodecOption = .hevc
    @Published var resolution: VideoResolutionOption = .original
    @Published var mode: VideoCompressionMode = .quality
    @Published var preset: VideoQualityPreset = .balanced
    @Published var targetText: String = "10"
    @Published var unit: SizeUnit = .mb
    @Published var isAnalyzing = false
    @Published var isCompressing = false
    @Published var progress: Double = 0.0
    @Published var isTargeted = false
    @Published var result: VideoCompressionResult?
    @Published var errorMessage: String?

    var availableResolutions: [VideoResolutionOption] {
        guard let analysis else { return [.original] }
        return VideoResolutionOption.available(forShortSide: analysis.shortSide)
    }

    var minTargetBytes: Int64 {
        guard let analysis else { return 0 }
        return analysis.minTargetBytes(for: codec, resolution: resolution)
    }

    var parsedTargetBytes: Int64? {
        let cleaned = targetText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let val = Double(cleaned), val > 0 else { return nil }
        return Int64((val * unit.multiplier).rounded())
    }

    var validationMessage: String? {
        guard let analysis, mode == .targetSize else { return nil }
        guard let bytes = parsedTargetBytes else {
            return targetText.isEmpty ? nil : "Enter a valid number"
        }
        if bytes < minTargetBytes {
            return "Minimum for \(codec.rawValue): \(ByteFormatter.short(minTargetBytes))"
        }
        if bytes >= analysis.originalSize {
            return "Enter a size smaller than original (\(ByteFormatter.exact(analysis.originalSize)))"
        }
        return nil
    }

    var canCompress: Bool {
        guard let analysis, !isAnalyzing, !isCompressing else { return false }
        if mode == .quality { return true }
        guard let bytes = parsedTargetBytes else { return false }
        return bytes >= minTargetBytes && bytes < analysis.originalSize
    }

    func loadVideo(url: URL) {
        errorMessage = nil
        result = nil
        analysis = nil
        thumbnail = nil
        progress = 0
        isAnalyzing = true

        // Applica le impostazioni predefinite scelte dall'utente
        let s = AppSettings.shared
        codec = s.defaultVideoCodec
        resolution = .original
        mode = s.defaultVideoMode
        preset = s.defaultVideoPreset

        Task.detached(priority: .userInitiated) {
            do {
                let info = try VideoCompressor.shared.analyze(url: url)
                let thumb = VideoCompressor.shared.thumbnail(for: url)
                await MainActor.run {
                    self.analysis = info
                    self.thumbnail = thumb
                    self.suggestInitialTarget(for: info)
                    self.isAnalyzing = false
                }
            } catch {
                await MainActor.run {
                    self.isAnalyzing = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func suggestInitialTarget(for info: VideoAnalysis) {
        let half = info.originalSize / 2
        let suggested = max(info.minTargetBytes(for: codec), min(half, 25_000_000))
        applyTargetBytes(suggested)
    }

    func applyTargetBytes(_ bytes: Int64) {
        result = nil
        errorMessage = nil
        if bytes >= 1_000_000 {
            unit = .mb
            let mb = ceil((Double(bytes) / 1_000_000.0) * 100.0) / 100.0
            targetText = mb.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", mb) : String(format: "%.2f", mb)
        } else {
            unit = .kb
            let kb = ceil((Double(bytes) / 1_000.0) * 10.0) / 10.0
            targetText = kb.truncatingRemainder(dividingBy: 1) == 0 ? String(format: "%.0f", kb) : String(format: "%.1f", kb)
        }
    }

    func compress() {
        guard let analysis else { return }
        isCompressing = true
        progress = 0.0
        errorMessage = nil
        result = nil

        let chosenCodec = codec
        let chosenResolution = resolution
        let chosenMode = mode
        let chosenPreset = preset
        let chosenTarget = parsedTargetBytes
        let outDir = AppSettings.shared.resolvedOutputDirectory

        Task.detached(priority: .userInitiated) {
            do {
                let res = try VideoCompressor.shared.compress(
                    analysis: analysis,
                    codec: chosenCodec,
                    mode: chosenMode,
                    preset: chosenPreset,
                    resolution: chosenResolution,
                    targetBytes: chosenTarget,
                    outputDirectory: outDir
                ) { pct in
                    Task { @MainActor in
                        self.progress = pct
                    }
                }
                await MainActor.run {
                    self.result = res
                    self.progress = 1.0
                    self.isCompressing = false
                    AppSettings.shared.handleCompressionFinished(outputURL: res.outputURL)
                }
            } catch {
                await MainActor.run {
                    self.errorMessage = error.localizedDescription
                    self.isCompressing = false
                }
            }
        }
    }

    func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie, .video]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            loadVideo(url: url)
        }
    }

    func openVideo() {
        guard let url = result?.outputURL else { return }
        NSWorkspace.shared.open(url)
    }

    func revealInFinder() {
        guard let url = result?.outputURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func saveAs() {
        guard let sourceOut = result?.outputURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = sourceOut.lastPathComponent
        if panel.runModal() == .OK, let dest = panel.url {
            do {
                if FileManager.default.fileExists(atPath: dest.path) {
                    try FileManager.default.removeItem(at: dest)
                }
                try FileManager.default.copyItem(at: sourceOut, to: dest)
                NSWorkspace.shared.activateFileViewerSelecting([dest])
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func clear() {
        analysis = nil
        thumbnail = nil
        result = nil
        errorMessage = nil
        progress = 0
    }
}

struct VideoCompressorView: View {
    @ObservedObject var vm: VideoViewModel
    let onDropAnyFile: (URL) -> Void

    var body: some View {
        VStack(spacing: 14) {
            if vm.analysis == nil && !vm.isAnalyzing {
                emptyDropZone
            } else {
                loadedVideoView
            }

            if let err = vm.errorMessage {
                Text(err)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $vm.isTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    private var emptyDropZone: some View {
        VStack(spacing: 16) {
            Image(systemName: vm.isTargeted ? "arrow.down.circle.fill" : "film")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(vm.isTargeted ? Color.accentColor : .secondary)
                .symbolRenderingMode(.hierarchical)

            Text("Drop a video")
                .font(.title3.weight(.semibold))

            Button("Choose file") {
                vm.openFilePicker()
            }
            .buttonStyle(.glass)
            .controlSize(.large)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 20)
        .glassEffect(
            vm.isTargeted ? .regular.tint(.accentColor.opacity(0.25)).interactive() : .regular.interactive(),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
    }

    private var loadedVideoView: some View {
        VStack(spacing: 12) {
            // Card 1: Video
            HStack(spacing: 12) {
                if let thumb = vm.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 60, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                } else {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(Color.accentColor.opacity(0.18))
                            .frame(width: 60, height: 50)
                        Image(systemName: "film")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    if let info = vm.analysis {
                        Text(info.sourceURL.lastPathComponent)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(ByteFormatter.exact(info.originalSize)) · \(info.durationFormatted) · \(info.width) × \(info.height) · \(Int(info.fps.rounded())) fps")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("Analyzing video…")
                            .font(.headline)
                        ProgressView()
                            .controlSize(.small)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    vm.clear()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(.glass)
                .clipShape(Circle())
                .help("Change video")
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            if vm.analysis != nil {
                // Card 2: Pannello impostazioni unificato
                VStack(spacing: 0) {
                    HStack {
                        Text("Codec")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Codec", selection: $vm.codec) {
                            ForEach(VideoCodecOption.allCases) { c in
                                Text(c.rawValue).tag(c)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().opacity(0.18).padding(.horizontal, 14)

                    if let info = vm.analysis {
                        HStack {
                            Text("Resolution")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("Resolution", selection: $vm.resolution) {
                                ForEach(vm.availableResolutions) { res in
                                    Text(res.label(forShortSide: info.shortSide)).tag(res)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)

                        Divider().opacity(0.18).padding(.horizontal, 14)
                    }

                    HStack {
                        Text("Mode")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Mode", selection: $vm.mode) {
                            ForEach(VideoCompressionMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().opacity(0.18).padding(.horizontal, 14)

                    if vm.mode == .quality {
                        VStack(spacing: 6) {
                            HStack {
                                Text("Quality")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Picker("Quality", selection: $vm.preset) {
                                    ForEach(VideoQualityPreset.allCases) { p in
                                        Text(p.rawValue).tag(p)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .fixedSize()
                            }

                            HStack {
                                Spacer()
                                Text(vm.preset.description)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    } else {
                        VStack(spacing: 8) {
                            HStack(spacing: 10) {
                                Text("Max size")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                TextField("10", text: $vm.targetText)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 72)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .onSubmit {
                                        if vm.canCompress { vm.compress() }
                                    }

                                Picker("", selection: $vm.unit) {
                                    ForEach(SizeUnit.allCases) { u in
                                        Text(u.rawValue).tag(u)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.segmented)
                                .fixedSize()
                            }

                            HStack {
                                Button {
                                    vm.applyTargetBytes(vm.minTargetBytes)
                                } label: {
                                    Text("Minimum: \(ByteFormatter.short(vm.minTargetBytes))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .buttonStyle(.plain)
                                .help("Set minimum size")

                                Spacer()

                                if let msg = vm.validationMessage {
                                    Text(msg)
                                        .font(.caption)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
                .frame(maxWidth: .infinity)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                if vm.isCompressing {
                    ProgressView(value: vm.progress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                }

                Button {
                    vm.compress()
                } label: {
                    HStack(spacing: 8) {
                        if vm.isCompressing {
                            ProgressView()
                                .controlSize(.small)
                            Text("Compressing… \(Int((vm.progress * 100).rounded()))%")
                                .monospacedDigit()
                        } else {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                            Text("Compress")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(!vm.canCompress)
            }

            if let res = vm.result {
                resultCard(res)
            }
        }
    }

    private func resultCard(_ res: VideoCompressionResult) -> some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(ByteFormatter.exact(res.compressedSize))
                            .font(.headline)
                            .monospacedDigit()
                        if res.savedPercent >= 0 {
                            Text(String(format: "-%.0f%%", res.savedPercent))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.green.opacity(0.14), in: Capsule())
                        }
                    }

                    Text("\(res.finalWidth) × \(res.finalHeight) · \(res.detailLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    vm.openVideo()
                } label: {
                    Label("Open", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)

                Button {
                    vm.revealInFinder()
                } label: {
                    Label("Finder", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)

                Button {
                    vm.saveAs()
                } label: {
                    Image(systemName: "square.and.arrow.down")
                        .frame(width: 22)
                }
                .buttonStyle(.glass)
                .help("Save as…")
            }
        }
        .padding(14)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?
            if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else if let direct = item as? URL {
                url = direct
            } else {
                url = nil
            }
            guard let fileURL = url else { return }
            Task { @MainActor in
                onDropAnyFile(fileURL)
            }
        }
        return true
    }
}
