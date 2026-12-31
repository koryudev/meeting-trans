import Foundation
import AVFoundation

@main
struct ArchiveEndurance {
    static func main() async throws {
        let folder = URL(fileURLWithPath: CommandLine.arguments[1])
        let store = MeetingStore(folder: folder)
        let meeting = Meeting(startedAt: Date(), language: .automatic, mode: .brave)
        try store.save(meeting)
        let writer = try AudioArchive(meetingID: meeting.id, store: store) { fatalError($0) }
        for source in AudioSource.allCases {
            for rate in [48000, 44100] {
                let frequency = source == .desktop ? 997.0 : 431.0
                let tone = (0..<rate).map { Float(0.25 * sin(2 * Double.pi * frequency * Double($0) / Double(rate))) }
                var marker = Array(repeating: Float.zero, count: rate)
                let start = rate / 2
                let end = start + rate / 4
                marker.replaceSubrange(start..<end, with: tone[start..<end])
                let first = rate == 48000 ? 0 : 1800
                for index in first..<(first + 1800) {
                    let samples = index == 0 || index == 3599 ? marker : tone
                    try writer.append(PCMChunk(source: source, rate: Double(rate), pts: Double(index), samples: samples))
                }
                try await writer.pause()
            }
        }
        try await writer.finish()
        for source in AudioSource.allCases {
            let rows = try store.audioChunks(meetingID: meeting.id, source: source)
            precondition(rows.count == 120)
            let gaps = try store.gaps(meetingID: meeting.id, source: source)
            precondition(gaps.isEmpty)
            for (index, row) in rows.enumerated() {
                precondition(row.startMS == Int64(index * 30000) && row.endMS == row.startMS + 30000 && row.state == .ready)
                let audio = try AVAudioFile(forReading: store.audioURL(for: row))
                precondition(abs(Double(audio.length) / audio.processingFormat.sampleRate - 30) < 0.05)
                if index != 0 && index != 119 { continue }
                let rate = audio.processingFormat.sampleRate
                let offset = index == 0 ? 0 : 29
                audio.framePosition = Int64(rate) * Int64(offset)
                let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(rate))!
                try audio.read(into: buffer)
                let channel = buffer.floatChannelData![0]
                let onset = (0..<Int(buffer.frameLength)).first { abs(channel[$0]) > 0.1 }!
                let error = abs(Double(onset) * 1000 / rate - 500)
                print(source, row.startMS, "marker offset error (ms)", error)
                precondition(error < 250)
            }
        }
        print("PASS 3600s per source, 240 AAC chunks, pause and rate switch, no missing audio")
    }
}
