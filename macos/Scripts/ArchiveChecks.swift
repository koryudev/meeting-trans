import AVFoundation
import Darwin
import Foundation
import os

@main
struct ArchiveChecks {
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try check(AudioArchive.chunkIndex(ms: 29_999) == 0, "First audio window")
        try check(AudioArchive.chunkIndex(ms: 30_000) == 1, "Rotate at 30 seconds")
        try await encoding(in: root.appendingPathComponent("encoding"))
        try await recovery(in: root.appendingPathComponent("recovery"))
        try await diskFull(in: root.appendingPathComponent("disk-full"))
        try await overload(in: root.appendingPathComponent("overload"))
        try await failedPrefix(in: root.appendingPathComponent("failed-prefix"))
        try await failedGapRollback(in: root.appendingPathComponent("failed-gap-rollback"))
    }

    private static func encoding(in folder: URL) async throws {
        let (store, meeting) = try fixture(in: folder)
        let archive = try AudioArchive(meetingID: meeting.id, store: store) { _ in }
        for source in AudioSource.allCases {
            let rate = source == .desktop ? 48_000.0 : 44_100.0
            let tone = source == .desktop ? 997.0 : 431.0
            let samples = signal(rate: rate, frequency: tone)
            try check(samples.count == Int(rate), "One second input")
            for second in 0..<29 {
                try archive.append(PCMChunk(source: source, rate: rate, pts: Double(second), samples: samples))
            }
            let half = Array(samples.prefix(samples.count / 2))
            try archive.append(PCMChunk(source: source, rate: rate, pts: 29, samples: half))
            try archive.append(PCMChunk(source: source, rate: rate, pts: 29.5, samples: samples))
            archive.receive(PCMChunk(source: source, rate: rate, pts: 30.5, samples: half))
        }
        try await archive.pause()
        for source in AudioSource.allCases {
            let tone = source == .desktop ? 997.0 : 431.0
            let otherTone = source == .desktop ? 431.0 : 997.0
            let rows = try store.audioChunks(meetingID: meeting.id, source: source)
            try check(rows.map(\.sequence) == [0, 1], "Two files for \(source)")
            try check(rows.map(\.startMS) == [0, 30_000] && rows.map(\.endMS) == [30_000, 31_000],
                      "Exact shared timeline bounds for \(source)")
            for (record, expectedSeconds) in zip(rows, [30.0, 1.0]) {
                try check(record.state == .ready, "Ready audio for \(source)")
                let file = try AVAudioFile(forReading: store.audioURL(for: record))
                try check(file.fileFormat.channelCount == 1 && file.fileFormat.sampleRate == 48_000,
                          "Mono 48 kHz AAC")
                try check(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC,
                          "AAC format")
                let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192)!
                try file.read(into: buffer)
                try check(tonePower(tone, in: buffer) > tonePower(otherTone, in: buffer) * 10,
                          "Decoded \(source) contains its own tone")
                try check(abs(Double(file.length) / file.fileFormat.sampleRate - expectedSeconds) < 0.05,
                          "Readable expected audio duration")
            }
        }
        let samples = signal(rate: 48_000, frequency: 431)
        archive.receive(PCMChunk(source: .microphone, rate: 48_000, pts: 31, samples: samples))
        try archive.append(PCMChunk(source: .microphone, rate: 44_100, pts: 32,
                                   samples: signal(rate: 44_100, frequency: 431)))
        archive.receive(PCMChunk(source: .microphone, rate: 44_100, pts: 33.125,
                                 samples: signal(rate: 44_100, frequency: 431)))
        try await archive.finish()
        try await archive.finish()
        let resumed = try store.audioChunks(meetingID: meeting.id, source: .microphone)
        try check(resumed.map(\.sequence) == [0, 1, 2, 3, 4] && resumed.allSatisfy { $0.state == .ready },
                  "Pause and format change consume new sequences inside the same window")
        try check(resumed.map(\.startMS) == [0, 30_000, 31_000, 32_000, 33_125], "Resume keeps session time")
        let gaps = try store.gaps(meetingID: meeting.id)
        try check(gaps.count == 1 && gaps.first?.reason == "captureDiscontinuity"
                  && gaps.first?.startMS == 33_000 && gaps.first?.endMS == 33_125,
                  "A source timestamp jump persists an explicit playback gap")
        let emptyMeeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try store.save(emptyMeeting)
        let empty = try AudioArchive(meetingID: emptyMeeting.id, store: store) { _ in }
        try await empty.pause()
        try await empty.finish()
        let emptyRows = try store.audioChunks(meetingID: emptyMeeting.id)
        try check(emptyRows.isEmpty, "An empty archive can be paused and finished")
        print("PASS two encoded tracks, exact rotation, pause, format change, source gap and empty finish")
    }

    private static func recovery(in folder: URL) async throws {
        let (store, meeting) = try fixture(in: folder)
        let archive = try AudioArchive(meetingID: meeting.id, store: store, onFailure: { _ in },
                                       makeEncoder: { try AudioArchive.makeEncoder(url: $0, rate: $1) },
                                       beforeReady: { _ in throw TestFailure("Interrupted after rename") })
        let samples = signal(rate: 48_000, frequency: 431)
        for source in AudioSource.allCases {
            try archive.append(PCMChunk(source: source, rate: 48_000, pts: 0, samples: samples))
        }
        try await expectFinishFailure(archive)
        let writing = try store.audioChunks(meetingID: meeting.id)
        try check(writing.count == 2 && writing.allSatisfy { $0.state == .writing },
                  "Rename precedes the SQLite ready commit")
        let temporary = writing.first { $0.source == .microphone }!
        try FileManager.default.moveItem(at: store.audioURL(for: temporary),
                                         to: store.audioURL(for: temporary, temporary: true))
        let lost = AudioChunkRecord(meetingID: meeting.id, source: .desktop, sequence: 1,
                                    startMS: 1000, endMS: 2000, state: .writing)
        try store.saveAudioChunk(lost)
        try Data("broken".utf8).write(to: store.audioURL(for: lost, temporary: true))
        for _ in 0..<2 {
            let reopened = MeetingStore(folder: folder)
            let rows = try reopened.audioChunks(meetingID: meeting.id)
            let gaps = try reopened.gaps(meetingID: meeting.id)
            let sessions = try reopened.load().meetings
            try check(rows.count == 3 && rows.filter { $0.state == .ready }.count == 2
                      && rows.first { $0.source == .desktop && $0.sequence == 1 }?.state == .missing,
                      "Reconcile final, temporary and corrupt audio without duplication")
            try check(gaps.count == 1 && gaps.first?.startMS == 1000 && gaps.first?.endMS == 2000,
                      "Gaps persist after repeated recovery")
            try check(sessions.first?.state == .interrupted, "Unclosed session becomes interrupted")
        }
        print("PASS SQLite recovery from renamed, temporary and corrupt audio is repeatable")
    }

    private static func diskFull(in folder: URL) async throws {
        let (store, meeting) = try fixture(in: folder)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let archive = try AudioArchive(meetingID: meeting.id, store: store,
                                       onFailure: { _ in failures.withLock { $0 += 1 } },
                                       makeEncoder: { url, rate in
            if url.lastPathComponent == "1.tmp.m4a" { return DiskFullEncoder() }
            return try AudioArchive.makeEncoder(url: url, rate: rate)
        })
        let samples = signal(rate: 48_000, frequency: 431)
        try archive.append(PCMChunk(source: .microphone, rate: 48_000, pts: 0, samples: samples))
        try await archive.pause()
        archive.receive(PCMChunk(source: .microphone, rate: 48_000, pts: 1, samples: samples))
        try await expectFinishFailure(archive)
        try await expectFinishFailure(archive)
        let rows = try store.audioChunks(meetingID: meeting.id)
        try check(rows.count == 2 && rows.first?.state == .ready && rows.last?.state == .missing,
                  "Disk-full keeps the closed file and marks the failed window")
        let file = try AVAudioFile(forReading: store.audioURL(for: rows[0]))
        try check(file.length > 0, "Earlier closed file remains readable")
        let gaps = try store.gaps(meetingID: meeting.id)
        try check(gaps.count == 1 && gaps.first?.startMS == 1000 && gaps.first?.endMS == 2000,
                  "Disk-full persists the missing interval when SQLite remains writable")
        try check(failures.withLock { $0 } == 1, "Notify safe-stop exactly once")
        print("PASS disk-full safe-stop and preservation of closed audio")
    }

    private static func fixture(in folder: URL) throws -> (MeetingStore, Meeting) {
        let store = MeetingStore(folder: folder)
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .room)
        try store.save(meeting)
        return (store, meeting)
    }

    private static func overload(in folder: URL) async throws {
        let (store, meeting) = try fixture(in: folder)
        let entered = DispatchSemaphore(value: 0)
        let unblock = DispatchSemaphore(value: 0)
        let notified = DispatchSemaphore(value: 0)
        let failures = OSAllocatedUnfairLock(initialState: 0)
        let archive = try AudioArchive(meetingID: meeting.id, store: store,
                                       onFailure: { _ in
            failures.withLock { $0 += 1 }
            notified.signal()
        },
                                       makeEncoder: { url, rate in
            let encoder = try AudioArchive.makeEncoder(url: url, rate: rate)
            guard url.deletingLastPathComponent().lastPathComponent == AudioSource.desktop.rawValue else {
                return encoder
            }
            return BlockingEncoder(wrapped: encoder, entered: entered, unblock: unblock)
        })
        let samples = signal(rate: 48_000, frequency: 431)
        archive.receive(PCMChunk(source: .desktop, rate: 48_000, pts: 0, samples: samples))
        try check(entered.wait(timeout: .now() + 5) == .success, "Writer entered blocked encoder")
        do {
            defer { unblock.signal() }
            try archive.append(PCMChunk(source: .microphone, rate: 48_000, pts: 0, samples: samples))
            for second in 1...4 {
                archive.receive(PCMChunk(source: .desktop, rate: 48_000, pts: Double(second), samples: samples))
            }
            try check(notified.wait(timeout: .now()) == .timedOut, "One second of loss stays below threshold")
            for second in 5...6 {
                archive.receive(PCMChunk(source: .desktop, rate: 48_000, pts: Double(second), samples: samples))
            }
            try check(notified.wait(timeout: .now() + 2) == .success,
                      "Safe-stop notification arrives while the encoder is still blocked")
        }
        try await expectFinishFailure(archive)
        let rows = try store.audioChunks(meetingID: meeting.id, source: .desktop)
        let microphone = try store.audioChunks(meetingID: meeting.id, source: .microphone)
        let gaps = try store.gaps(meetingID: meeting.id)
        try check(rows.count == 1 && rows.first?.state == .ready && rows.first?.endMS == 4_000,
                  "Four seconds of queued audio finish before the overflow gap")
        try check(microphone.first?.state == .ready && microphone.first?.endMS == 1_000,
                  "The second writer drains despite the first writer's failure")
        try check(gaps.count == 1 && gaps.first?.startMS == 4_000 && gaps.first?.endMS == 7_000
                  && gaps.first?.reason == "archiveOverflow", "Rejected PCM coalesces into one bounded gap")
        try check(failures.withLock { $0 } == 1, "Sustained overflow requests a safe stop")
        print("PASS bounded capture ingress, coalesced gap and sustained overload safe-stop")
    }

    private static func failedPrefix(in folder: URL) async throws {
        let (store, meeting) = try fixture(in: folder)
        let archive = try AudioArchive(meetingID: meeting.id, store: store, onFailure: { _ in },
                                       makeEncoder: { url, rate in
            try PrefixEncoder(wrapped: AudioArchive.makeEncoder(url: url, rate: rate))
        })
        let samples = signal(rate: 48_000, frequency: 431)
        archive.receive(PCMChunk(source: .microphone, rate: 48_000, pts: 0, samples: samples))
        archive.receive(PCMChunk(source: .microphone, rate: 48_000, pts: 1, samples: samples))
        try await expectFinishFailure(archive)
        for reader in [store, MeetingStore(folder: folder)] {
            let rows = try reader.audioChunks(meetingID: meeting.id)
            let gaps = try reader.gaps(meetingID: meeting.id)
            try check(rows.count == 1 && rows.first?.state == .ready && rows.first?.endMS == 1_000,
                      "Disk-full promotes the readable prefix")
            let file = try AVAudioFile(forReading: reader.audioURL(for: rows[0]))
            try check(file.length == 48_000, "The recovered prefix remains playable")
            try check(gaps.count == 1 && gaps.first?.reason == "writerFailure"
                      && gaps.first?.startMS == 1_000 && gaps.first?.endMS == 2_000,
                      "The writerFailure gap covers only the missing tail, including after reopen")
        }
        print("PASS encoder failure salvages a readable prefix without marking it as a gap")
    }

    private static func failedGapRollback(in folder: URL) async throws {
        let (store, meeting) = try fixture(in: folder)
        let db = try MeetingDatabase(url: store.databaseURL)
        try db.execute("""
            CREATE TRIGGER reject_failed_audio_gap BEFORE INSERT ON gaps
            WHEN NEW.reason = 'writerFailure' AND NEW.source = 'desktop'
            BEGIN SELECT RAISE(ABORT, 'injected gap failure'); END
            """)
        try db.execute("""
            CREATE TRIGGER reject_missing_audio_chunk BEFORE UPDATE ON audio_chunks
            WHEN NEW.state = 'missing' AND NEW.source = 'microphone'
            BEGIN SELECT RAISE(ABORT, 'injected chunk transition failure'); END
            """)
        let archive = try AudioArchive(meetingID: meeting.id, store: store, onFailure: { _ in },
                                       makeEncoder: { _, _ in DiskFullEncoder() })
        let samples = signal(rate: 48_000, frequency: 431)
        for source in AudioSource.allCases {
            archive.receive(PCMChunk(source: source, rate: 48_000, pts: 0, samples: samples))
        }
        try await expectFinishFailure(archive)
        let rows = try store.audioChunks(meetingID: meeting.id)
        let gaps = try store.gaps(meetingID: meeting.id)
        try check(rows.count == 2 && rows.allSatisfy { $0.state == .writing } && gaps.isEmpty,
                  "Rejecting either the gap or the chunk transition rolls back both changes")
        try db.execute("DROP TRIGGER reject_failed_audio_gap")
        try db.execute("DROP TRIGGER reject_missing_audio_chunk")
        let reopened = MeetingStore(folder: folder)
        let recoveredRows = try reopened.audioChunks(meetingID: meeting.id)
        let recoveredGaps = try reopened.gaps(meetingID: meeting.id)
        try check(recoveredRows.count == 2 && recoveredRows.allSatisfy { $0.state == .missing }
                  && recoveredGaps.count == 2
                  && recoveredGaps.allSatisfy { $0.startMS == 0 && $0.endMS == 1_000 },
                  "Startup can settle the failed chunk and gap after SQLite recovers")
        print("PASS failed chunk and gap roll back together")
    }

    private static func signal(rate: Double, frequency: Double) -> [Float] {
        (0..<Int(rate)).map { 0.4 * Float(sin(2 * Double.pi * frequency * Double($0) / rate)) }
    }

    private static func tonePower(_ frequency: Double, in buffer: AVAudioPCMBuffer) -> Double {
        let samples = buffer.floatChannelData![0]
        let radiansPerFrame = 2 * Double.pi * frequency / buffer.format.sampleRate
        var real = 0.0
        var imaginary = 0.0
        for frame in 0..<Int(buffer.frameLength) {
            let phase = Double(frame) * radiansPerFrame
            real += Double(samples[frame]) * cos(phase)
            imaginary += Double(samples[frame]) * sin(phase)
        }
        return real * real + imaginary * imaginary
    }

    private static func expectFinishFailure(_ archive: AudioArchive) async throws {
        do { try await archive.finish() }
        catch { return }
        throw TestFailure("Expected finish to surface the writer error")
    }

    private static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw TestFailure(message) }
    }

    private struct TestFailure: Error {
        let message: String
        init(_ message: String) { self.message = message }
    }

    private struct DiskFullEncoder: AudioArchiveEncoder {
        func write(_ samples: ArraySlice<Float>) throws { throw POSIXError(.ENOSPC) }
        func finish() throws {}
    }

    private final class PrefixEncoder: AudioArchiveEncoder {
        let wrapped: any AudioArchiveEncoder
        private var wrotePrefix = false

        init(wrapped: any AudioArchiveEncoder) { self.wrapped = wrapped }

        func write(_ samples: ArraySlice<Float>) throws {
            guard !wrotePrefix else { throw POSIXError(.ENOSPC) }
            try wrapped.write(samples)
            wrotePrefix = true
        }

        func finish() throws { try wrapped.finish() }
    }

    private final class BlockingEncoder: AudioArchiveEncoder {
        let wrapped: any AudioArchiveEncoder
        let entered: DispatchSemaphore
        let unblock: DispatchSemaphore
        private var blocked = false

        init(wrapped: any AudioArchiveEncoder, entered: DispatchSemaphore, unblock: DispatchSemaphore) {
            self.wrapped = wrapped
            self.entered = entered
            self.unblock = unblock
        }

        func write(_ samples: ArraySlice<Float>) throws {
            if !blocked {
                blocked = true
                entered.signal()
                guard unblock.wait(timeout: .now() + 5) == .success else {
                    throw TestFailure("Timed out waiting for capture test")
                }
            }
            try wrapped.write(samples)
        }

        func finish() throws { try wrapped.finish() }
    }
}
