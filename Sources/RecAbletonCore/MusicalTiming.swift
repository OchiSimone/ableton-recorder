import Foundation

public struct TimeSignature: Codable, Equatable, Hashable, Sendable {
    public let numerator: Int
    public let denominator: Int

    public static let fourFour = TimeSignature(numerator: 4, denominator: 4)
    public static let threeFour = TimeSignature(numerator: 3, denominator: 4)
    public static let sixEight = TimeSignature(numerator: 6, denominator: 8)
    public static let fiveFour = TimeSignature(numerator: 5, denominator: 4)

    public static let presets: [TimeSignature] = [
        .fourFour,
        .threeFour,
        .sixEight,
        .fiveFour
    ]

    public init(numerator: Int, denominator: Int) {
        self.numerator = numerator
        self.denominator = denominator
    }

    public init?(parsing text: String) {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "/")
        guard parts.count == 2,
              let num = Int(parts[0]),
              let den = Int(parts[1]),
              num >= 1, num <= 64,
              den >= 1, den <= 64 else {
            return nil
        }
        self.numerator = num
        self.denominator = den
    }

    public var label: String {
        "\(numerator)/\(denominator)"
    }
}

public enum MusicalTiming {
    public static let minBPM: Double = 20.0
    public static let maxBPM: Double = 300.0
    public static let minBars: Int = 1
    public static let maxBars: Int = 512

    /// Standard DAW (Ableton Live) duration where BPM is measured in quarter notes.
    /// duration = bars * numerator * (4 / denominator) * (60 / bpm)
    public static func durationSeconds(
        bpm: Double,
        bars: Int,
        signature: TimeSignature = .fourFour
    ) -> Double? {
        guard bpm >= minBPM, bpm <= maxBPM,
              bars >= minBars, bars <= maxBars,
              signature.numerator >= 1,
              signature.denominator >= 1 else {
            return nil
        }
        let quarterNotesPerBar = Double(signature.numerator) * (4.0 / Double(signature.denominator))
        let totalQuarterNotes = Double(bars) * quarterNotesPerBar
        return totalQuarterNotes * (60.0 / bpm)
    }

    public static func formatDuration(_ seconds: Double) -> String {
        if seconds < 60 {
            return String(format: "%.2f s", seconds)
        }
        let totalSecs = Int(seconds.rounded(.down))
        let mins = totalSecs / 60
        let rem = seconds - Double(mins * 60)
        return String(format: "%dm %05.2fs", mins, rem)
    }
}
