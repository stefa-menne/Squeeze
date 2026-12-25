import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers

@MainActor
final class AudioViewModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var analysis: AudioAnalysis?
    @Published var format: AudioOutputFormat = .m4a
    @Published var mode: AudioCompressionMode = .quality
    @Published var preset: AudioQualityPreset = .high
    @Published var targetText: String = "5"
    @Published var unit: SizeUnit = .mb
    @Published var isAnalyzing = false
    @Published var isCompressing = false
    @Published var compressionProgress: Double = 0.0
    @Published var isTargeted = false
    @Published var result: AudioCompressionResult?
    @Published var errorMessage: String?
    @Published var isPlaying = false
    @Published var playbackTime: Double = 0.0
    @Published var playbackDuration: Double = 0.0

    private var player: AVAudioPlayer?
    private var playbackTimer: Timer?

    var minTargetBytes: Int64 {
        guard let analysis else { return 0 }
        return analysis.minTargetBytes(for: format)
    }

    var parsedTargetBytes: Int64? {
        let cleaned = targetText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let val = Double(cleaned), val > 0 else { return nil }
        return Int64((val * unit.multiplier).rounded())
    }

    var antiFakeWarning: String? {
        guard let analysis else { return nil }
        if format.isLossless && !analysis.isLosslessSource {
            return "Fake FLAC blocked: source (\(analysis.codecName)) is already lossy."
        }
        if !format.isLossless && mode == .quality {
            let br = preset.bitrateKbps(for: format)
            if !analysis.isLosslessSource && analysis.bitrateKbps > 0 && br >= analysis.bitrateKbps {
                return "Pointless upscale blocked: source is already \(analysis.bitrateKbps) kbps (pick a lower preset)."
            }
        }
        if !format.isLossless && mode == .targetSize, let bytes = parsedTargetBytes {
            if bytes >= analysis.originalSize {
                return "Enter a size smaller than original (\(ByteFormatter.exact(analysis.originalSize)))."
            }
        }
        return nil
    }

    var validationMessage: String? {
        if let antiFake = antiFakeWarning { return antiFake }
        guard analysis != nil, !format.isLossless, mode == .targetSize else { return nil }
        guard let bytes = parsedTargetBytes else {
            return targetText.isEmpty ? nil : "Enter a valid number"
        }
        if bytes < minTargetBytes {
            return "Minimum for \(format.rawValue): \(ByteFormatter.short(minTargetBytes))"
        }
        return nil
    }

    var canCompress: Bool {
        guard analysis != nil, !isAnalyzing, !isCompressing else { return false }
        if antiFakeWarning != nil { return false }
        if format.isLossless || mode == .quality { return true }
        guard let bytes = parsedTargetBytes else { return false }
        return bytes >= minTargetBytes
    }

    func loadAudio(url: URL) {
        stopPlayback()
        errorMessage = nil
        result = nil
        analysis = nil
        isAnalyzing = true

        // Applica le impostazioni predefinite scelte dall'utente
        let s = AppSettings.shared
        format = s.defaultAudioFormat
        mode = s.defaultAudioMode
        preset = s.defaultAudioPreset

        Task.detached(priority: .userInitiated) {
            do {
                let info = try AudioCompressor.shared.analyze(url: url)
                await MainActor.run {
                    self.analysis = info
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

    private func suggestInitialTarget(for info: AudioAnalysis) {
        let est = max(info.minTargetBytes(for: format), info.estimatedBytes(for: format, preset: .balanced))
        applyTargetBytes(est)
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
        stopPlayback()
        isCompressing = true
        compressionProgress = 0.0
        errorMessage = nil
        result = nil

        let chosenFormat = format
        let chosenMode = mode
        let chosenPreset = preset
        let chosenTarget = parsedTargetBytes
        let outDir = AppSettings.shared.resolvedOutputDirectory

        Task.detached(priority: .userInitiated) {
            do {
                let res = try AudioCompressor.shared.compress(
                    analysis: analysis,
                    format: chosenFormat,
                    mode: chosenMode,
                    preset: chosenPreset,
                    targetBytes: chosenTarget,
                    outputDirectory: outDir
                ) { pct in
                    Task { @MainActor in
                        self.compressionProgress = pct
                    }
                }
                await MainActor.run {
                    self.result = res
                    self.compressionProgress = 1.0
                    self.playbackDuration = analysis.duration
                    self.playbackTime = 0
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
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            loadAudio(url: url)
        }
    }

    func togglePlayback() {
        if isPlaying {
            player?.pause()
            playbackTimer?.invalidate()
            playbackTimer = nil
            isPlaying = false
            return
        }
        guard let url = result?.outputURL else { return }
        do {
            if player == nil || player?.url != url {
                let audioPlayer = try AVAudioPlayer(contentsOf: url)
                audioPlayer.delegate = self
                audioPlayer.prepareToPlay()
                player = audioPlayer
                playbackDuration = audioPlayer.duration
            }
            if let p = player {
                if playbackTime >= p.duration - 0.1 {
                    playbackTime = 0
                    p.currentTime = 0
                } else {
                    p.currentTime = playbackTime
                }
                p.play()
                isPlaying = true
                startPlaybackTimer()
            }
        } catch {
            NSWorkspace.shared.open(url)
        }
    }

    func seek(to seconds: Double) {
        let clamped = min(max(seconds, 0), max(0.01, playbackDuration))
        playbackTime = clamped
        player?.currentTime = clamped
    }

    private func startPlaybackTimer() {
        playbackTimer?.invalidate()
        playbackTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player else { return }
                self.playbackTime = p.currentTime
                if p.duration > 0 {
                    self.playbackDuration = p.duration
                }
            }
        }
    }

    func stopPlayback() {
        playbackTimer?.invalidate()
        playbackTimer = nil
        player?.stop()
        player = nil
        isPlaying = false
        playbackTime = 0
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.playbackTimer?.invalidate()
            self.playbackTimer = nil
            self.isPlaying = false
            self.playbackTime = 0
        }
    }

    static func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }

    func revealInFinder() {
        guard let url = result?.outputURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func saveAs() {
        guard let sourceOut = result?.outputURL else { return }
        let panel = NSSavePanel()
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
        stopPlayback()
        analysis = nil
        result = nil
        errorMessage = nil
    }
}

struct AudioCompressorView: View {
    @ObservedObject var vm: AudioViewModel
    let onDropAnyFile: (URL) -> Void

    var body: some View {
        VStack(spacing: 14) {
            if vm.analysis == nil && !vm.isAnalyzing {
                emptyDropZone
            } else {
                loadedAudioView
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
            Image(systemName: vm.isTargeted ? "arrow.down.circle.fill" : "waveform.badge.plus")
                .font(.system(size: 40, weight: .light))
                .foregroundStyle(vm.isTargeted ? Color.accentColor : .secondary)
                .symbolRenderingMode(.hierarchical)

            Text("Drop an audio file")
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

    private var loadedAudioView: some View {
        VStack(spacing: 12) {
            // Card 1: File audio
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.accentColor.opacity(0.18))
                        .frame(width: 50, height: 50)
                    Image(systemName: "waveform")
                        .font(.system(size: 22, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }

                VStack(alignment: .leading, spacing: 3) {
                    if let info = vm.analysis {
                        Text(info.sourceURL.lastPathComponent)
                            .font(.headline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(ByteFormatter.exact(info.originalSize)) · \(info.durationFormatted) · \(String(format: "%.1f", Double(info.sampleRate) / 1000.0)) kHz · \(info.bitrateKbps) kbps")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .lineLimit(1)
                    } else {
                        Text("Analyzing audio…")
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
                .help("Change audio file")
            }
            .padding(12)
            .frame(maxWidth: .infinity)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

            if let info = vm.analysis {
                // Card 2: Pannello impostazioni unificato (stile Impostazioni macOS)
                VStack(spacing: 0) {
                    // Riga Formato
                    HStack {
                        Text("Format")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Picker("Format", selection: $vm.format) {
                            ForEach(AudioOutputFormat.allCases) { f in
                                Text(f.rawValue).tag(f)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .fixedSize()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)

                    if !vm.format.isLossless {
                        Divider().opacity(0.18).padding(.horizontal, 14)

                        // Riga Modalità
                        HStack {
                            Text("Mode")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Picker("Mode", selection: $vm.mode) {
                                ForEach(AudioCompressionMode.allCases) { m in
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
                            // Riga Qualità
                            VStack(spacing: 6) {
                                HStack {
                                    Text("Quality")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Picker("Quality", selection: $vm.preset) {
                                        ForEach(AudioQualityPreset.allCases) { p in
                                            Text(p.rawValue).tag(p)
                                        }
                                    }
                                    .labelsHidden()
                                    .pickerStyle(.segmented)
                                    .fixedSize()
                                }

                                let est = info.estimatedBytes(for: vm.format, preset: vm.preset)
                                HStack {
                                    Spacer()
                                    Text("\(vm.preset.label(for: vm.format)) · Est. ~\(ByteFormatter.exact(est))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                        } else {
                            // Riga Peso massimo
                            VStack(spacing: 8) {
                                HStack(spacing: 10) {
                                    Text("Max size")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    TextField("5", text: $vm.targetText)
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

                                    if let msg = vm.validationMessage, vm.antiFakeWarning == nil {
                                        Text(msg)
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                    }
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                        }
                    } else {
                        Divider().opacity(0.18).padding(.horizontal, 14)
                        HStack {
                            Text("Compression")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text("Lossless · \(String(format: "%.1f", Double(info.sampleRate) / 1000.0)) kHz")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 11)
                    }
                }
                .frame(maxWidth: .infinity)
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))

                if let msg = vm.antiFakeWarning {
                    HStack(spacing: 8) {
                        Image(systemName: "shield.lefthalf.filled")
                            .foregroundStyle(.orange)
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if vm.isCompressing {
                    ProgressView(value: vm.compressionProgress)
                        .progressViewStyle(.linear)
                        .tint(.accentColor)
                }

                // Pulsante Comprimi
                Button {
                    vm.compress()
                } label: {
                    HStack(spacing: 8) {
                        if vm.isCompressing {
                            ProgressView()
                                .controlSize(.small)
                            Text("Compressing… \(Int((vm.compressionProgress * 100).rounded()))%")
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

    private func resultCard(_ res: AudioCompressionResult) -> some View {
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

                    Text(res.detailLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
            }

            // Barra di avanzamento riproduzione interattiva (per ascoltare e spostarsi nel brano)
            if res.format != .opus && vm.playbackDuration > 0 {
                HStack(spacing: 8) {
                    Text(AudioViewModel.formatTime(vm.playbackTime))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 34, alignment: .leading)

                    Slider(
                        value: Binding(
                            get: { vm.playbackTime },
                            set: { vm.seek(to: $0) }
                        ),
                        in: 0...max(0.1, vm.playbackDuration)
                    )
                    .controlSize(.mini)

                    Text(AudioViewModel.formatTime(vm.playbackDuration))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                        .frame(width: 34, alignment: .trailing)
                }
            }

            HStack(spacing: 8) {
                Button {
                    vm.togglePlayback()
                } label: {
                    Label(vm.isPlaying ? "Pause" : "Play", systemImage: vm.isPlaying ? "pause.fill" : "play.fill")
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
