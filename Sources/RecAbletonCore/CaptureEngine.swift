import Foundation
import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
@preconcurrency import ScreenCaptureKit

public enum CaptureError: LocalizedError {
    case permissionDenied
    case abletonNotRunning
    case abletonWindowNotFound
    case displayNotFound
    case invalidState(String)
    case recordingFailed(String)
    case teardownTimeout

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "falta permiso de 'Grabación de pantalla y audio del sistema'. actívalo en Configuración del Sistema → Privacidad y seguridad y vuelve a intentarlo."
        case .abletonNotRunning:
            return "no se detectó Ableton Live abierto (`com.ableton.live`). ábrelo o usa `--source pantalla`."
        case .abletonWindowNotFound:
            return "Ableton Live está abierto, pero no se encontró una ventana visible (puede estar minimizada). tráela al frente o usa `--source pantalla`."
        case .displayNotFound:
            return "no se encontró ninguna pantalla disponible para capturar."
        case .invalidState(let msg):
            return "estado inválido de captura: \(msg)"
        case .recordingFailed(let msg):
            return "error durante la grabación: \(msg)"
        case .teardownTimeout:
            return "tiempo agotado esperando el cierre del archivo temporal de video."
        }
    }
}

public struct CaptureGeometry: Equatable, Sendable {
    public let sourceRect: CGRect?
    public let width: Int
    public let height: Int

    public static func makeEven(_ value: CGFloat, minimum: Int = 2) -> Int {
        let clamped = max(minimum, Int(value.rounded()))
        return max(minimum, clamped & ~1)
    }

    public static func computeForWindow(
        windowFrame: CGRect,
        displayFrame: CGRect,
        scale: CGFloat,
        clampToH264Max: Bool
    ) -> CaptureGeometry {
        let localX = windowFrame.origin.x - displayFrame.origin.x
        let localY = windowFrame.origin.y - displayFrame.origin.y
        let displayBounds = CGRect(origin: .zero, size: displayFrame.size)
        let rawLocal = CGRect(x: localX, y: localY, width: windowFrame.width, height: windowFrame.height)
        let intersected = rawLocal.intersection(displayBounds)
        let effectiveRect = intersected.isNull || intersected.width < 100 || intersected.height < 100
            ? displayBounds
            : intersected

        var pxW = effectiveRect.width * scale
        var pxH = effectiveRect.height * scale
        if clampToH264Max {
            (pxW, pxH) = clampDimensions(width: pxW, height: pxH, maxWidth: 3840, maxHeight: 2160)
        }
        return CaptureGeometry(
            sourceRect: effectiveRect,
            width: makeEven(pxW),
            height: makeEven(pxH)
        )
    }

    public static func computeForDisplay(
        contentRect: CGRect,
        scale: CGFloat,
        clampToH264Max: Bool
    ) -> CaptureGeometry {
        var pxW = contentRect.width * scale
        var pxH = contentRect.height * scale
        if clampToH264Max {
            (pxW, pxH) = clampDimensions(width: pxW, height: pxH, maxWidth: 3840, maxHeight: 2160)
        }
        return CaptureGeometry(
            sourceRect: nil,
            width: makeEven(pxW),
            height: makeEven(pxH)
        )
    }

    public static func clampDimensions(
        width: CGFloat,
        height: CGFloat,
        maxWidth: CGFloat,
        maxHeight: CGFloat
    ) -> (CGFloat, CGFloat) {
        guard width > 0, height > 0 else { return (maxWidth, maxHeight) }
        let ratio = min(1.0, min(maxWidth / width, maxHeight / height))
        return (width * ratio, height * ratio)
    }
}

public final class CaptureEngine: NSObject, @unchecked Sendable {
    private static let obsidianBackgroundColor = CGColor(
        srgbRed: 13.0 / 255.0,
        green: 13.0 / 255.0,
        blue: 18.0 / 255.0,
        alpha: 1.0
    )

    private enum LifecycleState {
        case idle
        case starting
        case recording
        case stopping
        case stopped
    }

    private let stateLock = NSLock()
    private var lifecycle: LifecycleState = .idle
    private var stream: SCStream?
    private var recordingOutput: SCRecordingOutput?
    private var tempOutputURL: URL?

    private var didStartRecording = false
    private var recordingStartUptime: Double?
    private var startContinuation: CheckedContinuation<Double, Error>?
    private var didResumeStart = false
    private var terminalError: Error?
    private var finishContinuation: CheckedContinuation<Void, Error>?
    private var didResumeFinish = false

    public override init() {
        super.init()
    }

    public static func preflightPermission() -> Bool {
        CGPreflightScreenCaptureAccess()
    }

    public static func requestPermissionIfNeeded() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            return true
        }
        return CGRequestScreenCaptureAccess()
    }

    public func start(source: CaptureSource, tempURL: URL) async throws {
        try withLock {
            guard lifecycle == .idle || lifecycle == .stopped else {
                throw CaptureError.invalidState("ya hay una captura en curso")
            }
            lifecycle = .starting
            didStartRecording = false
            recordingStartUptime = nil
            startContinuation = nil
            didResumeStart = false
            terminalError = nil
            finishContinuation = nil
            didResumeFinish = false
            tempOutputURL = tempURL
        }

        do {
            if source == .ableton {
                let activated = await MainActor.run { () -> Bool in
                    guard let liveApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.ableton.live").first else {
                        return false
                    }
                    liveApp.unhide()
                    return liveApp.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
                }
                if activated {
                    try? await Task.sleep(nanoseconds: 350_000_000)
                }
            }

            let content: SCShareableContent
            do {
                content = try await SCShareableContent.excludingDesktopWindows(
                    false,
                    onScreenWindowsOnly: false
                )
            } catch {
                resetToIdle()
                throw mapScreenCaptureError(error)
            }

            let (filter, geometry) = try buildFilterAndGeometry(from: content, source: source)

            let recConfig = SCRecordingOutputConfiguration()
            recConfig.outputURL = tempURL
            recConfig.outputFileType = .mov
            let useHEVC = recConfig.availableVideoCodecTypes.contains(.hevc)
            recConfig.videoCodecType = useHEVC ? .hevc : .h264

            let finalGeometry: CaptureGeometry
            if !useHEVC {
                if let srcRect = geometry.sourceRect {
                    let scale = CGFloat(filter.pointPixelScale)
                    let (w, h) = CaptureGeometry.clampDimensions(
                        width: srcRect.width * scale,
                        height: srcRect.height * scale,
                        maxWidth: 3840,
                        maxHeight: 2160
                    )
                    finalGeometry = CaptureGeometry(
                        sourceRect: srcRect,
                        width: CaptureGeometry.makeEven(w),
                        height: CaptureGeometry.makeEven(h)
                    )
                } else {
                    finalGeometry = CaptureGeometry.computeForDisplay(
                        contentRect: filter.contentRect,
                        scale: CGFloat(filter.pointPixelScale),
                        clampToH264Max: true
                    )
                }
            } else {
                finalGeometry = geometry
            }

            let streamConfig = SCStreamConfiguration()
            streamConfig.width = finalGeometry.width
            streamConfig.height = finalGeometry.height
            if let sourceRect = finalGeometry.sourceRect {
                streamConfig.sourceRect = sourceRect
            }
            streamConfig.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            streamConfig.scalesToFit = true
            streamConfig.preservesAspectRatio = true
            streamConfig.showsCursor = true
            streamConfig.capturesAudio = true
            streamConfig.excludesCurrentProcessAudio = true
            streamConfig.sampleRate = 48000
            streamConfig.channelCount = 2
            streamConfig.captureDynamicRange = .SDR
            streamConfig.backgroundColor = Self.obsidianBackgroundColor

            let stream = SCStream(filter: filter, configuration: streamConfig, delegate: self)
            let recordingOutput = SCRecordingOutput(configuration: recConfig, delegate: self)
            try stream.addRecordingOutput(recordingOutput)

            withLock {
                self.stream = stream
                self.recordingOutput = recordingOutput
            }

            try await stream.startCapture()

            withLock {
                if lifecycle == .starting {
                    lifecycle = .recording
                }
            }
        } catch {
            resetToIdle()
            throw mapScreenCaptureError(error)
        }
    }

    public func waitUntilRecordingStarted(timeoutSeconds: Double = 5.0) async throws -> Double {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Double, Error>) in
            let immediate: Result<Double, Error>? = withLock {
                if let startedAt = recordingStartUptime {
                    didResumeStart = true
                    return .success(startedAt)
                }
                if let err = terminalError {
                    didResumeStart = true
                    return .failure(err)
                }
                startContinuation = continuation
                didResumeStart = false
                return nil
            }
            if let immediate = immediate {
                continuation.resume(with: immediate)
                return
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) { [weak self] in
                self?.resumeStartIfNeeded(with: .failure(CaptureError.recordingFailed("timeout waiting for capture start")))
            }
        }
    }

    private func resumeStartIfNeeded(with result: Result<Double, Error>) {
        let cont: CheckedContinuation<Double, Error>? = withLock {
            guard !didResumeStart else { return nil }
            didResumeStart = true
            let c = startContinuation
            startContinuation = nil
            return c
        }
        cont?.resume(with: result)
    }

    public func stop() async throws -> URL {
        let snapshot: (
            state: LifecycleState,
            stream: SCStream?,
            output: SCRecordingOutput?,
            started: Bool,
            url: URL?,
            priorError: Error?
        ) = withLock {
            let current = (lifecycle, stream, recordingOutput, didStartRecording, tempOutputURL, terminalError)
            if lifecycle == .recording || lifecycle == .starting {
                lifecycle = .stopping
            }
            return current
        }

        guard let outputURL = snapshot.url else {
            throw CaptureError.invalidState("no hay archivo temporal activo")
        }
        guard snapshot.state == .recording || snapshot.state == .starting else {
            return outputURL
        }

        defer {
            withLock {
                self.stream = nil
                self.recordingOutput = nil
                self.lifecycle = .stopped
            }
        }

        if let stream = snapshot.stream, let output = snapshot.output {
            if snapshot.started && snapshot.priorError == nil {
                try await waitForRecordingFinalization(stream: stream, output: output)
            } else {
                try? stream.removeRecordingOutput(output)
            }
            try? await stream.stopCapture()
        }

        if let err = withLock({ terminalError }) {
            throw err
        }

        return outputURL
    }

    private func waitForRecordingFinalization(
        stream: SCStream,
        output: SCRecordingOutput
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let shouldResumeImmediately: Error? = withLock {
                if let err = terminalError {
                    didResumeFinish = true
                    return err
                }
                finishContinuation = continuation
                didResumeFinish = false
                return nil
            }

            if let err = shouldResumeImmediately {
                continuation.resume(throwing: err)
                return
            }

            do {
                try stream.removeRecordingOutput(output)
            } catch {
                resumeFinishIfNeeded(with: .failure(error))
                return
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 10.0) { [weak self] in
                self?.resumeFinishIfNeeded(with: .failure(CaptureError.teardownTimeout))
            }
        }
    }

    private func resumeFinishIfNeeded(with result: Result<Void, Error>) {
        let cont: CheckedContinuation<Void, Error>? = withLock {
            guard !didResumeFinish else { return nil }
            didResumeFinish = true
            let c = finishContinuation
            finishContinuation = nil
            return c
        }
        switch result {
        case .success:
            cont?.resume(returning: ())
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }

    private func buildFilterAndGeometry(
        from content: SCShareableContent,
        source: CaptureSource
    ) throws -> (SCContentFilter, CaptureGeometry) {
        switch source {
        case .ableton:
            let abletonApps = content.applications.filter { app in
                let bid = app.bundleIdentifier.lowercased()
                return bid == "com.ableton.live" || bid.contains("com.ableton.live")
            }
            guard let abletonApp = abletonApps.first else {
                throw CaptureError.abletonNotRunning
            }

            let candidates = content.windows.filter { win in
                guard let owner = win.owningApplication else { return false }
                let matchesApp = owner.processID == abletonApp.processID
                    || owner.bundleIdentifier.lowercased().contains("com.ableton.live")
                return matchesApp
                    && win.windowLayer == 0
                    && win.frame.width > 100
                    && win.frame.height > 100
            }

            let sorted = candidates.sorted { lhs, rhs in
                if lhs.isOnScreen != rhs.isOnScreen {
                    return lhs.isOnScreen && !rhs.isOnScreen
                }
                return (lhs.frame.width * lhs.frame.height) > (rhs.frame.width * rhs.frame.height)
            }

            guard let mainWindow = sorted.first else {
                throw CaptureError.abletonWindowNotFound
            }

            let targetDisplay = bestDisplay(for: mainWindow.frame, in: content.displays)
            guard let display = targetDisplay else {
                throw CaptureError.displayNotFound
            }

            // Isolates Ableton video (including floating plugin windows) AND Ableton-only audio.
            let filter = SCContentFilter(
                display: display,
                including: [abletonApp],
                exceptingWindows: []
            )
            filter.includeMenuBar = false

            let scale = max(1.0, CGFloat(filter.pointPixelScale))
            let geometry = CaptureGeometry.computeForWindow(
                windowFrame: mainWindow.frame,
                displayFrame: display.frame,
                scale: scale,
                clampToH264Max: false
            )
            return (filter, geometry)

        case .screen:
            let abletonWindow = content.windows.first { win in
                (win.owningApplication?.bundleIdentifier.lowercased().contains("com.ableton.live") ?? false)
                    && win.windowLayer == 0
                    && win.isOnScreen
                    && win.frame.width > 100
            }
            let targetDisplay: SCDisplay?
            if let win = abletonWindow {
                targetDisplay = bestDisplay(for: win.frame, in: content.displays)
            } else {
                targetDisplay = content.displays.first { $0.displayID == CGMainDisplayID() }
                    ?? content.displays.first
            }

            guard let display = targetDisplay else {
                throw CaptureError.displayNotFound
            }

            let filter = SCContentFilter(display: display, excludingWindows: [])
            let scale = max(1.0, CGFloat(filter.pointPixelScale))
            let geometry = CaptureGeometry.computeForDisplay(
                contentRect: filter.contentRect,
                scale: scale,
                clampToH264Max: false
            )
            return (filter, geometry)
        }
    }

    private func bestDisplay(for frame: CGRect, in displays: [SCDisplay]) -> SCDisplay? {
        guard !displays.isEmpty else { return nil }
        return displays.max { a, b in
            let ia = a.frame.intersection(frame)
            let ib = b.frame.intersection(frame)
            let areaA = ia.isNull ? 0 : ia.width * ia.height
            let areaB = ib.isNull ? 0 : ib.width * ib.height
            return areaA < areaB
        } ?? displays.first
    }

    private func mapScreenCaptureError(_ error: Error) -> Error {
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain && nsError.code == SCStreamError.userDeclined.rawValue {
            return CaptureError.permissionDenied
        }
        return error
    }

    private func resetToIdle() {
        withLock {
            stream = nil
            recordingOutput = nil
            lifecycle = .idle
            didStartRecording = false
            recordingStartUptime = nil
            startContinuation = nil
            didResumeStart = false
            finishContinuation = nil
            didResumeFinish = false
        }
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return try body()
    }
}

extension CaptureEngine: SCRecordingOutputDelegate {
    public func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        let now = ProcessInfo.processInfo.systemUptime
        withLock {
            didStartRecording = true
            recordingStartUptime = now
        }
        resumeStartIfNeeded(with: .success(now))
    }

    public func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        let wrapped = CaptureError.recordingFailed(error.localizedDescription)
        withLock {
            terminalError = wrapped
        }
        resumeStartIfNeeded(with: .failure(wrapped))
        resumeFinishIfNeeded(with: .failure(wrapped))
    }

    public func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        resumeFinishIfNeeded(with: .success(()))
    }
}

extension CaptureEngine: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let wrapped = CaptureError.recordingFailed(error.localizedDescription)
        withLock {
            if lifecycle != .stopping && lifecycle != .stopped {
                terminalError = wrapped
            }
        }
        resumeFinishIfNeeded(with: .failure(wrapped))
    }
}
