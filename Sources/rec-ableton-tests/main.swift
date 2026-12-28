import Foundation
import CoreGraphics
import RecAbletonCore

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func assertEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ label: String = "", line: Int = #line) throws {
    if lhs != rhs {
        throw TestFailure(description: "línea \(line) \(label): esperado \(rhs), obtenido \(lhs)")
    }
}

func assertTrue(_ cond: Bool, _ msg: String, line: Int = #line) throws {
    if !cond {
        throw TestFailure(description: "línea \(line): \(msg)")
    }
}

func runTest(_ name: String, _ block: () throws -> Void) -> Bool {
    do {
        try block()
        print("  [PASS] \(name)")
        return true
    } catch {
        fputs("  [FAIL] \(name): \(error)\n", stderr)
        return false
    }
}

@main
struct TestRunner {
    static func main() async {
        var passed = 0
        var failed = 0

        let cases: [(String, () throws -> Void)] = [
            ("CLIParser defaults y flags", {
                try assertEqual(try CLIParser.parse([]), .help)
                try assertEqual(try CLIParser.parse(["stop"]), .stop)
                try assertEqual(try CLIParser.parse(["status"]), .status)
                try assertEqual(try CLIParser.parse(["bar"]), .bar)

                let defaultStart = try CLIParser.parse(["start"])
                if case .start(let opts, let standalone) = defaultStart {
                    try assertEqual(opts.source, .ableton)
                    try assertEqual(opts.frame, .fit)
                    try assertEqual(opts.durationSeconds, nil)
                    try assertEqual(standalone, false)
                } else {
                    throw TestFailure(description: "se esperaba .start")
                }

                let customStart = try CLIParser.parse([
                    "start", "--source", "pantalla", "--frame", "recortar", "--duration", "12.5", "--out", "/tmp/vids", "--bg", "none", "--standalone"
                ])
                if case .start(let opts, let standalone) = customStart {
                    try assertEqual(opts.source, .screen)
                    try assertEqual(opts.frame, .crop)
                    try assertEqual(opts.durationSeconds, 12.5)
                    try assertEqual(opts.outputDirectory, "/tmp/vids")
                    try assertEqual(opts.backgroundImagePath, nil)
                    try assertEqual(standalone, true)
                } else {
                    throw TestFailure(description: "se esperaba .start personalizado")
                }

                let bgStart = try CLIParser.parse(["start", "--bg", "/tmp/my-bg.jpg"])
                if case .start(let opts, _) = bgStart {
                    try assertEqual(opts.backgroundImagePath, "/tmp/my-bg.jpg")
                } else {
                    throw TestFailure(description: "se esperaba .start con --bg")
                }

                let musicalStart = try CLIParser.parse(["start", "--bpm", "140", "--bars", "8", "--sig", "4/4"])
                if case .start(let opts, _) = musicalStart {
                    let dur = opts.durationSeconds ?? 0
                    try assertTrue(abs(dur - (32.0 * 60.0 / 140.0)) < 0.001, "duración musical esperada 13.714s, obtenida \(dur)")
                } else {
                    throw TestFailure(description: "se esperaba .start con --bpm/--bars")
                }

                let oddSigStart = try CLIParser.parse(["start", "--bpm", "120", "--compases", "4", "--metrica", "7/8"])
                if case .start(let opts, _) = oddSigStart {
                    let dur = opts.durationSeconds ?? 0
                    // 4 bars * 7 * (4/8) * (60/120) = 7.0s
                    try assertTrue(abs(dur - 7.0) < 0.001, "duración 7/8 esperada 7.0s, obtenida \(dur)")
                } else {
                    throw TestFailure(description: "se esperaba .start con 7/8")
                }

                for badArgs in [
                    ["start", "--source", "nope"],
                    ["start", "--frame", "wide"],
                    ["start", "--duration", "-2"],
                    ["weird"]
                ] {
                    var didThrow = false
                    do { _ = try CLIParser.parse(badArgs) } catch { didThrow = true }
                    try assertTrue(didThrow, "debió fallar para \(badArgs)")
                }
            }),

            ("CaptureGeometry dimensiones pares y mapeo local", {
                try assertEqual(CaptureGeometry.makeEven(1001.3), 1000)
                try assertEqual(CaptureGeometry.makeEven(1080.0), 1080)
                try assertEqual(CaptureGeometry.makeEven(1.0), 2)

                let displayFrame = CGRect(x: 100, y: 0, width: 1512, height: 982)
                let windowFrame = CGRect(x: 150, y: 40, width: 1201, height: 751)
                let geom = CaptureGeometry.computeForWindow(
                    windowFrame: windowFrame,
                    displayFrame: displayFrame,
                    scale: 2.0,
                    clampToH264Max: false
                )
                try assertEqual(geom.sourceRect, CGRect(x: 50, y: 40, width: 1201, height: 751))
                try assertEqual(geom.width % 2, 0)
                try assertEqual(geom.height % 2, 0)
                try assertEqual(geom.width, 2402)
                try assertEqual(geom.height, 1502)

                let clamped = CaptureGeometry.computeForDisplay(
                    contentRect: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                    scale: 2.0,
                    clampToH264Max: true
                )
                try assertTrue(clamped.width <= 3840 && clamped.height <= 2160, "debió limitar a 4K")
                try assertEqual(clamped.width % 2, 0)
                try assertEqual(clamped.height % 2, 0)
            }),

            ("InstagramExporter filtros 9:16 y argumentos ffmpeg", {
                let fitFilter = InstagramExporter.videoFilter(for: .fit)
                try assertTrue(fitFilter.contains("force_original_aspect_ratio=decrease:force_divisible_by=2"), "falta force_divisible_by=2")
                try assertTrue(fitFilter.contains("color=#0D0D12"), "falta color #0D0D12")
                try assertTrue(fitFilter.contains("setsar=1"), "falta setsar=1")

                let cropFilter = InstagramExporter.videoFilter(for: .crop)
                try assertTrue(cropFilter.contains("force_original_aspect_ratio=increase,crop=1080:1920,setsar=1"), "filtro crop incorrecto")

                let args = InstagramExporter.buildFFmpegArguments(
                    inputURL: URL(fileURLWithPath: "/tmp/in.mov"),
                    tempOutputURL: URL(fileURLWithPath: "/tmp/out.tmp.mp4"),
                    frame: .fit
                )
                for required in ["-nostdin", "yuv420p", "bt709", "+faststart", "320k", "48000"] {
                    try assertTrue(args.contains(required), "falta argumento \(required)")
                }

                let sampleVol = "[Parsed_volumedetect_0 @ 0x1] mean_volume: -14.2 dB\nmax_volume: -1.0 dB"
                try assertEqual(InstagramExporter.parseMeanVolumeDB(from: sampleVol), -14.2)
            }),

            ("InstagramExporter pipeline real end-to-end (16:9 -> 9:16 MP4)", {
                guard let ffmpeg = InstagramExporter.resolveBinary("ffmpeg") else {
                    throw TestFailure(description: "ffmpeg no encontrado")
                }

                let tmpDir = FileManager.default.temporaryDirectory
                    .appendingPathComponent("rec-ableton-test-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: tmpDir) }

                let rawMov = tmpDir.appendingPathComponent("synthetic.mov")
                let bgImg = tmpDir.appendingPathComponent("bg.png")
                let outFit = tmpDir.appendingPathComponent("out_fit.mp4")
                let outFitBG = tmpDir.appendingPathComponent("out_fit_bg.mp4")
                let outCrop = tmpDir.appendingPathComponent("out_crop.mp4")

                let bgProc = Process()
                bgProc.executableURL = URL(fileURLWithPath: ffmpeg)
                bgProc.arguments = [
                    "-nostdin", "-y",
                    "-f", "lavfi", "-i", "color=c=#3b1d5e:s=800x1200:d=1",
                    "-vframes", "1",
                    bgImg.path
                ]
                bgProc.standardError = FileHandle.nullDevice
                try bgProc.run()
                bgProc.waitUntilExit()
                try assertEqual(bgProc.terminationStatus, 0, "generación de imagen de fondo sintética")

                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: ffmpeg)
                proc.arguments = [
                    "-nostdin", "-y",
                    "-f", "lavfi", "-i", "testsrc=duration=2:size=1280x720:rate=30",
                    "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p",
                    "-c:a", "aac", "-b:a", "192k",
                    rawMov.path
                ]
                proc.standardError = FileHandle.nullDevice
                try proc.run()
                proc.waitUntilExit()
                try assertEqual(proc.terminationStatus, 0, "generación de clip sintético")

                let outTrimBG = tmpDir.appendingPathComponent("out_trim_bg.mp4")

                let exporter = InstagramExporter()
                _ = try exporter.export(inputURL: rawMov, outputURL: outFit, frame: .fit, backgroundImagePath: nil, deleteInputOnSuccess: false)
                _ = try exporter.export(inputURL: rawMov, outputURL: outFitBG, frame: .fit, backgroundImagePath: bgImg.path, deleteInputOnSuccess: false)
                _ = try exporter.export(inputURL: rawMov, outputURL: outTrimBG, frame: .fit, backgroundImagePath: bgImg.path, trimStartSeconds: 0.4, trimDurationSeconds: 1.0, deleteInputOnSuccess: false)
                _ = try exporter.export(inputURL: rawMov, outputURL: outCrop, frame: .crop, backgroundImagePath: nil, deleteInputOnSuccess: true)

                try assertTrue(!FileManager.default.fileExists(atPath: rawMov.path), "debió borrar el temporal .mov")

                for url in [outFit, outFitBG, outCrop] {
                    let info = try InstagramExporter.inspect(url: url)
                    try assertEqual(info.width, 1080)
                    try assertEqual(info.height, 1920)
                    try assertEqual(info.videoCodec, "h264")
                    try assertEqual(info.pixelFormat, "yuv420p")
                    try assertEqual(info.audioCodec, "aac")
                    try assertEqual(info.audioSampleRate, 48000)
                    try assertEqual(info.isAudioLikelySilent, false)
                    try assertTrue(info.durationSeconds >= 1.9, "duración válida en \(url.lastPathComponent)")
                }

                let trimInfo = try InstagramExporter.inspect(url: outTrimBG)
                try assertEqual(trimInfo.width, 1080)
                try assertEqual(trimInfo.height, 1920)
                try assertEqual(trimInfo.audioCodec, "aac")
                try assertEqual(trimInfo.isAudioLikelySilent, false)
                try assertTrue(abs(trimInfo.durationSeconds - 1.0) < 0.03, "duración recortada esperada ~1.000s (60 frames), obtenida \(trimInfo.durationSeconds)")

                let q10667 = InstagramExporter.quantizedTrimDuration(10.666667, fps: 60)
                try assertTrue(q10667 < 10.666667 && q10667 > 10.664, "quantizedTrimDuration debe quedar justo bajo 640 frames: \(q10667)")
            }),

            ("AbletonLinkBridge ciclo de vida, start/stop sync y estado", {
                let bridge = AbletonLinkBridge(initialBPM: 140.0)
                bridge.start()
                defer { bridge.stop() }
                let snap = bridge.snapshot()
                try assertTrue(snap.isEnabled, "link debió quedar habilitado")
                try assertTrue(snap.isStartStopSyncEnabled, "start/stop sync debió quedar habilitado")
                try assertTrue(abs(snap.tempo - 140.0) < 0.5, "tempo inicial esperado ~140, obtenido \(snap.tempo)")
                _ = bridge.setPlaying(true)
                try assertTrue(bridge.snapshot().isPlaying, "isPlaying debió cambiar a true")
                _ = bridge.setPlaying(false)
                try assertTrue(!bridge.snapshot().isPlaying, "isPlaying debió volver a false")

                let sched = bridge.schedulePlayAtNextDownbeat(quantum: 4.0)
                try assertTrue(sched.waitSeconds >= 0.0 && sched.waitSeconds <= 2.5, "waitSeconds fuera de rango: \(sched.waitSeconds)")
                try assertTrue(bridge.snapshot().isPlaying, "schedulePlayAtNextDownbeat debió dejar isPlaying en true")
                bridge.scheduleStop(atBeat: sched.startBeat + 16.0, quantum: 4.0, leadMicros: 15_000)
                try assertTrue(!bridge.snapshot().isPlaying, "scheduleStop debió programar isPlaying en false")
            }),

            ("IPCServer + IPCClient round-trip por Unix socket", {
                let sockPath = "/tmp/rec-ableton-test-\(UUID().uuidString.prefix(8)).sock"
                let server = IPCServer(socketPath: sockPath) { req in
                    IPCResponse(ok: true, message: "echo:\(req.action.rawValue)")
                }
                try server.start()
                defer { server.stop() }

                let client = IPCClient(socketPath: sockPath)
                try assertTrue(client.isServerReachable(), "servidor IPC debería ser alcanzable")
                let resp = try client.send(IPCRequest(action: .status))
                try assertTrue(resp.ok, "respuesta IPC debió ser ok")
                try assertEqual(resp.message, "echo:status")
            }),
        ]

        print("Corriendo \(cases.count) pruebas de RecAbletonCore...")
        for (name, block) in cases {
            if runTest(name, block) {
                passed += 1
            } else {
                failed += 1
            }
        }
        print("Resultado: \(passed) pasaron, \(failed) fallaron.")
        if failed > 0 {
            exit(1)
        }
    }
}
