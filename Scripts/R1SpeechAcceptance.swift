import AVFoundation
import Foundation

private func percentile(_ samples: [Double], p: Double) -> Double? {
    guard !samples.isEmpty, p > 0, p <= 1 else { return nil }
    return samples.sorted()[Int(ceil(Double(samples.count) * p)) - 1]
}

private func tokens(_ text: String, japanese: Bool) -> [String] {
    let normalized = text.precomposedStringWithCompatibilityMapping.lowercased()
        .replacingOccurrences(of: "’", with: "'")
    func isAlphanumeric(_ character: Character) -> Bool { character.isLetter || character.isNumber }
    if japanese { return normalized.filter(isAlphanumeric).map(String.init) }
    return normalized.split { !isAlphanumeric($0) && $0 != "'" }
        .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "'")) }
        .filter { !$0.isEmpty }
}

private func editDistance(_ reference: [String], _ hypothesis: [String]) -> Int {
    var row = Array(0...hypothesis.count)
    for (i, expected) in reference.enumerated() {
        var diagonal = row[0]
        row[0] = i + 1
        for (j, actual) in hypothesis.enumerated() {
            let above = row[j + 1]
            row[j + 1] = min(above + 1, row[j] + 1, diagonal + (expected == actual ? 0 : 1))
            diagonal = above
        }
    }
    return row[hypothesis.count]
}

private func classification(_ votes: [(language: String?, uncertain: Bool)]) -> String {
    let labels = votes.compactMap { $0.uncertain ? nil : $0.language }
    guard let first = labels.first, labels.count == votes.count else { return "unknown" }
    return labels.allSatisfy { $0 == first } ? first : "mixed"
}

private func selfTest() {
    let samples = [3.0, 0.5, 2, 1, 1.5]
    let checks: [(String, Bool)] = [
        ("nearest-rank p50", percentile(samples, p: 0.5) == 1.5),
        ("nearest-rank p95", percentile(samples, p: 0.95) == 3),
        ("nearest-rank empty and invalid", percentile([], p: 0.95) == nil && percentile(samples, p: 0) == nil),
        ("Japanese character normalization", tokens("ＡＩ、会議。", japanese: true) == ["a", "i", "会", "議"]),
        ("Vietnamese accent and English apostrophe normalization",
         tokens("Cha\u{0300}o, LAN! Don’t.", japanese: false) == ["chào", "lan", "don't"]),
        ("substitution and deletion", editDistance(["one", "two", "three"], ["won", "three"]) == 2),
        ("insertion and missing output", editDistance(["one"], ["one", "two"]) == 1 &&
         editDistance(["one", "two"], []) == 2),
        ("missing and uncertain are unknown", classification([]) == "unknown" &&
         classification([("en", true)]) == "unknown" && classification([(nil, false)]) == "unknown"),
        ("mixed and consistent classification", classification([("vi", false), ("en", false)]) == "mixed" &&
         classification([("vi", false), ("vi", false)]) == "vi")
    ]
    let failures = checks.filter { !$0.1 }.map(\.0)
    if !failures.isEmpty {
        print("FAIL self-test: \(failures.joined(separator: ", "))")
        exit(1)
    }
    print("PASS R1 metric self-test (\(checks.count) checks)")
}


private struct CheckFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private struct Phrase {
    let id: String
    let language: MeetingLanguage
    let text: String

    static func read(_ url: URL) throws -> [String: Phrase] {
        let content = try String(contentsOf: url, encoding: .utf8)
        var phrases: [String: Phrase] = [:]
        for line in content.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count == 3, let language = MeetingLanguage(rawValue: String(fields[1])),
                  !fields[2].isEmpty else {
                throw CheckFailure("Malformed corpus row: \(line)")
            }
            let id = String(fields[0])
            guard phrases[id] == nil else { throw CheckFailure("Duplicate fixture ID: \(id)") }
            phrases[id] = Phrase(id: id, language: language, text: String(fields[2]))
        }
        for language in [MeetingLanguage.japanese, .english, .vietnamese] {
            let expected = Set((1...20).map { language.rawValue + String(format: "%02d", $0) })
            let group = phrases.values.filter { $0.language == language }
            let distinct = Set(group.map { tokens($0.text, japanese: language == .japanese) })
            guard Set(group.map(\.id)) == expected, distinct.count == expected.count else {
                throw CheckFailure("Expected IDs 01–20 and 20 distinct phrases for \(language.rawValue)")
            }
        }
        return phrases
    }
}

private struct TrackSpec {
    let phrase: Phrase
    let source: AudioSource
    var offsetFrames = 0
}

private struct Track {
    static let rate = 48_000
    static let leadFrames = rate / 5
    static let tailFrames = rate * 9 / 10

    let spec: TrackSpec
    let speechFrames: Int
    let samples: [Float]
    var onset: Double { Double(spec.offsetFrames + Self.leadFrames) / Double(Self.rate) }
    var speechEnd: Double { onset + Double(speechFrames) / Double(Self.rate) }

    init(spec: TrackSpec, directory: URL, noiseSeed: UInt64?) throws {
        self.spec = spec
        let file = try AVAudioFile(forReading: directory.appendingPathComponent(spec.phrase.id + ".wav"))
        let format = file.processingFormat
        guard format.sampleRate == Double(Self.rate), format.channelCount == 1,
              file.length > 0, file.length <= Self.rate * 14,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw CheckFailure("Expected mono 48 kHz fixture under 14 seconds for \(spec.phrase.id)")
        }
        try file.read(into: buffer)
        guard let channel = buffer.floatChannelData?[0], buffer.frameLength == file.length else {
            throw CheckFailure("Could not read fixture \(spec.phrase.id)")
        }
        let waveform = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
        let peak = waveform.lazy.map(abs).max() ?? 0
        guard peak.isFinite, peak > 0 else { throw CheckFailure("Silent fixture \(spec.phrase.id)") }
        let normalized = waveform.map { $0 * 0.8 / peak }
        let window = Self.rate / 100
        let activeWindows = stride(from: 0, to: normalized.count, by: window).filter { start in
            rms(normalized[start..<min(start + window, normalized.count)]) >= 0.01
        }
        guard let start = activeWindows.first, let last = activeWindows.last else {
            throw CheckFailure("Missing active speech in fixture \(spec.phrase.id)")
        }
        let speech = normalized[start..<min(last + window, normalized.count)]
        speechFrames = speech.count
        var padded = [Float](repeating: 0, count: Self.leadFrames)
        padded.append(contentsOf: speech)
        padded.append(contentsOf: repeatElement(0, count: Self.tailFrames))
        if let noiseSeed {
            let range = (Self.leadFrames - Self.rate / 10)..<(Self.leadFrames + speech.count + Self.rate / 10)
            var generator = NoiseGenerator(state: noiseSeed)
            let whiteNoise = range.map { _ in generator.next() }
            let active = (Self.rate / 10)..<(Self.rate / 10 + speech.count)
            let gain = rms(speech) * 0.1 / rms(whiteNoise[active])
            for (index, noise) in zip(range, whiteNoise) { padded[index] += gain * noise }
        }
        samples = padded
    }
}

private func rms(_ samples: ArraySlice<Float>) -> Float {
    sqrt(samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count))
}

private struct NoiseGenerator {
    var state: UInt64

    mutating func next() -> Float {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return Float(state >> 40) / 8_388_608 - 1
    }
}

private struct Preview: Encodable {
    let latencySeconds: Double
    let beforeSpeechEnd: Bool
    let language: String?
    let uncertain: Bool
    let text: String
    let retainedAsFinal: Bool
}

private struct Final: Encodable {
    let start: Double
    let end: Double
    let language: String?
    let confidence: Float?
    let uncertain: Bool
    let text: String
}

private struct Trial: Encodable {
    let phraseID: String
    let source: String
    let expected: String
    let classified: String
    let reference: String
    let hypothesis: String
    let referenceUnits: Int
    let edits: Int
    let speechOnsetSeconds: Double
    let speechEndSeconds: Double
    let preview: Preview?
    let segments: [Final]
}

private struct ScenarioResult: Encodable {
    let id: String
    let group: String
    let trials: [Trial]
    let runnerIssues: [String]
    let backlogCount: Int
    let maxInputLatenessSeconds: Double
    let finalOverlapSeconds: Double?

    var infrastructureOK: Bool { runnerIssues.isEmpty && backlogCount == 0 }
}

private struct ScheduledChunk {
    let chunk: PCMChunk
    let deadlineNanoseconds: UInt64
}

private func runScenario(id: String, group: String, tracks: [Track], models: TranscriptModels) async throws
    -> ScenarioResult {
    // Schedule each chunk when its last frame would be available from a real capture device.
    // Keep PCM PTS and preview observations on the same monotonic DispatchTime clock.
    let rate = Double(Track.rate)
    let chunkFrames = Track.rate / 25
    let nanosecondsPerSecond = 1_000_000_000.0
    let pollInterval: UInt64 = 10_000_000
    var timeline: [(source: AudioSource, start: Int, end: Int, samples: [Float])] = []
    for track in tracks {
        for start in stride(from: 0, to: track.samples.count, by: chunkFrames) {
            let end = min(start + chunkFrames, track.samples.count)
            timeline.append((track.spec.source, track.spec.offsetFrames + start,
                             track.spec.offsetFrames + end, Array(track.samples[start..<end])))
        }
    }
    timeline.sort { $0.end == $1.end ? $0.source.rawValue < $1.source.rawValue : $0.end < $1.end }
    let originNanoseconds = DispatchTime.now().uptimeNanoseconds + 50_000_000
    let origin = Double(originNanoseconds) / nanosecondsPerSecond
    let runner = TranscriptRunner(models: models, origin: origin)
    let chunks = timeline.map { input in
        let pts = origin + Double(input.start) / rate
        let offset = UInt64(Double(input.end) / rate * nanosecondsPerSecond)
        let chunk = PCMChunk(source: input.source, rate: rate, pts: pts, samples: input.samples)
        return ScheduledChunk(chunk: chunk, deadlineNanoseconds: originNanoseconds + offset)
    }

    var observed: [AudioSource: (line: LiveUtterance, seconds: Double)] = [:]
    var finals: [Segment] = []
    var uncertainIDs: Set<UUID> = []
    var issues: Set<String> = []
    var backlogCount = 0
    var maxLateness = 0.0

    func observe() {
        let batch = runner.drain()
        let observedAt = Double(DispatchTime.now().uptimeNanoseconds - originNanoseconds) / nanosecondsPerSecond
        for preview in batch.previews where !preview.preview.isEmpty && observed[preview.source] == nil {
            observed[preview.source] = (preview, observedAt)
        }
        finals.append(contentsOf: batch.segments)
        uncertainIDs.formUnion(batch.uncertainSegments)
        if let issue = batch.issue { issues.insert(issue) }
        backlogCount += batch.backlog.count
    }

    var nextChunk = 0
    var nextPoll = originNanoseconds
    while nextChunk < chunks.count {
        let deadline = min(chunks[nextChunk].deadlineNanoseconds, nextPoll)
        let now = DispatchTime.now().uptimeNanoseconds
        if now < deadline { try await Task.sleep(nanoseconds: deadline - now) }
        let readyAt = DispatchTime.now().uptimeNanoseconds
        while nextChunk < chunks.count, chunks[nextChunk].deadlineNanoseconds <= readyAt {
            let scheduled = chunks[nextChunk]
            runner.receive(scheduled.chunk)
            maxLateness = max(maxLateness, Double(readyAt - scheduled.deadlineNanoseconds) / nanosecondsPerSecond)
            nextChunk += 1
        }
        if readyAt >= nextPoll {
            observe()
            nextPoll = readyAt + pollInterval
        }
    }
    await runner.finish()
    observe()

    let trials = tracks.map { track in
        let phrase = track.spec.phrase
        let segments = finals.filter { $0.source == track.spec.source }.sorted { $0.start < $1.start }
        let rows = segments.map {
            Final(start: $0.start, end: $0.end, language: $0.language?.rawValue, confidence: $0.languageConfidence,
                  uncertain: uncertainIDs.contains($0.id), text: $0.text)
        }
        let preview = observed[track.spec.source].map { value in
            Preview(latencySeconds: value.seconds - track.onset, beforeSpeechEnd: value.seconds < track.speechEnd,
                    language: value.line.language?.rawValue, uncertain: value.line.languageIsUncertain,
                    text: value.line.preview, retainedAsFinal: segments.contains { $0.id == value.line.id })
        }
        let hypothesis = rows.map(\.text).joined(separator: " ")
        let japanese = phrase.language == .japanese
        let reference = tokens(phrase.text, japanese: japanese)
        return Trial(phraseID: phrase.id, source: track.spec.source.rawValue, expected: phrase.language.rawValue,
                     classified: classification(rows.map { ($0.language, $0.uncertain) }), reference: phrase.text,
                     hypothesis: hypothesis, referenceUnits: reference.count,
                     edits: editDistance(reference, tokens(hypothesis, japanese: japanese)),
                     speechOnsetSeconds: track.onset, speechEndSeconds: track.speechEnd,
                     preview: preview, segments: rows)
    }

    var overlap: Double?
    if tracks.count == 2 {
        let desktop = finals.filter { $0.source == .desktop }
        let microphone = finals.filter { $0.source == .microphone }
        overlap = desktop.reduce(0.0) { total, appSegment in
            total + microphone.reduce(0.0) { subtotal, micSegment in
                subtotal + max(0, min(appSegment.end, micSegment.end) - max(appSegment.start, micSegment.start))
            }
        }
    }
    return ScenarioResult(id: id, group: group, trials: trials, runnerIssues: issues.sorted(),
                          backlogCount: backlogCount, maxInputLatenessSeconds: maxLateness,
                          finalOverlapSeconds: overlap)
}

private func summarize(_ results: [ScenarioResult]) -> Bool {
    func milliseconds(_ seconds: Double?) -> String {
        guard let seconds else { return "-" }
        return String(format: "%.1f", seconds * 1000)
    }
    print("group\tlanguage\tsource\tn\tcorrect\tunknown\tmixed\tmetric\tedits\tref_units\terror_pct\tpreview_n\tpreview_missing\tpreview_before_end\tpreview_p50_ms\tpreview_p95_ms\tpreview_max_ms")
    var passed = true
    for group in ["clean", "noise", "overlap"] {
        let scenarios = results.filter { $0.group == group }
        for language in [MeetingLanguage.japanese, .english, .vietnamese] {
            let trials = scenarios.flatMap(\.trials).filter { $0.expected == language.rawValue }
            let correct = trials.filter { $0.classified == $0.expected }.count
            let unknown = trials.filter { $0.classified == "unknown" }.count
            let mixed = trials.filter { $0.classified == "mixed" }.count
            let edits = trials.reduce(0) { $0 + $1.edits }
            let units = trials.reduce(0) { $0 + $1.referenceUnits }
            let previews = trials.compactMap(\.preview)
            let latencies = previews.map(\.latencySeconds)
            let source = Set(trials.map(\.source)).sorted().joined(separator: "+")
            print([group, language.rawValue, source, String(trials.count), String(correct), String(unknown),
                   String(mixed), language == .japanese ? "CER" : "WER", String(edits), String(units),
                   String(format: "%.2f", 100 * Double(edits) / Double(units)), String(previews.count),
                   String(trials.count - previews.count), String(previews.filter(\.beforeSpeechEnd).count),
                   milliseconds(percentile(latencies, p: 0.5)), milliseconds(percentile(latencies, p: 0.95)),
                   milliseconds(latencies.max())].joined(separator: "\t"))
            if group == "clean" && (trials.count != 20 || correct < 19) { passed = false }
        }
    }
    let infrastructureErrors = results.filter { !$0.infrastructureOK }.map(\.id)
    print("runner_issue_or_backlog_cases\t\(infrastructureErrors.isEmpty ? "-" : infrastructureErrors.joined(separator: ","))")
    print("max_input_lateness_ms\t\(milliseconds(results.map(\.maxInputLatenessSeconds).max()))")
    print("clean_classification_gate\t\(passed ? "PASS" : "FAIL")")
    return passed
}

@main
private struct R1SpeechAcceptance {
    static func main() async {
        do {
            try await run()
        } catch {
            FileHandle.standardError.write(Data("R1 error: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func run() async throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == ["--self-test"] { selfTest(); return }
        guard arguments.count == 2 else { throw CheckFailure("Usage: r1-speech <model-directory> <evidence-directory>") }
        let output = URL(fileURLWithPath: arguments[1], isDirectory: true)
        let phrases = try Phrase.read(output.appendingPathComponent("phrases.tsv"))
        let fixtures = output.appendingPathComponent("fixtures", isDirectory: true)
        let models = try TranscriptModels(mode: .automatic, directory: URL(fileURLWithPath: arguments[0]))
        let languages: [MeetingLanguage] = [.japanese, .english, .vietnamese]
        func phrase(_ language: MeetingLanguage, _ index: Int) throws -> Phrase {
            let id = language.rawValue + String(format: "%02d", index)
            guard let phrase = phrases[id] else { throw CheckFailure("Missing fixture \(id)") }
            return phrase
        }

        var results: [ScenarioResult] = []
        let evidence = output.appendingPathComponent("cases.json")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]

        func runCase(_ group: String, specs: [TrackSpec], noiseSeed: UInt64? = nil) async throws {
            let id = group + "-" + specs.map(\.phrase.id).joined(separator: "-")
            let tracks = try specs.map { try Track(spec: $0, directory: fixtures, noiseSeed: noiseSeed) }
            let result = try await runScenario(id: id, group: group, tracks: tracks, models: models)
            results.append(result)
            try encoder.encode(results).write(to: evidence, options: .atomic)
            let labels = result.trials.map { "\($0.expected)=\($0.classified)" }.joined(separator: " ")
            FileHandle.standardError.write(Data("\(id): \(labels)\n".utf8))
        }

        for index in 1...20 {
            for language in languages {
                try await runCase("clean", specs: [TrackSpec(phrase: phrase(language, index), source: .microphone)])
            }
        }
        for index in [2, 8, 16] {
            for (languageIndex, language) in languages.enumerated() {
                try await runCase("noise", specs: [TrackSpec(phrase: phrase(language, index), source: .microphone)],
                                  noiseSeed: UInt64(1 + index * languages.count + languageIndex))
            }
        }
        for (index, language) in languages.enumerated() {
            let other = languages[(index + 1) % languages.count]
            try await runCase("overlap", specs: [
                TrackSpec(phrase: phrase(language, 7), source: .desktop),
                TrackSpec(phrase: phrase(other, 18), source: .microphone, offsetFrames: Track.rate * 6 / 25)
            ])
        }
        let passed = summarize(results)
        if results.contains(where: { !$0.infrastructureOK }) { exit(1) }
        if !passed { exit(2) }
    }
}
