import Foundation
import Darwin

public enum CaptureSource: String, Codable, CaseIterable, Sendable {
    case ableton = "ableton"
    case screen = "pantalla"

    public var displayName: String {
        switch self {
        case .ableton: return "solo ableton"
        case .screen: return "pantalla completa"
        }
    }

    public init?(cliValue: String) {
        switch cliValue.lowercased() {
        case "ableton", "live":
            self = .ableton
        case "pantalla", "screen", "display", "desktop":
            self = .screen
        default:
            return nil
        }
    }
}

public enum FrameMode: String, Codable, CaseIterable, Sendable {
    case fit = "encuadrar"
    case crop = "recortar"

    public var displayName: String {
        switch self {
        case .fit: return "encuadrar 9:16"
        case .crop: return "recortar 9:16"
        }
    }

    public init?(cliValue: String) {
        switch cliValue.lowercased() {
        case "encuadrar", "fit", "pad":
            self = .fit
        case "recortar", "crop", "fill":
            self = .crop
        default:
            return nil
        }
    }
}

public enum RecorderPhase: String, Codable, Sendable {
    case idle
    case starting
    case recording
    case exporting
    case failed
}

public struct RecordingOptions: Codable, Equatable, Sendable {
    public var source: CaptureSource
    public var frame: FrameMode
    public var durationSeconds: Double?
    public var outputDirectory: String
    public var backgroundImagePath: String?

    public init(
        source: CaptureSource = .ableton,
        frame: FrameMode = .fit,
        durationSeconds: Double? = nil,
        outputDirectory: String = RuntimePaths.defaultOutputDirectory.path,
        backgroundImagePath: String? = RuntimePaths.defaultBackgroundImagePath
    ) {
        self.source = source
        self.frame = frame
        self.durationSeconds = durationSeconds
        self.outputDirectory = outputDirectory
        self.backgroundImagePath = backgroundImagePath
    }
}

public struct RecorderState: Codable, Equatable, Sendable {
    public var pid: Int32
    public var phase: RecorderPhase
    public var source: CaptureSource
    public var frame: FrameMode
    public var startedAt: Date
    public var outputPath: String?
    public var lastError: String?

    public init(
        pid: Int32,
        phase: RecorderPhase,
        source: CaptureSource,
        frame: FrameMode,
        startedAt: Date = Date(),
        outputPath: String? = nil,
        lastError: String? = nil
    ) {
        self.pid = pid
        self.phase = phase
        self.source = source
        self.frame = frame
        self.startedAt = startedAt
        self.outputPath = outputPath
        self.lastError = lastError
    }
}

public enum RuntimePaths {
    public static var homeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    public static var appSupportDirectory: URL {
        homeDirectory
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("rec-ableton", isDirectory: true)
    }

    public static var defaultOutputDirectory: URL {
        homeDirectory
            .appendingPathComponent("Movies", isDirectory: true)
            .appendingPathComponent("rec-ableton", isDirectory: true)
    }

    public static var controlSocketPath: String {
        appSupportDirectory.appendingPathComponent("control.sock").path
    }

    public static var stateFileURL: URL {
        appSupportDirectory.appendingPathComponent("state.json")
    }

    public static var lockFileURL: URL {
        appSupportDirectory.appendingPathComponent("recorder.lock")
    }

    public static var tempDirectory: URL {
        appSupportDirectory.appendingPathComponent("tmp", isDirectory: true)
    }

    public static var backgroundsDirectory: URL {
        appSupportDirectory.appendingPathComponent("backgrounds", isDirectory: true)
    }

    public static var defaultBackgroundImageURL: URL {
        backgroundsDirectory.appendingPathComponent("la-chica-de-los-robots.jpeg")
    }

    public static var defaultBackgroundImagePath: String? {
        let path = defaultBackgroundImageURL.path
        return FileManager.default.fileExists(atPath: path) ? path : nil
    }

    public static func ensureDirectories(outputDirectory: URL? = nil) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: outputDirectory ?? defaultOutputDirectory, withIntermediateDirectories: true)
    }

    public static func makeOutputURL(
        in directory: URL,
        source: CaptureSource,
        date: Date = Date()
    ) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let stamp = formatter.string(from: date)
        let suffix = source == .ableton ? "ableton" : "pantalla"
        return directory.appendingPathComponent("\(stamp)_\(suffix).mp4")
    }

    public static func makeTempRecordingURL(date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone.current
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = formatter.string(from: date)
        let id = UUID().uuidString.prefix(8)
        return tempDirectory.appendingPathComponent("raw_\(stamp)_\(id).mov")
    }
}

public enum StateStoreError: LocalizedError {
    case alreadyRunning(pid: Int32)
    case lockFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning(let pid):
            return "ya hay una grabación activa (pid \(pid)). usa `rec-ableton stop` para detenerla."
        case .lockFailed(let code):
            return "no se pudo adquirir el lock de grabación (errno \(code))."
        }
    }
}

public final class ProcessLock {
    private var fd: Int32 = -1

    public init() {}

    public func acquire(at url: URL = RuntimePaths.lockFileURL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let descriptor = open(url.path, O_CREAT | O_RDWR, 0o600)
        if descriptor < 0 {
            throw StateStoreError.lockFailed(errno)
        }
        if flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let err = errno
            close(descriptor)
            if err == EWOULDBLOCK {
                let existingPid = StateStore.read()?.pid ?? 0
                throw StateStoreError.alreadyRunning(pid: existingPid)
            }
            throw StateStoreError.lockFailed(err)
        }
        self.fd = descriptor
    }

    public func release() {
        if fd >= 0 {
            flock(fd, LOCK_UN)
            close(fd)
            fd = -1
        }
    }

    deinit {
        release()
    }
}

public enum StateStore {
    public static func write(_ state: RecorderState, to url: URL = RuntimePaths.stateFileURL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(state)
        let tmp = url.appendingPathExtension("tmp")
        try data.write(to: tmp, options: .atomic)
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    public static func read(from url: URL = RuntimePaths.stateFileURL) -> RecorderState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(RecorderState.self, from: data)
    }

    public static func clear(at url: URL = RuntimePaths.stateFileURL) {
        try? FileManager.default.removeItem(at: url)
    }

    public static func isProcessAliveAndMatchesRecorder(pid: Int32) -> Bool {
        guard pid > 1 else { return false }
        if kill(pid, 0) != 0 && errno == ESRCH {
            return false
        }
        var buffer = [CChar](repeating: 0, count: 4096)
        let ret = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard ret > 0 else { return false }
        let path = String(cString: buffer)
        return path.contains("rec-ableton") || path.contains("RecAbletonBar")
    }
}
