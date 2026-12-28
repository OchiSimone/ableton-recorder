import Foundation

public struct RecordingResult: Sendable {
    public let outputURL: URL
    public let inspection: MediaInspection?
    public let warning: String?
}

public final class RecordingSessionManager: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: CaptureEngine?
    private var processLock: ProcessLock?
    private var activeOptions: RecordingOptions?
    private var activeTrimStartSeconds: Double?
    private var activeTrimDurationSeconds: Double?
    private var activeLinkForStop: AbletonLinkBridge?
    private var currentState: RecorderState
    private var pendingStopTask: Task<RecordingResult, Error>?

    public var onStateChange: ((RecorderState) -> Void)?

    public init() {
        self.currentState = RecorderState(
            pid: getpid(),
            phase: .idle,
            source: .ableton,
            frame: .fit
        )
    }

    public var state: RecorderState {
        lock.withLock { currentState }
    }

    public func start(options: RecordingOptions) async throws {
        let outDir = URL(fileURLWithPath: options.outputDirectory, isDirectory: true)
        try RuntimePaths.ensureDirectories(outputDirectory: outDir)

        let pLock = ProcessLock()
        try pLock.acquire()

        let startingState = RecorderState(
            pid: getpid(),
            phase: .starting,
            source: options.source,
            frame: options.frame,
            startedAt: Date()
        )
        updateState(startingState)

        let tempURL = RuntimePaths.makeTempRecordingURL()
        let engine = CaptureEngine()

        do {
            try await engine.start(source: options.source, tempURL: tempURL)
            lock.withLock {
                self.engine = engine
                self.processLock = pLock
                self.activeOptions = options
                self.activeTrimStartSeconds = nil
                self.activeTrimDurationSeconds = nil
                self.activeLinkForStop = nil
            }

            let recState = RecorderState(
                pid: getpid(),
                phase: .recording,
                source: options.source,
                frame: options.frame,
                startedAt: startingState.startedAt
            )
            updateState(recState)
        } catch {
            pLock.release()
            StateStore.clear()
            updateState(
                RecorderState(
                    pid: getpid(),
                    phase: .failed,
                    source: options.source,
                    frame: options.frame,
                    lastError: error.localizedDescription
                )
            )
            throw error
        }
    }

    /// Starts capture, waits for recordingOutputDidStartRecording, schedules Ableton Link play at the next downbeat,
    /// waits until that downbeat, and stores exact trim offsets so stopAndExport() produces a beat-accurate clip.
    /// Returns the exact Link `endBeat` so the caller can schedule Link stop right before the next loop repetition.
    @discardableResult
    public func startLinkSynced(
        options: RecordingOptions,
        link: AbletonLinkBridge,
        exactDurationSeconds: Double,
        quantum: Double = 4.0,
        totalBeats: Double? = nil
    ) async throws -> Double {
        let snap = link.snapshot()
        guard snap.isConnected else {
            throw CaptureError.invalidState("turn on link in ableton (open setup guide)")
        }
        guard !snap.isPlaying else {
            throw CaptureError.invalidState("pause ableton first")
        }

        let outDir = URL(fileURLWithPath: options.outputDirectory, isDirectory: true)
        try RuntimePaths.ensureDirectories(outputDirectory: outDir)

        let pLock = ProcessLock()
        try pLock.acquire()

        let startingState = RecorderState(
            pid: getpid(),
            phase: .starting,
            source: options.source,
            frame: options.frame,
            startedAt: Date()
        )
        updateState(startingState)

        let tempURL = RuntimePaths.makeTempRecordingURL()
        let engine = CaptureEngine()

        do {
            try await engine.start(source: options.source, tempURL: tempURL)
            let captureStartedUptime = try await engine.waitUntilRecordingStarted(timeoutSeconds: 5.0)
            // Brief settle so the first video+audio frames are actively flowing before triggering play.
            try await Task.sleep(nanoseconds: 120_000_000)

            let scheduled = link.schedulePlayAtNextDownbeat(quantum: quantum)
            let trimStart = max(0.0, scheduled.triggerUptime - captureStartedUptime)
            if scheduled.waitSeconds > 0.005 {
                try await Task.sleep(nanoseconds: UInt64(scheduled.waitSeconds * 1_000_000_000))
            }
            let playDate = Date()
            let beatsSpan = totalBeats ?? (exactDurationSeconds * (snap.tempo / 60.0))
            let endBeat = scheduled.startBeat + beatsSpan

            lock.withLock {
                self.engine = engine
                self.processLock = pLock
                self.activeOptions = options
                self.activeTrimStartSeconds = trimStart
                self.activeTrimDurationSeconds = exactDurationSeconds
                self.activeLinkForStop = link
            }

            let recState = RecorderState(
                pid: getpid(),
                phase: .recording,
                source: options.source,
                frame: options.frame,
                startedAt: playDate
            )
            updateState(recState)
            return endBeat
        } catch {
            _ = try? await engine.stop()
            pLock.release()
            StateStore.clear()
            updateState(
                RecorderState(
                    pid: getpid(),
                    phase: .failed,
                    source: options.source,
                    frame: options.frame,
                    lastError: error.localizedDescription
                )
            )
            throw error
        }
    }

    public func stopAndExport(applyExactTrim: Bool = true) async throws -> RecordingResult {
        enum StopDecision {
            case existing(Task<RecordingResult, Error>)
            case startNew(CaptureEngine, RecordingOptions, Double?, Double?, AbletonLinkBridge?)
            case notActive
        }

        let decision: StopDecision = lock.withLock {
            if let existing = pendingStopTask {
                return .existing(existing)
            }
            guard let engine = self.engine, let options = self.activeOptions else {
                return .notActive
            }
            return .startNew(
                engine,
                options,
                applyExactTrim ? self.activeTrimStartSeconds : self.activeTrimStartSeconds,
                applyExactTrim ? self.activeTrimDurationSeconds : nil,
                self.activeLinkForStop
            )
        }

        switch decision {
        case .existing(let task):
            return try await task.value
        case .notActive:
            throw CaptureError.invalidState("no hay grabación activa")
        case .startNew(let engine, let options, let trimStart, let trimDuration, let linkToStop):
            let task = Task<RecordingResult, Error> { [weak self] in
                guard let self = self else {
                    throw CaptureError.invalidState("sesión liberada")
                }
                defer {
                    self.lock.withLock {
                        self.engine = nil
                        self.activeOptions = nil
                        self.activeTrimStartSeconds = nil
                        self.activeTrimDurationSeconds = nil
                        self.activeLinkForStop = nil
                        self.pendingStopTask = nil
                        self.processLock?.release()
                        self.processLock = nil
                    }
                    StateStore.clear()
                }

                if let link = linkToStop, link.snapshot().isPlaying {
                    link.setPlaying(false)
                }

                let tempURL = try await engine.stop()
                let outDir = URL(fileURLWithPath: options.outputDirectory, isDirectory: true)
                let finalURL = RuntimePaths.makeOutputURL(in: outDir, source: options.source)

                let exportingState = RecorderState(
                    pid: getpid(),
                    phase: .exporting,
                    source: options.source,
                    frame: options.frame,
                    startedAt: self.state.startedAt,
                    outputPath: finalURL.path
                )
                self.updateState(exportingState)

                let exporter = InstagramExporter()
                let savedURL = try exporter.export(
                    inputURL: tempURL,
                    outputURL: finalURL,
                    frame: options.frame,
                    backgroundImagePath: options.backgroundImagePath,
                    trimStartSeconds: trimStart,
                    trimDurationSeconds: trimDuration,
                    deleteInputOnSuccess: true
                )

                let inspection = try? InstagramExporter.inspect(url: savedURL)
                var warning: String? = nil
                if let info = inspection {
                    if !info.hasAudio {
                        warning = "aviso: el video se guardó sin pista de audio. revisa el dispositivo de salida de Ableton."
                    } else if info.isAudioLikelySilent {
                        warning = "aviso: la pista de audio quedó casi en silencio (\(String(format: "%.1f", info.meanVolumeDB ?? -91.0)) dB). revisa si Ableton estaba sonando por la salida del sistema."
                    }
                }

                self.updateState(
                    RecorderState(
                        pid: getpid(),
                        phase: .idle,
                        source: options.source,
                        frame: options.frame,
                        outputPath: savedURL.path
                    )
                )

                return RecordingResult(
                    outputURL: savedURL,
                    inspection: inspection,
                    warning: warning
                )
            }

            lock.withLock {
                self.pendingStopTask = task
            }

            do {
                return try await task.value
            } catch {
                updateState(
                    RecorderState(
                        pid: getpid(),
                        phase: .failed,
                        source: options.source,
                        frame: options.frame,
                        lastError: error.localizedDescription
                    )
                )
                throw error
            }
        }
    }

    private func updateState(_ newState: RecorderState) {
        let callback: ((RecorderState) -> Void)? = lock.withLock {
            currentState = newState
            return onStateChange
        }

        if newState.phase == .idle || newState.phase == .failed {
            StateStore.clear()
        } else {
            try? StateStore.write(newState)
        }
        callback?(newState)
    }
}
