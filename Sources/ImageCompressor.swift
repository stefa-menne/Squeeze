import Foundation
import AppKit
import ImageIO

struct ImageAnalysis: Sendable {
    let sourceURL: URL
    let originalSize: Int64
    let width: Int
    let height: Int
    let minNoResizeBytes: Int64
    let minAbsoluteBytes: Int64
    let minDimensions: (Int, Int)
    let workDir: URL
    let rawImageURL: URL
    let iccProfileURL: URL?
    let minRawImageURL: URL
}

struct CompressionResult: Sendable {
    let outputURL: URL
    let originalSize: Int64
    let compressedSize: Int64
    let originalWidth: Int
    let originalHeight: Int
    let finalWidth: Int
    let finalHeight: Int
    let quality: Int
    let subsampling: String

    var savedPercent: Double {
        guard originalSize > 0 else { return 0 }
        return max(0, (1.0 - Double(compressedSize) / Double(originalSize)) * 100.0)
    }
}

enum CompressorError: LocalizedError {
    case unreadableImage
    case targetTooSmall(minBytes: Int64)
    case processFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadableImage:
            return "Unable to read this image."
        case .targetTooSmall(let minBytes):
            return "Target size is too small. Minimum for this image is \(ByteFormatter.short(minBytes))."
        case .processFailed(let msg):
            return msg
        }
    }
}

enum ByteFormatter {
    static func short(_ bytes: Int64) -> String {
        if bytes >= 1_000_000 {
            let mb = ceil((Double(bytes) / 1_000_000.0) * 100.0) / 100.0
            return String(format: "%.2f MB", mb)
        } else if bytes >= 1_000 {
            let kb = ceil(Double(bytes) / 100.0) / 10.0
            return String(format: "%.1f KB", kb)
        } else {
            return "\(bytes) B"
        }
    }

    static func exact(_ bytes: Int64) -> String {
        if bytes >= 1_000_000 {
            return String(format: "%.2f MB", Double(bytes) / 1_000_000.0)
        } else if bytes >= 1_000 {
            return String(format: "%.1f KB", Double(bytes) / 1_000.0)
        } else {
            return "\(bytes) B"
        }
    }
}

final class ImageCompressor: Sendable {
    static let shared = ImageCompressor()

    private let minMaxSide = 128
    private let minQualityExtreme = 30
    private let minQualityNoResize = 65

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

    private func imageDimensions(of url: URL) -> (Int, Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int else {
            return nil
        }
        if let orientation = props[kCGImagePropertyOrientation] as? Int,
           (5...8).contains(orientation) {
            return (h, w)
        }
        return (w, h)
    }

    private func isCMYK(url: URL) -> Bool {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let model = props[kCGImagePropertyColorModel] as? String else {
            return false
        }
        return model == (kCGImagePropertyColorModelCMYK as String)
    }

    private func decodeWithCoreGraphics(src: URL, toPPM ppmURL: URL) -> Bool {
        guard let imgSource = CGImageSourceCreateWithURL(src as CFURL, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(imgSource, 0, nil) else {
            return false
        }
        // Rispetta orientamento EXIF
        let props = CGImageSourceCopyPropertiesAtIndex(imgSource, 0, nil) as? [CFString: Any]
        let orientation = (props?[kCGImagePropertyOrientation] as? Int) ?? 1
        let rotated = (5...8).contains(orientation)
        let width = rotated ? cgImage.height : cgImage.width
        let height = rotated ? cgImage.width : cgImage.height
        guard width > 0, height > 0 else { return false }

        let bytesPerRow = width * 4
        var rgba = [UInt8](repeating: 255, count: height * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(
                data: &rgba,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return false
        }

        // Sfondo bianco per immagini con trasparenza (PNG/HEIC/WEBP)
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        switch orientation {
        case 2:
            ctx.translateBy(x: CGFloat(width), y: 0); ctx.scaleBy(x: -1, y: 1)
        case 3:
            ctx.translateBy(x: CGFloat(width), y: CGFloat(height)); ctx.rotate(by: .pi)
        case 4:
            ctx.translateBy(x: 0, y: CGFloat(height)); ctx.scaleBy(x: 1, y: -1)
        case 5:
            ctx.translateBy(x: CGFloat(width), y: 0); ctx.rotate(by: .pi / 2); ctx.scaleBy(x: 1, y: -1)
        case 6:
            ctx.translateBy(x: 0, y: CGFloat(height)); ctx.rotate(by: -.pi / 2)
        case 7:
            ctx.translateBy(x: 0, y: CGFloat(height)); ctx.rotate(by: -.pi / 2); ctx.scaleBy(x: 1, y: -1)
        case 8:
            ctx.translateBy(x: CGFloat(width), y: 0); ctx.rotate(by: .pi / 2)
        default:
            break
        }

        let drawW = rotated ? CGFloat(height) : CGFloat(width)
        let drawH = rotated ? CGFloat(width) : CGFloat(height)
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: drawW, height: drawH))

        // Converte RGBA -> RGB puro e scrive PPM P6 standard (letto sempre da cjpeg)
        let pixelCount = width * height
        var rgb = [UInt8](repeating: 0, count: pixelCount * 3)
        rgba.withUnsafeBufferPointer { srcBuf in
            rgb.withUnsafeMutableBufferPointer { dstBuf in
                var s = 0
                var d = 0
                for _ in 0..<pixelCount {
                    dstBuf[d] = srcBuf[s]
                    dstBuf[d + 1] = srcBuf[s + 1]
                    dstBuf[d + 2] = srcBuf[s + 2]
                    s += 4
                    d += 3
                }
            }
        }

        let header = Data("P6\n\(width) \(height)\n255\n".utf8)
        var fileData = Data(capacity: header.count + rgb.count)
        fileData.append(header)
        fileData.append(contentsOf: rgb)
        do {
            try fileData.write(to: ppmURL)
            return true
        } catch {
            return false
        }
    }

    private func exifOrientation(url: URL) -> Int {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let orientation = props[kCGImagePropertyOrientation] as? Int else {
            return 1
        }
        return orientation
    }

    private func decodeToRaw(src: URL, workDir: URL) throws -> (URL, URL?) {
        let ext = src.pathExtension.lowercased()
        let ppm = workDir.appendingPathComponent("source.ppm")
        let icc = workDir.appendingPathComponent("profile.icc")

        // JPEG sRGB/RGB con orientamento normale (EXIF = 1) -> djpeg (estrae anche eventuale profilo ICC)
        // Se EXIF != 1 (es. foto verticali iPhone), passa da CoreGraphics così cuoce l'orientamento corretto nei pixel!
        if (ext == "jpg" || ext == "jpeg") && !isCMYK(url: src) && exifOrientation(url: src) == 1,
           let djpeg = findTool("djpeg") {
            let (status, _) = try runProcess(djpeg, args: ["-rgb", "-icc", icc.path, "-outfile", ppm.path, src.path])
            if status == 0 && FileManager.default.fileExists(atPath: ppm.path) && fileSize(of: ppm) > 0 {
                let hasICC = fileSize(of: icc) > 0
                return (ppm, hasICC ? icc : nil)
            }
        }

        // Tutti gli altri formati (HEIC, PNG, TIFF, WEBP, BMP, GIF, CMYK, RAW) -> CoreGraphics nativo macOS
        if decodeWithCoreGraphics(src: src, toPPM: ppm) {
            return (ppm, nil)
        }

        // Fallback finale -> ffmpeg
        if let ffmpeg = findTool("ffmpeg") {
            let (status, _) = try runProcess(ffmpeg, args: [
                "-nostdin", "-y", "-threads", "0", "-loglevel", "error",
                "-i", src.path,
                "-frames:v", "1",
                "-pix_fmt", "rgb24",
                ppm.path
            ])
            if status == 0 && FileManager.default.fileExists(atPath: ppm.path) && fileSize(of: ppm) > 0 {
                return (ppm, nil)
            }
        }

        throw CompressorError.unreadableImage
    }

    private func resizeRaw(rawURL: URL, outURL: URL, width: Int, height: Int) throws {
        if let ffmpeg = findTool("ffmpeg") {
            let (status, err) = try runProcess(ffmpeg, args: [
                "-nostdin", "-y", "-threads", "0", "-loglevel", "error",
                "-i", rawURL.path,
                "-vf", "scale=\(width):\(height):flags=lanczos",
                "-frames:v", "1",
                outURL.path
            ])
            if status == 0 { return }
            throw CompressorError.processFailed("Resize failed: \(err)")
        }
        if let sips = findTool("sips") {
            let (status, err) = try runProcess(sips, args: [
                "-z", "\(height)", "\(width)", rawURL.path, "--out", outURL.path
            ])
            if status == 0 { return }
            throw CompressorError.processFailed("Resize failed: \(err)")
        }
        throw CompressorError.processFailed("No image resize tool available.")
    }

    private func encodeJPEG(rawURL: URL, outURL: URL, quality: Int, sample: String, icc: URL?) throws -> Int64 {
        if let cjpeg = findTool("cjpeg") {
            var args = ["-quality", "\(quality)", "-optimize", "-progressive", "-sample", sample]
            if let icc = icc, FileManager.default.fileExists(atPath: icc.path) {
                args += ["-icc", icc.path]
            }
            args += ["-outfile", outURL.path, rawURL.path]
            let (status, err) = try runProcess(cjpeg, args: args)
            guard status == 0 else {
                throw CompressorError.processFailed("JPEG encoding failed: \(err)")
            }
            return fileSize(of: outURL)
        }
        guard let sips = findTool("sips") else {
            throw CompressorError.processFailed("JPEG encoder not found.")
        }
        let (status, err) = try runProcess(sips, args: [
            "-s", "format", "jpeg", "-s", "formatOptions", "\(quality)",
            rawURL.path, "--out", outURL.path
        ])
        guard status == 0 else {
            throw CompressorError.processFailed("JPEG encoding failed: \(err)")
        }
        return fileSize(of: outURL)
    }

    private func binarySearchQuality(
        rawURL: URL,
        tmpJPG: URL,
        targetBytes: Int64,
        sample: String,
        icc: URL?,
        minQ: Int = 1,
        maxQ: Int = 100
    ) throws -> (Int, Int64)? {
        // Quick check: if minQ already exceeds target, bail in 1 call instead of 7
        let minSize = try encodeJPEG(rawURL: rawURL, outURL: tmpJPG, quality: minQ, sample: sample, icc: icc)
        if minSize > targetBytes {
            return nil
        }

        var lo = minQ + 1
        var hi = maxQ
        var best: (Int, Int64) = (minQ, minSize)

        while lo <= hi {
            let mid = (lo + hi) / 2
            let sz = try encodeJPEG(rawURL: rawURL, outURL: tmpJPG, quality: mid, sample: sample, icc: icc)
            if sz <= targetBytes {
                best = (mid, sz)
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return best
    }

    private func minDimensions(width: Int, height: Int) -> (Int, Int) {
        let maxSide = max(width, height)
        if maxSide <= minMaxSide { return (width, height) }
        let scale = Double(minMaxSide) / Double(maxSide)
        return (max(1, Int((Double(width) * scale).rounded())), max(1, Int((Double(height) * scale).rounded())))
    }

    private func uniqueOutputURL(for sourceURL: URL, in outputDirectory: URL? = nil) -> URL {
        let dir = outputDirectory ?? sourceURL.deletingLastPathComponent()
        let stem = sourceURL.deletingPathExtension().lastPathComponent
        let base = dir.appendingPathComponent("\(stem)_compressed.jpg")
        if !FileManager.default.fileExists(atPath: base.path) {
            return base
        }
        var idx = 2
        while true {
            let candidate = dir.appendingPathComponent("\(stem)_compressed_\(idx).jpg")
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            idx += 1
        }
    }

    func analyze(url: URL) throws -> ImageAnalysis {
        guard let dims = imageDimensions(of: url) else {
            throw CompressorError.unreadableImage
        }
        let origSize = fileSize(of: url)
        let workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Squeeze-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)

        do {
            let (rawURL, iccURL) = try decodeToRaw(src: url, workDir: workDir)
            let probeJPG = workDir.appendingPathComponent("probe.jpg")

            let minNoResize = try encodeJPEG(
                rawURL: rawURL,
                outURL: probeJPG,
                quality: minQualityNoResize,
                sample: "2x2",
                icc: iccURL
            )

            let minDims = minDimensions(width: dims.0, height: dims.1)
            var minRawURL = rawURL
            if minDims.0 != dims.0 || minDims.1 != dims.1 {
                let candidate = workDir.appendingPathComponent("min_\(minDims.0)x\(minDims.1).\(rawURL.pathExtension)")
                try resizeRaw(rawURL: rawURL, outURL: candidate, width: minDims.0, height: minDims.1)
                minRawURL = candidate
            }

            let minAbs = try encodeJPEG(
                rawURL: minRawURL,
                outURL: probeJPG,
                quality: minQualityExtreme,
                sample: "2x2",
                icc: iccURL
            )

            return ImageAnalysis(
                sourceURL: url,
                originalSize: origSize,
                width: dims.0,
                height: dims.1,
                minNoResizeBytes: minNoResize,
                minAbsoluteBytes: minAbs,
                minDimensions: minDims,
                workDir: workDir,
                rawImageURL: rawURL,
                iccProfileURL: iccURL,
                minRawImageURL: minRawURL
            )
        } catch {
            try? FileManager.default.removeItem(at: workDir)
            throw error
        }
    }

    func compress(analysis: ImageAnalysis, targetBytes: Int64, outputDirectory: URL? = nil) throws -> CompressionResult {
        if targetBytes < analysis.minAbsoluteBytes {
            throw CompressorError.targetTooSmall(minBytes: analysis.minAbsoluteBytes)
        }

        let outURL = uniqueOutputURL(for: analysis.sourceURL, in: outputDirectory)
        let testJPG = analysis.workDir.appendingPathComponent("test.jpg")
        let labels = ["1x1": "4:4:4", "2x1": "4:2:2", "2x2": "4:2:0"]

        var chosenRaw = analysis.rawImageURL
        var chosenQ = 0
        var chosenSample = "2x2"
        var chosenDims = (analysis.width, analysis.height)
        var found = false

        // Percorso veloce: se target >= minNoResize, non serve ridimensionare
        if targetBytes >= analysis.minNoResizeBytes {
            // 1. Prova 4:4:4 (qualità >= 85) — esce subito in 1 chiamata se Q85 non ci sta
            if let (q444, _) = try binarySearchQuality(
                rawURL: analysis.rawImageURL,
                tmpJPG: testJPG,
                targetBytes: targetBytes,
                sample: "1x1",
                icc: analysis.iccProfileURL,
                minQ: 85,
                maxQ: 100
            ) {
                chosenQ = q444
                chosenSample = "1x1"
                found = true
            } else if let (q422, _) = try binarySearchQuality(
                rawURL: analysis.rawImageURL,
                tmpJPG: testJPG,
                targetBytes: targetBytes,
                sample: "2x1",
                icc: analysis.iccProfileURL,
                minQ: 80,
                maxQ: 100
            ) {
                chosenQ = q422
                chosenSample = "2x1"
                found = true
            } else if let (q420, _) = try binarySearchQuality(
                rawURL: analysis.rawImageURL,
                tmpJPG: testJPG,
                targetBytes: targetBytes,
                sample: "2x2",
                icc: analysis.iccProfileURL,
                minQ: minQualityNoResize,
                maxQ: 100
            ) {
                chosenQ = q420
                chosenSample = "2x2"
                found = true
            }
        } else {
            // Percorso veloce con ridimensionamento: ricerca binaria sulla scala (3-4 passaggi invece di 15!)
            let minScale = Double(minMaxSide) / Double(max(analysis.width, analysis.height))
            var loScale = minScale
            var hiScale = 0.92

            // Prima verifica se a minScale con Q78 ci sta; altrimenti usa direttamente minRaw
            let minAtQ78 = try encodeJPEG(
                rawURL: analysis.minRawImageURL,
                outURL: testJPG,
                quality: 78,
                sample: "2x2",
                icc: analysis.iccProfileURL
            )

            if minAtQ78 <= targetBytes {
                var bestScale: Double = minScale
                var bestRaw: URL = analysis.minRawImageURL
                var bestDims = analysis.minDimensions

                // 4 iterazioni di ricerca binaria sulla scala -> precisione ~5% in pochissimo tempo
                for _ in 0..<4 {
                    let midScale = (loScale + hiScale) / 2.0
                    let nw = max(1, Int((Double(analysis.width) * midScale).rounded()))
                    let nh = max(1, Int((Double(analysis.height) * midScale).rounded()))
                    let scaledRaw = analysis.workDir.appendingPathComponent("scaled_\(nw)x\(nh).\(analysis.rawImageURL.pathExtension)")
                    if !FileManager.default.fileExists(atPath: scaledRaw.path) {
                        try resizeRaw(rawURL: analysis.rawImageURL, outURL: scaledRaw, width: nw, height: nh)
                    }
                    let szAt78 = try encodeJPEG(
                        rawURL: scaledRaw,
                        outURL: testJPG,
                        quality: 78,
                        sample: "2x2",
                        icc: analysis.iccProfileURL
                    )
                    if szAt78 <= targetBytes {
                        bestScale = midScale
                        bestRaw = scaledRaw
                        bestDims = (nw, nh)
                        loScale = midScale
                    } else {
                        hiScale = midScale
                    }
                }

                // Ora massimizza la qualità alla risoluzione migliore trovata
                _ = bestScale
                if let (qBest, _) = try binarySearchQuality(
                    rawURL: bestRaw,
                    tmpJPG: testJPG,
                    targetBytes: targetBytes,
                    sample: "2x2",
                    icc: analysis.iccProfileURL,
                    minQ: 78,
                    maxQ: 100
                ) {
                    chosenRaw = bestRaw
                    chosenQ = qBest
                    chosenSample = "2x2"
                    chosenDims = bestDims
                    found = true
                }
            }

            if !found, let (qMin, _) = try binarySearchQuality(
                rawURL: analysis.minRawImageURL,
                tmpJPG: testJPG,
                targetBytes: targetBytes,
                sample: "2x2",
                icc: analysis.iccProfileURL,
                minQ: minQualityExtreme,
                maxQ: 100
            ) {
                chosenRaw = analysis.minRawImageURL
                chosenQ = qMin
                chosenSample = "2x2"
                chosenDims = analysis.minDimensions
                found = true
            }
        }

        guard found else {
            throw CompressorError.targetTooSmall(minBytes: analysis.minAbsoluteBytes)
        }

        let finalSize = try encodeJPEG(
            rawURL: chosenRaw,
            outURL: outURL,
            quality: chosenQ,
            sample: chosenSample,
            icc: analysis.iccProfileURL
        )

        return CompressionResult(
            outputURL: outURL,
            originalSize: analysis.originalSize,
            compressedSize: finalSize,
            originalWidth: analysis.width,
            originalHeight: analysis.height,
            finalWidth: chosenDims.0,
            finalHeight: chosenDims.1,
            quality: chosenQ,
            subsampling: labels[chosenSample] ?? "4:2:0"
        )
    }

    func cleanup(_ analysis: ImageAnalysis?) {
        guard let dir = analysis?.workDir else { return }
        try? FileManager.default.removeItem(at: dir)
    }
}
