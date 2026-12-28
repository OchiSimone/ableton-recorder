import Foundation
import CAbletonLink

public struct LinkSnapshot: Equatable, Sendable {
    public let isEnabled: Bool
    public let isStartStopSyncEnabled: Bool
    public let numPeers: Int
    public let tempo: Double
    public let isPlaying: Bool
    public let clockMicros: Int64

    public var isConnected: Bool {
        isEnabled && numPeers > 0
    }
}

public final class AbletonLinkBridge: @unchecked Sendable {
    private let lock = NSLock()
    private var link: abl_link
    private var sessionState: abl_link_session_state
    private var destroyed = false

    public init(initialBPM: Double = 120.0) {
        self.link = abl_link_create(initialBPM)
        self.sessionState = abl_link_create_session_state()
    }

    public func start() {
        lock.withLock {
            guard !destroyed else { return }
            abl_link_enable_start_stop_sync(link, true)
            abl_link_enable(link, true)
        }
    }

    public func stop() {
        lock.withLock {
            guard !destroyed else { return }
            abl_link_enable(link, false)
        }
    }

    public func snapshot() -> LinkSnapshot {
        lock.withLock {
            guard !destroyed else {
                return LinkSnapshot(
                    isEnabled: false,
                    isStartStopSyncEnabled: false,
                    numPeers: 0,
                    tempo: 120.0,
                    isPlaying: false,
                    clockMicros: 0
                )
            }
            abl_link_capture_app_session_state(link, sessionState)
            let enabled = abl_link_is_enabled(link)
            let syncEnabled = abl_link_is_start_stop_sync_enabled(link)
            let peers = Int(abl_link_num_peers(link))
            let tempo = abl_link_tempo(sessionState)
            let playing = abl_link_is_playing(sessionState)
            let micros = abl_link_clock_micros(link)
            return LinkSnapshot(
                isEnabled: enabled,
                isStartStopSyncEnabled: syncEnabled,
                numPeers: peers,
                tempo: tempo,
                isPlaying: playing,
                clockMicros: micros
            )
        }
    }

    /// Schedules transport play at the next Link downbeat (multiple of `quantum`),
    /// returning `(triggerUptime, waitSeconds, startBeat)` so callers can align timers, stop beat, and ffmpeg trim.
    public func schedulePlayAtNextDownbeat(quantum: Double = 4.0) -> (triggerUptime: Double, waitSeconds: Double, startBeat: Double) {
        lock.withLock {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            guard !destroyed else { return (nowUptime, 0.0, 0.0) }
            let q = max(1.0, quantum)
            abl_link_capture_app_session_state(link, sessionState)
            let nowMicros = abl_link_clock_micros(link)
            let currentBeat = abl_link_beat_at_time(sessionState, nowMicros, q)
            let nextBeat = ceil((currentBeat + 0.05) / q) * q
            let targetMicros = abl_link_time_at_beat(sessionState, nextBeat, q)
            let waitMicros = max(0, targetMicros - nowMicros)
            let waitSeconds = Double(waitMicros) / 1_000_000.0
            abl_link_set_is_playing_and_request_beat_at_time(sessionState, true, targetMicros, 0.0, q)
            abl_link_commit_app_session_state(link, sessionState)
            return (nowUptime + waitSeconds, waitSeconds, nextBeat)
        }
    }

    /// Schedules transport stop slightly before `endBeat` (default 15 ms lead) in Link's clock,
    /// so Ableton stops right before firing beat 1 of the next loop repetition.
    /// Call this only AFTER playback has already started (so it doesn't overwrite a pending future start).
    public func scheduleStop(atBeat endBeat: Double, quantum: Double = 4.0, leadMicros: Int64 = 15_000) {
        lock.withLock {
            guard !destroyed else { return }
            let q = max(1.0, quantum)
            abl_link_capture_app_session_state(link, sessionState)
            let nowMicros = abl_link_clock_micros(link)
            let targetEndMicros = abl_link_time_at_beat(sessionState, endBeat, q)
            let stopMicros = max(nowMicros, targetEndMicros - max(0, leadMicros))
            abl_link_set_is_playing(sessionState, false, stopMicros)
            abl_link_commit_app_session_state(link, sessionState)
        }
    }

    /// Triggers transport play or stop across Link peers and returns the monotonic uptime (seconds) of the trigger.
    @discardableResult
    public func setPlaying(_ playing: Bool) -> Double {
        lock.withLock {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            guard !destroyed else { return nowUptime }
            abl_link_capture_app_session_state(link, sessionState)
            let micros = abl_link_clock_micros(link)
            abl_link_set_is_playing(sessionState, playing, micros)
            abl_link_commit_app_session_state(link, sessionState)
            return nowUptime
        }
    }

    deinit {
        lock.withLock {
            guard !destroyed else { return }
            destroyed = true
            abl_link_enable(link, false)
            abl_link_destroy_session_state(sessionState)
            abl_link_destroy(link)
        }
    }
}
