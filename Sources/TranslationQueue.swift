import Foundation

struct TranslationKey: Equatable {
    let meeting: UUID
    let segment: UUID
    let revision: Int
    let source: MeetingLanguage
    let target: MeetingLanguage
    var isFinal: Bool
}

func accepts(_ result: TranslationKey, current: TranslationKey?) -> Bool {
    current == result
}

struct TranslationInput: Equatable {
    let text: String
    let source: MeetingLanguage
    let target: MeetingLanguage

    var extra: MeetingLanguage? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.extra == rhs.extra && lhs.source == rhs.source && lhs.target == rhs.target && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

struct PreviewTranslation: Equatable {
    let key: TranslationKey
    let input: TranslationInput
    let state: TranslationState
    var text: String? = nil
    var error: String? = nil
    // Never reuse a prefix as the translation of the completed input.
    var displayedPrefix: String? = nil

    var displayText: String? { text ?? displayedPrefix }

    func translatedPrefix(for next: TranslationInput) -> String? {
        guard input.extra == next.extra, input.source == next.source, input.target == next.target,
              next.text.hasPrefix(input.text) else { return nil }
        return displayText
    }
}

struct TranslationClock {
    let now: @MainActor () -> Duration
    let wallNow: @MainActor () -> Date
    let sleep: @MainActor (Duration) async throws -> Void

    static func continuous() -> Self {
        let clock = ContinuousClock()
        let origin = clock.now
        return Self(now: { origin.duration(to: clock.now) }, wallNow: { Date() },
                    sleep: { try await clock.sleep(until: origin.advanced(by: $0)) })
    }
}

@MainActor
final class TranslationQueue {
    private enum Slot: Hashable {
        case final
        case preview(AudioSource)
    }

    private struct Job {
        let key: TranslationKey
        let slot: Slot
        let input: TranslationInput
        var readyAt: Duration
        var retries = 0
    }

    private struct Flight {
        let key: TranslationKey
        let task: Task<Void, Never>
    }

    private static let previewDebounce = Duration.milliseconds(400)
    private static let previewInterval = Duration.milliseconds(1200)
    private let clock: TranslationClock
    private let send: (TranslationInput) async throws -> String
    private let complete: (TranslationKey, TranslationInput, Result<String, TranslationProblem>) -> Void
    private var pending: [Job] = []
    private var flights: [Slot: Flight] = [:]
    private var lastPreviewStart: [AudioSource: Duration] = [:]
    private var wake: Task<Void, Never>?
    private var revision = 0

    init(clock: TranslationClock, send: @escaping (TranslationInput) async throws -> String,
         complete: @escaping (TranslationKey, TranslationInput, Result<String, TranslationProblem>) -> Void) {
        self.clock = clock
        self.send = send
        self.complete = complete
    }

    deinit {
        wake?.cancel()
        for flight in flights.values { flight.task.cancel() }
    }

    func nextRevision(after previous: Int = 0) -> Int {
        revision = max(revision, previous) + 1
        return revision
    }

    func containsFinal(meeting: UUID, segment: UUID, revision: Int) -> Bool {
        func matches(_ key: TranslationKey) -> Bool {
            key.isFinal && key.meeting == meeting && key.segment == segment && key.revision == revision
        }
        return pending.contains { matches($0.key) } || flights.values.contains { matches($0.key) }
    }

    func enqueue(_ key: TranslationKey, input: TranslationInput, audioSource: AudioSource) {
        let slot: Slot = key.isFinal ? .final : .preview(audioSource)
        let readyAt = clock.now() + (key.isFinal ? .zero : Self.previewDebounce)
        pending.append(Job(key: key, slot: slot, input: input, readyAt: readyAt))
        pump()
    }

    func cancel(meeting: UUID? = nil, segment: UUID? = nil, isFinal: Bool? = nil) {
        func matches(_ key: TranslationKey) -> Bool {
            (meeting == nil || key.meeting == meeting) && (segment == nil || key.segment == segment)
                && (isFinal == nil || key.isFinal == isFinal)
        }
        pending.removeAll { matches($0.key) }
        for (slot, flight) in flights.filter({ matches($0.value.key) }) {
            flights.removeValue(forKey: slot)
            flight.task.cancel()
        }
        pump()
    }

    private func readyTime(_ job: Job) -> Duration {
        guard case .preview(let source) = job.slot, let lastStart = lastPreviewStart[source] else {
            return job.readyAt
        }
        return max(job.readyAt, lastStart + Self.previewInterval)
    }

    private func pump() {
        wake?.cancel()
        wake = nil
        let now = clock.now()
        if flights[.final] == nil,
           let index = pending.firstIndex(where: { $0.slot == .final && readyTime($0) <= now }) {
            start(pending.remove(at: index))
        }
        let finalWaiting = pending.contains { $0.slot == .final && readyTime($0) <= now }
        let slots = finalWaiting ? [] : AudioSource.allCases.map(Slot.preview)
        for slot in slots where flights[slot] == nil {
            if let index = pending.firstIndex(where: { $0.slot == slot && readyTime($0) <= now }) {
                start(pending.remove(at: index))
            }
        }
        if let next = pending.lazy.filter({
            self.flights[$0.slot] == nil && ($0.slot == .final || !finalWaiting)
        }).map(readyTime).min() {
            wake = Task { [weak self, sleep = clock.sleep] in
                do { try await sleep(next) }
                catch { return }
                guard !Task.isCancelled else { return }
                self?.pump()
            }
        }
    }

    private func start(_ job: Job) {
        let task = Task { [weak self, send] in
            guard !Task.isCancelled, self?.flights[job.slot]?.key == job.key else { return }
            if case .preview(let source) = job.slot, let self {
                self.lastPreviewStart[source] = self.clock.now()
            }
            do {
                let value = try await send(job.input)
                self?.finish(job, result: .success(value))
            } catch let problem as TranslationProblem {
                self?.finish(job, result: .failure(problem))
            } catch {
                self?.finish(job, result: .failure(.transport))
            }
        }
        flights[job.slot] = Flight(key: job.key, task: task)
    }

    private func finish(_ job: Job, result: Result<String, TranslationProblem>) {
        guard !Task.isCancelled, accepts(job.key, current: flights[job.slot]?.key) else { return }
        flights.removeValue(forKey: job.slot)
        if case .failure(let problem) = result,
           let delay = problem.retryDelay(after: job.retries, now: clock.wallNow()) {
            var retry = job
            retry.retries += 1
            retry.readyAt = clock.now() + delay
            pending.append(retry)
        } else {
            complete(job.key, job.input, result)
        }
        pump()
    }
}
