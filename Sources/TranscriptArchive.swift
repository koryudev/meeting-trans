import AVFoundation
import Foundation

enum TranscriptArchive {
    static func read(store: MeetingStore, meetingID: UUID, range: ASRBacklog) async throws -> [PCMChunk] {
        guard range.start.isFinite, range.end.isFinite, range.start >= 0, range.end > range.start,
              let firstMS = Int64(exactly: (range.start * 1_000).rounded(.down)),
              let lastMS = Int64(exactly: (range.end * 1_000).rounded(.up)) else {
            throw CaptureIssue(ui("Invalid transcription time range.", "Khoảng thời gian chép lại không hợp lệ."))
        }
        let decode = Task.detached(priority: .utility) {
            let rows = try store.audioChunks(meetingID: meetingID, source: range.source, overlapping: firstMS..<lastMS)
            var chunks: [PCMChunk] = []
            for row in rows where row.state == .ready {
                try Task.checkCancellation()
                let url = try store.audioURL(for: row)
                let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
                try append(file, row: row, range: range, to: &chunks)
            }
            return chunks
        }
        return try await withTaskCancellationHandler {
            try await decode.value
        } onCancel: {
            decode.cancel()
        }
    }

    private static func append(_ file: AVAudioFile, row: AudioChunkRecord, range: ASRBacklog,
                               to chunks: inout [PCMChunk]) throws {
        let format = file.processingFormat
        let rate = format.sampleRate
        let start = Double(row.startMS) / 1_000
        let end = min(range.end, Double(row.endMS) / 1_000)
        let channelCount = Int(format.channelCount)
        guard (8_000...384_000).contains(rate), channelCount > 0,
              let firstFrame = Int64(exactly: (max(0, range.start - start) * rate).rounded(.down)),
              let endFrame = Int64(exactly: (max(0, end - start) * rate).rounded(.up)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4_096) else {
            throw CaptureIssue(ui("Cannot read the recorded audio format.", "Không đọc được định dạng âm thanh lưu trữ."))
        }
        let stop = min(file.length, endFrame)
        guard firstFrame < stop else { return }
        file.framePosition = firstFrame
        while file.framePosition < stop {
            try Task.checkCancellation()
            let position = file.framePosition
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(4_096, stop - position)))
            guard buffer.frameLength > 0, let channels = buffer.floatChannelData else { break }
            let count = Int(buffer.frameLength)
            var samples = Array(UnsafeBufferPointer(start: channels[0], count: count))
            if channelCount > 1 {
                for channel in 1..<channelCount {
                    for frame in samples.indices { samples[frame] += channels[channel][frame] }
                }
                for frame in samples.indices { samples[frame] /= Float(channelCount) }
            }
            chunks.append(PCMChunk(source: row.source, rate: rate,
                                   pts: start + Double(position) / rate, samples: samples))
        }
    }
}
