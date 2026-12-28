import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers
import RecAbletonCore

@MainActor
final class RecorderViewModel: ObservableObject {
    private enum DefaultsKey {
        static let bpm = "recAbleton.bpm"
        static let bars = "recAbleton.bars"
        static let sigNum = "recAbleton.sigNum"
        static let sigDen = "recAbleton.sigDen"
        static let autoStop = "recAbleton.autoStop"
        static let source = "recAbleton.source"
        static let frame = "recAbleton.frame"
        static let bgPath = "recAbleton.backgroundImagePath"
    }

    let sessionManager = RecordingSessionManager()
    let linkBridge = AbletonLinkBridge(initialBPM: 140.0)

    @Published var phase: RecorderPhase = .idle
    @Published var bpm: Double = 140.0 {
        didSet { UserDefaults.standard.set(bpm, forKey: DefaultsKey.bpm) }
    }
    @Published var bpmInput: String = "140"
    @Published var bars: Int = 8 {
        didSet { UserDefaults.standard.set(bars, forKey: DefaultsKey.bars) }
    }
    @Published var barsInput: String = "8"
    @Published var signature: TimeSignature = .fourFour {
        didSet {
            UserDefaults.standard.set(signature.numerator, forKey: DefaultsKey.sigNum)
            UserDefaults.standard.set(signature.denominator, forKey: DefaultsKey.sigDen)
        }
    }
    @Published var sigNumeratorInput: String = "4"
    @Published var sigDenominatorInput: String = "4"
    @Published var autoStopEnabled: Bool = true {
        didSet { UserDefaults.standard.set(autoStopEnabled, forKey: DefaultsKey.autoStop) }
    }
    @Published var selectedSource: CaptureSource = .ableton {
        didSet { UserDefaults.standard.set(selectedSource.rawValue, forKey: DefaultsKey.source) }
    }
    @Published var selectedFrame: FrameMode = .fit {
        didSet { UserDefaults.standard.set(selectedFrame.rawValue, forKey: DefaultsKey.frame) }
    }
    @Published var selectedBackgroundPath: String? {
        didSet {
            UserDefaults.standard.set(selectedBackgroundPath ?? "", forKey: DefaultsKey.bgPath)
        }
    }

    @Published var linkConnected: Bool = false
    @Published var linkIsPlaying: Bool = false
    @Published var linkPeers: Int = 0

    @Published var lastOutputURL: URL?
    @Published var statusMessage: String = "ready"
    @Published var elapsedSeconds: Double = 0
    @Published var activeTargetDuration: Double?

    var onStatusBarUpdate: ((RecorderPhase, Double, Double?) -> Void)?

    private var elapsedTimer: Timer?
    private var linkPollTimer: Timer?
    private var lastSyncedLinkTempo: Double?
    private var recordingStartedAt: Date?
    private var autoStopTask: Task<Void, Never>?
    private var linkStopTask: Task<Void, Never>?

    init() {
        loadPersistedSettings()
        sessionManager.onStateChange = { [weak self] newState in
            Task { @MainActor in
                self?.handleStateChange(newState)
            }
        }
        linkBridge.start()
        startLinkPolling()
    }

    var calculatedDuration: Double? {
        MusicalTiming.durationSeconds(bpm: bpm, bars: bars, signature: signature)
    }

    var isLockedForEditing: Bool {
        phase == .starting || phase == .recording || phase == .exporting
    }

    var isBusy: Bool {
        phase == .starting || phase == .exporting
    }

    var backgroundDisplayName: String {
        if let path = selectedBackgroundPath {
            return URL(fileURLWithPath: path).lastPathComponent.lowercased()
        }
        return "solid dark"
    }

    var formattedElapsed: String {
        formatClock(elapsedSeconds)
    }

    var formattedTarget: String? {
        activeTargetDuration.map(formatClock)
    }

    var progressFraction: Double {
        guard let target = activeTargetDuration, target > 0 else { return 0 }
        return min(1.0, max(0.0, elapsedSeconds / target))
    }

    func stepBPM(by delta: Double) {
        let next = min(MusicalTiming.maxBPM, max(MusicalTiming.minBPM, (bpm + delta).rounded()))
        bpm = next
        bpmInput = formatBPM(next)
    }

    func commitBPMInput() {
        let normalized = bpmInput.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)
        if let parsed = Double(normalized), parsed >= MusicalTiming.minBPM, parsed <= MusicalTiming.maxBPM {
            bpm = parsed
            bpmInput = formatBPM(parsed)
        } else {
            bpmInput = formatBPM(bpm)
        }
    }

    func selectBars(_ count: Int) {
        let clamped = min(MusicalTiming.maxBars, max(MusicalTiming.minBars, count))
        bars = clamped
        barsInput = "\(clamped)"
    }

    func commitBarsInput() {
        let trimmed = barsInput.trimmingCharacters(in: .whitespaces)
        if let parsed = Int(trimmed), parsed >= MusicalTiming.minBars, parsed <= MusicalTiming.maxBars {
            bars = parsed
            barsInput = "\(parsed)"
        } else {
            barsInput = "\(bars)"
        }
    }

    func commitSignatureInputs() {
        let numStr = sigNumeratorInput.trimmingCharacters(in: .whitespaces)
        let denStr = sigDenominatorInput.trimmingCharacters(in: .whitespaces)
        let nextNum = (Int(numStr).flatMap { ($0 >= 1 && $0 <= 64) ? $0 : nil }) ?? signature.numerator
        let nextDen = (Int(denStr).flatMap { ($0 >= 1 && $0 <= 64) ? $0 : nil }) ?? signature.denominator
        signature = TimeSignature(numerator: nextNum, denominator: nextDen)
        sigNumeratorInput = "\(nextNum)"
        sigDenominatorInput = "\(nextDen)"
    }

    func toggleRecording() {
        commitBPMInput()
        commitBarsInput()
        commitSignatureInputs()

        if phase == .recording {
            stopRecordingFromUI(manualStop: true)
        } else if phase == .idle || phase == .failed {
            startRecordingFromUI()
        }
    }

    func startRecordingFromUI() {
        if autoStopEnabled {
            let snap = linkBridge.snapshot()
            guard snap.isConnected else {
                statusMessage = "turn on link in ableton (open setup guide)"
                return
            }
            guard !snap.isPlaying else {
                statusMessage = "pause ableton first"
                return
            }
            // Refresh BPM from live Link right before calculating exact duration.
            if snap.tempo >= MusicalTiming.minBPM && snap.tempo <= MusicalTiming.maxBPM {
                bpm = snap.tempo
                bpmInput = formatBPM(snap.tempo)
            }
            guard let exactDuration = calculatedDuration else {
                statusMessage = "check bpm and bars"
                return
            }

            let options = RecordingOptions(
                source: selectedSource,
                frame: selectedFrame,
                durationSeconds: exactDuration,
                backgroundImagePath: selectedBackgroundPath
            )
            activeTargetDuration = exactDuration
            autoStopTask?.cancel()
            autoStopTask = nil
            linkStopTask?.cancel()
            linkStopTask = nil

            let manager = sessionManager
            let link = linkBridge
            let quantum = Double(signature.numerator)
            let totalBeats = Double(bars) * Double(signature.numerator) * (4.0 / Double(signature.denominator))
            Task { [weak self] in
                do {
                    let endBeat = try await Task.detached {
                        try await manager.startLinkSynced(
                            options: options,
                            link: link,
                            exactDurationSeconds: exactDuration,
                            quantum: quantum,
                            totalBeats: totalBeats
                        )
                    }.value
                    // Arm Link stop 15ms before endBeat once playback is underway so bar 1 never re-triggers.
                    self?.scheduleLinkStop(after: max(0.05, exactDuration - 0.5), endBeat: endBeat, quantum: quantum)
                    // Wait exactDuration + 220ms capture tail so final frames flush before exact ffmpeg trim.
                    self?.scheduleAutoStop(after: exactDuration + 0.22)
                } catch {
                    self?.activeTargetDuration = nil
                    self?.statusMessage = error.localizedDescription.lowercased()
                }
            }
            return
        }

        // Free mode (manual start/stop, Link not required)
        let options = RecordingOptions(
            source: selectedSource,
            frame: selectedFrame,
            durationSeconds: nil,
            backgroundImagePath: selectedBackgroundPath
        )

        activeTargetDuration = nil
        autoStopTask?.cancel()
        autoStopTask = nil

        let manager = sessionManager
        Task { [weak self] in
            do {
                try await Task.detached {
                    try await manager.start(options: options)
                }.value
            } catch {
                self?.activeTargetDuration = nil
                self?.statusMessage = error.localizedDescription.lowercased()
            }
        }
    }

    func stopRecordingFromUI(manualStop: Bool = false) {
        autoStopTask?.cancel()
        autoStopTask = nil
        linkStopTask?.cancel()
        linkStopTask = nil

        let manager = sessionManager
        let applyTrim = !manualStop
        Task { [weak self] in
            do {
                let result = try await Task.detached {
                    try await manager.stopAndExport(applyExactTrim: applyTrim)
                }.value
                self?.lastOutputURL = result.outputURL
                self?.statusMessage = (result.warning ?? "saved: \(result.outputURL.lastPathComponent)").lowercased()
                self?.activeTargetDuration = nil
            } catch {
                self?.statusMessage = error.localizedDescription.lowercased()
                self?.activeTargetDuration = nil
            }
        }
    }

    func openSetupGuide() {
        let candidates = [
            Bundle.main.url(forResource: "link-setup-guide", withExtension: "png"),
            URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
                .appendingPathComponent("Resources/link-setup-guide.png")
        ]
        for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
            return
        }
        statusMessage = "setup guide image not found"
    }

    func chooseBackgroundImage() {
        let panel = NSOpenPanel()
        panel.title = "choose 9:16 background image"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            selectedBackgroundPath = url.path
            selectedFrame = .fit
        }
    }

    func clearBackgroundImage() {
        selectedBackgroundPath = nil
    }

    func revealLastVideo() {
        guard let url = lastOutputURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openVideosFolder() {
        let dir = RuntimePaths.defaultOutputDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    func quitApp() {
        linkPollTimer?.invalidate()
        linkBridge.stop()
        NSApp.terminate(nil)
    }

    nonisolated func handleIPC(_ request: IPCRequest) async -> IPCResponse {
        switch request.action {
        case .status:
            let st = sessionManager.state
            let snap = linkBridge.snapshot()
            let lastPath = await MainActor.run { self.lastOutputURL?.path }
            let linkMsg = snap.isConnected
                ? "link: connected (\(String(format: "%.1f", snap.tempo)) bpm, playing: \(snap.isPlaying))"
                : "link: off"
            return IPCResponse(
                ok: true,
                message: "\(st.phase.rawValue) | \(linkMsg)",
                state: st,
                outputPath: st.outputPath ?? lastPath
            )

        case .start:
            let defaults = await MainActor.run {
                (self.selectedSource, self.selectedFrame, self.selectedBackgroundPath)
            }
            let opts = request.options ?? RecordingOptions(
                source: defaults.0,
                frame: defaults.1,
                backgroundImagePath: defaults.2
            )
            await MainActor.run {
                self.selectedSource = opts.source
                self.selectedFrame = opts.frame
                self.activeTargetDuration = opts.durationSeconds
                self.autoStopTask?.cancel()
                self.autoStopTask = nil
            }

            let snap = linkBridge.snapshot()
            do {
                if let exactDur = opts.durationSeconds, snap.isConnected {
                    try await sessionManager.startLinkSynced(
                        options: opts,
                        link: linkBridge,
                        exactDurationSeconds: exactDur
                    )
                } else {
                    try await sessionManager.start(options: opts)
                }
                return IPCResponse(
                    ok: true,
                    message: "recording",
                    state: sessionManager.state
                )
            } catch {
                await MainActor.run {
                    self.activeTargetDuration = nil
                    self.statusMessage = error.localizedDescription.lowercased()
                }
                return IPCResponse(
                    ok: false,
                    message: error.localizedDescription,
                    state: sessionManager.state
                )
            }

        case .stop:
            await MainActor.run {
                self.autoStopTask?.cancel()
                self.autoStopTask = nil
            }
            do {
                let result = try await sessionManager.stopAndExport(applyExactTrim: true)
                await MainActor.run {
                    self.lastOutputURL = result.outputURL
                    self.statusMessage = (result.warning ?? "saved: \(result.outputURL.lastPathComponent)").lowercased()
                    self.activeTargetDuration = nil
                }
                return IPCResponse(
                    ok: true,
                    message: "exported",
                    state: sessionManager.state,
                    outputPath: result.outputURL.path,
                    warning: result.warning
                )
            } catch {
                await MainActor.run {
                    self.statusMessage = error.localizedDescription.lowercased()
                    self.activeTargetDuration = nil
                }
                return IPCResponse(
                    ok: false,
                    message: error.localizedDescription,
                    state: sessionManager.state
                )
            }
        }
    }

    private func startLinkPolling() {
        linkPollTimer?.invalidate()
        linkPollTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshLinkSnapshot()
            }
        }
        refreshLinkSnapshot()
    }

    private func refreshLinkSnapshot() {
        let snap = linkBridge.snapshot()
        linkConnected = snap.isConnected
        linkIsPlaying = snap.isPlaying
        linkPeers = snap.numPeers

        if snap.isConnected && !isLockedForEditing {
            if snap.tempo >= MusicalTiming.minBPM && snap.tempo <= MusicalTiming.maxBPM {
                let changed = lastSyncedLinkTempo.map { abs($0 - snap.tempo) > 0.05 } ?? true
                if changed {
                    lastSyncedLinkTempo = snap.tempo
                    bpm = snap.tempo
                    bpmInput = formatBPM(snap.tempo)
                }
            }
        } else if !snap.isConnected {
            lastSyncedLinkTempo = nil
        }
    }

    private func scheduleLinkStop(after delaySeconds: Double, endBeat: Double, quantum: Double) {
        linkStopTask?.cancel()
        let nanos = UInt64(max(0.05, delaySeconds) * 1_000_000_000)
        let link = linkBridge
        linkStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self = self, self.phase == .recording else { return }
            link.scheduleStop(atBeat: endBeat, quantum: quantum, leadMicros: 15_000)
        }
    }

    private func scheduleAutoStop(after duration: Double) {
        autoStopTask?.cancel()
        let nanos = UInt64(max(0.1, duration) * 1_000_000_000)
        autoStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled, let self = self, self.phase == .recording else { return }
            self.stopRecordingFromUI(manualStop: false)
        }
    }

    private func handleStateChange(_ state: RecorderState) {
        phase = state.phase
        switch state.phase {
        case .idle:
            stopElapsedTimer()
            if let path = state.outputPath {
                lastOutputURL = URL(fileURLWithPath: path)
            }
        case .starting:
            statusMessage = "starting capture..."
        case .recording:
            recordingStartedAt = state.startedAt
            elapsedSeconds = 0
            statusMessage = state.source == .ableton ? "recording ableton..." : "recording screen..."
            startElapsedTimer()
        case .exporting:
            stopElapsedTimer()
            statusMessage = "exporting 9:16 mp4..."
        case .failed:
            stopElapsedTimer()
            activeTargetDuration = nil
            statusMessage = (state.lastError ?? "recording error").lowercased()
        }
        onStatusBarUpdate?(phase, elapsedSeconds, activeTargetDuration)
    }

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let started = self.recordingStartedAt else { return }
                self.elapsedSeconds = Date().timeIntervalSince(started)
                self.onStatusBarUpdate?(self.phase, self.elapsedSeconds, self.activeTargetDuration)
            }
        }
    }

    private func stopElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
        recordingStartedAt = nil
        elapsedSeconds = 0
    }

    private func loadPersistedSettings() {
        let d = UserDefaults.standard
        let savedBPM = d.double(forKey: DefaultsKey.bpm)
        if savedBPM >= MusicalTiming.minBPM && savedBPM <= MusicalTiming.maxBPM {
            bpm = savedBPM
        }
        bpmInput = formatBPM(bpm)

        let savedBars = d.integer(forKey: DefaultsKey.bars)
        if savedBars >= MusicalTiming.minBars && savedBars <= MusicalTiming.maxBars {
            bars = savedBars
        }
        barsInput = "\(bars)"

        let num = d.integer(forKey: DefaultsKey.sigNum)
        let den = d.integer(forKey: DefaultsKey.sigDen)
        if num >= 1 && num <= 64 && den >= 1 && den <= 64 {
            signature = TimeSignature(numerator: num, denominator: den)
        }
        sigNumeratorInput = "\(signature.numerator)"
        sigDenominatorInput = "\(signature.denominator)"

        if d.object(forKey: DefaultsKey.autoStop) != nil {
            autoStopEnabled = d.bool(forKey: DefaultsKey.autoStop)
        }

        if let rawSource = d.string(forKey: DefaultsKey.source),
           let src = CaptureSource(rawValue: rawSource) {
            selectedSource = src
        }

        if let rawFrame = d.string(forKey: DefaultsKey.frame),
           let frm = FrameMode(rawValue: rawFrame) {
            selectedFrame = frm
        }

        if d.object(forKey: DefaultsKey.bgPath) != nil {
            let savedBG = d.string(forKey: DefaultsKey.bgPath) ?? ""
            if !savedBG.isEmpty && FileManager.default.fileExists(atPath: savedBG) {
                selectedBackgroundPath = savedBG
            } else {
                selectedBackgroundPath = nil
            }
        } else {
            selectedBackgroundPath = RuntimePaths.defaultBackgroundImagePath
        }
    }

    private func formatBPM(_ val: Double) -> String {
        if val.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(val))"
        }
        return String(format: "%.1f", val)
    }

    private func formatClock(_ secs: Double) -> String {
        let total = max(0, Int(secs.rounded(.down)))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }
}
