import Foundation
import Darwin
import RecAbletonCore

@main
struct RecAbletonCLI {
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        do {
            let command = try CLIParser.parse(args)
            switch command {
            case .help:
                print(CLIParser.helpText)
            case .bar:
                try launchMenuBarApp()
            case .status:
                runStatus()
            case .stop:
                try await runStop()
            case .start(let options, let standalone):
                try await runStart(options: options, standalone: standalone)
            }
        } catch {
            fputs("error: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }

    private static func launchMenuBarApp() throws {
        let appPath = "/Applications/ableton recorder.app"
        guard FileManager.default.fileExists(atPath: appPath) else {
            throw CaptureError.invalidState("no se encontró \(appPath). ejecuta scripts/install.sh primero.")
        }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = [appPath]
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus == 0 {
            print("barra superior iniciada (rec-ableton).")
        } else {
            throw CaptureError.invalidState("no se pudo abrir RecAbletonBar.app")
        }
    }

    private static func runStatus() {
        let client = IPCClient()
        if client.isServerReachable(),
           let response = try? client.send(IPCRequest(action: .status)) {
            print("modo: barra superior activa")
            if let st = response.state {
                print("estado: \(st.phase.rawValue) | fuente: \(st.source.displayName) | encuadre: \(st.frame.displayName)")
                if let out = st.outputPath {
                    print("último archivo: \(out)")
                }
            } else {
                print("estado: \(response.message)")
            }
            return
        }

        if let st = StateStore.read(),
           StateStore.isProcessAliveAndMatchesRecorder(pid: st.pid) {
            print("modo: proceso cli (pid \(st.pid))")
            print("estado: \(st.phase.rawValue) | fuente: \(st.source.displayName) | encuadre: \(st.frame.displayName)")
            if let out = st.outputPath {
                print("destino: \(out)")
            }
        } else {
            StateStore.clear()
            print("estado: inactivo (sin grabación en curso)")
        }
    }

    private static func runStop() async throws {
        let client = IPCClient()
        if client.isServerReachable() {
            print("deteniendo grabación y exportando a 9:16...")
            let response = try client.send(IPCRequest(action: .stop))
            if !response.ok {
                throw CaptureError.invalidState(response.message)
            }
            if let path = response.outputPath {
                print("video listo: \(path)")
            } else {
                print(response.message)
            }
            if let warning = response.warning {
                fputs("\(warning)\n", stderr)
            }
            return
        }

        guard let st = StateStore.read(),
              StateStore.isProcessAliveAndMatchesRecorder(pid: st.pid) else {
            StateStore.clear()
            print("no hay ninguna grabación activa.")
            return
        }

        if st.phase == .recording || st.phase == .starting {
            print("enviando señal de detención a pid \(st.pid)...")
            kill(st.pid, SIGINT)
        } else if st.phase == .exporting {
            print("la grabación ya está exportando con ffmpeg (pid \(st.pid)); esperando...")
        }

        while StateStore.isProcessAliveAndMatchesRecorder(pid: st.pid) {
            if let latest = StateStore.read(), latest.phase == .exporting {
                // Wait patiently for ffmpeg export to complete without SIGKILLing.
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        print("proceso finalizado.")
    }

    private static func runStart(options: RecordingOptions, standalone: Bool) async throws {
        let client = IPCClient()
        if !standalone && client.isServerReachable() {
            let startResp = try client.send(IPCRequest(action: .start, options: options))
            guard startResp.ok else {
                throw CaptureError.invalidState(startResp.message)
            }
            print("grabando via barra superior (\(options.source.displayName), \(options.frame.displayName))...")

            if let duration = options.durationSeconds {
                print("duración programada: \(String(format: "%.2f", duration))s (Ctrl+C para cortar antes)...")
                // Slight capture tail so final frames flush before exact ffmpeg trim.
                await waitForDurationOrSignal(seconds: duration + 0.22)
                print("deteniendo y exportando MP4 9:16...")
                let stopResp = try client.send(IPCRequest(action: .stop))
                guard stopResp.ok else {
                    throw CaptureError.invalidState(stopResp.message)
                }
                if let path = stopResp.outputPath {
                    print("video listo: \(path)")
                }
                if let warning = stopResp.warning {
                    fputs("\(warning)\n", stderr)
                }
            } else {
                print("usa `rec-ableton stop` o el botón en la barra superior para terminar.")
            }
            return
        }

        // Standalone capture in this CLI process
        let manager = RecordingSessionManager()
        print("iniciando captura (\(options.source.displayName), \(options.frame.displayName))...")
        try await manager.start(options: options)
        print("grabando... \(options.durationSeconds != nil ? "duración: \(Int(options.durationSeconds!.rounded()))s" : "presiona Ctrl+C o ejecuta `rec-ableton stop` para terminar.")")

        await waitForDurationOrSignal(seconds: options.durationSeconds)

        // Ignore further SIGINT while ffmpeg exports so a second stop doesn't corrupt the MP4.
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)

        print("deteniendo captura y exportando MP4 9:16...")
        let result = try await manager.stopAndExport()
        print("video listo: \(result.outputURL.path)")
        if let info = result.inspection {
            let audioDesc = info.audioCodec.map { "\($0) \(info.audioSampleRate ?? 0) Hz" } ?? "sin audio"
            print("detalle: \(info.width)x\(info.height) \(info.videoCodec) (\(info.pixelFormat)) | \(audioDesc) | \(String(format: "%.1f", info.durationSeconds))s")
        }
        if let warning = result.warning {
            fputs("\(warning)\n", stderr)
        }
    }

    private static func waitForDurationOrSignal(seconds: Double?) async {
        // Must ignore default POSIX handlers BEFORE creating DispatchSource signal sources.
        signal(SIGINT, SIG_IGN)
        signal(SIGTERM, SIG_IGN)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let lock = NSLock()
            var resumed = false

            let queue = DispatchQueue(label: "cl.simon.rec-ableton.signals")
            let sigInt = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
            let sigTerm = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
            var timer: DispatchSourceTimer?

            let finish = {
                lock.lock()
                guard !resumed else {
                    lock.unlock()
                    return
                }
                resumed = true
                lock.unlock()

                sigInt.cancel()
                sigTerm.cancel()
                timer?.cancel()
                continuation.resume()
            }

            sigInt.setEventHandler { finish() }
            sigTerm.setEventHandler { finish() }
            sigInt.resume()
            sigTerm.resume()

            if let seconds = seconds {
                let t = DispatchSource.makeTimerSource(queue: queue)
                t.schedule(deadline: .now() + seconds)
                t.setEventHandler { finish() }
                timer = t
                t.resume()
            }
        }
    }
}
