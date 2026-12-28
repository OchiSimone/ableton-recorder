import Foundation

public enum ExportError: LocalizedError {
    case ffmpegNotFound
    case ffprobeNotFound
    case ffmpegFailed(code: Int32, stderr: String)
    case inputMissing(String)

    public var errorDescription: String? {
        switch self {
        case .ffmpegNotFound:
            return "no se encontró `ffmpeg` en /opt/homebrew/bin, /usr/local/bin ni en PATH."
        case .ffprobeNotFound:
            return "no se encontró `ffprobe` en /opt/homebrew/bin, /usr/local/bin ni en PATH."
        case .ffmpegFailed(let code, let stderr):
            let tail = stderr.split(separator: "\n").suffix(8).joined(separator: "\n")
            return "ffmpeg falló (código \(code)):\n\(tail)"
        case .inputMissing(let path):
            return "no existe el archivo temporal de captura: \(path)"
        }
    }
}

public struct MediaInspection: Equatable, Sendable {
    public let width: Int
    public let height: Int
    public let videoCodec: String
    public let pixelFormat: String
    public let audioCodec: String?
    public let audioSampleRate: Int?
    public let durationSeconds: Double
    public let meanVolumeDB: Double?

    public var hasAudio: Bool {
        audioCodec != nil
    }

    public var isAudioLikelySilent: Bool {
        guard let mean = meanVolumeDB else { return !hasAudio }
        return mean <= -85.0
    }
}

public struct InstagramExporter {
    public static let backgroundHex = "#0D0D12"
    public static let targetWidth = 1080
    public static let targetHeight = 1920
    public static let targetFPS = 60

    public init() {}

    public static func resolveBinary(_ name: String) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("bin/\(name)").path)
        }
        candidates.append(contentsOf: [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            "/usr/bin/\(name)"
        ])
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/\(name)"
                if fm.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    public static func videoFilter(for frame: FrameMode) -> String {
        switch frame {
        case .fit:
            return "scale=\(targetWidth):\(targetHeight):force_original_aspect_ratio=decrease:force_divisible_by=2,pad=\(targetWidth):\(targetHeight):(ow-iw)/2:(oh-ih)/2:color=\(backgroundHex),setsar=1"
        case .crop:
            return "scale=\(targetWidth):\(targetHeight):force_original_aspect_ratio=increase,crop=\(targetWidth):\(targetHeight),setsar=1"
        }
    }

    public static func quantizedTrimDuration(_ seconds: Double, fps: Int = targetFPS) -> Double {
        let frames = max(1, Int(floor(seconds * Double(fps) + 1e-6)))
        // Subtract 1 ms so ffmpeg emits exactly `frames` (indices 0..<frames) without spilling an extra frame.
        return max(1.0 / Double(fps), (Double(frames) / Double(fps)) - 0.001)
    }

    public static func buildFFmpegArguments(
        inputURL: URL,
        tempOutputURL: URL,
        frame: FrameMode,
        backgroundImageURL: URL? = nil,
        trimStartSeconds: Double? = nil,
        trimDurationSeconds: Double? = nil
    ) -> [String] {
        var trimArgs: [String] = []
        if let start = trimStartSeconds, start > 0.001 {
            trimArgs.append(contentsOf: ["-ss", String(format: "%.3f", start)])
        }
        if let duration = trimDurationSeconds, duration > 0.05 {
            let exact = quantizedTrimDuration(duration, fps: targetFPS)
            trimArgs.append(contentsOf: ["-t", String(format: "%.6f", exact)])
        }

        if frame == .fit, let bgURL = backgroundImageURL {
            let filterComplex =
                "[1:v]scale=\(targetWidth):\(targetHeight):force_original_aspect_ratio=increase,crop=\(targetWidth):\(targetHeight),setsar=1[bg];" +
                "[0:v]scale=\(targetWidth):\(targetHeight):force_original_aspect_ratio=decrease:force_divisible_by=2,setsar=1[fg];" +
                "[bg][fg]overlay=(W-w)/2:(H-h)/2:eof_action=repeat:shortest=0[outv]"
            return [
                "-nostdin",
                "-y",
                "-i", inputURL.path,
                "-i", bgURL.path,
                "-filter_complex", filterComplex,
                "-map", "[outv]",
                "-map", "0:a?"
            ] + trimArgs + [
                "-fps_mode", "cfr",
                "-r", "\(targetFPS)",
                "-c:v", "libx264",
                "-preset", "fast",
                "-crf", "18",
                "-profile:v", "high",
                "-level:v", "4.2",
                "-pix_fmt", "yuv420p",
                "-colorspace", "bt709",
                "-color_primaries", "bt709",
                "-color_trc", "bt709",
                "-color_range", "tv",
                "-c:a", "aac",
                "-b:a", "320k",
                "-ar", "48000",
                "-ac", "2",
                "-movflags", "+faststart",
                tempOutputURL.path
            ]
        }

        return [
            "-nostdin",
            "-y",
            "-i", inputURL.path,
            "-vf", videoFilter(for: frame)
        ] + trimArgs + [
            "-fps_mode", "cfr",
            "-r", "\(targetFPS)",
            "-c:v", "libx264",
            "-preset", "fast",
            "-crf", "18",
            "-profile:v", "high",
            "-level:v", "4.2",
            "-pix_fmt", "yuv420p",
            "-colorspace", "bt709",
            "-color_primaries", "bt709",
            "-color_trc", "bt709",
            "-color_range", "tv",
            "-c:a", "aac",
            "-b:a", "320k",
            "-ar", "48000",
            "-ac", "2",
            "-movflags", "+faststart",
            tempOutputURL.path
        ]
    }

    public func export(
        inputURL: URL,
        outputURL: URL,
        frame: FrameMode,
        backgroundImagePath: String? = nil,
        trimStartSeconds: Double? = nil,
        trimDurationSeconds: Double? = nil,
        deleteInputOnSuccess: Bool = true
    ) throws -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: inputURL.path) else {
            throw ExportError.inputMissing(inputURL.path)
        }
        guard let ffmpegPath = Self.resolveBinary("ffmpeg") else {
            throw ExportError.ffmpegNotFound
        }

        try fm.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let tempOut = outputURL
            .deletingPathExtension()
            .appendingPathExtension("tmp.mp4")
        try? fm.removeItem(at: tempOut)

        let resolvedBG: URL?
        if let bgPath = backgroundImagePath, fm.fileExists(atPath: bgPath) {
            resolvedBG = URL(fileURLWithPath: bgPath)
        } else {
            resolvedBG = nil
        }

        let args = Self.buildFFmpegArguments(
            inputURL: inputURL,
            tempOutputURL: tempOut,
            frame: frame,
            backgroundImageURL: resolvedBG,
            trimStartSeconds: trimStartSeconds,
            trimDurationSeconds: trimDurationSeconds
        )

        let result = try Self.runProcess(executablePath: ffmpegPath, arguments: args)
        guard result.exitCode == 0 else {
            try? fm.removeItem(at: tempOut)
            throw ExportError.ffmpegFailed(code: result.exitCode, stderr: result.stderr)
        }

        if fm.fileExists(atPath: outputURL.path) {
            try fm.removeItem(at: outputURL)
        }
        try fm.moveItem(at: tempOut, to: outputURL)

        if deleteInputOnSuccess {
            try? fm.removeItem(at: inputURL)
        }

        return outputURL
    }

    public static func inspect(url: URL) throws -> MediaInspection {
        guard let ffprobePath = resolveBinary("ffprobe") else {
            throw ExportError.ffprobeNotFound
        }

        let probeResult = try runProcess(
            executablePath: ffprobePath,
            arguments: [
                "-v", "error",
                "-show_entries", "stream=codec_type,codec_name,width,height,pix_fmt,sample_rate:format=duration",
                "-of", "json",
                url.path
            ]
        )
        guard probeResult.exitCode == 0,
              let jsonData = probeResult.stdout.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            throw ExportError.ffmpegFailed(code: probeResult.exitCode, stderr: probeResult.stderr)
        }

        let streams = root["streams"] as? [[String: Any]] ?? []
        let video = streams.first { ($0["codec_type"] as? String) == "video" }
        let audio = streams.first { ($0["codec_type"] as? String) == "audio" }
        let format = root["format"] as? [String: Any]

        let width = video?["width"] as? Int ?? 0
        let height = video?["height"] as? Int ?? 0
        let vCodec = video?["codec_name"] as? String ?? "unknown"
        let pixFmt = video?["pix_fmt"] as? String ?? "unknown"
        let aCodec = audio?["codec_name"] as? String
        let aSampleRate = (audio?["sample_rate"] as? String).flatMap(Int.init)
        let duration = (format?["duration"] as? String).flatMap(Double.init) ?? 0

        var meanDB: Double? = nil
        if aCodec != nil, let ffmpegPath = resolveBinary("ffmpeg") {
            let vol = try runProcess(
                executablePath: ffmpegPath,
                arguments: [
                    "-nostdin",
                    "-i", url.path,
                    "-af", "volumedetect",
                    "-vn",
                    "-f", "null",
                    "-"
                ]
            )
            meanDB = parseMeanVolumeDB(from: vol.stderr)
        }

        return MediaInspection(
            width: width,
            height: height,
            videoCodec: vCodec,
            pixelFormat: pixFmt,
            audioCodec: aCodec,
            audioSampleRate: aSampleRate,
            durationSeconds: duration,
            meanVolumeDB: meanDB
        )
    }

    public static func parseMeanVolumeDB(from stderr: String) -> Double? {
        for line in stderr.split(separator: "\n") {
            if let range = line.range(of: "mean_volume:") {
                let remainder = line[range.upperBound...].trimmingCharacters(in: .whitespaces)
                if let token = remainder.split(separator: " ").first,
                   let value = Double(token) {
                    return value
                }
            }
        }
        return nil
    }

    struct ProcessResult {
        let exitCode: Int32
        let stdout: String
        let stderr: String
    }

    static func runProcess(executablePath: String, arguments: [String]) throws -> ProcessResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let lock = NSLock()
        var outData = Data()
        var errData = Data()

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                lock.lock()
                outData.append(chunk)
                lock.unlock()
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if !chunk.isEmpty {
                lock.lock()
                errData.append(chunk)
                lock.unlock()
            }
        }

        try process.run()
        process.waitUntilExit()

        outPipe.fileHandleForReading.readabilityHandler = nil
        errPipe.fileHandleForReading.readabilityHandler = nil

        let trailingOut = outPipe.fileHandleForReading.readDataToEndOfFile()
        let trailingErr = errPipe.fileHandleForReading.readDataToEndOfFile()
        lock.lock()
        outData.append(trailingOut)
        errData.append(trailingErr)
        lock.unlock()

        return ProcessResult(
            exitCode: process.terminationStatus,
            stdout: String(data: outData, encoding: .utf8) ?? "",
            stderr: String(data: errData, encoding: .utf8) ?? ""
        )
    }
}
