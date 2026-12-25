import Foundation
import AppKit
import AVFoundation

enum VideoCodecOption: String, CaseIterable, Identifiable, Sendable {
    case hevc = "H.265"
    case h264 = "H.264"

    var id: String { rawValue }

    var subtitle: String {
        switch self {
        case .hevc: return "Hardware HEVC (smallest size, high quality)"
        case .h264: return "Hardware MP4 (universal compatibility)"
        }
    }

    var minVideoBitrateKbps: Int {
        switch self {
        case .hevc: return 220
        case .h264: return 350
        }
    }
}

enum VideoQualityPreset: String, CaseIterable, Identifiable, Sendable {
    case high = "High"
    case balanced = "Balanced"
    case compact = "Compact"

    var id: String { rawValue }

    // Valore -q:v per VideoToolbox (1..100, più alto = più qualità)
    func vtQuality(for codec: VideoCodecOption) -> Int {
        switch (codec, self) {
        case (.hevc, .high): return 68
        case (.hevc, .balanced): return 55
        case (.hevc, .compact): return 42
        case (.h264, .high): return 72
        case (.h264, .balanced): return 58
        case (.h264, .compact): return 44
        }
    }

    var description: String {
        switch self {
        case .high: return "Virtually indistinguishable from original"
        case .balanced: return "Best balance of size and quality"
        case .compact: return "Ideal for fast sharing (messaging / email)"
        }
    }
}

enum VideoResolutionOption: Int, CaseIterable, Identifiable, Sendable {
    case original = 0
    case p2160 = 2160
    case p1440 = 1440
    case p1080 = 1080
    case p720 = 720
    case p480 = 480
    case p360 = 360
    case p240 = 240
    case p144 = 144

    var id: Int { rawValue }

    func label(forShortSide shortSide: Int) -> String {
        switch self {
        case .original: return "Original (\(shortSide)p)"
        case .p2160: return "2160p (4K)"
        default: return "\(rawValue)p"
        }
    }

    static func available(forShortSide shortSide: Int) -> [VideoResolutionOption] {
        var list: [VideoResolutionOption] = [.original]
        for opt in allCases where opt != .original && opt.rawValue < shortSide {
            list.append(opt)
        }
        return list
    }

    func minBitrateFactor(forShortSide shortSide: Int) -> Double {
        let effective = (self == .original) ? shortSide : min(rawValue, shortSide)
        switch effective {
        case ...144: return 0.20
        case ...240: return 0.30
        case ...360: return 0.45
        case ...480: return 0.65
        case ...720: return 0.85
        default: return 1.0
        }
    }
}

enum VideoCompressionMode: String, CaseIterable, Identifiable, Sendable {
    case quality = "Quality"
    case targetSize = "Max size"

    var id: String { rawValue }
}

struct VideoAnalysis: Sendable {
    let sourceURL: URL
    let originalSize: Int64
    let duration: Double
    let width: Int
    let height: Int
    let fps: Double
    let codecName: String
    let hasAudio: Bool
    let audioSampleRate: Int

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

    var shortSide: Int {
        min(width, height)
    }

    func minTargetBytes(for codec: VideoCodecOption, resolution: VideoResolutionOption = .original) -> Int64 {
        guard duration > 0 else { return 0 }
        let factor = resolution.minBitrateFactor(forShortSide: shortSide)
        let minVideoKbps = max(40, Int((Double(codec.minVideoBitrateKbps) * factor).rounded()))
        let audioKbps = hasAudio ? 64 : 0
        let totalKbps = minVideoKbps + audioKbps
        let raw = Double(totalKbps) * 1000.0 / 8.0 * duration
        return Int64((raw * 1.08 + 40_000).rounded(.up))
    }
}

struct VideoCompressionResult: Sendable {
    let outputURL: URL
    let originalSize: Int64
    let compressedSize: Int64
    let codec: VideoCodecOption
    let finalWidth: Int
    let finalHeight: Int
    let detailLabel: String

    var savedPercent: Double {
        guard originalSize > 0 else { return 0 }
        return (1.0 - Double(compressedSize) / Double(originalSize)) * 100.0
    }
}

enum VideoCompressorError: LocalizedError {
    case unreadableVideo
    case toolMissing(String)
    case targetTooSmall(minBytes: Int64)
    case targetTooLarge(origBytes: Int64)
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableVideo:
            return "Unable to read this video file."
        case .toolMissing(let name):
            return "Required tool \(name) not found."
        case .targetTooSmall(let minBytes):
            return "Target size is too small. Minimum for this video is \(ByteFormatter.short(minBytes))."
        case .targetTooLarge(let origBytes):
            return "Enter a size smaller than original (\(ByteFormatter.exact(origBytes)))."
        case .processFailed(let msg):
            return msg
        }
    }
}

final class VideoCompressor: Sendable {
    static let shared = VideoCompressor()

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

    private func fileSize(of url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func uniqueOutputURL(for sourceURL: URL, in outputDirectory: URL? = nil) -> URL {
        let dir = outputDirectory ?? sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let base = dir.appendingPathComponent("\(stem)_compressed.mp4")
        if !FileManager.default.fileExists(atPath: base.path) {
            return base
        }
        var idx = 2
        while true {
            let candidate = dir.appendingPathComponent("\(stem)_compressed_\(idx).mp4")
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            idx += 1
        }
    }

    @discardableResult
    private func runSimple(_ executable: String, args: [String]) throws -> (Int32, String) {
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
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    func thumbnail(for url: URL) -> NSImage? {
        let asset = AVURLAsset(url: url)
        let gen = AVAssetImageGenerator(asset: asset)
        gen.appliesPreferredTrackTransform = true
        gen.maximumSize = CGSize(width: 240, height: 240)
        if let cg = try? gen.copyCGImage(at: CMTime(seconds: 0.5, preferredTimescale: 600), actualTime: nil) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        if let cg = try? gen.copyCGImage(at: .zero, actualTime: nil) {
            return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        }
        return nil
    }

    func analyze(url: URL) throws -> VideoAnalysis {
        guard let ffprobe = findTool("ffprobe") else {
            throw VideoCompressorError.toolMissing("ffprobe")
        }
        let (status, out) = try runSimple(ffprobe, args: [
            "-v", "error",
            "-show_entries", "stream=codec_type,codec_name,width,height,r_frame_rate,sample_rate,duration:stream_side_data=rotation:format=duration",
            "-of", "json",
            url.path
        ])
        guard status == 0,
              let data = out.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VideoCompressorError.unreadableVideo
        }

        let streams = json["streams"] as? [[String: Any]] ?? []
        guard let vStream = streams.first(where: { ($0["codec_type"] as? String) == "video" }) else {
            throw VideoCompressorError.unreadableVideo
        }
        let aStream = streams.first(where: { ($0["codec_type"] as? String) == "audio" })
        let formatDict = json["format"] as? [String: Any] ?? [:]

        let durStr = (formatDict["duration"] as? String) ?? (vStream["duration"] as? String) ?? "0"
        let duration = Double(durStr) ?? 0
        guard duration > 0 else {
            throw VideoCompressorError.unreadableVideo
        }

        var w = (vStream["width"] as? Int) ?? 0
        var h = (vStream["height"] as? Int) ?? 0
        // Rispetta rotazione video verticale (es. iPhone)
        if let sideData = vStream["side_data_list"] as? [[String: Any]] {
            for item in sideData {
                if let rot = item["rotation"] as? Int, abs(rot) == 90 || abs(rot) == 270 {
                    swap(&w, &h)
                    break
                }
            }
        }
        guard w > 0, h > 0 else {
            throw VideoCompressorError.unreadableVideo
        }

        var fps = 30.0
        if let fpsStr = vStream["r_frame_rate"] as? String {
            let parts = fpsStr.split(separator: "/")
            if parts.count == 2, let num = Double(parts[0]), let den = Double(parts[1]), den > 0 {
                fps = num / den
            } else if let direct = Double(fpsStr), direct > 0 {
                fps = direct
            }
        }

        let codecName = ((vStream["codec_name"] as? String) ?? "video").uppercased()
        let hasAudio = aStream != nil
        let audioRate = Int((aStream?["sample_rate"] as? String) ?? "48000") ?? 48000

        return VideoAnalysis(
            sourceURL: url,
            originalSize: fileSize(of: url),
            duration: duration,
            width: w,
            height: h,
            fps: fps,
            codecName: codecName,
            hasAudio: hasAudio,
            audioSampleRate: audioRate
        )
    }

    private func recommendedScaleHeight(origW: Int, origH: Int, videoBitrateKbps: Int, codec: VideoCodecOption) -> Int? {
        let shortSide = min(origW, origH)
        // Soglie intelligenti: riduce risoluzione solo se il bitrate è troppo basso per mantenere nitida la risoluzione originale
        let factor: Double = (codec == .hevc) ? 1.0 : 1.4
        let targetShort: Int
        if Double(videoBitrateKbps) < 600 * factor {
            targetShort = 480
        } else if Double(videoBitrateKbps) < 1400 * factor {
            targetShort = 720
        } else if Double(videoBitrateKbps) < 3500 * factor {
            targetShort = 1080
        } else {
            return nil
        }
        guard shortSide > targetShort else { return nil }
        return targetShort
    }

    private func runFFmpegWithProgress(
        ffmpeg: String,
        args: [String],
        duration: Double,
        onProgress: @Sendable (Double) -> Void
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

        // Legge l'avanzamento in tempo reale da -progress pipe:1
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
                        onProgress(p)
                    }
                }
            }
        }

        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let errText = String(data: errData, encoding: .utf8) ?? "Unknown error"
            throw VideoCompressorError.processFailed("Video encoding failed: \(errText)")
        }
        onProgress(1.0)
    }

    func compress(
        analysis: VideoAnalysis,
        codec: VideoCodecOption,
        mode: VideoCompressionMode,
        preset: VideoQualityPreset,
        resolution: VideoResolutionOption = .original,
        targetBytes: Int64?,
        outputDirectory: URL? = nil,
        onProgress: @Sendable (Double) -> Void
    ) throws -> VideoCompressionResult {
        guard let ffmpeg = findTool("ffmpeg") else {
            throw VideoCompressorError.toolMissing("ffmpeg")
        }

        let outURL = uniqueOutputURL(for: analysis.sourceURL, in: outputDirectory)
        let encoder = (codec == .hevc) ? "hevc_videotoolbox" : "h264_videotoolbox"

        var args = [
            "-nostdin", "-y",
            "-loglevel", "error",
            "-progress", "pipe:1",
            "-i", analysis.sourceURL.path,
            "-map", "0:v:0"
        ]
        if analysis.hasAudio {
            args += ["-map", "0:a:0"]
        }

        var finalW = analysis.width
        var finalH = analysis.height
        var explicitScaleApplied = false

        // Se l'utente ha scelto una risoluzione specifica (< sorgente), applica subito il ridimensionamento Lanczos
        if resolution != .original && resolution.rawValue < analysis.shortSide {
            let scale = Double(resolution.rawValue) / Double(analysis.shortSide)
            finalW = max(2, Int((Double(analysis.width) * scale).rounded()) & ~1)
            finalH = max(2, Int((Double(analysis.height) * scale).rounded()) & ~1)
            args += ["-vf", "scale=\(finalW):\(finalH):flags=lanczos"]
            explicitScaleApplied = true
        }

        var detailLabel = ""

        switch mode {
        case .quality:
            let q = preset.vtQuality(for: codec)
            args += ["-c:v", encoder, "-q:v", "\(q)", "-pix_fmt", "yuv420p"]
            if codec == .hevc {
                args += ["-tag:v", "hvc1"]
            }
            if analysis.hasAudio {
                let audioRate = analysis.audioSampleRate > 48_000 ? 48_000 : analysis.audioSampleRate
                args += ["-c:a", "aac_at", "-b:a", "128k", "-ar", "\(audioRate)"]
            }
            detailLabel = "\(codec.rawValue) · \(preset.rawValue)"

        case .targetSize:
            guard let target = targetBytes else {
                throw VideoCompressorError.processFailed("Enter a valid target size.")
            }
            if target >= analysis.originalSize {
                throw VideoCompressorError.targetTooLarge(origBytes: analysis.originalSize)
            }
            let minBytes = analysis.minTargetBytes(for: codec, resolution: resolution)
            if target < minBytes {
                throw VideoCompressorError.targetTooSmall(minBytes: minBytes)
            }

            let audioKbps = analysis.hasAudio ? (target < 2_000_000 ? 64 : 128) : 0
            let totalUsableKbps = Int(floor((Double(target) * 8.0 * 0.94 - 160_000.0) / analysis.duration / 1000.0))
            let minVideoKbps = max(40, Int((Double(codec.minVideoBitrateKbps) * resolution.minBitrateFactor(forShortSide: analysis.shortSide)).rounded()))
            let videoKbps = max(minVideoKbps, totalUsableKbps - audioKbps)

            if !explicitScaleApplied,
               let shortTarget = recommendedScaleHeight(origW: analysis.width, origH: analysis.height, videoBitrateKbps: videoKbps, codec: codec) {
                let scale = Double(shortTarget) / Double(min(analysis.width, analysis.height))
                finalW = max(2, Int((Double(analysis.width) * scale).rounded()) & ~1)
                finalH = max(2, Int((Double(analysis.height) * scale).rounded()) & ~1)
                args += ["-vf", "scale=\(finalW):\(finalH):flags=lanczos"]
            }

            args += [
                "-c:v", encoder,
                "-b:v", "\(videoKbps)k",
                "-maxrate", "\(Int(Double(videoKbps) * 1.25))k",
                "-bufsize", "\(videoKbps * 2)k",
                "-pix_fmt", "yuv420p"
            ]
            if codec == .hevc {
                args += ["-tag:v", "hvc1"]
            }
            if analysis.hasAudio {
                let audioRate = analysis.audioSampleRate > 48_000 ? 48_000 : analysis.audioSampleRate
                args += ["-c:a", "aac_at", "-b:a", "\(audioKbps)k", "-ar", "\(audioRate)"]
            }
            detailLabel = "\(codec.rawValue) · \(videoKbps) kbps"
        }

        args += ["-movflags", "+faststart", outURL.path]

        try runFFmpegWithProgress(ffmpeg: ffmpeg, args: args, duration: analysis.duration, onProgress: onProgress)

        let finalSize = fileSize(of: outURL)
        return VideoCompressionResult(
            outputURL: outURL,
            originalSize: analysis.originalSize,
            compressedSize: finalSize,
            codec: codec,
            finalWidth: finalW,
            finalHeight: finalH,
            detailLabel: detailLabel
        )
    }
}
