import Foundation
import AppKit
import ServiceManagement

enum AppPresentationMode: String, CaseIterable, Identifiable {
    case menuBar = "Menu Bar"
    case window = "App"
    var id: String { rawValue }
}

enum OutputLocationMode: String, CaseIterable, Identifiable {
    case sameAsOriginal = "Original"
    case customFolder = "Folder"
    var id: String { rawValue }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults = UserDefaults.standard

    // Generali
    @Published var presentationMode: AppPresentationMode {
        didSet {
            defaults.set(presentationMode.rawValue, forKey: "presentationMode")
            NotificationCenter.default.post(name: .appPresentationModeChanged, object: presentationMode)
        }
    }
    @Published var launchAtLogin: Bool {
        didSet { updateLoginItem() }
    }
    @Published var outputLocationMode: OutputLocationMode {
        didSet { defaults.set(outputLocationMode.rawValue, forKey: "outputLocationMode") }
    }
    @Published var customOutputFolderPath: String {
        didSet { defaults.set(customOutputFolderPath, forKey: "customOutputFolderPath") }
    }
    @Published var revealInFinderWhenDone: Bool {
        didSet { defaults.set(revealInFinderWhenDone, forKey: "revealInFinderWhenDone") }
    }
    @Published var playSoundWhenDone: Bool {
        didSet { defaults.set(playSoundWhenDone, forKey: "playSoundWhenDone") }
    }

    // Predefinite Immagini (opzionale)
    @Published var useDefaultImageTarget: Bool {
        didSet { defaults.set(useDefaultImageTarget, forKey: "useDefaultImageTarget") }
    }
    @Published var defaultImageTargetValue: String {
        didSet { defaults.set(defaultImageTargetValue, forKey: "defaultImageTargetValue") }
    }
    @Published var defaultImageTargetUnit: SizeUnit {
        didSet { defaults.set(defaultImageTargetUnit.rawValue, forKey: "defaultImageTargetUnit") }
    }

    // Predefinite Audio
    @Published var defaultAudioFormat: AudioOutputFormat {
        didSet { defaults.set(defaultAudioFormat.rawValue, forKey: "defaultAudioFormat") }
    }
    @Published var defaultAudioMode: AudioCompressionMode {
        didSet { defaults.set(defaultAudioMode.rawValue, forKey: "defaultAudioMode") }
    }
    @Published var defaultAudioPreset: AudioQualityPreset {
        didSet { defaults.set(defaultAudioPreset.rawValue, forKey: "defaultAudioPreset") }
    }

    // Predefinite Video
    @Published var defaultVideoCodec: VideoCodecOption {
        didSet { defaults.set(defaultVideoCodec.rawValue, forKey: "defaultVideoCodec") }
    }
    @Published var defaultVideoMode: VideoCompressionMode {
        didSet { defaults.set(defaultVideoMode.rawValue, forKey: "defaultVideoMode") }
    }
    @Published var defaultVideoPreset: VideoQualityPreset {
        didSet { defaults.set(defaultVideoPreset.rawValue, forKey: "defaultVideoPreset") }
    }

    @Published var loginItemError: String?

    private init() {
        self.presentationMode = AppPresentationMode(rawValue: defaults.string(forKey: "presentationMode") ?? "") ?? .menuBar
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.outputLocationMode = OutputLocationMode(rawValue: defaults.string(forKey: "outputLocationMode") ?? "") ?? .sameAsOriginal
        self.customOutputFolderPath = defaults.string(forKey: "customOutputFolderPath") ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path ?? ""
        self.revealInFinderWhenDone = defaults.bool(forKey: "revealInFinderWhenDone")
        self.playSoundWhenDone = defaults.object(forKey: "playSoundWhenDone") == nil ? true : defaults.bool(forKey: "playSoundWhenDone")

        self.useDefaultImageTarget = defaults.bool(forKey: "useDefaultImageTarget")
        self.defaultImageTargetValue = defaults.string(forKey: "defaultImageTargetValue") ?? "10"
        self.defaultImageTargetUnit = SizeUnit(rawValue: defaults.string(forKey: "defaultImageTargetUnit") ?? "") ?? .mb

        self.defaultAudioFormat = AudioOutputFormat(rawValue: defaults.string(forKey: "defaultAudioFormat") ?? "") ?? .m4a
        self.defaultAudioMode = AudioCompressionMode(rawValue: defaults.string(forKey: "defaultAudioMode") ?? "") ?? .quality
        self.defaultAudioPreset = AudioQualityPreset(rawValue: defaults.string(forKey: "defaultAudioPreset") ?? "") ?? .high

        self.defaultVideoCodec = VideoCodecOption(rawValue: defaults.string(forKey: "defaultVideoCodec") ?? "") ?? .hevc
        self.defaultVideoMode = VideoCompressionMode(rawValue: defaults.string(forKey: "defaultVideoMode") ?? "") ?? .quality
        self.defaultVideoPreset = VideoQualityPreset(rawValue: defaults.string(forKey: "defaultVideoPreset") ?? "") ?? .balanced
    }

    var resolvedOutputDirectory: URL? {
        guard outputLocationMode == .customFolder, !customOutputFolderPath.isEmpty else { return nil }
        let url = URL(fileURLWithPath: customOutputFolderPath, isDirectory: true)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    var customFolderDisplayName: String {
        guard !customOutputFolderPath.isEmpty else { return "Choose…" }
        return URL(fileURLWithPath: customOutputFolderPath).lastPathComponent
    }

    var defaultImageTargetBytes: Int64? {
        guard useDefaultImageTarget else { return nil }
        let cleaned = defaultImageTargetValue.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let val = Double(cleaned), val > 0 else { return nil }
        return Int64((val * defaultImageTargetUnit.multiplier).rounded())
    }

    func chooseCustomOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Select"
        if panel.runModal() == .OK, let url = panel.url {
            customOutputFolderPath = url.path
            outputLocationMode = .customFolder
        }
    }

    func handleCompressionFinished(outputURL: URL) {
        if playSoundWhenDone {
            NSSound(named: NSSound.Name("Glass"))?.play()
        }
        if revealInFinderWhenDone {
            NSWorkspace.shared.activateFileViewerSelecting([outputURL])
        }
    }

    private func updateLoginItem() {
        loginItemError = nil
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginItemError = "Move Squeeze.app to Applications to enable launch at login."
            let actual = (SMAppService.mainApp.status == .enabled)
            if actual != launchAtLogin {
                DispatchQueue.main.async {
                    self.launchAtLogin = actual
                }
            }
        }
    }
}

extension Notification.Name {
    static let appPresentationModeChanged = Notification.Name("Squeeze.appPresentationModeChanged")
}
