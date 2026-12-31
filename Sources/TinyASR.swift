import CTinyASR
import Foundation
import NaturalLanguage

struct PCMChunk: Sendable {
    let source: AudioSource
    let rate: Double
    let pts: Double
    let samples: [Float]
}

final class TinyASRModel: @unchecked Sendable {
    fileprivate let handle: OpaquePointer
    let language: MeetingLanguage
    fileprivate let detector: TinySpeechDetector

    init(language: MeetingLanguage, directory: URL, detector: TinySpeechDetector? = nil) throws {
        self.language = language
        self.detector = try detector ?? TinySpeechDetector(directory: directory)
        let asr = directory.appendingPathComponent(language.modelFilename)
        let vad = directory.appendingPathComponent("silero_vad.onnx")
        var error = [CChar](repeating: 0, count: 1024)
        guard let handle = tinyasr_load_file(asr.path, vad.path, &error, error.count) else {
            throw CaptureIssue(ui("TinyASR cannot open the \(language.label) model. \(String(cString: error))", "TinyASR không mở được model \(language.label). \(String(cString: error))"))
        }
        self.handle = handle
        tinyasr_set_threads(handle, 2)
    }

    deinit { tinyasr_free(handle) }

    // A streaming commit can jump over a quiet interjection between louder
    // speakers. Recheck only voiced, unclaimed audio between two timed words.
    fileprivate func words(inGap samples: ArraySlice<Float>, startingAt start: Double) -> [ASREvent.Word] {
        let audio = Array(samples)
        guard detector.hasSpeech(audio) else { return [] }
        var error = [CChar](repeating: 0, count: 256)
        guard let file = tinyasr_file_new(handle, language.rawValue, 0, &error, error.count) else { return [] }
        defer { tinyasr_file_free(file) }
        let lead = 2_560
        let padded = [Float](repeating: 0, count: lead) + audio + [Float](repeating: 0, count: 4_800)
        padded.withUnsafeBufferPointer { tinyasr_file_push(file, $0.baseAddress, $0.count) }
        tinyasr_file_finish(file)
        var words: [ASREvent.Word] = []
        let offset = Double(lead) / 16_000
        let duration = Double(samples.count) / 16_000
        while let response = tinyasr_file_next(file) {
            guard let chunk = try? JSONDecoder().decode([ASREvent.Word].self, from: Data(String(cString: response).utf8))
            else { return [] }
            for word in chunk {
                let from = max(0, word.start - offset)
                let to = min(duration, word.end - offset)
                if to > from {
                    words.append(.init(text: word.text, start: start + from, end: start + to, join: word.join))
                }
            }
        }
        return words
    }
}

enum TranscriptModels: Sendable {
    case manual(TinyASRModel)
    case automatic(TinyAutomaticRecognizer)

    init(mode: MeetingLanguageMode, directory: URL) throws {
        if let language = mode.fixedLanguage {
            self = .manual(try TinyASRModel(language: language, directory: directory))
        } else {
            self = .automatic(try TinyAutomaticRecognizer(directory: directory))
        }
    }

    fileprivate var detector: TinySpeechDetector {
        switch self {
        case .manual(let model): return model.detector
        case .automatic(let recognizer): return recognizer.detector
        }
    }

    var manualLanguage: MeetingLanguage? {
        if case .manual(let model) = self { return model.language }
        if case .automatic(let recognizer) = self, recognizer.detector.enabled.count == 1 {
            return recognizer.detector.enabled.first
        }
        return nil
    }

    func model(for language: MeetingLanguage) throws -> TinyASRModel {
        switch self {
        case .manual(let model) where model.language == language:
            return model
        case .automatic(let recognizer):
            if let model = try recognizer.model(for: language) { return model }
        default:
            break
        }
        throw CaptureIssue(ui("TinyASR has not loaded the \(language.label) model.", "TinyASR chưa tải model \(language.label)."))
    }
}

final class TinySpeechDetector: @unchecked Sendable {
    let enabled: [MeetingLanguage]
    private let candidates: String
    private let handle: OpaquePointer

    init(directory: URL) throws {
        enabled = SpeechCatalog.shared.active(in: directory)
        guard !enabled.isEmpty else { throw CaptureIssue(ui("Download or enable a speech language first.", "Hãy tải hoặc bật một ngôn ngữ trước.")) }
        candidates = enabled.map(\.rawValue).joined(separator: ",")
        let data = try Data(contentsOf: directory.appendingPathComponent("tinylid.bin"))
        let vad = try Data(contentsOf: directory.appendingPathComponent("silero_vad.onnx"))
        guard let handle = data.withUnsafeBytes({
            tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }) else { throw CaptureIssue(ui("Cannot open TinyLID.", "Không mở được model nhận diện ngôn ngữ TinyLID.")) }
        let result = vad.withUnsafeBytes {
            tinylid_set_vad(handle, $0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        guard result == 0 else {
            tinylid_free(handle)
            throw CaptureIssue(ui("Cannot load the voice activity detector.", "Không mở được bộ phát hiện giọng nói cho TinyLID."))
        }
        tinylid_set_threads(handle, 2)
        self.handle = handle
    }

    deinit { tinylid_free(handle) }

    func hasSpeech(_ samples: [Float]) -> Bool {
        var output = [Float](repeating: 0, count: samples.count)
        return samples.withUnsafeBufferPointer { input in
            output.withUnsafeMutableBufferPointer {
                tinylid_speech(handle, input.baseAddress, input.count, $0.baseAddress) > 0
            }
        }
    }

    func detect(_ samples: [Float]) throws -> (language: MeetingLanguage, probability: Float)? {
        var code = [CChar](repeating: 0, count: 32)
        var probability: Float = 0
        let result = samples.withUnsafeBufferPointer {
            tinylid_detect(handle, $0.baseAddress, $0.count, candidates, &code, code.count, &probability)
        }
        if result == 0 { return nil }
        guard result == 1, let language = MeetingLanguage(rawValue: String(cString: code)) else {
            throw CaptureIssue(ui("Could not identify the spoken language.", "Không nhận diện được ngôn ngữ của đoạn nói."))
        }
        return (language, probability)
    }

    // TinyLID's speech filter discards stretches below 250 ms. Use its raw
    // classifier only for bounded candidates that the live gate retained.
    func detectBriefSpeech(_ samples: [Float]) -> MeetingLanguage? {
        guard let probabilities = probabilities(samples[...]) else { return nil }
        var restricted = [Float](repeating: 0, count: probabilities.count)
        guard tinylid_restrict(handle, probabilities, candidates, &restricted) == 0 else { return nil }
        return restricted.indices.compactMap { index -> (MeetingLanguage, Float)? in
            guard let code = tinylid_language(handle, UInt32(index)),
                  let language = MeetingLanguage(rawValue: String(cString: code)), enabled.contains(language) else { return nil }
            return (language, restricted[index])
        }.max { $0.1 < $1.1 }?.0
    }

    fileprivate func supports(_ language: MeetingLanguage, in audio: ArraySlice<Float>) -> Bool {
        var speech = [Float](repeating: 0, count: audio.count)
        let count = audio.withUnsafeBufferPointer { input in
            tinylid_speech(handle, input.baseAddress, input.count, &speech)
        }
        guard count >= 16_000, let full = probabilities(speech.prefix(Int(count))),
              let strongest = full.max() else { return false }
        let supported = full.indices.compactMap { index -> (MeetingLanguage, Float)? in
            guard let code = tinylid_language(handle, UInt32(index)),
                  let language = MeetingLanguage(rawValue: String(cString: code)), enabled.contains(language) else { return nil }
            return (language, full[index])
        }
        guard let candidate = supported.first(where: { $0.0 == language })?.1 else { return false }
        let alternative = supported.filter { $0.0 != language }.map(\.1).max() ?? 0
        // Reject a competing supported language or a dominant out-of-set class.
        return candidate > 2 * alternative && candidate >= 0.5 * strongest
    }

    private func probabilities(_ samples: ArraySlice<Float>) -> [Float]? {
        var values = [Float](repeating: 0, count: Int(tinylid_num_languages(handle)))
        let status = samples.withUnsafeBufferPointer {
            tinylid_predict_parallel(handle, $0.baseAddress, $0.count, 16_000, 0, &values)
        }
        return status == 0 ? values : nil
    }
}

enum FinalTranscriptLanguage {
    static func agrees(_ text: String, with language: MeetingLanguage) -> Bool {
        let letters = text.lowercased().filter(\.isLetter)
        guard letters.count >= 16, Set(letters).count >= 8 else { return false }
        if language != .japanese && language != .chinese && language != .cantonese {
            let words = text.lowercased().split { !$0.isLetter }
            guard Set(words).count >= 4 else { return false }
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 1)
        if language == .chinese { return (hypotheses[.simplifiedChinese] ?? hypotheses[.traditionalChinese] ?? 0) >= 0.95 }
        return (hypotheses[NLLanguage(rawValue: language.rawValue)] ?? 0) >= 0.95
    }
}

final class TinyAutomaticRecognizer: @unchecked Sendable {
    fileprivate let detector: TinySpeechDetector
    private let directory: URL
    private let lock = NSLock()
    private var models: [MeetingLanguage: TinyASRModel] = [:]

    init(directory: URL) throws {
        self.directory = directory
        detector = try TinySpeechDetector(directory: directory)
    }

    func model(for language: MeetingLanguage) throws -> TinyASRModel? {
        guard detector.enabled.contains(language) else { return nil }
        return try lock.withLock {
            if let model = models[language] { return model }
            let model = try TinyASRModel(language: language, directory: directory, detector: detector)
            models[language] = model
            return model
        }
    }
}

struct ASREvent: Decodable {
    struct Word: Decodable {
        let text: String
        let start: Double
        let end: Double
        let join: Bool?
    }

    let type: String
    var words: [Word]? = nil
    var open: [Word]? = nil
    var tail: [Word]? = nil
    var at: Double? = nil
    var p: Double? = nil

    // Low-CPU TinyASR reports EOU only at its later silence check, after
    // resumed speech has had the opportunity to cancel the initial pause.
    static func completesUtterance(_ events: [ASREvent]) -> Bool {
        var candidate = false
        var committed = false
        var emptyPartial = false
        for event in events {
            switch event.type {
            case "eou":
                candidate = (event.p ?? 0) > 0.5
                committed = false
                emptyPartial = false
            case "commit" where candidate && event.words?.isEmpty == false:
                committed = true
            case "partial" where committed:
                emptyPartial = event.open?.isEmpty == true && event.tail?.isEmpty == true
            default:
                break
            }
        }
        return committed && emptyPartial
    }
}

// A streaming box filter averages the complete source interval for each 16 kHz sample.
// Carrying the fractional interval forward avoids drift for 44.1 kHz and short buffers.
private struct MonoResampler {
    let ratio: Double
    private var remaining: Double
    private var total: Double = 0

    init(rate: Double) {
        ratio = rate / 16_000
        remaining = ratio
    }

    mutating func convert(_ samples: [Float]) -> [Float] {
        if ratio == 1 { return samples }
        var output: [Float] = []
        output.reserveCapacity(Int(Double(samples.count) / ratio) + 1)
        for sample in samples {
            var available = 1.0
            while available > 0.000_000_001 {
                let weight = min(available, remaining)
                total += Double(sample) * weight
                available -= weight
                remaining -= weight
                if remaining <= 0.000_000_001 {
                    output.append(Float(total / ratio))
                    remaining = ratio
                    total = 0
                }
            }
        }
        return output
    }
}

private final class TinySourceSession {
    private let model: TinyASRModel
    private let handle: OpaquePointer

    init(model: TinyASRModel) throws {
        self.model = model
        var error = [CChar](repeating: 0, count: 1024)
        guard let handle = tinyasr_session_new(model.handle, model.language.rawValue, nil, 0, 1,
                                               &error, error.count) else {
            throw CaptureIssue(ui("Cannot start TinyASR. \(String(cString: error))", "TinyASR không khởi tạo được luồng. \(String(cString: error))"))
        }
        self.handle = handle
    }

    deinit { tinyasr_session_free(handle) }

    var language: MeetingLanguage { model.language }

    func push(_ samples: [Float]) throws -> [ASREvent] {
        try samples.withUnsafeBufferPointer { try events(tinyasr_session_push(handle, $0.baseAddress, $0.count)) }
    }

    func finish() throws -> [ASREvent] { try events(tinyasr_session_finish(handle)) }

    private func events(_ pointer: UnsafePointer<CChar>?) throws -> [ASREvent] {
        guard let pointer else { return [] }
        return try JSONDecoder().decode([ASREvent].self, from: Data(String(cString: pointer).utf8))
    }
}

struct ASRBacklog: Hashable, Sendable {
    let source: AudioSource
    let start: Double
    let end: Double
    var recognitionMode: MeetingLanguageMode?
}

struct PCMTranscription: Sendable {
    var segments: [Segment] = []
    var uncertainSegments: Set<UUID> = []
}

struct TranscriptBatch {
    var segments: [Segment] = []
    var issue: String?
    var pendingStarts: [AudioSource: Double] = [:]
    var previews: [LiveUtterance] = []
    var processedThrough: [AudioSource: Double] = [:]
    var uncertainSegments: Set<UUID> = []
    var backlog: [ASRBacklog] = []
}

// Samples and timestamps are owned by the source queue throughout a turn.
private final class StreamingSource {
    private static let rate = 16_000.0
    private static let block = 320
    // Browser audio can mix speech with sustained background noise. Keep enough
    // context for Silero to recognize the voice and retain its onset for ASR.
    private static let shortVADWindow = 7_680
    let vadWindow: Int
    private static let vadStride = 1_280
    // At 16 kHz, wait for 700 ms of detected quiet for a brief reply or
    // a native end-of-utterance hint, otherwise wait 800 ms.
    private static let shortPause = 11_200
    private static let pause = 12_800
    private static let offlinePassAt = 8_000
    private static let firstDetection = 12_800
    private static let retryDetection = 12_800
    private static let splitAfter = 240_000
    private static let forceSplit = 304_000
    private static let confident = LiveUtterance.minimumLanguageConfidence
    private static let briefMaximum = 5_120

    private struct BriefCandidate {
        let start: Double
        let preRoll: [Float]
        var samples: [Float] = []
        var activeFrames = 0
        var strong = false
        var quiet = 0
        var tooLong = false
        var interrupted = false
    }

    private struct Turn {
        var line: LiveUtterance
        var samples: [Float]
        var voiced = 0
        var quiet = 0
        var lowEnergyFrames = 0
        var checkedAt = 0
        var probability: Float = 0
        var decoder: TinySourceSession?
        var firstWord: Double?
        var lastWord: Double?
        var timedWords: [ASREvent.Word] = []
        var endSuggested = false
        var ungated = false
        var tracksBrief = false
        var leadingFrames = 0
        var briefOpen: [ASREvent.Word] = []
        var vietnamesePass: Gipformer.Request?
        var livePass: Gipformer.Request?
        var liveSubmittedAt = 0
        var liveText: String?
        var liveRevision = 0

        mutating func setLiveText(_ text: String?) {
            guard liveText != text else { return }
            liveText = text
            line.revision += 1
            liveRevision = line.revision
        }
    }

    private let source: AudioSource
    private let models: TranscriptModels
    private let gipformer: Gipformer?
    private(set) var fixed: MeetingLanguage?
    private let origin: Double
    private let exact: Bool
    private var inputRate: Double?
    private var resampler: MonoResampler?
    private var nextFrameTime = 0.0
    private var remainder: [Float] = []
    private var preRoll: [Float] = []
    private var vadFrames: [Float] = []
    private var untilVAD = StreamingSource.vadStride
    private(set) var hasSpeech = false
    private var brief: BriefCandidate?
    private var turn: Turn?
    private var result = PCMTranscription()
    private var lastCommitEnd: Double
    private(set) var lastSampleEnd: Double?

    init(source: AudioSource, models: TranscriptModels, fixed: MeetingLanguage?, origin: Double, after: Double = 0,
         exact: Bool = false, gipformer: Gipformer? = nil) {
        self.source = source
        vadWindow = source == .desktop ? 16_384 : Self.shortVADWindow
        self.models = models
        self.gipformer = gipformer
        self.fixed = fixed
        self.origin = origin
        self.exact = exact
        lastCommitEnd = after
    }

    var preview: LiveUtterance? {
        guard let current = turn else { return nil }
        var line = current.line
        if let text = current.liveText {
            line.committed = []
            line.open = [text]
            line.tail = []
            // Hidden TinyASR updates must not restart translation of the same text.
            line.revision = current.liveRevision
        }
        return line
    }

    // Only the live runner requests previews. Each request belongs to one
    // turn, so a late result cannot replace a finalized or corrected line.
    func updateVietnamesePreview() {
        guard let gipformer, var current = turn, current.line.language == .vietnamese,
              !current.line.languageIsUncertain else { return }
        let elapsed = current.samples.count - current.liveSubmittedAt
        if let pass = current.livePass, pass.isReady {
            current.livePass = nil
            current.setLiveText(elapsed < 16_000 ? pass.result() : nil)
        } else if elapsed >= 16_000 {
            current.setLiveText(nil)
        }
        if elapsed >= 8_000, current.livePass == nil, current.vietnamesePass == nil {
            current.livePass = gipformer.submit(current.samples[...])
            current.liveSubmittedAt = current.samples.count
            if current.livePass == nil { current.setLiveText(nil) }
        }
        turn = current
    }
    var processedThrough: Double? { lastSampleEnd.map { max(0, $0 - origin) } }

    func selectLanguage(_ language: MeetingLanguage?) throws {
        guard fixed != language else { return }
        // Pin an open Auto turn using the audio already buffered for this source.
        // Finishing it first would save the previous guess and split the sentence.
        if fixed == nil, language != nil {
            fixed = language
            if var current = turn {
                turn = nil
                current.briefOpen.removeAll()
                try updateDecoder(&current, newFrames: [], finishing: false)
                turn = current
            }
        } else {
            defer { fixed = language }
            try finish()
        }
    }

    func drain() -> PCMTranscription {
        defer { result = PCMTranscription() }
        return result
    }

    func push(_ chunk: PCMChunk, discontinuity: Bool = false) throws {
        // The first admitted buffer after a drop consumes the boundary even
        // when it contains no new samples.
        if discontinuity { try finish() }
        var samples = chunk.samples
        var pts = chunk.pts
        if let last = lastSampleEnd {
            let end = pts + Double(samples.count) / chunk.rate
            guard end > last else { return }
            if pts < last - 0.002 {
                let trim = Int(((last - pts) * chunk.rate).rounded(.up))
                guard trim < samples.count else { return }
                samples.removeFirst(trim)
                pts += Double(trim) / chunk.rate
            }
            if inputRate != chunk.rate || pts - last > 0.025 { try finish() }
        }
        if resampler == nil {
            inputRate = chunk.rate
            resampler = MonoResampler(rate: chunk.rate)
            nextFrameTime = pts - origin
        }
        guard let frames = resampler?.convert(samples) else { return }
        lastSampleEnd = pts + Double(samples.count) / chunk.rate

        let available = remainder + frames
        let limit = available.count - available.count % Self.block
        remainder = Array(available.suffix(from: limit))
        for offset in stride(from: 0, to: limit, by: Self.block) {
            defer { nextFrameTime += Double(Self.block) / Self.rate }
            do { try consume(Array(available[offset..<(offset + Self.block)])) }
            catch {
                resampler = nil
                remainder.removeAll(keepingCapacity: true)
                resetVAD()
                throw error
            }
        }
    }

    func finish() throws {
        guard resampler != nil else { return }
        defer {
            turn = nil
            resampler = nil
            remainder.removeAll(keepingCapacity: true)
            resetVAD()
        }
        if !remainder.isEmpty { try consume(remainder) }
        try finishAtBoundary()
    }

    private func consume(_ frames: [Float]) throws {
        if !exact {
            if turn == nil || turn?.tracksBrief == true { observeBrief(frames) }
            vadFrames.append(contentsOf: frames)
            untilVAD -= frames.count
            if untilVAD <= 0 {
                vadFrames = Array(vadFrames.suffix(vadWindow))
                // At a quiet endpoint, older speech in the long window would
                // keep a finished caption open. Use the original short gate there.
                let recent = vadFrames.suffix(Self.vadStride)
                if source == .desktop, let turn, turn.voiced >= Self.shortVADWindow,
                   recent.allSatisfy({ $0 == 0 }) {
                    hasSpeech = false
                } else if vadFrames.count > Self.shortVADWindow,
                   recent.reduce(Float.zero, { $0 + $1 * $1 }) < Float(recent.count) * 0.004 * 0.004 {
                    hasSpeech = models.detector.hasSpeech(Array(vadFrames.suffix(Self.shortVADWindow)))
                } else {
                    hasSpeech = models.detector.hasSpeech(vadFrames)
                }
                untilVAD += Self.vadStride
            }
        }
        guard var current = turn ?? (exact || hasSpeech ? makeTurn() : nil) else {
            if let brief, brief.quiet >= Self.pause {
                // A brief onset that never opened a VAD turn uses the same
                // quiet duration as the normal endpoint.
                try finishAtBoundary()
                resetVAD()
            } else {
                // A short onset may not trigger Silero until speech resumes. Keep
                // that onset through one quiet interval and one VAD window.
                let limit = brief?.interrupted == true
                    ? Self.briefMaximum + Self.pause + vadWindow + Self.vadStride
                    : vadWindow
                preRoll = Array((preRoll + frames).suffix(limit))
            }
            return
        }
        if hasSpeech && current.quiet > 0 { brief = nil }
        current.tracksBrief = brief?.tooLong == false
        if !current.tracksBrief { brief = nil }
        turn = nil
        current.samples.append(contentsOf: frames)
        current.line.end = max(current.line.start, nextFrameTime + Double(frames.count) / Self.rate)
        current.quiet = hasSpeech ? 0 : current.quiet + frames.count
        if !exact, source == .microphone {
            let power = frames.reduce(Float.zero) { $0 + $1 * $1 }
            current.lowEnergyFrames = power <= Float(frames.count) * 0.009 * 0.009
                ? current.lowEnergyFrames + frames.count : 0
        }
        if hasSpeech {
            current.voiced += frames.count
            current.endSuggested = false
        }
        try updateDecoder(&current, newFrames: frames, finishing: false)
        // Start the offline pass while TinyASR is still streaming the pause.
        // Even a quiet new syllable invalidates this speculative result.
        if let gipformer, !exact, current.line.language == .vietnamese {
            if current.vietnamesePass != nil && (hasSpeech || frames.contains { abs($0) > 0.003 }) {
                current.vietnamesePass = nil
            }
            if current.quiet == Self.offlinePassAt {
                current.vietnamesePass = gipformer.submit(current.samples[...])
            }
        }
        turn = current

        let ended = !exact && shouldEnd(current)
        if !ended, !exact, source == .desktop, current.samples.count >= Self.splitAfter,
           current.line.language == .vietnamese, gipformer != nil {
            // Keep decoding through speech. A 23 s ceiling leaves headroom
            // for Gipformer's 25 s input limit on continuous audio.
            if current.samples.count >= 23 * 16_000 || vietnamesePause(in: current.samples) {
                try finishTurn()
                turn = Turn(line: makeLine(start: current.line.end, end: current.line.end), samples: [])
            }
            return
        }
        if current.samples.count >= Self.forceSplit || ended {
            if current.endSuggested {
                try finishTurn()
            } else {
                try finishAtBoundary()
            }
            // The trailing VAD window still contains the speech just finalized.
            resetVAD()
        } else if !exact && current.samples.count >= Self.splitAfter, let boundary = current.lastWord {
            let cut = Int((boundary * Self.rate).rounded(.up))
            if cut >= Int(13.5 * Self.rate), cut <= current.samples.count {
                // The suffix belongs to the next turn, even if a full pass was in flight.
                let pass = current.line.language == .vietnamese ? gipformer?.submit(current.samples[..<cut]) : nil
                emit(current, vietnamesePass: pass, frameCount: cut)
                let rest = Array(current.samples.dropFirst(cut))
                if !rest.isEmpty {
                    let start = current.line.end - Double(rest.count) / Self.rate
                    var next = Turn(line: makeLine(start: start, end: current.line.end), samples: rest)
                    next.quiet = min(current.quiet, rest.count)
                    next.voiced = rest.count - next.quiet
                    turn = next
                } else {
                    turn = nil
                }
            }
        }
    }

    private func vietnamesePause(in samples: [Float]) -> Bool {
        // Compare the last 200 ms with the preceding 800 ms, once per VAD stride.
        let pauseFrames = 3_200
        let contextFrames = 12_800
        guard samples.count % Self.vadStride < Self.block else { return false }
        let recent = samples.suffix(pauseFrames)
        let context = samples.dropLast(pauseFrames).suffix(contextFrames)
        let quietPower = recent.reduce(Float.zero) { $0 + $1 * $1 } / Float(recent.count)
        let speechPower = context.reduce(Float.zero) { $0 + $1 * $1 } / Float(context.count)
        return quietPower <= 0.035 * 0.035 && quietPower < speechPower * 0.063
    }

    private func shouldEnd(_ current: Turn) -> Bool {
        // Leave room for Vietnamese speakers to resume after an 800 ms pause.
        let vietnameseMic = source == .microphone && current.line.language == .vietnamese && gipformer != nil
        let limit = vietnameseMic ? Int(Self.rate * 0.95)
            : (current.endSuggested || current.tracksBrief ? Self.shortPause : Self.pause)
        // A trailing analysis window can still contain the previous syllable.
        // Count the low-level PCM already inside it once VAD confirms quiet.
        if source == .microphone, current.quiet >= 3 * Self.vadStride && current.lowEnergyFrames >= limit {
            return true
        }
        guard current.quiet >= limit else { return false }
        // Silero needs several frames to confirm resumed speech. A rise above
        // the noise floor buys it one more window, so a new syllable isn't
        // split between two turns. Steady background noise can't hold a line.
        guard current.quiet < limit + Self.shortVADWindow else { return true }
        let gap = current.samples.suffix(current.quiet)
        let window = 3 * Self.vadStride
        let baseline = gap.prefix(window).reduce(Float.zero) { $0 + $1 * $1 }
        let recent = gap.suffix(window).reduce(Float.zero) { $0 + $1 * $1 }
        return recent <= max(4 * baseline, Float(window) * 0.004 * 0.004)
    }

    private func finishAtBoundary() throws {
        // A quiet sentence can have only one loud syllable. Prefer the full
        // VAD turn over a shorter energy-based candidate when both exist.
        let line = turn?.line
        let count = result.segments.count
        try finishTurn()
        if result.segments.count == count { try finishBrief(reusing: line) }
    }

    private func resetVAD() {
        preRoll.removeAll(keepingCapacity: true)
        vadFrames.removeAll(keepingCapacity: true)
        untilVAD = Self.vadStride
        hasSpeech = false
        brief = nil
    }

    private func observeBrief(_ frames: [Float]) {
        let energy = frames.reduce(Float.zero) { $0 + $1 * $1 }
        let strong = energy >= Float(frames.count) * 0.018 * 0.018
        let quietMic = source == .microphone && (fixed ?? models.manualLanguage) != nil
        let active = strong || (quietMic && energy >= Float(frames.count) * 0.006 * 0.006)
        if brief == nil && active {
            brief = BriefCandidate(start: nextFrameTime, preRoll: Array(preRoll.suffix(Self.vadStride)))
        }
        guard var candidate = brief else { return }
        candidate.quiet = active ? 0 : candidate.quiet + frames.count
        if active { candidate.activeFrames += frames.count }
        candidate.strong = candidate.strong || strong
        if !candidate.tooLong {
            if candidate.quiet >= Self.vadStride { candidate.interrupted = true }
            candidate.samples += frames
            if candidate.samples.count - candidate.quiet > Self.briefMaximum {
                candidate.tooLong = true
                candidate.samples = []
            }
        }
        brief = candidate
    }

    private func finishBrief(reusing previous: LiveUtterance?) throws {
        guard let candidate = brief else { return }
        brief = nil
        // Require at least 80 ms of signal at the quieter mic threshold.
        guard !candidate.tooLong, candidate.strong || candidate.activeFrames >= Self.vadStride else { return }
        let useful = Array(candidate.samples.dropLast(candidate.quiet))
        guard useful.count >= Self.block * 2 else { return }
        let input = candidate.preRoll + useful
        guard let language = fixed ?? models.manualLanguage ?? models.detector.detectBriefSpeech(input) else { return }
        let lead = 2_400
        let end = candidate.start + Double(useful.count) / Self.rate
        let start = candidate.start - Double(lead + candidate.preRoll.count) / Self.rate
        var line = previous ?? makeLine(start: start, end: end)
        line.end = max(line.start, end)
        line.committed = []
        line.open = []
        line.tail = []
        var current = Turn(line: line,
                           samples: [Float](repeating: 0, count: lead) + input, ungated: true, leadingFrames: lead)
        current.line.setLanguage(language, uncertain: fixed == nil && models.manualLanguage == nil)
        current.probability = current.line.languageIsUncertain ? 0 : 1
        turn = current
        try finishTurn()
    }

    private func makeLine(start: Double, end: Double) -> LiveUtterance {
        let start = max(lastCommitEnd, start)
        return LiveUtterance(source: source, start: start, end: max(start, end))
    }

    private func makeTurn() -> Turn {
        let lead = max(preRoll.count, 2_400, min(vadWindow, preRoll.count + Self.vadStride))
        let start = nextFrameTime - Double(lead) / Self.rate
        let line = makeLine(start: start, end: nextFrameTime)
        let padding = lead - preRoll.count
        let initial = [Float](repeating: 0, count: padding) + preRoll
        preRoll.removeAll(keepingCapacity: true)
        return Turn(line: line, samples: initial, leadingFrames: padding)
    }

    private func updateDecoder(_ current: inout Turn, newFrames: [Float], finishing: Bool) throws {
        var selection = fixed ?? models.manualLanguage
        var uncertain = false
        if current.ungated {
            selection = current.line.language
            uncertain = current.line.languageIsUncertain
        }
        if selection != nil && !uncertain { current.probability = 1 }
        if selection == nil {
            selection = current.line.language
            uncertain = current.line.languageIsUncertain
            let due = current.voiced >= Self.firstDetection &&
                (current.checkedAt == 0 || current.voiced - current.checkedAt >= Self.retryDetection)
            let needsFinalCheck = finishing && (selection == nil || uncertain) &&
                (current.checkedAt < current.voiced || selection == nil)
            if (due && (uncertain || current.checkedAt < 2 * Self.firstDetection)) || needsFinalCheck {
                current.checkedAt = current.voiced
                if let prediction = try models.detector.detect(current.samples) {
                    let stable = current.probability >= Self.confident
                    let canSwitch = !stable || prediction.probability >= max(0.9, current.probability + 0.05)
                    if prediction.language == selection || canSwitch {
                        current.probability = prediction.probability
                        uncertain = prediction.probability < Self.confident
                        if prediction.probability >= 0.50 || finishing || selection != nil {
                            selection = prediction.language
                        }
                    }
                }
            }
        }
        guard let selection else { return }
        current.line.setLanguage(selection, uncertain: uncertain)
        if current.decoder == nil || current.decoder?.language != selection {
            current.vietnamesePass = nil
            current.livePass = nil
            current.liveSubmittedAt = 0
            current.setLiveText(nil)
            if selection == .vietnamese { gipformer?.prepare() }
            current.timedWords.removeAll()
            current.firstWord = nil
            current.lastWord = nil
            current.endSuggested = false
            current.decoder = try TinySourceSession(model: models.model(for: selection))
            if let decoder = current.decoder {
                apply(try decoder.push(current.samples), to: &current, language: selection)
            }
        } else if !newFrames.isEmpty, let decoder = current.decoder {
            let events = try decoder.push(newFrames)
            if ASREvent.completesUtterance(events) { current.endSuggested = true }
            apply(events, to: &current, language: selection)
        }
    }

    private func apply(_ events: [ASREvent], to current: inout Turn, language: MeetingLanguage) {
        for var event in events {
            switch event.type {
            case "commit", "replace":
                guard let first = event.words?.first, let last = event.words?.last else { continue }
                if source == .desktop, !exact, let words = event.words {
                    if event.type == "replace" { current.timedWords.removeAll() }
                    if !current.line.languageIsUncertain, language != .vietnamese {
                        event.words = fillingSpeechGaps(in: words, turn: current, language: language)
                    }
                    current.timedWords += event.words ?? words
                }
                if current.firstWord == nil || event.type == "replace" { current.firstWord = first.start }
                current.lastWord = last.end
            case "partial":
                if let end = current.lastWord {
                    event.open = event.open?.filter { $0.end > end }
                    event.tail = event.tail?.filter { $0.end > end }
                }
                if needsBriefContext(current), let words = event.open, !words.isEmpty {
                    current.briefOpen = words
                }
            default:
                break
            }
            current.line.apply(event, language: language)
        }
    }

    private func fillingSpeechGaps(in words: [ASREvent.Word], turn: Turn, language: MeetingLanguage) -> [ASREvent.Word] {
        var result: [ASREvent.Word] = []
        var previousEnd = turn.timedWords.last?.end
        for word in words {
            if let end = previousEnd, end >= 0, (1...8).contains(word.start - end),
               word.start <= Double(turn.samples.count) / Self.rate,
               let model = try? models.model(for: language) {
                let from = Int((end * Self.rate).rounded(.up))
                let to = Int((word.start * Self.rate).rounded(.down))
                result += model.words(inGap: turn.samples[from..<to], startingAt: end)
            }
            result.append(word)
            previousEnd = word.end
        }
        return result
    }

    private func finishTurn() throws {
        guard var current = turn else { return }
        turn = nil
        try updateDecoder(&current, newFrames: [], finishing: true)
        let pass = current.line.language == .vietnamese
            ? current.vietnamesePass ?? gipformer?.submit(current.samples[...]) : nil
        if let decoder = current.decoder, let language = current.line.language {
            if needsBriefContext(current) {
                // Give the native decoder trailing context without extending the PCM interval.
                apply(try decoder.push([Float](repeating: 0, count: 5_760)), to: &current, language: language)
            }
            apply(try decoder.finish(), to: &current, language: language)
            if needsBriefContext(current) && current.line.committed.isEmpty {
                // A full-context open result can disappear on the final native
                // pass for brief speech. Use only words timed over original PCM.
                let start = Double(current.leadingFrames) / Self.rate
                let end = Double(current.samples.count) / Self.rate
                let words = current.briefOpen.filter { $0.end > start && $0.start < end }
                apply([ASREvent(type: "commit", words: words)], to: &current, language: language)
            }
        }
        emit(current, vietnamesePass: pass, frameCount: current.samples.count)
    }

    private func needsBriefContext(_ turn: Turn) -> Bool {
        turn.ungated || (exact && turn.samples.count - turn.leadingFrames < 4_000)
    }

    private func emit(_ current: Turn, vietnamesePass: Gipformer.Request?, frameCount: Int) {
        // Keep question and response in separate rows even when the next
        // speaker takes over without a VAD-length pause. Preserve decoder context.
        guard source == .desktop, !exact, !current.ungated, vietnamesePass == nil,
              let language = current.line.language, current.samples.count >= 6 * 16_000 else {
            appendSegment(current, vietnamesePass: vietnamesePass, frameCount: frameCount)
            return
        }
        var first = current.timedWords.startIndex
        var part = current
        for index in current.timedWords.indices.dropLast() {
            let word = current.timedWords[index]
            guard let mark = word.text.last, "?？!！".contains(mark) else { continue }
            let end = index + 1
            let words = Array(current.timedWords[first..<end])
            part.line.apply(ASREvent(type: "replace", words: words), language: language)
            part.firstWord = words.first?.start
            part.lastWord = word.end
            appendSegment(part, vietnamesePass: nil, frameCount: frameCount)
            part.line = makeLine(start: lastCommitEnd, end: current.line.end)
            part.line.setLanguage(language, uncertain: current.line.languageIsUncertain)
            first = end
        }
        if first > 0 {
            let words = Array(current.timedWords[first...])
            part.line.apply(ASREvent(type: "replace", words: words), language: language)
            part.firstWord = words.first?.start
        }
        part.lastWord = current.lastWord
        appendSegment(part, vietnamesePass: nil, frameCount: frameCount)
    }

    private func appendSegment(_ current: Turn, vietnamesePass: Gipformer.Request?, frameCount: Int) {
        let tiny = current.line.committed.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep the existing evidence requirement for sub-second energy-only
        // candidates. A VAD-confirmed utterance can survive an empty TinyASR pass.
        guard !tiny.isEmpty || (!current.ungated && current.voiced > 0) else { return }
        let text = vietnamesePass?.result() ?? tiny
        let first = current.firstWord ?? Double(current.leadingFrames) / Self.rate
        let last = current.lastWord ?? Double(min(frameCount, current.samples.count - current.quiet)) / Self.rate
        guard !text.isEmpty, first.isFinite, last.isFinite else { return }
        let base = current.line.end - Double(current.samples.count) / Self.rate
        let start = min(current.line.end, max(lastCommitEnd, base + first))
        // A desktop player can switch to digital silence abruptly. Decoder
        // timestamps for the last token can extend into that silent tail.
        var speechEnd = current.line.end
        if source == .desktop, current.samples.prefix(frameCount).last == 0,
           let lastSignal = current.samples.prefix(frameCount).lastIndex(where: { $0 != 0 }) {
            speechEnd = min(speechEnd, base + Double(lastSignal + 1) / Self.rate)
        }
        let end = max(start, min(speechEnd, base + last))
        lastCommitEnd = end
        let corroborated = current.line.languageIsUncertain && transcriptConfirms(current, text: text, first: first, last: last)
        result.segments.append(Segment(id: current.line.id, source: source, start: start, end: end,
                                       text: text, language: current.line.language,
                                       languageConfidence: current.probability, languageCorroborated: corroborated))
        if current.line.languageIsUncertain && !corroborated {
            result.uncertainSegments.insert(current.line.id)
        }
    }

    private func transcriptConfirms(_ turn: Turn, text: String, first: Double, last: Double) -> Bool {
        guard !turn.ungated, let language = turn.line.language, first >= 0, last - first >= 1,
              last <= Double(turn.samples.count) / Self.rate,
              FinalTranscriptLanguage.agrees(text, with: language) else { return false }
        // Check actual PCM around committed words, excluding unrelated audio beyond a bounded split.
        let start = max(turn.leadingFrames, Int((first * Self.rate).rounded(.down)) - 3_200)
        let end = min(turn.samples.count, Int((last * Self.rate).rounded(.up)) + 3_200)
        guard end > start else { return false }
        return models.detector.supports(language, in: turn.samples[start..<end])
    }
}

// Each source runs inference in order and publishes snapshots under one short lock.
// Capture gives audio to the recorder independently before submitting it to this runner.
final class TranscriptRunner: @unchecked Sendable {
    private final class Lane: @unchecked Sendable {
        let queue: DispatchQueue
        let capacity: DispatchSemaphore
        let stream: StreamingSource
        // These values are guarded by resultLock.
        var generation = 0
        var selectedLanguage: MeetingLanguage?
        var hasDroppedAudio = false
        var speechEnd: Double?
        var queuedStarts: [UUID: Double] = [:]
        var backlog: [ASRBacklog] = []

        init(source: AudioSource, stream: StreamingSource, capacity: Int) {
            queue = DispatchQueue(label: "meeting-trans.transcript.\(source.rawValue)", qos: .userInitiated)
            self.capacity = DispatchSemaphore(value: capacity)
            self.stream = stream
            selectedLanguage = stream.fixed
        }
    }

    private let resultLock = NSLock()
    private let recoveryQueue = DispatchQueue(label: "meeting-trans.transcript.recovery", qos: .utility)
    private let finishGroup = DispatchGroup()
    private let models: TranscriptModels
    private let gipformer: Gipformer?
    private let origin: Double
    private let lanes: [AudioSource: Lane]
    private var ready = PCMTranscription()
    private var previews: [AudioSource: LiveUtterance] = [:]
    private var openStarts: [AudioSource: Double] = [:]
    private var processedThrough: [AudioSource: Double] = [:]
    private var issue: String?
    private var closing = false

    init(models: TranscriptModels, origin: Double, fixedDesktopLanguage: MeetingLanguage? = nil,
         fixedMicrophoneLanguage: MeetingLanguage? = nil,
         queueCapacity: Int = 192, gipformer: Gipformer? = Gipformer.bundled()) {
        self.models = models
        self.gipformer = gipformer
        self.origin = origin
        lanes = Dictionary(uniqueKeysWithValues: AudioSource.allCases.map { source in
            let fixed = source == .desktop ? fixedDesktopLanguage : fixedMicrophoneLanguage
            let stream = StreamingSource(source: source, models: models, fixed: fixed, origin: origin,
                                         gipformer: gipformer)
            return (source, Lane(source: source, stream: stream, capacity: max(1, queueCapacity)))
        })
    }

    func receive(_ chunk: PCMChunk) {
        guard Self.valid(chunk), let lane = lanes[chunk.source] else { return }
        resultLock.lock()
        defer { resultLock.unlock() }
        guard !closing else { return }
        let source = chunk.source
        guard lane.capacity.wait(timeout: .now()) == .success else {
            let start = max(0, chunk.pts - origin)
            let end = max(start, chunk.pts - origin + Double(chunk.samples.count) / chunk.rate)
            if end > start {
                let mode = lane.selectedLanguage.flatMap { MeetingLanguageMode(rawValue: $0.rawValue) } ?? .automatic
                if let last = lane.backlog.last, last.recognitionMode == mode,
                   start <= last.end + 0.002, end >= last.start {
                    lane.backlog[lane.backlog.count - 1] = ASRBacklog(source: source, start: min(start, last.start),
                                                                   end: max(end, last.end), recognitionMode: mode)
                } else {
                    lane.backlog.append(ASRBacklog(source: source, start: start, end: end, recognitionMode: mode))
                }
            }
            if !lane.hasDroppedAudio { lane.generation += 1 }
            lane.hasDroppedAudio = true
            lane.speechEnd = nil
            previews[source] = nil
            issue = ui("TinyASR queue full. Some audio needs to be transcribed later.", "Hàng đợi TinyASR đầy. Một phần âm thanh cần được chép bù.")
            return
        }
        let generation = lane.generation
        let discontinuity = lane.hasDroppedAudio
        lane.hasDroppedAudio = false
        let id = UUID()
        lane.queuedStarts[id] = max(0, chunk.pts - origin - Double(lane.stream.vadWindow) / 16_000)
        lane.queue.async {
            self.run(lane, source: source, generation: generation, queuedID: id) {
                try lane.stream.push(chunk, discontinuity: discontinuity)
                lane.stream.updateVietnamesePreview()
            }
        }
    }

    func finish() async {
        await flush(closingSession: true)
    }

    func flush() async {
        await flush(closingSession: false)
    }

    private func flush(closingSession: Bool) async {
        await withCheckedContinuation { continuation in
            resultLock.lock()
            if !closing {
                closing = closingSession
                for (source, lane) in lanes {
                    let generation = lane.generation
                    lane.queue.async(group: finishGroup) {
                        self.run(lane, source: source, generation: generation) { try lane.stream.finish() }
                    }
                }
            }
            resultLock.unlock()
            finishGroup.notify(queue: .global()) { continuation.resume() }
        }
    }

    func selectLanguage(_ language: MeetingLanguage?, on source: AudioSource) {
        resultLock.lock()
        defer { resultLock.unlock() }
        guard !closing, let lane = lanes[source], lane.selectedLanguage != language else { return }
        lane.selectedLanguage = language
        lane.generation += 1
        previews[source] = nil
        let generation = lane.generation
        lane.queue.async {
            self.run(lane, source: source, generation: generation) {
                try lane.stream.selectLanguage(language)
            }
        }
    }

    func finishSource(_ source: AudioSource) {
        resultLock.lock()
        defer { resultLock.unlock() }
        guard !closing, let lane = lanes[source] else { return }
        lane.generation += 1
        lane.speechEnd = nil
        previews[source] = nil
        let generation = lane.generation
        lane.queue.async {
            self.run(lane, source: source, generation: generation) { try lane.stream.finish() }
        }
    }

    // Compare in the capture clock domain so delayed decoding cannot relight a silent input.
    func isSpeaking(_ source: AudioSource, at time: Double) -> Bool {
        resultLock.lock()
        defer { resultLock.unlock() }
        guard !closing, let end = lanes[source]?.speechEnd else { return false }
        return time - end < 0.45
    }

    func finalizeInactive(at hostTime: Double) {
        resultLock.lock()
        defer { resultLock.unlock() }
        guard !closing else { return }
        for (source, lane) in lanes where lane.capacity.wait(timeout: .now()) == .success {
            let generation = lane.generation
            lane.queue.async {
                defer { lane.capacity.signal() }
                guard let end = lane.stream.lastSampleEnd, hostTime - end >= 0.8 else { return }
                self.run(lane, source: source, generation: generation) { try lane.stream.finish() }
            }
        }
    }

    func drain() -> TranscriptBatch {
        resultLock.lock()
        defer { resultLock.unlock() }
        var pending = openStarts
        var backlog: [ASRBacklog] = []
        for (source, lane) in lanes {
            if let start = lane.queuedStarts.values.min() {
                pending[source] = min(start, pending[source] ?? .infinity)
            }
            backlog += lane.backlog
            lane.backlog.removeAll(keepingCapacity: true)
        }
        let result = TranscriptBatch(segments: ready.segments.sorted { $0.start < $1.start }, issue: issue,
                                     pendingStarts: pending, previews: previews.values.sorted { $0.start < $1.start },
                                     processedThrough: processedThrough, uncertainSegments: ready.uncertainSegments,
                                     backlog: backlog.sorted { $0.start < $1.start })
        ready = PCMTranscription()
        issue = nil
        return result
    }

    // PCM uses the runner's original clock. The caller supplies the decoded archive chunks
    // and persists the returned segments. The live lanes and their snapshots remain untouched.
    func retranscribe(_ chunks: [PCMChunk], in range: ASRBacklog,
                      language: MeetingLanguage? = nil) async throws -> PCMTranscription {
        let selected = resultLock.withLock { lanes[range.source]?.selectedLanguage }
        let fixed = language ?? (range.recognitionMode == nil ? selected : range.recognitionMode?.fixedLanguage)
        return try await withCheckedThrowingContinuation { continuation in
            recoveryQueue.async {
                continuation.resume(with: Result {
                    if let fixed { _ = try self.models.model(for: fixed) }
                    guard range.start.isFinite, range.end.isFinite, range.end > range.start else {
                        return PCMTranscription()
                    }
                    let stream = StreamingSource(source: range.source, models: self.models, fixed: fixed,
                                                 origin: self.origin, after: max(0, range.start), exact: language != nil,
                                                 gipformer: self.gipformer)
                    for chunk in chunks.sorted(by: { $0.pts < $1.pts }) where chunk.source == range.source {
                        if let clipped = self.clip(chunk, to: range) { try stream.push(clipped) }
                    }
                    try stream.finish()
                    return stream.drain()
                })
            }
        }
    }

    func correct(_ segment: Segment, from chunks: [PCMChunk], language: MeetingLanguage) async throws -> Segment {
        let range = ASRBacklog(source: segment.source, start: segment.start, end: segment.end)
        let result = try await retranscribe(chunks, in: range, language: language)
        guard !result.segments.isEmpty else { throw CaptureIssue(ui("Could not transcribe this recording again.", "Không chép lại được đoạn nói từ bản ghi.")) }
        let text = result.segments.map(\.text).joined(separator: language == .japanese || language == .chinese || language == .cantonese ? "" : " ")
        return Segment(id: segment.id, source: segment.source, start: segment.start, end: segment.end,
                       text: text, language: language, languageConfidence: 1)
    }

    private static func valid(_ chunk: PCMChunk) -> Bool {
        chunk.pts.isFinite && chunk.rate >= 8_000 && chunk.rate <= 384_000 && !chunk.samples.isEmpty
    }

    private func clip(_ chunk: PCMChunk, to range: ASRBacklog) -> PCMChunk? {
        guard Self.valid(chunk), range.start.isFinite, range.end.isFinite, range.end > range.start else { return nil }
        let count = Double(chunk.samples.count)
        let relative = chunk.pts - origin
        let first = Int(min(count, max(0, ((range.start - relative) * chunk.rate).rounded(.up))))
        let last = Int(min(count, max(0, ((range.end - relative) * chunk.rate).rounded(.down))))
        guard first < last else { return nil }
        return PCMChunk(source: chunk.source, rate: chunk.rate, pts: chunk.pts + Double(first) / chunk.rate,
                        samples: Array(chunk.samples[first..<last]))
    }

    private func run(_ lane: Lane, source: AudioSource, generation: Int, queuedID: UUID? = nil,
                     _ work: () throws -> Void) {
        var failure: String?
        do { try work() }
        catch { failure = error.localizedDescription }
        let batch = lane.stream.drain()
        resultLock.lock()
        defer { resultLock.unlock() }
        ready.segments.append(contentsOf: batch.segments)
        ready.uncertainSegments.formUnion(batch.uncertainSegments)
        processedThrough[source] = lane.stream.processedThrough
        openStarts[source] = lane.stream.preview?.start
        if let queuedID {
            lane.queuedStarts[queuedID] = nil
            lane.capacity.signal()
        }
        if generation == lane.generation && !lane.hasDroppedAudio {
            previews[source] = lane.stream.preview
            lane.speechEnd = failure == nil && lane.stream.hasSpeech ? lane.stream.lastSampleEnd : nil
        }
        if let failure { issue = failure }
    }
}
