import Foundation

struct SourceGap: Equatable, Sendable {
    let source: AudioSource
    let startMS: Int64
    let endMS: Int64
    let reason: CaptureGapReason
}

struct SourceGapTracker {
    private struct Pending {
        let startMS: Int64
        let reason: CaptureGapReason
    }

    private let milliseconds: (TimeInterval) -> Int64
    private let write: (SourceGap) -> Void
    private var pending: [AudioSource: Pending] = [:]

    init(milliseconds: @escaping (TimeInterval) -> Int64, write: @escaping (SourceGap) -> Void) {
        self.milliseconds = milliseconds
        self.write = write
    }

    mutating func finish(at time: TimeInterval) {
        for source in Array(pending.keys) { receive(.ended(source: source, at: time)) }
    }

    mutating func receive(_ event: CaptureGapEvent) {
        switch event {
        case .began(let source, let time, let reason):
            guard pending[source] == nil else { return }
            pending[source] = Pending(startMS: max(0, milliseconds(time)), reason: reason)
        case .ended(let source, let time):
            guard let start = pending.removeValue(forKey: source) else { return }
            let endMS = milliseconds(time)
            guard endMS > start.startMS else { return }
            write(SourceGap(source: source, startMS: start.startMS, endMS: endMS, reason: start.reason))
        }
    }
}

struct CaptureGapBoundaries {
    private var starts: [AudioSource: TimeInterval] = [:]
    private var lastIdle: [AudioSource: TimeInterval] = [:]

    mutating func observeIdle(_ source: AudioSource, at time: TimeInterval) {
        lastIdle[source] = time
    }

    mutating func recover(_ source: AudioSource, stats: SourceStats,
                          openedAt: TimeInterval) -> CaptureGapEvent? {
        guard let arrival = stats.lastReadableArrival, arrival >= openedAt,
              let first = stats.firstReadablePTS else { return nil }
        return end(source, at: first)
    }

    mutating func loseDesktop(reason: CaptureGapReason, openedAt: TimeInterval, clock: () -> TimeInterval,
                              stop: () -> Void, snapshot: () -> SourceStats) -> [CaptureGapEvent] {
        let detectedAt = clock()
        stop()
        return lose(.desktop, reason: reason, stats: snapshot(), openedAt: openedAt, now: detectedAt)
    }

    mutating func lose(_ source: AudioSource, reason: CaptureGapReason, stats: SourceStats,
                       openedAt: TimeInterval, now: TimeInterval) -> [CaptureGapEvent] {
        var events: [CaptureGapEvent] = []
        if let recovered = recover(source, stats: stats, openedAt: openedAt) { events.append(recovered) }
        let idle = lastIdle.removeValue(forKey: source)
        guard starts[source] == nil else { return events }
        var start = stats.lastReadableEnd ?? now
        if let idle, idle >= start {
            // The last PCM preceded a healthy idle period. Use loss detection as the boundary.
            start = now
        }
        starts[source] = start
        events.append(.began(source: source, at: start, reason: reason))
        return events
    }

    mutating func stop(_ source: AudioSource, stats: SourceStats,
                       openedAt: TimeInterval, now: TimeInterval) -> [CaptureGapEvent] {
        lastIdle[source] = nil
        if let event = recover(source, stats: stats, openedAt: openedAt) ?? end(source, at: now) {
            return [event]
        }
        return []
    }

    private mutating func end(_ source: AudioSource, at time: TimeInterval) -> CaptureGapEvent? {
        guard let start = starts.removeValue(forKey: source) else { return nil }
        return .ended(source: source, at: max(start, time))
    }
}
