import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum SizeUnit: String, CaseIterable, Identifiable {
    case mb = "MB"
    case kb = "KB"
    var id: String { rawValue }
    var multiplier: Double {
        switch self {
        case .mb: return 1_000_000.0
        case .kb: return 1_000.0
        }
    }
}

enum AppTool: String, Identifiable {
    case image
    case audio
    case video
    case settings
    var id: String { rawValue }
    var title: String {
        switch self {
        case .image: return "Images"
        case .audio: return "Audio"
        case .video: return "Video"
        case .settings: return "Settings"
        }
    }
    var transitionAnchor: UnitPoint {
        switch self {
        case .image: return .leading
        case .audio: return .center
        case .video: return .trailing
        case .settings: return .topTrailing
        }
    }
}

@MainActor
final class AppNavigationModel: ObservableObject {
    @Published var selectedTool: AppTool? = nil
    @Published var isHomeDropTargeted = false

    let imageVM = CompressorViewModel()
    let audioVM = AudioViewModel()
    let videoVM = VideoViewModel()

    func openIncomingFile(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        let audioExts: Set<String> = ["mp3", "wav", "flac", "m4a", "aac", "aiff", "aif", "ogg", "opus", "caf", "alac", "wma"]
        let videoExts: Set<String> = ["mp4", "mov", "mkv", "webm", "avi", "m4v", "mts", "m2ts", "ts", "wmv", "flv", "3gp"]
        audioVM.stopPlayback()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
            if videoExts.contains(ext) {
                selectedTool = .video
                videoVM.loadVideo(url: url)
            } else if audioExts.contains(ext) {
                selectedTool = .audio
                audioVM.loadAudio(url: url)
            } else {
                selectedTool = .image
                imageVM.loadImage(url: url)
            }
        }
    }

    func openFilePickerForCurrentTool() {
        switch selectedTool {
        case .image:
            imageVM.openFilePicker()
        case .audio:
            audioVM.openFilePicker()
        case .video:
            videoVM.openFilePicker()
        case .settings, nil:
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image, .audio, .movie, .video]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.prompt = "Choose"
            if panel.runModal() == .OK, let url = panel.url {
                openIncomingFile(url)
            }
        }
    }

    func goHome() {
        audioVM.stopPlayback()
        selectedTool = nil
    }
}

@MainActor
final class CompressorViewModel: ObservableObject {
    @Published var analysis: ImageAnalysis?
    @Published var thumbnail: NSImage?
    @Published var targetText: String = "5"
    @Published var unit: SizeUnit = .mb
    @Published var isAnalyzing = false
    @Published var isCompressing = false
    @Published var isTargeted = false
    @Published var result: CompressionResult?
    @Published var errorMessage: String?

    var parsedTargetBytes: Int64? {
        let cleaned = targetText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let val = Double(cleaned), val > 0 else { return nil }
        return Int64((val * unit.multiplier).rounded())
    }

    var validationMessage: String? {
        guard let analysis else { return nil }
        guard let bytes = parsedTargetBytes else {
            return targetText.isEmpty ? nil : "Enter a valid number"
        }
        if bytes < analysis.minAbsoluteBytes {
            return "Minimum allowed: \(ByteFormatter.short(analysis.minAbsoluteBytes))"
        }
        if bytes >= analysis.originalSize {
            return "Enter a size smaller than original (\(ByteFormatter.exact(analysis.originalSize)))"
        }
        return nil
    }

    var canCompress: Bool {
        guard let analysis, !isAnalyzing, !isCompressing, let bytes = parsedTargetBytes else {
            return false
        }
        return bytes >= analysis.minAbsoluteBytes && bytes < analysis.originalSize
    }

    func loadImage(url: URL) {
        cleanupCurrent()
        errorMessage = nil
        result = nil
        isAnalyzing = true
        thumbnail = NSImage(contentsOf: url)

        Task.detached(priority: .userInitiated) {
            do {
                let info = try ImageCompressor.shared.analyze(url: url)
                await MainActor.run {
                    self.analysis = info
                    self.suggestInitialTarget(for: info)
                    self.isAnalyzing = false
                }
            } catch {
                await MainActor.run {
                    self.thumbnail = nil
                    self.isAnalyzing = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func suggestInitialTarget(for info: ImageAnalysis) {
        if let preferred = AppSettings.shared.defaultImageTargetBytes {
            let clamped = max(info.minAbsoluteBytes, min(preferred, info.originalSize - 1))
            applyTargetBytes(clamped)
            return
        }
        let half = info.originalSize / 2
        let suggested = max(info.minAbsoluteBytes, min(half, info.originalSize > 10_000_000 ? 10_000_000 : half))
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
        guard let analysis, let targetBytes = parsedTargetBytes else { return }
        isCompressing = true
        errorMessage = nil
        result = nil
        let outDir = AppSettings.shared.resolvedOutputDirectory

        Task.detached(priority: .userInitiated) {
            do {
                let res = try ImageCompressor.shared.compress(analysis: analysis, targetBytes: targetBytes, outputDirectory: outDir)
                await MainActor.run {
                    self.result = res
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
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Scegli"
        if panel.runModal() == .OK, let url = panel.url {
            loadImage(url: url)
        }
    }

    func revealInFinder() {
        guard let url = result?.outputURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func saveAs() {
        guard let sourceOut = result?.outputURL else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.jpeg]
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
        cleanupCurrent()
        thumbnail = nil
        result = nil
        errorMessage = nil
    }

    func cleanupCurrent() {
        ImageCompressor.shared.cleanup(analysis)
        analysis = nil
    }
}

struct ContentView: View {
    @ObservedObject var nav: AppNavigationModel

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 14) {
                if let tool = nav.selectedTool {
                    GlassEffectContainer(spacing: 14) {
                        VStack(spacing: 14) {
                            // Barra di navigazione minimal
                            HStack {
                                Button {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                        nav.goHome()
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "chevron.left")
                                            .font(.caption.weight(.semibold))
                                        Text("Tools")
                                            .font(.subheadline.weight(.medium))
                                    }
                                }
                                .buttonStyle(.glass)
                                .controlSize(.small)

                                Spacer()

                                Text(tool.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }

                            switch tool {
                            case .image:
                                ImageCompressorView(vm: nav.imageVM, onDropAnyFile: { nav.openIncomingFile($0) })
                            case .audio:
                                AudioCompressorView(vm: nav.audioVM, onDropAnyFile: { nav.openIncomingFile($0) })
                            case .video:
                                VideoCompressorView(vm: nav.videoVM, onDropAnyFile: { nav.openIncomingFile($0) })
                            case .settings:
                                SettingsView(settings: AppSettings.shared)
                            }
                        }
                    }
                    .id("tool-\(tool.rawValue)")
                    .transition(
                        .asymmetric(
                            insertion: .scale(scale: 0.92, anchor: tool.transitionAnchor)
                                .combined(with: .opacity),
                            removal: .opacity
                        )
                    )
                } else {
                    GlassEffectContainer(spacing: 14) {
                        homeLauncher
                    }
                    .id("home")
                    .transition(.opacity)
                }
            }
            .padding(.top, 12)
            .padding(.horizontal, 20)
            .padding(.bottom, 20)
        }
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        .onDrop(of: [.fileURL], isTargeted: $nav.isHomeDropTargeted) { providers in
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
                    nav.openIncomingFile(fileURL)
                }
            }
            return true
        }
    }

    private var homeLauncher: some View {
        VStack(spacing: 16) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 4) {
                    Text("Squeeze")
                        .font(.title2.weight(.semibold))
                    Text("Choose a tool or drop a file")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.top, 6)

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        nav.selectedTool = .settings
                    }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.glass)
                .clipShape(Circle())
                .help("Settings")
            }

            HStack(spacing: 10) {
                toolCard(
                    title: "Images",
                    symbol: "photo.stack"
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        nav.selectedTool = .image
                    }
                }

                toolCard(
                    title: "Audio",
                    symbol: "waveform"
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        nav.selectedTool = .audio
                    }
                }

                toolCard(
                    title: "Video",
                    symbol: "film"
                ) {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        nav.selectedTool = .video
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .onDrop(of: [.fileURL], isTargeted: $nav.isHomeDropTargeted) { providers in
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
                    nav.openIncomingFile(fileURL)
                }
            }
            return true
        }
    }

    private func toolCard(title: String, symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.white)
                    .symbolRenderingMode(.hierarchical)
                    .frame(height: 36)

                Text(title)
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 28)
            .padding(.horizontal, 10)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

struct ImageCompressorView: View {
    @ObservedObject var vm: CompressorViewModel
    let onDropAnyFile: (URL) -> Void

    var body: some View {
        VStack(spacing: 14) {
            if vm.analysis == nil && !vm.isAnalyzing {
                emptyDropZone
            } else {
                loadedImageView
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
        .animation(.snappy(duration: 0.25), value: vm.analysis != nil)
        .animation(.snappy(duration: 0.25), value: vm.result != nil)
        .animation(.easeOut(duration: 0.15), value: vm.isTargeted)
    }

    private var emptyDropZone: some View {
        VStack(spacing: 16) {
            Image(systemName: vm.isTargeted ? "arrow.down.circle.fill" : "photo.badge.arrow.down")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(vm.isTargeted ? Color.accentColor : .secondary)
                .symbolRenderingMode(.hierarchical)

            Text("Drop an image")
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

    private var loadedImageView: some View {
        VStack(spacing: 12) {
            // Card 1: Immagine
            HStack(spacing: 12) {
                if let thumb = vm.thumbnail {
                    Image(nsImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 50, height: 50)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 3) {
                    if let info = vm.analysis {
                        Text(info.sourceURL.lastPathComponent)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(ByteFormatter.exact(info.originalSize)) · \(info.width) × \(info.height)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("Analyzing image…")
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
                .help("Change image")
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            if let info = vm.analysis {
                // Card 2: Pannello impostazioni unificato
                VStack(spacing: 0) {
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
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    Divider().opacity(0.18).padding(.horizontal, 14)

                    HStack(spacing: 12) {
                        Button {
                            vm.applyTargetBytes(info.minNoResizeBytes)
                        } label: {
                            HStack(spacing: 4) {
                                Text("Min. original:")
                                    .foregroundStyle(.secondary)
                                Text(ByteFormatter.short(info.minNoResizeBytes))
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                            }
                            .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .help("Set \(ByteFormatter.short(info.minNoResizeBytes))")

                        Spacer()

                        Button {
                            vm.applyTargetBytes(info.minAbsoluteBytes)
                        } label: {
                            HStack(spacing: 4) {
                                Text("Min. absolute:")
                                    .foregroundStyle(.secondary)
                                Text(ByteFormatter.short(info.minAbsoluteBytes))
                                    .fontWeight(.semibold)
                                    .monospacedDigit()
                            }
                            .font(.caption)
                        }
                        .buttonStyle(.plain)
                        .help("Set \(ByteFormatter.short(info.minAbsoluteBytes))")
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)

                    if let msg = vm.validationMessage {
                        Divider().opacity(0.18).padding(.horizontal, 14)
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                    }
                }
                .frame(maxWidth: .infinity)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                Button {
                    vm.compress()
                } label: {
                    HStack(spacing: 8) {
                        if vm.isCompressing {
                            ProgressView()
                                .controlSize(.small)
                            Text("Compressing…")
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

    private func limitPill(title: String, value: String, bytes: Int64) -> some View {
        Button {
            vm.applyTargetBytes(bytes)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .help("Imposta \(value)")
    }

    private func resultCard(_ res: CompressionResult) -> some View {
        VStack(spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(ByteFormatter.exact(res.compressedSize))
                            .font(.headline)
                            .monospacedDigit()
                        Text(String(format: "-%.0f%%", res.savedPercent))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.green.opacity(0.14), in: Capsule())
                    }

                    let resized = (res.originalWidth != res.finalWidth || res.originalHeight != res.finalHeight)
                    Text("\(res.finalWidth) × \(res.finalHeight)\(resized ? " (resized)" : "") · Q\(res.quality) · \(res.subsampling)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    if let info = vm.analysis {
                        CompareWindowController.shared.show(
                            originalURL: info.sourceURL,
                            compressedURL: res.outputURL,
                            originalSize: res.originalSize,
                            compressedSize: res.compressedSize,
                            originalDims: "\(res.originalWidth) × \(res.originalHeight)",
                            compressedDims: "\(res.finalWidth) × \(res.finalHeight)"
                        )
                    }
                } label: {
                    Label("Compare", systemImage: "rectangle.split.2x1")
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
