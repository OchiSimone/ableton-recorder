import Foundation

public enum CLICommand: Equatable, Sendable {
    case start(options: RecordingOptions, standalone: Bool)
    case stop
    case status
    case bar
    case help
}

public enum CLIParseError: LocalizedError, Equatable {
    case unknownCommand(String)
    case unknownFlag(String)
    case missingValue(String)
    case invalidSource(String)
    case invalidFrame(String)
    case invalidDuration(String)
    case invalidBPM(String)
    case invalidBars(String)
    case invalidSignature(String)

    public var errorDescription: String? {
        switch self {
        case .unknownCommand(let cmd):
            return "comando desconocido: '\(cmd)'. usa `rec-ableton --help`."
        case .unknownFlag(let flag):
            return "opción desconocida: '\(flag)'. usa `rec-ableton --help`."
        case .missingValue(let flag):
            return "falta un valor para '\(flag)'."
        case .invalidSource(let val):
            return "fuente inválida: '\(val)'. usa `ableton` o `pantalla`."
        case .invalidFrame(let val):
            return "encuadre inválido: '\(val)'. usa `encuadrar` o `recortar`."
        case .invalidDuration(let val):
            return "duración inválida: '\(val)'. debe ser un número mayor a 0 en segundos."
        case .invalidBPM(let val):
            return "bpm inválido: '\(val)'. usa un valor entre 20 y 300."
        case .invalidBars(let val):
            return "compases inválidos: '\(val)'. usa un entero entre 1 y 512."
        case .invalidSignature(let val):
            return "métrica inválida: '\(val)'. ejemplo válido: `4/4`, `3/4`, `6/8`."
        }
    }
}

public enum CLIParser {
    public static func parse(_ args: [String]) throws -> CLICommand {
        guard let first = args.first else {
            return .help
        }
        switch first.lowercased() {
        case "-h", "--help", "help":
            return .help
        case "stop":
            return .stop
        case "status":
            return .status
        case "bar", "menubar":
            return .bar
        case "start":
            return try parseStart(Array(args.dropFirst()))
        default:
            throw CLIParseError.unknownCommand(first)
        }
    }

    private static func parseStart(_ args: [String]) throws -> CLICommand {
        var options = RecordingOptions()
        var standalone = false
        var bpm: Double?
        var bars: Int?
        var signature: TimeSignature = .fourFour
        var idx = 0

        while idx < args.count {
            let arg = args[idx]
            switch arg {
            case "--source", "-s":
                idx += 1
                guard idx < args.count else { throw CLIParseError.missingValue(arg) }
                guard let src = CaptureSource(cliValue: args[idx]) else {
                    throw CLIParseError.invalidSource(args[idx])
                }
                options.source = src

            case "--frame", "-f":
                idx += 1
                guard idx < args.count else { throw CLIParseError.missingValue(arg) }
                guard let frame = FrameMode(cliValue: args[idx]) else {
                    throw CLIParseError.invalidFrame(args[idx])
                }
                options.frame = frame

            case "--duration", "-d":
                idx += 1
                guard idx < args.count else { throw CLIParseError.missingValue(arg) }
                guard let sec = Double(args[idx]), sec > 0 else {
                    throw CLIParseError.invalidDuration(args[idx])
                }
                options.durationSeconds = sec

            case "--bpm":
                idx += 1
                guard idx < args.count else { throw CLIParseError.missingValue(arg) }
                guard let val = Double(args[idx]), val >= MusicalTiming.minBPM, val <= MusicalTiming.maxBPM else {
                    throw CLIParseError.invalidBPM(args[idx])
                }
                bpm = val

            case "--bars", "--compases":
                idx += 1
                guard idx < args.count else { throw CLIParseError.missingValue(arg) }
                guard let val = Int(args[idx]), val >= MusicalTiming.minBars, val <= MusicalTiming.maxBars else {
                    throw CLIParseError.invalidBars(args[idx])
                }
                bars = val

            case "--sig", "--metrica":
                idx += 1
                guard idx < args.count else { throw CLIParseError.missingValue(arg) }
                guard let parsed = TimeSignature(parsing: args[idx]) else {
                    throw CLIParseError.invalidSignature(args[idx])
                }
                signature = parsed

            case "--out", "-o":
                idx += 1
                guard idx < args.count else { throw CLIParseError.missingValue(arg) }
                let expanded = NSString(string: args[idx]).expandingTildeInPath
                options.outputDirectory = expanded

            case "--bg", "--background":
                idx += 1
                guard idx < args.count else { throw CLIParseError.missingValue(arg) }
                let raw = args[idx]
                if ["none", "ninguno", "oscuro", "solid"].contains(raw.lowercased()) {
                    options.backgroundImagePath = nil
                } else {
                    options.backgroundImagePath = NSString(string: raw).expandingTildeInPath
                }

            case "--standalone":
                standalone = true

            case "-h", "--help":
                return .help

            default:
                throw CLIParseError.unknownFlag(arg)
            }
            idx += 1
        }

        if options.durationSeconds == nil, let bpm = bpm, let bars = bars {
            options.durationSeconds = MusicalTiming.durationSeconds(
                bpm: bpm,
                bars: bars,
                signature: signature
            )
        }

        return .start(options: options, standalone: standalone)
    }

    public static let helpText = """
    rec-ableton — grabador nativo de macOS para Ableton Live (MP4 9:16 para Instagram)

    uso:
      rec-ableton start [opciones]   inicia una grabación (usa la barra superior si está abierta)
      rec-ableton stop               detiene la grabación activa y exporta el MP4 9:16
      rec-ableton status             muestra el estado actual
      rec-ableton bar                abre el ícono de control en la barra superior

    opciones de start:
      --source, -s <ableton|pantalla>   fuente de video y audio (default: ableton)
      --frame,  -f <encuadrar|recortar> encuadre vertical 9:16 (default: encuadrar)
      --duration, -d <segundos>         detiene automáticamente tras N segundos
      --bpm <valor>                     tempo del loop (20–300) para corte exacto con --bars
      --bars, --compases <entero>       cantidad de compases (1–512) para corte exacto
      --sig, --metrica <num/den>        métrica musical (default: 4/4)
      --out, -o <carpeta>               carpeta de salida (default: ~/Movies/rec-ableton)
      --bg <imagen|none>                imagen de fondo 9:16 detrás de ableton (o `none` para fondo oscuro)
      --standalone                      graba directo en este proceso aunque la barra esté abierta
    """
}
