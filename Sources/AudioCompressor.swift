import Foundation

enum AudioOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case m4a = "M4A"
    case mp3 = "MP3"
    case opus = "OPUS"
    case flac = "FLAC"

    var id: String { rawValue }

    var fileExtension: String {
        switch self {
        case .m4a: return "m4a"
        case .mp3: return "mp3"
        case .opus: return "opus"
        case .flac: return "flac"
        }
    }

    var isLossless: Bool {
        self == .flac
    }

    var subtitle: String {
        switch self {
        case .m4a: return "Apple AAC (fast, high quality)"
        case .mp3: return "LAME MP3 (universal compatibility)"
        case .opus: return "Opus (best efficiency at low bitrates)"
        case .flac: return "FLAC (lossless compression)"
        }
    }

    var minBitrateKbps: Int {
        switch self {
        case .m4a: return 48
        case .mp3: return 64
        case .opus: return 24
        case .flac: return 0
        }
    }

    var maxBitrateKbps: Int {
        switch self {
        case .m4a: return 320
        case .mp3: return 320
        case .opus: return 256
        case .flac: return 0
        }
    }
}

enum AudioQualityPreset: String, CaseIterable, Identifiable, Sendable {
    case high = "High"
    case balanced = "Balanced"
    case compact = "Compact"

    var id: String { rawValue }

    func bitrateKbps(for format: AudioOutputFormat) -> Int {
        switch (format, self) {
        case (.m4a, .high): return 256
        case (.m4a, .balanced): return 160
        case (.m4a, .compact): return 96
        case (.mp3, .high): return 256
        case (.mp3, .balanced): return 192
        case (.mp3, .compact): return 128
        case (.opus, .high): return 160
        case (.opus, .balanced): return 112
        case (.opus, .compact): return 64
        case (.flac, _): return 0
        }
    }

    func label(for format: AudioOutputFormat) -> String {
        if format == .flac { return "Lossless" }
        return "\(bitrateKbps(for: format)) kbps"
    }
}

enum AudioCompressionMode: String, CaseIterable, Identifiable, Sendable {
    case quality = "Quality"
    case targetSize = "Max size"

    var id: String { rawValue }
}

struct AudioAnalysis: Sendable {
    let sourceURL: URL
    let originalSize: Int64
    let duration: Double
    let sampleRate: Int
    let channels: Int
    let codecName: String
    let bitrateKbps: Int

    var isLosslessSource: Bool {
        let c = codecName.uppercased()
        if c.hasPrefix("PCM") || c.hasPrefix("DSD") { return true }
        let losslessCodecs: Set<String> = ["FLAC", "ALAC", "WAVPACK", "APE", "TTA", "SHN", "MLP", "TRUEHD"]
        return losslessCodecs.contains(c)
    }

    var durationFormatted: String {
        let total = max(0, Int(duration.rounded()))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    var channelsLabel: String {
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        default: return "\(channels) ch"
        }
    }

    func minTargetBytes(for format: AudioOutputFormat) -> Int64 {
        guard !format.isLossless, duration > 0 else { return 0 }
        let raw = Double(format.minBitrateKbps) * 1000.0 / 8.0 * duration
        // Piccolo margine contenitore (~4% + 8 KB)
        return Int64((raw * 1.05 + 8_000).rounded(.up))
    }

    func estimatedBytes(for format: AudioOutputFormat, preset: AudioQualityPreset) -> Int64 {
        guard !format.isLossless, duration > 0 else { return 0 }
        let kbps = preset.bitrateKbps(for: format)
        return Int64((Double(kbps) * 1000.0 / 8.0 * duration * 1.02).rounded())
    }
}

struct AudioCompressionResult: Sendable {
    let outputURL: URL
    let originalSize: Int64
    let compressedSize: Int64
    let format: AudioOutputFormat
    let detailLabel: String

    var savedPercent: Double {
        guard originalSize > 0 else { return 0 }
        return (1.0 - Double(compressedSize) / Double(originalSize)) * 100.0
    }
}

enum AudioCompressorError: LocalizedError {
    case unreadableAudio
    case toolMissing(String)
    case targetTooSmall(minBytes: Int64)
    case fakeQualityBlocked(String)
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableAudio:
            return "Unable to read this audio file."
        case .toolMissing(let name):
            return "Required tool \(name) not found."
        case .targetTooSmall(let minBytes):
            return "Target size is too small. Minimum for this format is \(ByteFormatter.short(minBytes))."
        case .fakeQualityBlocked(let reason):
            return reason
        case .processFailed(let msg):
            return msg
        }
    }
}

final class AudioCompressor: Sendable {
    static let shared = AudioCompressor()

    private func findTool(_ name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    @discardableResult
    private func runProcess(_ executable: String, args: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(data: data, encoding: .utf8) ?? ""
        return (process.terminationStatus, output)
    }

    private func fileSize(of url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func uniqueOutputURL(for sourceURL: URL, ext: String, in outputDirectory: URL? = nil) -> URL {
        let dir = outputDirectory ?? sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let base = dir.appendingPathComponent("\(stem)_compressed.\(ext)")
        if !FileManager.default.fileExists(atPath: base.path) {
            return base
        }
        var idx = 2
        while true {
            let candidate = dir.appendingPathComponent("\(stem)_compressed_\(idx).\(ext)")
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            idx += 1
        }
    }

    func analyze(url: URL) throws -> AudioAnalysis {
        guard let ffprobe = findTool("ffprobe") else {
            throw AudioCompressorError.toolMissing("ffprobe")
        }
        let (status, out) = try runProcess(ffprobe, args: [
            "-v", "error",
            "-select_streams", "a:0",
            "-show_entries", "stream=codec_name,sample_rate,channels,bit_rate,duration:format=duration,bit_rate",
            "-of", "json",
            url.path
        ])
        guard status == 0,
              let data = out.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AudioCompressorError.unreadableAudio
        }

        let streams = json["streams"] as? [[String: Any]] ?? []
        guard let stream = streams.first else {
            throw AudioCompressorError.unreadableAudio
        }
        let formatDict = json["format"] as? [String: Any] ?? [:]

        let durationStr = (formatDict["duration"] as? String) ?? (stream["duration"] as? String) ?? "0"
        let duration = Double(durationStr) ?? 0
        guard duration > 0 else {
            throw AudioCompressorError.unreadableAudio
        }

        let sampleRate = Int((stream["sample_rate"] as? String) ?? "44100") ?? 44100
        let channels = (stream["channels"] as? Int) ?? 2
        let codecName = ((stream["codec_name"] as? String) ?? "audio").uppercased()
        let brStr = (stream["bit_rate"] as? String) ?? (formatDict["bit_rate"] as? String) ?? "0"
        let origSize = fileSize(of: url)
        let bitrateKbps: Int
        if let br = Int(brStr), br > 0 {
            bitrateKbps = br / 1000
        } else {
            bitrateKbps = Int((Double(origSize) * 8.0 / duration / 1000.0).rounded())
        }

        return AudioAnalysis(
            sourceURL: url,
            originalSize: origSize,
            duration: duration,
            sampleRate: sampleRate,
            channels: channels,
            codecName: codecName,
            bitrateKbps: bitrateKbps
        )
    }

    private func targetSampleRate(for format: AudioOutputFormat, inputRate: Int) -> Int? {
        switch format {
        case .flac:
            return nil // Mantieni sempre il sample rate originale (es. 96/192 kHz)
        case .opus:
            return 48_000 // Opus lavora nativamente a 48 kHz
        case .m4a, .mp3:
            if inputRate > 48_000 {
                // Preserva la famiglia di clock (176.4/88.2 -> 44.1 kHz; 192/96 -> 48 kHz)
                return (inputRate % 44_100 == 0) ? 44_100 : 48_000
            }
            return nil
        }
    }

    private func runFFmpegWithProgress(
        ffmpeg: String,
        args: [String],
        duration: Double,
        onProgress: (@Sendable (Double) -> Void)?
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: ffmpeg)
        process.arguments = args
        process.standardInput = FileHandle.nullDevice

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        try process.run()

        let handle = outPipe.fileHandleForReading
        var buffer = ""
        while true {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            if let str = String(data: chunk, encoding: .utf8) {
                buffer += str
                while let nl = buffer.firstIndex(of: "\n") {
                    let line = String(buffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
                    buffer.removeSubrange(...nl)
                    if line.hasPrefix("out_time_us="),
                       let us = Double(line.dropFirst("out_time_us=".count)),
                       duration > 0 {
                        let p = min(max(us / 1_000_000.0 / duration, 0.0), 0.99)
                        onProgress?(p)
                    }
                }
            }
        }

        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8) ?? "Unknown error"
            throw AudioCompressorError.processFailed("Audio encoding failed: \(errText)")
        }
        onProgress?(1.0)
    }

    private func encodeAudio(
        ffmpeg: String,
        src: URL,
        dst: URL,
        format: AudioOutputFormat,
        inputSampleRate: Int,
        inputChannels: Int,
        duration: Double,
        bitrateKbps: Int?,
        stripCover: Bool,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws -> Int64 {
        var args = ["-nostdin", "-y", "-threads", "0", "-loglevel", "error", "-progress", "pipe:1", "-i", src.path]
        args += ["-map", "0:a:0", "-vn", "-map_metadata", "0"]
        _ = stripCover

        if let outRate = targetSampleRate(for: format, inputRate: inputSampleRate) {
            args += ["-ar", "\(outRate)"]
        }

        // MP3 supporta massimo 2 canali (Mono/Stereo): downmix automatico se l'input è multicanale (es. 5.1)
        if format == .mp3 && inputChannels > 2 {
            args += ["-ac", "2"]
        }

        switch format {
        case .m4a:
            let br = bitrateKbps ?? 192
            // Apple AudioToolbox hardware/native AAC encoder: massima qualità e velocità su macOS
            args += ["-c:a", "aac_at", "-b:a", "\(br)k", "-movflags", "+faststart", dst.path]
        case .mp3:
            let br = bitrateKbps ?? 192
            args += ["-c:a", "libmp3lame", "-b:a", "\(br)k", "-compression_level", "2", dst.path]
        case .opus:
            let br = bitrateKbps ?? 128
            args += ["-c:a", "libopus", "-b:a", "\(br)k", "-vbr", "on", "-compression_level", "8", dst.path]
        case .flac:
            args += ["-c:a", "flac", "-compression_level", "8", dst.path]
        }

        try runFFmpegWithProgress(ffmpeg: ffmpeg, args: args, duration: duration, onProgress: onProgress)
        guard FileManager.default.fileExists(atPath: dst.path) else {
            throw AudioCompressorError.processFailed("Output file was not created.")
        }
        return fileSize(of: dst)
    }

    func compress(
        analysis: AudioAnalysis,
        format: AudioOutputFormat,
        mode: AudioCompressionMode,
        preset: AudioQualityPreset,
        targetBytes: Int64?,
        outputDirectory: URL? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) throws -> AudioCompressionResult {
        guard let ffmpeg = findTool("ffmpeg") else {
            throw AudioCompressorError.toolMissing("ffmpeg")
        }

        let outURL = uniqueOutputURL(for: analysis.sourceURL, ext: format.fileExtension, in: outputDirectory)

        // Protezione anti-falsi FLAC / anti-upscaling fittizio
        if format.isLossless {
            if !analysis.isLosslessSource {
                throw AudioCompressorError.fakeQualityBlocked(
                    "Blocked: source (\(analysis.codecName)) is already lossy. Converting to FLAC creates a fake lossless file without improving quality."
                )
            }
            let sz = try encodeAudio(ffmpeg: ffmpeg, src: analysis.sourceURL, dst: outURL, format: .flac, inputSampleRate: analysis.sampleRate, inputChannels: analysis.channels, duration: analysis.duration, bitrateKbps: nil, stripCover: true, onProgress: onProgress)
            return AudioCompressionResult(
                outputURL: outURL,
                originalSize: analysis.originalSize,
                compressedSize: sz,
                format: .flac,
                detailLabel: "Lossless · \(String(format: "%.1f", Double(analysis.sampleRate) / 1000.0)) kHz"
            )
        }

        switch mode {
        case .quality:
            let br = preset.bitrateKbps(for: format)
            if !analysis.isLosslessSource && analysis.bitrateKbps > 0 && br >= analysis.bitrateKbps {
                throw AudioCompressorError.fakeQualityBlocked(
                    "Blocked: source is already \(analysis.codecName) at \(analysis.bitrateKbps) kbps. Exporting at \(br) kbps won't improve quality."
                )
            }
            let sz = try encodeAudio(ffmpeg: ffmpeg, src: analysis.sourceURL, dst: outURL, format: format, inputSampleRate: analysis.sampleRate, inputChannels: analysis.channels, duration: analysis.duration, bitrateKbps: br, stripCover: true, onProgress: onProgress)
            return AudioCompressionResult(
                outputURL: outURL,
                originalSize: analysis.originalSize,
                compressedSize: sz,
                format: format,
                detailLabel: "\(format.rawValue) · \(br) kbps"
            )

        case .targetSize:
            guard let target = targetBytes else {
                throw AudioCompressorError.processFailed("Enter a valid target size.")
            }
            if target >= analysis.originalSize {
                throw AudioCompressorError.fakeQualityBlocked(
                    "Blocked: target size is equal to or larger than original (\(ByteFormatter.exact(analysis.originalSize)))."
                )
            }
            let minBytes = analysis.minTargetBytes(for: format)
            if target < minBytes {
                throw AudioCompressorError.targetTooSmall(minBytes: minBytes)
            }

            // Calcolo diretto del bitrate ideale in 1 singolo passaggio (velocissimo!)
            let usableBits = Double(target) * 8.0 * 0.96 - 16_000.0
            let rawKbps = Int(floor(usableBits / analysis.duration / 1000.0))
            let maxAllowedKbps = (!analysis.isLosslessSource && analysis.bitrateKbps > 0)
                ? min(format.maxBitrateKbps, max(format.minBitrateKbps, analysis.bitrateKbps - 1))
                : format.maxBitrateKbps
            var chosenKbps = min(maxAllowedKbps, max(format.minBitrateKbps, rawKbps))

            var finalSize = try encodeAudio(
                ffmpeg: ffmpeg,
                src: analysis.sourceURL,
                dst: outURL,
                format: format,
                inputSampleRate: analysis.sampleRate,
                inputChannels: analysis.channels,
                duration: analysis.duration,
                bitrateKbps: chosenKbps,
                stripCover: true,
                onProgress: onProgress
            )

            // Se l'overhead del contenitore fa sforare leggermente, ricalcola 1 volta in modo esatto
            if finalSize > target && chosenKbps > format.minBitrateKbps {
                let ratio = Double(target) / Double(finalSize) * 0.97
                chosenKbps = max(format.minBitrateKbps, Int(floor(Double(chosenKbps) * ratio)))
                finalSize = try encodeAudio(
                    ffmpeg: ffmpeg,
                    src: analysis.sourceURL,
                    dst: outURL,
                    format: format,
                    inputSampleRate: analysis.sampleRate,
                    inputChannels: analysis.channels,
                    duration: analysis.duration,
                    bitrateKbps: chosenKbps,
                    stripCover: true,
                    onProgress: onProgress
                )
            }

            return AudioCompressionResult(
                outputURL: outURL,
                originalSize: analysis.originalSize,
                compressedSize: finalSize,
                format: format,
                detailLabel: "\(format.rawValue) · \(chosenKbps) kbps"
            )
        }
    }
}
